//
//  ResponseVerifierTests.swift
//  SuperwallKitTests
//
//  Created by Superwall on 19/11/2026.
//

import Foundation
import Testing
@testable import SuperwallKit

private struct Vectors: Decodable {
  struct Root: Decodable {
    let publicKey: String
  }

  struct Case: Decodable {
    struct Context: Decodable {
      let endpoint: String
      let apiKey: String
      let subject: String
      let deviceId: String
      let nonce: String
    }

    struct Expected: Decodable {
      let status: String
      let reason: String?
    }

    let name: String
    let now: Int64
    let context: Context
    let body: String
    let header: String?
    let expected: Expected
  }

  let roots: [Root]
  let cases: [Case]

  static let shared = decode(responseSigningVectorsJSON)

  /// Responses the services signed through emulated KMS, recorded rather than written by hand.
  static let live = decode(responseSigningLiveVectorsJSON)

  private static func decode(_ json: String) -> Vectors {
    // swiftlint:disable:next force_try
    try! JSONDecoder().decode(Vectors.self, from: Data(json.utf8))
  }

  var trustedRoots: [ResponseVerifier.TrustedRoot] {
    roots.map {
      ResponseVerifier.TrustedRoot(publicKey: Data(base64Encoded: $0.publicKey) ?? Data())
    }
  }
}

private extension Vectors.Case {
  var verifierContext: ResponseVerifier.Context? {
    ResponseVerifier.Endpoint(rawValue: context.endpoint).map {
      ResponseVerifier.Context(
        endpoint: $0,
        apiKey: context.apiKey,
        subject: context.subject,
        deviceId: context.deviceId,
        nonce: context.nonce
      )
    }
  }
}

struct ResponseVerifierTests {
  @Test("the shared vectors are loaded")
  func vectorsAreLoaded() {
    let names = Vectors.shared.cases.map(\.name)
    #expect(names.count >= 42)
    #expect(names.contains("entitlements_verified"))
    #expect(names.contains("x509_kind_rejected"))
  }

  @Test(
    "every shared vector reaches the expected result",
    arguments: Vectors.shared.cases.map(\.name)
  )
  func vector(named name: String) throws {
    let vector = try #require(Vectors.shared.cases.first { $0.name == name })
    let context = try #require(vector.verifierContext)
    let verifier = ResponseVerifier(roots: Vectors.shared.trustedRoots)

    let result = verifier.verify(
      header: vector.header,
      context: context,
      body: Data(base64Encoded: vector.body) ?? Data(),
      now: vector.now
    )

    switch vector.expected.status {
    case "verified":
      #expect(result == .verified)
    case "unsigned":
      #expect(result == .unsigned)
    default:
      guard case .failed(let failure) = result else {
        Issue.record("Expected a failure, got \(result)")
        return
      }
      #expect(failure.rawValue == vector.expected.reason)
    }
  }

  @Test(
    "responses the services signed through KMS verify, and stop verifying when changed",
    arguments: Vectors.live.cases.map(\.name)
  )
  func liveVector(named name: String) throws {
    let vector = try #require(Vectors.live.cases.first { $0.name == name })
    let context = try #require(vector.verifierContext)
    let body = try #require(Data(base64Encoded: vector.body))
    let verifier = ResponseVerifier(roots: Vectors.live.trustedRoots)
    #expect(vector.expected.status == "verified")
    #expect(verifier.verify(header: vector.header, context: context, body: body, now: vector.now) == .verified)

    var tampered = body
    tampered[tampered.count / 2] ^= 0x01
    #expect(
      verifier.verify(header: vector.header, context: context, body: tampered, now: vector.now)
        == .failed(.invalidSignature)
    )
  }

  @Test("the live vectors cover both signed endpoints")
  func liveVectorsCoverBothEndpoints() {
    #expect(Set(Vectors.live.cases.map(\.context.endpoint)) == ["entitlements", "static_config"])
    #expect(Vectors.live.roots.count == 2)
  }

  @Test("a credential that verified once is reused, and still binds the subject")
  func credentialCache() throws {
    let vector = try #require(Vectors.shared.cases.first { $0.name == "entitlements_verified" })
    let context = try #require(vector.verifierContext)
    let body = Data(base64Encoded: vector.body) ?? Data()
    let verifier = ResponseVerifier(roots: Vectors.shared.trustedRoots)

    for _ in 0..<2 {
      #expect(verifier.verify(header: vector.header, context: context, body: body, now: vector.now) == .verified)
    }
    let otherUser = ResponseVerifier.Context(
      endpoint: context.endpoint,
      apiKey: context.apiKey,
      subject: "user_456",
      deviceId: context.deviceId,
      nonce: context.nonce
    )
    #expect(
      verifier.verify(header: vector.header, context: otherUser, body: body, now: vector.now)
        == .failed(.invalidSignature)
    )
  }

  @Test("no embedded roots means nothing verifies")
  func noRoots() throws {
    let vector = try #require(Vectors.shared.cases.first { $0.name == "entitlements_verified" })
    let context = try #require(vector.verifierContext)
    let result = ResponseVerifier(roots: []).verify(
      header: vector.header,
      context: context,
      body: Data(base64Encoded: vector.body) ?? Data(),
      now: vector.now
    )
    #expect(result == .failed(.unknownRoot))
  }

  @Test("header members may come in any order, and unknown ones are ignored")
  func headerOrder() throws {
    let envelope = try #require(
      SignatureEnvelope(header: "sig=:AQ==:,future=1, cred=:AgM=:, kind=raw, t=12, v=1")
    )
    #expect(envelope.version == 1)
    #expect(envelope.signedAt == 12)
    #expect(envelope.credential == Data([2, 3]))
    #expect(SignatureEnvelope(header: "v=1, v=1, t=1, kind=raw, cred=:AA==:, sig=:AA==:") == nil)
    #expect(SignatureEnvelope(header: "v=1, t=-1, kind=raw, cred=:AA==:, sig=:AA==:") == nil)
    #expect(SignatureEnvelope(header: "v=1, t=1, kind=raw, cred=:AQI:, sig=:AA==:") == nil)
    #expect(SignatureEnvelope(header: "v=1, t=1, kind=x509, cred=:AA==:, sig=:AA==:") == nil)
    #expect(SignatureEnvelope(header: "v=1, t=01, kind=raw, cred=:AA==:, sig=:AA==:") == nil)
    #expect(SignatureEnvelope(header: "v=01, t=1, kind=raw, cred=:AA==:, sig=:AA==:") == nil)
    #expect(SignatureEnvelope(header: "v=1, t=0, kind=raw, cred=:AA==:, sig=:AA==:")?.signedAt == 0)
  }

  @Test("a version too large for Int is malformed, not a trap")
  func hugeVersion() {
    // Unsupported on every platform, 32-bit watches included (the version is an Int64).
    let result = ResponseVerifier(roots: []).verify(
      header: "v=999999999999999, t=1, kind=raw, cred=:AA==:, sig=:AA==:",
      context: ResponseVerifier.Context(
        endpoint: .entitlements,
        apiKey: "pk",
        subject: "u",
        deviceId: "",
        nonce: "n"
      ),
      body: Data(),
      now: 0
    )
    #expect(result == .failed(.unsupportedVersion))
  }

  @Test("embedded roots are P-384 points, and a bad one is left out")
  func embeddedRoots() {
    for encoded in [ResponseSigningRoots.active, ResponseSigningRoots.standby].compactMap({ $0 }) {
      #expect(ResponseSigningRoots.decode([encoded]).count == 1)
    }
    if let active = ResponseSigningRoots.active {
      #expect(active != ResponseSigningRoots.standby)
    }
    let vectorRoots = Vectors.shared.roots.map(\.publicKey)
    #expect(ResponseSigningRoots.decode(vectorRoots).count == 2)
    let truncated = String(vectorRoots[0].dropFirst(4))
    var offCurve = Data(base64Encoded: vectorRoots[0]) ?? Data()
    offCurve[96] ^= 0x01
    let rejected = ["AQID", "not base64", truncated, offCurve.base64EncodedString()]
    #expect(ResponseSigningRoots.decode(rejected).isEmpty)
  }

  @Test("the release check refuses any root the SDK wouldn't trust")
  func releaseCheck() throws {
    let roots = Vectors.shared.roots.map(\.publicKey)
    let active = roots[0]
    let standby = roots[1]
    #expect(ResponseSigningRoots.releaseProblems(active: active, standby: standby).isEmpty)

    var offCurve = try #require(Data(base64Encoded: active))
    offCurve[96] ^= 0x01
    // The same 97 bytes with a non-zero unused bit in the character before the "==".
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
    let lastIndex = try #require(alphabet.firstIndex(of: Array(active)[active.count - 3]))
    let nonCanonical = String(active.dropLast(3)) + String(alphabet[lastIndex ^ 1]) + "=="
    #expect(SignatureEnvelope.canonicalBase64(nonCanonical) == nil)

    #expect(ResponseSigningRoots.releaseProblems(active: nil, standby: standby).count == 1)
    #expect(ResponseSigningRoots.releaseProblems(active: nil, standby: nil).count == 2)
    #expect(ResponseSigningRoots.releaseProblems(active: active, standby: active).count == 1)
    #expect(
      ResponseSigningRoots.releaseProblems(active: active, standby: offCurve.base64EncodedString()).count == 1
    )
    #expect(ResponseSigningRoots.releaseProblems(active: nonCanonical, standby: standby).count == 1)
  }

  @Test("signatures must be strict DER")
  func strictDer() {
    let r = Data(repeating: 0x11, count: 48)
    let s = Data(repeating: 0x22, count: 48)
    func integer(_ content: Data) -> Data { Data([0x02, UInt8(content.count)]) + content }
    func sequence(_ content: Data) -> Data { Data([0x30, UInt8(content.count)]) + content }
    let strict = sequence(integer(r) + integer(s))
    #expect(ResponseVerifier.isStrictDerSignature(strict))
    // A leading zero is required before a byte with the top bit set.
    let high = Data(repeating: 0x81, count: 48)
    #expect(ResponseVerifier.isStrictDerSignature(sequence(integer(Data([0]) + high) + integer(s))))

    let rejected: [Data] = [
      // Long-form lengths below 128, with or without a leading zero byte.
      Data([0x30, 0x81, strict[1]]) + strict.dropFirst(2),
      Data([0x30, 0x82, 0x00, strict[1]]) + strict.dropFirst(2),
      // An unneeded leading zero, a negative integer, an empty integer.
      sequence(integer(Data([0]) + r) + integer(s)),
      sequence(integer(Data([0x81]) + r.prefix(47)) + integer(s)),
      sequence(Data([0x02, 0x00]) + integer(s)),
      // 49 bytes of magnitude.
      sequence(integer(Data([0x01]) + r) + integer(s)),
      // Trailing bytes inside and after the sequence, a truncated one, nothing.
      sequence(integer(r) + integer(s) + Data([0])),
      strict + Data([0]),
      strict.dropLast(),
      Data()
    ]
    for der in rejected {
      #expect(!ResponseVerifier.isStrictDerSignature(Data(der)))
    }
  }
}
