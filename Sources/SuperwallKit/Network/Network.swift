//
//  ModelLoader.swift
//  Superwall
//
//  Created by Yusuf Tör on 04/03/2022.
//
// swiftlint:disable type_body_length file_length

import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Combine

class Network {
  private let urlSession: CustomURLSession
  private let factory: ApiFactory
  private let options: SuperwallOptions
  /// Requests wait while this is `background`. A Mac app is never suspended, so
  /// there it starts out active rather than waiting for its first activation.
  #if os(macOS)
  private var applicationStateSubject: CurrentValueSubject<ApplicationState, Never> = .init(.active)
  #else
  private var applicationStateSubject: CurrentValueSubject<ApplicationState, Never> = .init(.background)
  #endif

  init(
    urlSession: CustomURLSession? = nil,
    options: SuperwallOptions,
    factory: ApiFactory
  ) {
    self.options = options
    self.urlSession = urlSession ?? CustomURLSession(factory: factory)
    self.factory = factory

    Task { @MainActor [weak self] in
      self?.applicationStateDidChange()
    }

    NotificationCenter.default.addObserver(
      self,
      selector: #selector(applicationStateDidChange),
      name: SystemInfo.applicationDidBecomeActiveNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(applicationStateDidChange),
      name: SystemInfo.applicationDidEnterBackgroundNotification,
      object: nil
    )
  }

  /// Whether a request made now would wait for the app to come to the
  /// foreground before it's sent.
  var isWaitingForForeground: Bool {
    if Self.isShareExtension {
      return false
    }
    return applicationStateSubject.value == .background
  }

  /// Share extensions shouldn't need to wait for the app to be in the foreground to run.
  private static var isShareExtension: Bool {
    Bundle.main.bundlePath.hasSuffix(".appex")
  }

  @objc
  @MainActor
  private func applicationStateDidChange() {
    guard let sharedApplication = PlatformApplication.sharedApplication else {
      return
    }
    applicationStateSubject.send(sharedApplication.applicationState)
  }

  /// Sends `events` to the collector.
  ///
  /// - Parameter identity: The user the events were tracked for. When that
  ///   user has since been replaced, the events are still sent as theirs.
  /// - Returns: Which of the events reached Superwall.
  @discardableResult
  func sendEvents(
    events: EventsRequest,
    identity: EventIdentity? = nil
  ) async -> EventsDelivery {
    guard let endpoint = Endpoint<EndpointKinds.Superwall, EventsResponse>.events(eventsRequest: events) else {
      return .failed
    }
    do {
      let result = try await urlSession.request(
        endpoint,
        data: SuperwallRequestData(factory: factory, eventIdentity: identity)
      )
      switch result.status {
      case .ok:
        break
      case .partialSuccess:
        Logger.debug(
          logLevel: .warn,
          scope: .network,
          message: "Request had partial success: /events",
          info: ["payload": result.invalidIndexes as Any]
        )
      case .unknown:
        Logger.debug(
          logLevel: .warn,
          scope: .network,
          message: "Request had an unknown status: /events"
        )
      }
      return result.delivery
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /events",
        info: ["payload": events.redactedForLogs],
        error: error
      )
      return .failure(from: error)
    }
  }

  func getPaywall(
    withId identifier: String? = nil,
    fromPlacement placement: PlacementData? = nil,
    retryCount: Int
  ) async throws -> Paywall {
    do {
      return try await urlSession.request(
        .paywall(
          withIdentifier: identifier,
          fromPlacement: placement,
          retryCount: retryCount,
          appUserId: factory.identityManager.userId,
          apiKey: factory.storage.apiKey,
          config: factory.configManager.config,
          locale: factory.deviceHelper.localeIdentifier
        ),
        data: SuperwallRequestData(factory: factory)
      )
    } catch {
      if identifier == nil {
        Logger.debug(
          logLevel: .error,
          scope: .network,
          message: "Request Failed: /paywall",
          info: [
            "identifier": identifier ?? "none",
            "event": placement.debugDescription
          ],
          error: error
        )
      } else {
        Logger.debug(
          logLevel: .error,
          scope: .network,
          message: "Request Failed: /paywall/:identifier",
          error: error
        )
      }
      throw error
    }
  }

  /// Resolves a numeric paywall database id to its identifier (slug) so the
  /// debug/preview flow can fetch a single paywall instead of all of them.
  func resolvePaywallIdentifier(
    forDatabaseId databaseId: String,
    retryCount: Int = 6
  ) async throws -> PaywallSummary {
    do {
      return try await urlSession.request(
        .resolvePaywall(
          byDatabaseId: databaseId,
          retryCount: retryCount
        ),
        data: SuperwallRequestData(
          factory: factory,
          isForDebugging: true
        )
      )
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /v2/paywalls/resolve",
        error: error
      )
      throw error
    }
  }

  /// Lists the paywalls available to preview for the application in the
  /// debugger's signed preview token, backing the debugger's paywall picker.
  ///
  /// Retries less than the resolver: this only populates an optional picker, so
  /// a failure should degrade to "no alternatives to offer" quickly rather than
  /// hold the debugger up.
  func listPreviewPaywalls(retryCount: Int = 2) async throws -> PaywallPreviewList {
    do {
      return try await urlSession.request(
        .listPreviewPaywalls(retryCount: retryCount),
        data: SuperwallRequestData(
          factory: factory,
          isForDebugging: true
        )
      )
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /v2/paywalls/preview-list",
        error: error
      )
      throw error
    }
  }

  func getConfig(
    injectedApplicationStatePublisher: (AnyPublisher<ApplicationState, Never>)? = nil,
    maxRetry: Int? = nil,
    isRetryingCallback: ((Int) -> Void)? = nil,
    timeout: Seconds? = nil
  ) async throws -> Config {
    try await appInForeground(injectedApplicationStatePublisher)

    do {
      let requestId = UUID().uuidString
      var config = try await urlSession.request(
        .config(
          maxRetry: maxRetry ?? options.maxConfigRetryCount,
          apiKey: factory.storage.apiKey,
          timeout: timeout
        ),
        data: SuperwallRequestData(
          factory: factory,
          requestId: requestId
        ),
        isRetryingCallback: isRetryingCallback
      )
      config.requestId = requestId
      return config
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /static_config",
        error: error
      )
      throw error
    }
  }

  @MainActor
  private func appInForeground(
    _ injectedApplicationStatePublisher: (AnyPublisher<ApplicationState, Never>)? = nil
  ) async throws {
    if Self.isShareExtension {
      return
    }

    let existingApplicationStatePublisher = self.applicationStateSubject.eraseToAnyPublisher()
    let applicationStatePublisher = injectedApplicationStatePublisher ?? existingApplicationStatePublisher

    // Suspend until app is in foreground.
    try await applicationStatePublisher
      .subscribe(on: DispatchQueue.main)
      .filter { $0 != .background }
      .throwableAsync()
  }

  func getEnrichment(
    request: EnrichmentRequest,
    injectedApplicationStatePublisher: (AnyPublisher<ApplicationState, Never>)? = nil,
    maxRetry: Int?,
    timeout: Seconds?
  ) async throws -> Enrichment {
    let configManager = factory.configManager
    let canSend: @Sendable () -> Bool = { [weak configManager] in
      guard let behavior = configManager?.options.eventTrackingBehavior else {
        return false
      }
      return behavior != .none
    }
    do {
      try await appInForeground(injectedApplicationStatePublisher)

      // The app can opt out while waiting for the foreground.
      if !canSend() {
        throw NetworkError.trackingDisabled
      }

      let start = InternalSuperwallEvent.EnrichmentLoad(state: .start)
      await Superwall.shared.track(start)

      let response = try await urlSession.request(
        .enrichment(
          request: request,
          maxRetry: maxRetry ?? options.maxConfigRetryCount,
          timeout: timeout,
          canSend: canSend
        ),
        data: SuperwallRequestData(factory: factory)
      )

      let complete = InternalSuperwallEvent.EnrichmentLoad(
        state: .complete(response)
      )
      await Superwall.shared.track(complete)

      return response
    } catch NetworkError.trackingDisabled {
      Logger.debug(
        logLevel: .debug,
        scope: .network,
        message: "Skipped: /enrich",
        info: ["reason": "Event tracking turned off"]
      )
      throw NetworkError.trackingDisabled
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /enrich",
        error: error
      )

      let fail = InternalSuperwallEvent.EnrichmentLoad(state: .fail)
      await Superwall.shared.track(fail)

      throw error
    }
  }

  func confirmAssignment(_ assignment: Assignment) async -> Assignment {
    let postback = PostbackAssignmentWrapper.create(from: assignment)

    do {
      try await urlSession.request(
        .confirmAssignments(postback),
        data: SuperwallRequestData(factory: factory)
      )
      assignment.markAsSent()
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /confirm_assignments",
        info: ["assignments": postback],
        error: error
      )
    }

    return assignment
  }

  func getAssignments() async throws -> [PostbackAssignment] {
    do {
      let result = try await urlSession.request(
        .assignments(),
        data: SuperwallRequestData(factory: factory)
      )
      return result.assignments
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /assignments",
        error: error
      )
      throw error
    }
  }

  func sendSessionEvents(_ session: SessionEventsRequest) async {
    do {
      let result = try await urlSession.request(
        .sessionEvents(session),
        data: SuperwallRequestData(factory: factory)
      )
      switch result.status {
      case .ok:
        break
      case .partialSuccess,
        .unknown:
        Logger.debug(
          logLevel: .warn,
          scope: .network,
          message: "Request had partial success: /session_events",
          info: ["payload": result.invalidIndexes as Any]
        )
      }
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /session_events",
        info: ["payload": session],
        error: error
      )
    }
  }

  func sendToken(_ token: String) async throws -> AdServicesResponse {
    do {
      return try await urlSession.request(
        .adServices(token: token),
        data: SuperwallRequestData(factory: factory)
      )
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /apple-ad-services/token",
        info: ["payload": token],
        error: error
      )
      throw error
    }
  }

  func redeemEntitlements(request: RedeemRequest) async throws -> RedeemResponse {
    return try await urlSession.request(
      .redeem(request: request),
      data: SuperwallRequestData(factory: factory)
    )
  }

  func pollRedemptionResult(request: PollRedemptionResultRequest) async throws -> RedeemResponse {
    return try await urlSession.request(
      .pollRedemptionResult(request: request),
      data: SuperwallRequestData(factory: factory)
    )
  }

  func getTeleportStatus(teleportId: String) async throws -> TeleportStatusResponse {
    return try await urlSession.request(
      .teleportStatus(request: TeleportStatusRequest(teleportId: teleportId)),
      data: SuperwallRequestData(factory: factory)
    )
  }

  func getCheckoutStatus(checkoutId: String) async throws -> CheckoutStatusResponse {
    return try await urlSession.request(
      .checkoutStatus(request: CheckoutStatusRequest(checkoutId: checkoutId)),
      data: SuperwallRequestData(factory: factory)
    )
  }

  func getEntitlements(
    appUserId: String?,
    deviceId: String
  ) async throws -> EntitlementsResponse {
    return try await urlSession.request(
      .entitlements(
        appUserId: appUserId,
        deviceId: deviceId
      ),
      data: SuperwallRequestData(factory: factory)
    )
  }

  func getIntroOfferToken(
    productIds: [String],
    appTransactionId: String,
    allowIntroductoryOffer: Bool
  ) async throws -> [String: IntroOfferToken] {
    return try await urlSession.request(
      .getIntroOfferToken(
        productIds: productIds,
        appTransactionId: appTransactionId,
        allowIntroductoryOffer: allowIntroductoryOffer
      ),
      data: SuperwallRequestData(factory: factory)
    ).tokensByProductId
  }

  /// Fetches all products from the subscriptions API.
  /// The application is inferred from the SDK's public API key.
  ///
  /// - Returns: A response containing all products for this application.
  func getSuperwallProducts() async throws -> SuperwallProductsResponse {
    do {
      let response: SuperwallProductsResponse = try await urlSession.request(
        .superwallProducts(),
        data: SuperwallRequestData(factory: factory)
      )
      return response
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /v1/products",
        error: error
      )
      throw error
    }
  }

  /// The body of the install match request, read from the device as it is now.
  func makeMMPMatchRequest(
    idfa: String?,
    advertiserTrackingEnabled: Bool,
    applicationTrackingEnabled: Bool,
    appUserId: String?,
    vendorId: String?,
    deviceHelper: DeviceHelper,
    metadata: [String: String],
    ipAttributes: [String: String]
  ) -> MMPMatchRequest {
    return MMPMatchRequest(
      platform: "ios",
      appUserId: appUserId,
      deviceId: factory.makeDeviceId(),
      vendorId: vendorId,
      idfa: idfa,
      idfv: vendorId,
      advertiserTrackingEnabled: advertiserTrackingEnabled,
      applicationTrackingEnabled: applicationTrackingEnabled,
      attStatus: deviceHelper.attStatusProvider().map { String($0) },
      appVersion: deviceHelper.appVersion,
      sdkVersion: sdkVersion,
      osVersion: deviceHelper.osVersion,
      deviceModel: deviceHelper.model,
      deviceLocale: deviceHelper.localeIdentifier,
      deviceLanguageCode: deviceHelper.languageCode,
      timezoneOffsetSeconds: deviceHelper.timezoneOffsetSeconds,
      screenWidth: deviceHelper.screenWidth,
      screenHeight: deviceHelper.screenHeight,
      devicePixelRatio: deviceHelper.devicePixelRatio,
      bundleId: deviceHelper.bundleId,
      clientTimestamp: Date().isoString,
      metadata: metadata,
      ipV4: ipAttributes["ipV4"],
      ipV4ObservedAt: ipAttributes["ipV4ObservedAt"],
      ipV6: ipAttributes["ipV6"],
      ipV6ObservedAt: ipAttributes["ipV6ObservedAt"]
    )
  }

  /// Transport for the MMP install-attribution match. Builds and sends the
  /// request and returns the decoded response; the attribution semantics
  /// (caching, merging attributes, tracking) live in `MMPAttributionManager`.
  // swiftlint:disable:next function_body_length
  func matchMMPInstall(
    idfa: String?,
    advertiserTrackingEnabled: Bool,
    applicationTrackingEnabled: Bool
  ) async throws -> MMPMatchResponse {
    guard MMPAttributionManager.isSupported else {
      throw MMPMatchError.unsupportedPlatform
    }
    guard
      let deviceHelper = factory.deviceHelper,
      let identityManager = factory.identityManager
    else {
      Logger.debug(
        logLevel: .warn,
        scope: .network,
        message: "Skipped: /api/match",
        info: ["reason": "Dependencies unavailable"]
      )
      throw MMPMatchError.dependenciesUnavailable
    }

    let rawMetadata = [
      "preferredLocaleIdentifier": deviceHelper.preferredLocaleIdentifier,
      "preferredLanguageCode": deviceHelper.preferredLanguageCode,
      "preferredRegionCode": deviceHelper.preferredRegionCode,
      "interfaceType": deviceHelper.interfaceType,
      "appInstalledAt": deviceHelper.appInstalledAtString,
      "radioType": deviceHelper.radioType,
      "isLowPowerModeEnabled": deviceHelper.isLowPowerModeEnabled,
      "isSandbox": deviceHelper.isSandbox,
      "platformWrapper": deviceHelper.platformWrapper,
      "platformWrapperVersion": deviceHelper.platformWrapperVersion
    ]

    let metadata: [String: String] = rawMetadata.reduce(into: [:]) { result, entry in
      guard let value = entry.value, !value.isEmpty else {
        return
      }
      result[entry.key] = value
    }

    let vendorId = deviceHelper.vendorId
    let ipAttributes = await deviceHelper.ipAttributesForMMPMatch()

    // The app can opt out of tracking while the IP lookup is awaited.
    if factory.configManager.options.eventTrackingBehavior == .none {
      Logger.debug(
        logLevel: .debug,
        scope: .network,
        message: "Skipped: /api/match",
        info: ["reason": "Event tracking turned off"]
      )
      throw MMPMatchError.trackingDisabled
    }

    let request = makeMMPMatchRequest(
      idfa: idfa,
      advertiserTrackingEnabled: advertiserTrackingEnabled,
      applicationTrackingEnabled: applicationTrackingEnabled,
      appUserId: identityManager.appUserId,
      vendorId: vendorId,
      deviceHelper: deviceHelper,
      metadata: metadata,
      ipAttributes: ipAttributes
    )

    do {
      let response: MMPMatchResponse = try await urlSession.request(
        .matchMMPInstall(request: request),
        data: SuperwallRequestData(factory: factory)
      )

      Logger.debug(
        logLevel: .debug,
        scope: .network,
        message: "Request Completed: /api/match",
        info: [
          "matched": response.matched,
          "confidence": response.confidence as Any,
          "link_id": response.linkId as Any
        ]
      )

      return response
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .network,
        message: "Request Failed: /api/match",
        info: ["payload": request.withoutIPAddresses()],
        error: error
      )

      throw error
    }
  }
}
