//
//  File.swift
//  
//
//  Created by Yusuf Tör on 23/05/2022.
//

import UIKit
import Combine
@testable import SuperwallKit

final class NetworkMock: Network {
  var sentSessionEvents: SessionEventsRequest?
  var sentEvents: [EventsRequest] = []
  var getConfigCalled = false
  var assignmentsConfirmed = false
  var assignments: [PostbackAssignment] = []
  var configReturnValue: Result<Config, Error> = .success(.stub())
  /// When set, `getConfig` returns what this returns instead of
  /// `configReturnValue`, so a test can hold a request open.
  var getConfigHandler: (() async throws -> Config)?
  /// What `isWaitingForForeground` returns.
  var isWaitingForForegroundValue = false
  /// The `maxRetry` of each `getConfig` call, in order.
  var getConfigMaxRetries: [Int?] = []
  var getWebEntitlementsResponse: RedeemResponse?
  var getEntitlementsResponse: EntitlementsResponse?
  /// Returned in order, one per call, before falling back to `getEntitlementsResponse`.
  var getEntitlementsResponses: [EntitlementsResponse] = []
  var getEntitlementsCallCount = 0
  var getEntitlementsDelayNs: UInt64 = 0
  /// Used in order, one per call, before falling back to `getEntitlementsDelayNs`.
  var getEntitlementsDelaysNs: [UInt64] = []
  var redeemError: Error?
  var redeemRequest: RedeemRequest?
  var pollRedemptionResultRequest: PollRedemptionResultRequest?
  var pollRedemptionResultResponses: [Result<RedeemResponse, Error>] = []
  var getIntroOfferTokenResult: Result<[String: IntroOfferToken], Error>?
  var getIntroOfferTokenCallCount = 0
  var redeemDelay: TimeInterval = 0
  var redeemCallCount = 0
  var pollRedemptionResultCallCount = 0
  var teleportStatusResponses: [Result<TeleportStatusResponse, Error>] = []
  var teleportStatusRequests: [String] = []
  var checkoutStatusResponses: [Result<CheckoutStatusResponse, Error>] = []
  var checkoutStatusRequests: [String] = []
  var onRedeemEntitlements: (() -> Void)?
  var onPollRedemptionResult: (() -> Void)?
  var getEnrichmentCallCount = 0
  var onGetEnrichment: (() -> Void)?
  var enrichmentRequests: [EnrichmentRequest] = []
  var enrichmentResponse = Enrichment(user: JSON([:]), device: JSON(["demandScore": 42]))
  var enrichmentError: Error?

  /// When set, `getPaywall` returns this instead of making a request.
  var getPaywallResult: Result<Paywall, Error>?
  var getPaywallCallCount = 0

  override func getPaywall(
    withId identifier: String? = nil,
    fromPlacement placement: PlacementData? = nil,
    retryCount: Int
  ) async throws -> Paywall {
    getPaywallCallCount += 1
    guard let getPaywallResult = getPaywallResult else {
      return try await super.getPaywall(
        withId: identifier,
        fromPlacement: placement,
        retryCount: retryCount
      )
    }
    return try getPaywallResult.get()
  }

  var sendEventsResult: EventsDelivery = .delivered(rejectedIndexes: [])
  /// Waited on before an events request answers, to keep it in flight.
  var holdSendEvents: (@Sendable () async -> Void)?

  var sentEventIdentities: [EventIdentity?] = []
  /// Requests for different users are sent at the same time.
  private let sentEventsLock = NSLock()

  /// The events requests sent so far with the user each was sent for, once
  /// there are at least `count` of them. The queue sends from tasks of its
  /// own, so this waits for them rather than for a fixed time.
  func sentEventRequests(
    atLeast count: Int
  ) async throws -> [(events: EventsRequest, identity: EventIdentity?)] {
    func requests() -> [(events: EventsRequest, identity: EventIdentity?)] {
      return sentEventsLock.withLock {
        zip(sentEvents, sentEventIdentities).map { (events: $0, identity: $1) }
      }
    }
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      let requests = requests()
      if requests.count >= count {
        return requests
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    return requests()
  }

  override func sendEvents(
    events: EventsRequest,
    identity: EventIdentity? = nil
  ) async -> EventsDelivery {
    sentEventsLock.withLock {
      sentEvents.append(events)
      sentEventIdentities.append(identity)
    }
    await holdSendEvents?()
    return sendEventsResult
  }

  override func sendSessionEvents(_ session: SessionEventsRequest) async {
    sentSessionEvents = session
  }

  override var isWaitingForForeground: Bool {
    isWaitingForForegroundValue
  }

  @MainActor
  override func getConfig(
    injectedApplicationStatePublisher: (AnyPublisher<UIApplication.State, Never>)? = nil,
    maxRetry: Int? = nil,
    isRetryingCallback: ((Int) -> Void)? = nil,
    timeout: Seconds? = nil
  ) async throws -> Config {
    getConfigCalled = true
    getConfigMaxRetries.append(maxRetry)
    if let getConfigHandler = getConfigHandler {
      return try await getConfigHandler()
    }

    switch configReturnValue {
    case .success(let success):
      return success
    case .failure(let failure):
      throw failure
    }
  }

  override func getSuperwallProducts() async throws -> SuperwallProductsResponse {
    return SuperwallProductsResponse(data: [])
  }

  override func confirmAssignment(_ assignment: Assignment) async -> Assignment {
    assignmentsConfirmed = true
    assignment.markAsSent()
    return assignment
  }

  /// When set, runs while the assignments request is out, so a test can
  /// change things before it answers.
  var whileGettingAssignments: (() async -> Void)?

  override func getAssignments() async throws -> [PostbackAssignment] {
    await whileGettingAssignments?()
    return assignments
  }

  override func redeemEntitlements(request: RedeemRequest) async throws -> RedeemResponse {
    redeemRequest = request
    redeemCallCount += 1
    onRedeemEntitlements?()

    if redeemDelay > 0 {
      try? await Task.sleep(nanoseconds: UInt64(redeemDelay * 1_000_000_000))
    }

    if let getWebEntitlementsResponse = getWebEntitlementsResponse {
      return getWebEntitlementsResponse
    } else if let redeemError = redeemError {
      throw redeemError
    }
    throw NetworkError.unknown
  }

  override func getEntitlements(
    appUserId: String?,
    deviceId: String
  ) async throws -> EntitlementsResponse {
    getEntitlementsCallCount += 1
    // Picked when the call starts, so a slow call keeps its own response.
    let queuedResponse = getEntitlementsResponses.isEmpty ? nil : getEntitlementsResponses.removeFirst()
    let delay = getEntitlementsDelaysNs.isEmpty ? getEntitlementsDelayNs : getEntitlementsDelaysNs.removeFirst()
    if delay > 0 {
      try? await Task.sleep(nanoseconds: delay)
    }
    if let queuedResponse = queuedResponse {
      return queuedResponse
    }
    if let getEntitlementsResponse = getEntitlementsResponse {
      return getEntitlementsResponse
    } else if let redeemError = redeemError {
      throw redeemError
    }
    throw NetworkError.unknown
  }

  /// Runs while a teleport status request is in flight, before it answers.
  var whileTeleportStatusRequested: (() async -> Void)?

  override func getTeleportStatus(teleportId: String) async throws -> TeleportStatusResponse {
    teleportStatusRequests.append(teleportId)
    if let whileTeleportStatusRequested {
      self.whileTeleportStatusRequested = nil
      await whileTeleportStatusRequested()
    }
    guard !teleportStatusResponses.isEmpty else {
      throw NetworkError.unknown
    }
    return try teleportStatusResponses.removeFirst().get()
  }

  override func getCheckoutStatus(checkoutId: String) async throws -> CheckoutStatusResponse {
    checkoutStatusRequests.append(checkoutId)
    guard !checkoutStatusResponses.isEmpty else {
      throw NetworkError.unknown
    }
    return try checkoutStatusResponses.removeFirst().get()
  }

  override func pollRedemptionResult(request: PollRedemptionResultRequest) async throws -> RedeemResponse {
    pollRedemptionResultRequest = request
    pollRedemptionResultCallCount += 1
    onPollRedemptionResult?()

    if !pollRedemptionResultResponses.isEmpty {
      let result = pollRedemptionResultResponses.removeFirst()
      switch result {
      case .success(let response):
        return response
      case .failure(let error):
        throw error
      }
    }

    if let getWebEntitlementsResponse {
      return getWebEntitlementsResponse
    }
    if let redeemError {
      throw redeemError
    }
    throw NetworkError.unknown
  }

  override func getEnrichment(
    request: EnrichmentRequest,
    injectedApplicationStatePublisher: (AnyPublisher<ApplicationState, Never>)? = nil,
    maxRetry: Int?,
    timeout: Seconds?
  ) async throws -> Enrichment {
    getEnrichmentCallCount += 1
    enrichmentRequests.append(request)
    onGetEnrichment?()
    if let enrichmentError {
      throw enrichmentError
    }
    return enrichmentResponse
  }

  override func getIntroOfferToken(
    productIds: [String],
    appTransactionId: String,
    allowIntroductoryOffer: Bool
  ) async throws -> [String: IntroOfferToken] {
    getIntroOfferTokenCallCount += 1
    if let result = getIntroOfferTokenResult {
      switch result {
      case .success(let tokens):
        return tokens
      case .failure(let error):
        throw error
      }
    }
    throw NetworkError.unknown
  }
}
