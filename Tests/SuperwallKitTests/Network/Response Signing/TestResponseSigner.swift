//
//  TestResponseSigner.swift
//  SuperwallKitTests
//

import CryptoKit
import Foundation
@testable import SuperwallKit

/// Signs responses as the backend does (superwall/paywall-next `packages/response-signing`), with a
/// throwaway root and signing key, so tests can sign whatever request a stubbed server receives.
final class TestResponseSigner {
  private let root = P384.Signing.PrivateKey()
  private let signingKey = P384.Signing.PrivateKey()
  private let credential: Data

  /// The root's 97-byte uncompressed point, to trust it with `ResponseVerifier.TrustedRoot`.
  var rootPoint: Data {
    root.publicKey.x963Representation
  }

  init(now: Int64 = Int64(Date().timeIntervalSince1970)) {
    // Version 1, algorithm 2 (ECDSA P-384 / SHA-384).
    var statement = Data([1, 2])
    statement.append(Data(SHA256.hash(data: root.publicKey.x963Representation)))
    statement.append(Self.bigEndian(now - 3600))
    statement.append(Self.bigEndian(now - 3600 + 7 * 86_400))
    statement.append(signingKey.publicKey.x963Representation)
    // swiftlint:disable:next force_try
    let rootSignature = try! root.signature(
      for: Data("superwall-signing-key-v1\u{0}".utf8) + statement
    ).derRepresentation
    statement.append(contentsOf: [UInt8(rootSignature.count >> 8), UInt8(rootSignature.count & 0xFF)])
    statement.append(rootSignature)
    credential = statement
  }

  /// The `X-Superwall-Signature` value for `body` answering a request with `context`.
  func header(context: ResponseVerifier.Context, body: Data) -> String {
    let signedAt = Int64(Date().timeIntervalSince1970)
    let message = ResponseVerifier.signedMessage(
      credentialHash: Data(SHA256.hash(data: credential)),
      signedAt: signedAt,
      context: context,
      body: body
    )
    // swiftlint:disable:next force_try
    let signature = try! signingKey.signature(for: message).derRepresentation
    return "v=1, t=\(signedAt), kind=raw, cred=:\(credential.base64EncodedString()):, "
      + "sig=:\(signature.base64EncodedString()):"
  }

  private static func bigEndian(_ value: Int64) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
  }
}
