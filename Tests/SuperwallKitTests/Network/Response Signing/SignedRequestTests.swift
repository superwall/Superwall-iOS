//
//  SignedRequestTests.swift
//  SuperwallKitTests
//
//  Signed requests through `CustomURLSession`, retries included, against a stubbed server that
//  signs as the backend does.
//

import CryptoKit
import Foundation
import Testing
@testable import SuperwallKit

/// What the stubbed server received, and how it answers each attempt.
private final class SigningStub: URLProtocol {
  struct Received {
    let nonce: String?
    let apiKey: String?
    let body: Data
  }

  struct Answer {
    var status = 200
    var signature: String?
    var body = Data(#"{"ok":"yes"}"#.utf8)
  }

  private static let lock = NSLock()
  private static var receivedRequests: [Received] = []
  private static var answer: (Received, _ attempt: Int) -> Answer = { _, _ in Answer() }

  static var received: [Received] {
    lock.lock()
    defer { lock.unlock() }
    return receivedRequests
  }

  static func reset(answer: @escaping (Received, _ attempt: Int) -> Answer) {
    lock.lock()
    defer { lock.unlock() }
    receivedRequests = []
    self.answer = answer
  }

  override class func canInit(with request: URLRequest) -> Bool {
    return true
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    return request
  }

  override func startLoading() {
    let received = Received(
      nonce: request.value(forHTTPHeaderField: "X-Superwall-Nonce"),
      apiKey: request.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) },
      body: request.httpBody ?? Self.read(request.httpBodyStream)
    )
    Self.lock.lock()
    Self.receivedRequests.append(received)
    let attempt = Self.receivedRequests.count
    let answer = Self.answer(received, attempt)
    Self.lock.unlock()

    var headers = ["Content-Type": "application/json"]
    headers["X-Superwall-Signature"] = answer.signature
    let response = HTTPURLResponse(
      url: request.url ?? URL(fileURLWithPath: "/"),
      statusCode: answer.status,
      httpVersion: nil,
      headerFields: headers
    )
    if let response = response {
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    client?.urlProtocol(self, didLoad: answer.body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  private static func read(_ stream: InputStream?) -> Data {
    guard let stream = stream else {
      return Data()
    }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      if count <= 0 {
        break
      }
      data.append(buffer, count: count)
    }
    return data
  }
}

private struct Answer: Decodable, Equatable {
  let ok: String
}

@Suite(.serialized)
struct SignedRequestTests {
  private let signer = TestResponseSigner()
  private let requestBody = Data(#"{"deviceId":"d1", "appUserId":"user_1","codes":[]}"#.utf8)

  private func hexSHA256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// A redeem answer signed for the request as received: its key, its nonce, and `subject`.
  private func signature(for received: SigningStub.Received, subject: String) -> String {
    signer.header(
      context: ResponseVerifier.Context(
        endpoint: .redeem,
        apiKey: received.apiKey ?? "",
        subject: subject,
        deviceId: "",
        nonce: received.nonce ?? ""
      ),
      body: SigningStub.Answer().body
    )
  }

  private func makeSession(enforce: Bool) -> (CustomURLSession, DependencyContainer) {
    let container = DependencyContainer()
    container.storage.apiKey = "pk_test"
    container.configManager.options.shouldEnforceResponseSignatures = enforce
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SigningStub.self]
    let session = CustomURLSession(
      factory: container,
      urlSession: URLSession(configuration: configuration),
      responseVerifier: ResponseVerifier(roots: [ResponseVerifier.TrustedRoot(publicKey: signer.rootPoint)])
    )
    return (session, container)
  }

  private func redeem(
    _ session: CustomURLSession,
    container: DependencyContainer,
    retries: Int = 0
  ) async throws -> Answer {
    let endpoint = Endpoint<EndpointKinds.SubscriptionsAPI, Answer>(
      retryCount: retries,
      retryInterval: 0.01,
      components: .init(host: .subscriptionsApi, path: "redeem", bodyData: requestBody),
      method: .post,
      signedAs: .forRequestBody(.redeem, body: requestBody)
    )
    return try await session.request(endpoint, data: SuperwallRequestData(factory: container))
  }

  @Test("a redeem answer is verified against the exact body sent, with a fresh nonce")
  func redeemBinding() async throws {
    SigningStub.reset { received, _ in
      SigningStub.Answer(signature: signature(for: received, subject: hexSHA256(received.body)))
    }
    let (session, container) = makeSession(enforce: true)
    #expect(try await redeem(session, container: container) == Answer(ok: "yes"))
    let received = try #require(SigningStub.received.first)
    #expect(received.body == requestBody)
    #expect(received.nonce?.count == 22)
  }

  @Test("an answer signed for another request body is rejected")
  func anotherBody() async {
    SigningStub.reset { received, _ in
      SigningStub.Answer(signature: signature(for: received, subject: hexSHA256(Data("other".utf8))))
    }
    let (session, container) = makeSession(enforce: true)
    await #expect(throws: NetworkError.invalidResponseSignature) {
      _ = try await redeem(session, container: container)
    }
  }

  @Test("each retry sends a new nonce, and the answer is verified against the one it answered")
  func nonceForEachAttempt() async throws {
    SigningStub.reset { received, attempt in
      attempt == 1
        ? SigningStub.Answer(status: 500)
        : SigningStub.Answer(signature: signature(for: received, subject: hexSHA256(received.body)))
    }
    let (session, container) = makeSession(enforce: true)
    #expect(try await redeem(session, container: container, retries: 2) == Answer(ok: "yes"))
    let nonces = SigningStub.received.compactMap(\.nonce)
    #expect(nonces.count == 2)
    #expect(Set(nonces).count == 2)
  }

  @Test("an answer held back from one attempt and delivered on the next doesn't verify")
  func heldBackAnswer() async {
    var firstNonce: String?
    SigningStub.reset { received, attempt in
      if attempt == 1 {
        firstNonce = received.nonce
        return SigningStub.Answer(status: 500)
      }
      let replayed = SigningStub.Received(nonce: firstNonce, apiKey: received.apiKey, body: received.body)
      return SigningStub.Answer(signature: signature(for: replayed, subject: hexSHA256(received.body)))
    }
    let (session, container) = makeSession(enforce: true)
    await #expect(throws: NetworkError.invalidResponseSignature) {
      _ = try await redeem(session, container: container, retries: 2)
    }
  }

  @Test("an unsigned answer is rejected every time when enforcing, even once it's been reported")
  func unsignedEveryTime() async {
    SigningStub.reset { _, _ in SigningStub.Answer() }
    let (session, container) = makeSession(enforce: true)
    for _ in 0..<2 {
      await #expect(throws: NetworkError.invalidResponseSignature) {
        _ = try await redeem(session, container: container)
      }
    }
  }

  @Test("report-only uses an unsigned answer")
  func reportOnly() async throws {
    SigningStub.reset { _, _ in SigningStub.Answer() }
    let (session, container) = makeSession(enforce: false)
    #expect(try await redeem(session, container: container) == Answer(ok: "yes"))
  }
}
