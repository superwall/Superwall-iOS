//
//  ResponseVerifier.swift
//  SuperwallKit
//
//  Created by Superwall on 19/11/2026.
//

import CryptoKit
import Foundation

/// Verifies `X-Superwall-Signature` on SDK responses. The format and the shared test vectors live
/// in superwall/paywall-next `packages/response-signing`; Android implements the same steps.
///
/// The response is signed by a short-lived signing key, which an embedded root authorises with a
/// raw key statement (`kind=raw`, the only kind): a fixed layout the root signs directly. There is
/// no X.509 and no intermediate, so there's nothing to parse but that layout.
final class ResponseVerifier: @unchecked Sendable {
  /// A root the SDK trusts: its 97-byte uncompressed P-384 public key (see ``ResponseSigningRoots``).
  struct TrustedRoot {
    let publicKey: Data

    var keyId: Data {
      Data(SHA256.hash(data: publicKey))
    }
  }

  enum Endpoint: String {
    case staticConfig = "static_config"
    case entitlements
    /// `POST /redeem`; its subject is the request body's hash (``SignedResponse/forRequestBody(_:body:)``).
    case redeem
    /// `POST /checkout/session/poll-redemption-result`, bound like ``redeem``.
    case pollRedemptionResult = "poll_redemption_result"
  }

  /// What the response must be about, from the request this SDK sent:
  /// - `apiKey`: the public API key the request used.
  /// - `subject`: entitlements, the user ID in the path (not URL-encoded); redemption, the request
  ///   body's SHA-256 in lowercase hex; empty for config.
  /// - `deviceId`: entitlements only, the `deviceId` query value; empty otherwise.
  /// - `nonce`: the `X-Superwall-Nonce` the answered attempt sent; empty for config.
  ///
  /// Callers that enforce must also treat ``Result/unsigned`` as a failure and send a fresh nonce
  /// with every attempt. Several signature header lines arrive joined by ", ", which HTTP defines
  /// as the same value; two complete signatures then repeat members and are malformed.
  struct Context: Equatable {
    let endpoint: Endpoint
    let apiKey: String
    let subject: String
    let deviceId: String
    let nonce: String
  }

  enum Failure: String, Error {
    case malformedHeader = "malformed_header"
    case unsupportedVersion = "unsupported_version"
    case malformedCredential = "malformed_credential"
    case unknownRoot = "unknown_root"
    case invalidCredentialSignature = "invalid_credential_signature"
    case credentialNotValidAtSigningTime = "credential_not_valid_at_signing_time"
    case signedInFuture = "signed_in_future"
    case credentialExpired = "credential_expired"
    case invalidSignature = "invalid_signature"
  }

  enum Result: Equatable {
    case verified
    case unsigned
    case failed(Failure)
  }

  private struct VerifiedKey {
    let publicKey: P384.Signing.PublicKey
    let notBefore: Int64
    let notAfter: Int64
  }

  /// How far the device clock may be from the server's: a signature dated further ahead than this
  /// is rejected, and so is any response once the clock is this far past the signing key's expiry.
  /// Generous, because device clocks are often wrong; entitlements get their freshness from the
  /// nonce, not the clock.
  static let clockToleranceSeconds: Int64 = 24 * 60 * 60

  /// The longest validity a key statement may give a signing key (7 days issued, plus a day).
  /// Longer ones are refused, so whoever can make the root sign can't mint long-lived keys.
  static let maxSigningKeyLifetimeSeconds: Int64 = 8 * 24 * 60 * 60

  private static let pointLength = 97
  /// The key statement's algorithm: ECDSA P-384 / SHA-384.
  private static let algorithm: UInt8 = 2
  private static let statementLength = 1 + 1 + 32 + 8 + 8 + pointLength
  private static let keyStatementPrefix = Data("superwall-signing-key-v1\u{0}".utf8)
  private static let responsePrefix = Data("superwall-response-v1\u{0}".utf8)

  private let roots: [TrustedRoot]
  private let lock = NSLock()
  /// Verified credentials, keyed by SHA-256, so a reused credential is checked once.
  private var credentialCache: [String: VerifiedKey] = [:]
  private static let maxCachedCredentials = 8

  /// Whether any root is embedded. Without one nothing can verify.
  var hasRoots: Bool {
    return !roots.isEmpty
  }

  init(roots: [TrustedRoot] = ResponseSigningRoots.all) {
    self.roots = roots
  }

  /// - Parameters:
  ///   - header: The response's `X-Superwall-Signature`, or `nil`.
  ///   - body: The response body exactly as received, after decompression.
  ///   - now: The device's current Unix time in seconds.
  func verify(
    header: String?,
    context: Context,
    body: Data,
    now: Int64
  ) -> Result {
    guard let header = header else {
      return .unsigned
    }
    guard let envelope = SignatureEnvelope(header: header) else {
      return .failed(.malformedHeader)
    }
    guard envelope.version == SignatureEnvelope.currentVersion else {
      return .failed(.unsupportedVersion)
    }

    let credentialHash = Data(SHA256.hash(data: envelope.credential))
    let cacheKey = credentialHash.base64EncodedString()
    let key: VerifiedKey
    let cached = lock.withLock { credentialCache[cacheKey] }
    if let cached = cached {
      key = cached
    } else {
      switch verifyRawCredential(envelope.credential) {
      case .success(let verifiedKey):
        key = verifiedKey
      case .failure(let failure):
        return .failed(failure)
      }
    }

    if let failure = Self.timeFailure(signedAt: envelope.signedAt, key: key, now: now) {
      return .failed(failure)
    }
    // Only cache a credential once it's been used for a valid signing time, and only on a miss.
    if cached == nil {
      lock.withLock {
        if credentialCache[cacheKey] == nil, credentialCache.count >= Self.maxCachedCredentials {
          credentialCache.removeAll()
        }
        credentialCache[cacheKey] = key
      }
    }

    let message = Self.signedMessage(
      credentialHash: credentialHash,
      signedAt: envelope.signedAt,
      context: context,
      body: body
    )
    return Self.verifyEcdsa(key.publicKey, derSignature: envelope.signature, message: message)
      ? .verified
      : .failed(.invalidSignature)
  }

  /// The signing time must be inside the key's validity and not far ahead of the device clock,
  /// and the device clock not far past the key's expiry: that bounds what a leaked signing key, or
  /// a replayed config, is good for.
  private static func timeFailure(signedAt: Int64, key: VerifiedKey, now: Int64) -> Failure? {
    if signedAt < key.notBefore || signedAt > key.notAfter {
      return .credentialNotValidAtSigningTime
    }
    if signedAt > now + clockToleranceSeconds {
      return .signedInFuture
    }
    if now - clockToleranceSeconds > key.notAfter {
      return .credentialExpired
    }
    return nil
  }

  // MARK: - Raw key statements

  /// `u8 version | u8 alg | [32] rootKeyId | i64 notBefore | i64 notAfter | [97] key`
  /// `u16 sigLen | [sigLen]` root signature over `keyStatementPrefix || statement`.
  private func verifyRawCredential(_ credential: Data) -> Swift.Result<VerifiedKey, Failure> {
    let bytes = [UInt8](credential)
    let length = Self.statementLength
    guard
      bytes.count >= length + 2,
      bytes[0] == 1,
      bytes[1] == Self.algorithm
    else {
      return .failure(.malformedCredential)
    }
    let signatureLength = Int(bytes[length]) << 8 | Int(bytes[length + 1])
    guard bytes.count == length + 2 + signatureLength else {
      return .failure(.malformedCredential)
    }

    let rootKeyId = Data(bytes[2..<34])
    guard
      let root = roots.first(where: { $0.keyId == rootKeyId }),
      let rootKey = Self.uncompressedPoint(root.publicKey)
    else {
      return .failure(.unknownRoot)
    }
    let statement = Data(bytes[0..<length])
    let rootSignature = Data(bytes[(length + 2)...])
    guard Self.verifyEcdsa(
      rootKey,
      derSignature: rootSignature,
      message: Self.keyStatementPrefix + statement
    ) else {
      return .failure(.invalidCredentialSignature)
    }
    // What the root signed must still make sense: a real validity no longer than the cap, and a
    // signing key that is a point on P-384 (CryptoKit checks the curve).
    let notBefore = Self.int64(bytes, at: 34)
    let notAfter = Self.int64(bytes, at: 42)
    let (lifetime, overflow) = notAfter.subtractingReportingOverflow(notBefore)
    guard
      !overflow,
      lifetime >= 0,
      lifetime <= Self.maxSigningKeyLifetimeSeconds,
      let signingKey = Self.uncompressedPoint(Data(bytes[50..<(50 + Self.pointLength)]))
    else {
      return .failure(.malformedCredential)
    }
    return .success(VerifiedKey(publicKey: signingKey, notBefore: notBefore, notAfter: notAfter))
  }

  private static func int64(_ bytes: [UInt8], at offset: Int) -> Int64 {
    var value: UInt64 = 0
    for byte in bytes[offset..<(offset + 8)] {
      value = value << 8 | UInt64(byte)
    }
    return Int64(bitPattern: value)
  }

  // MARK: - Signed message

  static func signedMessage(
    credentialHash: Data,
    signedAt: Int64,
    context: Context,
    body: Data
  ) -> Data {
    var message = responsePrefix
    let fields: [Data] = [
      credentialHash,
      Data(String(signedAt).utf8),
      Data(context.endpoint.rawValue.utf8),
      Data(context.apiKey.utf8),
      Data(context.subject.utf8),
      Data(context.deviceId.utf8),
      Data(context.nonce.utf8),
      Data(SHA256.hash(data: body))
    ]
    for field in fields {
      let length = UInt32(field.count).bigEndian
      withUnsafeBytes(of: length) { message.append(contentsOf: $0) }
      message.append(field)
    }
    return message
  }

  /// A P-384 public key from its 97-byte uncompressed form (`0x04 || x || y`) only. CryptoKit's
  /// x9.63 parser may also take other forms, which the other platforms refuse.
  static func uncompressedPoint(_ point: Data) -> P384.Signing.PublicKey? {
    guard point.count == pointLength, point.first == 0x04 else {
      return nil
    }
    return try? P384.Signing.PublicKey(x963Representation: point)
  }

  /// ECDSA P-384 / SHA-384 with a DER signature. Malformed input is `false`. The encoding is
  /// checked here rather than left to CryptoKit, so every platform accepts exactly the same bytes.
  static func verifyEcdsa(
    _ publicKey: P384.Signing.PublicKey,
    derSignature: Data,
    message: Data
  ) -> Bool {
    guard
      isStrictDerSignature(derSignature),
      let signature = try? P384.Signing.ECDSASignature(derRepresentation: derSignature)
    else {
      return false
    }
    return publicKey.isValidSignature(signature, for: message)
  }

  /// A DER `SEQUENCE { INTEGER r, INTEGER s }` as the spec requires: minimal lengths, each
  /// integer positive and minimal with at most 48 bytes of magnitude, nothing after it.
  static func isStrictDerSignature(_ signature: Data) -> Bool {
    var reader = StrictDerReader(bytes: Array(signature))
    guard
      reader.readByte() == 0x30,
      let length = reader.readLength(),
      reader.remaining == length,
      reader.readInteger(),
      reader.readInteger()
    else {
      return false
    }
    return reader.remaining == 0
  }
}

/// Reads the two DER forms an ECDSA signature uses, refusing anything that isn't minimal.
private struct StrictDerReader {
  let bytes: [UInt8]
  var offset = 0

  var remaining: Int {
    return bytes.count - offset
  }

  mutating func readByte() -> UInt8? {
    guard offset < bytes.count else {
      return nil
    }
    defer { offset += 1 }
    return bytes[offset]
  }

  mutating func readLength() -> Int? {
    guard let first = readByte() else {
      return nil
    }
    if first < 0x80 {
      return Int(first)
    }
    let count = Int(first & 0x7F)
    guard count > 0, count <= 2, remaining >= count else {
      return nil
    }
    var length = 0
    for index in 0..<count {
      guard let byte = readByte(), index > 0 || byte != 0 else {
        return nil
      }
      length = length << 8 | Int(byte)
    }
    // The long form only for lengths the short form can't hold.
    return length >= 0x80 ? length : nil
  }

  mutating func readInteger() -> Bool {
    guard
      readByte() == 0x02,
      let length = readLength(),
      length > 0,
      remaining >= length
    else {
      return false
    }
    let first = bytes[offset]
    guard first & 0x80 == 0 else {
      return false
    }
    if length > 1, first == 0, bytes[offset + 1] & 0x80 == 0 {
      return false
    }
    let magnitude = first == 0 ? length - 1 : length
    offset += length
    return magnitude <= 48
  }
}
