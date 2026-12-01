//
//  Endpoint.swift
//  Superwall
//
//  Created by Yusuf Tör on 04/03/2022.
//
// swiftlint:disable file_length

import Foundation

struct Endpoint<Kind: EndpointKind, Response: Decodable> {
  enum HttpMethod: String {
    case get = "GET"
    case post = "POST"
  }

  struct Components {
    let host: EndpointHost?
    let path: String
    var queryItems: [URLQueryItem]?
    var bodyData: Data?
  }

  var retryCount = 6
  var timeout: Seconds?
  var retryInterval: Seconds?
  var components: Components?
  var url: URL?
  var method: HttpMethod = .get
  /// Checked before every attempt, including retries. When it returns `false`
  /// the request isn't sent and fails with ``NetworkError/trackingDisabled``.
  var canSend: (@Sendable () -> Bool)?

  func makeRequest(
    with data: Kind.RequestData,
    factory: ApiFactory
  ) async -> URLRequest? {
    let url: URL

    if let components = components {
      let defaultComponents = factory.makeDefaultComponents(host: components.host ?? .base)
      var component = URLComponents()
      component.scheme = defaultComponents.scheme

      // Handle local environment where host contains port (e.g., "localhost:3000")
      let host = defaultComponents.host
      if case .local = defaultComponents.networkEnvironment,
        host.contains(":") {
        let hostParts = host.split(separator: ":")
        if hostParts.count == 2,
          let portString = hostParts.last,
          let port = Int(portString),
          let firstHostPart = hostParts.first {
          component.host = String(firstHostPart)
          component.port = port
        } else {
          component.host = host
          component.port = defaultComponents.port
        }
      } else {
        component.host = host
        component.port = defaultComponents.port
      }

      component.queryItems = components.queryItems
      component.path = defaultComponents.path + components.path

      // If either the path or the query items passed contained
      // invalid characters, we'll get a nil URL back:
      guard let componentUrl = component.url else {
        return nil
      }
      url = componentUrl
    } else if let selfUrl = self.url {
      url = selfUrl
    } else {
      return nil
    }

    var request = URLRequest(url: url)
    request.cachePolicy = .reloadRevalidatingCacheData
    request.httpMethod = method.rawValue

    if let bodyData = components?.bodyData {
      request.httpBody = bodyData
    }
    await Kind.prepare(&request, with: data)
    return request
  }
}

// MARK: - EventsResponse
extension Endpoint where
  Kind == EndpointKinds.Superwall,
  Response == EventsResponse {
  /// Returns `nil` when none of the events can be encoded, so there's nothing to send.
  static func events(eventsRequest: EventsRequest) -> Self? {
    guard let bodyData = encodedEvents(eventsRequest) else {
      return nil
    }

    return Endpoint(
      components: Components(
        host: .collector,
        path: "events",
        bodyData: bodyData
      ),
      method: .post
    )
  }

  /// Encodes the batch, leaving out any event that can't be encoded rather than
  /// sending a request with no body and losing every event in the batch with it.
  /// Returns `nil` when no event is left.
  static func encodedEvents(_ eventsRequest: EventsRequest) -> Data? {
    if let data = try? Kind.jsonEncoder.encode(eventsRequest) {
      return data
    }
    let encodable = eventsRequest.events.filter { event in
      if (try? Kind.jsonEncoder.encode(EventsRequest(events: [event]))) != nil {
        return true
      }
      Logger.debug(
        logLevel: .warn,
        scope: .network,
        message: "Dropped an event that couldn't be encoded",
        info: ["event_name": event["event_name"].stringValue]
      )
      return false
    }
    if encodable.isEmpty {
      return nil
    }
    return try? Kind.jsonEncoder.encode(EventsRequest(events: encodable))
  }

  static func sessionEvents(_ session: SessionEventsRequest) -> Self {
    let bodyData = try? Kind.jsonEncoder.encode(session)

    return Endpoint(
      components: Components(
        host: .collector,
        path: "session_events",
        bodyData: bodyData
      ),
      method: .post
    )
  }
}

// MARK: - Paywall
extension Endpoint where
  Kind == EndpointKinds.Superwall,
  Response == Paywall {
  static func paywall(
    withIdentifier identifier: String? = nil,
    fromPlacement placement: PlacementData? = nil,
    retryCount: Int,
    appUserId: String?,
    apiKey: String,
    config: Config?,
    locale: String
  ) -> Self {
    var bodyData: Data?

    if let identifier = identifier {
      return paywall(
        byIdentifier: identifier,
        retryCount: retryCount,
        apiKey: apiKey,
        config: config,
        locale: locale
      )
    } else if let placement = placement {
      let bodyDict = ["event": placement.jsonData]
      bodyData = try? Kind.jsonEncoder.encode(bodyDict)
    } else if let appUserId = appUserId {
      let body = PaywallRequestBody(appUserId: appUserId)
      bodyData = try? Kind.jsonEncoder.encode(body)
    }

    return Endpoint(
      retryCount: retryCount,
      components: Components(
        host: .base,
        path: "paywall",
        bodyData: bodyData
      ),
      method: .post
    )
  }

  static private func paywall(
    byIdentifier identifier: String,
    retryCount: Int,
    apiKey: String,
    config: Config?,
    locale: String
  ) -> Self {
    // WARNING: Do not modify anything about this request without considering our cache eviction code
    // we must know all the exact urls we need to invalidate so changing the order, inclusion, etc of any query
    // parameters will cause issues
    var queryItems = [URLQueryItem(name: "pk", value: apiKey)]

    // In the config endpoint we return all the locales, this code will check if:
    // 1. The device locale (ex: en_US) exists in the locales list
    // 2. The shortend device locale (ex: en, or sr-Latn for sr-Latn_RS) exists in it
    // 3. For a locale with a script, its language alone (ex: sr) exists in it
    // If any exist (preferring the most specific) include the locale in the
    // the url as a query param. Android checks the same three.
    if let config = config {
      if config.locales.contains(locale) {
        let localeQuery = URLQueryItem(
          name: "locale",
          value: locale
        )
        queryItems.append(localeQuery)
      } else if let shortLocale = Self.shortLocale(of: locale, in: config.locales) {
        let localeQuery = URLQueryItem(
          name: "locale",
          value: shortLocale
        )
        queryItems.append(localeQuery)
      }
    }

    return Endpoint(
      retryCount: retryCount,
      components: Components(
        host: .base,
        path: "paywall/\(identifier)",
        queryItems: queryItems
      ),
      method: .get
    )
  }
}

extension Endpoint {
  /// The listed locale a paywall request falls back to when `locale` itself
  /// isn't listed: its part before the first `_` (`sr-Latn` for `sr-Latn_RS`),
  /// else, for a locale with a script, the language before the `-` (`sr`).
  /// `split` drops empty parts, so a locale of "" or "_" has none.
  static func shortLocale(of locale: String, in locales: Set<String>) -> String? {
    guard let short = locale.split(separator: "_").first.map(String.init) else {
      return nil
    }
    if locales.contains(short) {
      return short
    }
    if let language = short.split(separator: "-").first.map(String.init),
      language != short,
      locales.contains(language) {
      return language
    }
    return nil
  }
}

// MARK: - PaywallSummary
extension Endpoint where
  Kind == EndpointKinds.Superwall,
  Response == PaywallSummary {
  /// Resolves a numeric paywall database id to its identifier (slug).
  ///
  /// Used by the debug/preview flow so it no longer has to fetch every paywall
  /// for the app just to translate a deep-link `paywall_id` into an identifier.
  static func resolvePaywall(
    byDatabaseId databaseId: String,
    retryCount: Int
  ) -> Self {
    return Endpoint(
      retryCount: retryCount,
      components: Components(
        host: .paywallsV2,
        path: "paywalls/resolve",
        queryItems: [URLQueryItem(name: "id", value: databaseId)]
      ),
      method: .get
    )
  }
}

// MARK: - PaywallPreviewList
extension Endpoint where
  Kind == EndpointKinds.Superwall,
  Response == PaywallPreviewList {
  /// Lists the paywalls available to preview for the application in the
  /// debugger's signed preview token.
  ///
  /// Backs the debugger's "Your Paywalls" picker. Returns id/identifier/name
  /// only.
  static func listPreviewPaywalls(retryCount: Int) -> Self {
    return Endpoint(
      retryCount: retryCount,
      components: Components(
        host: .paywallsV2,
        path: "paywalls/preview-list"
      ),
      method: .get
    )
  }
}

// MARK: - ConfigResponse
extension Endpoint where
  Kind == EndpointKinds.Superwall,
  Response == Config {
  static func config(
    maxRetry: Int,
    apiKey: String,
    timeout: Seconds?
  ) -> Self {
    let queryItems = [URLQueryItem(name: "pk", value: apiKey)]

    return Endpoint(
      retryCount: maxRetry,
      timeout: timeout,
      components: Components(
        host: .base,
        path: "static_config",
        queryItems: queryItems
      ),
      method: .get
    )
  }
}

// MARK: - ConfirmedAssignmentResponse
extension Endpoint where
  Kind == EndpointKinds.Superwall,
  Response == PostbackAssignmentWrapper {
  static func assignments() -> Self {
    return Endpoint(
      components: Components(
        host: .base,
        path: "assignments"
      ),
      method: .get
    )
  }

  static func confirmAssignments(
    _ assignments: PostbackAssignmentWrapper
  ) -> Self {
    let bodyData = try? Kind.jsonEncoder.encode(assignments)

    return Endpoint(
      components: Components(
        host: .base,
        path: "confirm_assignments",
        bodyData: bodyData
      ),
      method: .post
    )
  }
}

// MARK: - Enrichment
extension Endpoint where
  Kind == EndpointKinds.Superwall,
  Response == Enrichment {
  static func enrichment(
    request: EnrichmentRequest,
    maxRetry: Int,
    timeout: Seconds?,
    canSend: @escaping @Sendable () -> Bool
  ) -> Self {
    let bodyData = try? Kind.jsonEncoder.encode(request)

    return Endpoint(
      retryCount: maxRetry,
      timeout: timeout,
      components: Components(
        host: .enrichment,
        path: "enrich",
        bodyData: bodyData
      ),
      method: .post,
      canSend: canSend
    )
  }
}


// MARK: - Ad Services
extension Endpoint where
  Kind == EndpointKinds.Superwall,
  Response == AdServicesResponse {
  static func adServices(token: String) -> Self {
    let body = ["token": token]
    let bodyData = try? Kind.jsonEncoder.encode(body)

    return Endpoint(
      retryCount: 3,
      retryInterval: 5,
      components: Components(
        host: .base,
        path: "apple-search-ads/token",
        bodyData: bodyData
      ),
      method: .post
    )
  }
}

// MARK: - IntroOfferToken
extension Endpoint where
  Kind == EndpointKinds.SubscriptionsAPI,
  Response == IntroOfferTokenWrapper {
  static func getIntroOfferToken(
    productIds: [String],
    appTransactionId: String,
    allowIntroductoryOffer: Bool
  ) -> Self {
    let products = productIds.map { productId in
      IntroOfferEligibilityRequest.Product(
        productId: productId,
        transactionId: appTransactionId
      )
    }

    let body = IntroOfferEligibilityRequest(
      allowIntroductoryOffer: allowIntroductoryOffer,
      products: products
    )
    let bodyData = try? Kind.jsonEncoder.encode(body)

    return Endpoint(
      components: Components(
        host: .subscriptionsApi,
        path: "app-store/intro-eligibility/jws",
        bodyData: bodyData
      ),
      method: .post
    )
  }
}


// MARK: - SubscriptionsAPI
extension Endpoint where
  Kind == EndpointKinds.SubscriptionsAPI,
  Response == RedeemResponse {
  static func redeem(request: RedeemRequest) -> Self {
    let bodyData = try? Kind.jsonEncoder.encode(request)

    return Endpoint(
      components: Components(
        host: .subscriptionsApi,
        path: "redeem",
        bodyData: bodyData
      ),
      method: .post
    )
  }

  static func pollRedemptionResult(request: PollRedemptionResultRequest) -> Self {
    let bodyData = try? Kind.jsonEncoder.encode(request)

    return Endpoint(
      components: Components(
        host: .subscriptionsApi,
        path: "checkout/session/poll-redemption-result",
        bodyData: bodyData
      ),
      method: .post
    )
  }
}

extension Endpoint where
  Kind == EndpointKinds.SubscriptionsAPI,
  Response == TeleportStatusResponse {
  static func teleportStatus(request: TeleportStatusRequest) -> Self {
    let bodyData = try? Kind.jsonEncoder.encode(request)

    // The foreground polls wait behind this, so it gives up sooner than the default.
    return Endpoint(
      retryCount: 2,
      components: Components(
        host: .subscriptionsApi,
        path: "checkout/teleport/status",
        bodyData: bodyData
      ),
      method: .post
    )
  }
}

extension Endpoint where
  Kind == EndpointKinds.SubscriptionsAPI,
  Response == CheckoutStatusResponse {
  static func checkoutStatus(request: CheckoutStatusRequest) -> Self {
    let bodyData = try? Kind.jsonEncoder.encode(request)

    // The foreground polls wait behind this, so it gives up sooner than the default.
    return Endpoint(
      retryCount: 2,
      components: Components(
        host: .subscriptionsApi,
        path: "checkout/status",
        bodyData: bodyData
      ),
      method: .post
    )
  }
}

extension Endpoint where
  Kind == EndpointKinds.SubscriptionsAPI,
  Response == EntitlementsResponse {
  static func entitlements(
    appUserId: String?,
    deviceId: String
  ) -> Self {
    let queryItems = [URLQueryItem(name: "deviceId", value: deviceId)]

    return Endpoint(
      components: Components(
        host: .subscriptionsApi,
        path: "users/\(appUserId ?? deviceId)/entitlements",
        queryItems: queryItems
      ),
      method: .get
    )
  }
}

// MARK: - Superwall Products
extension Endpoint where
  Kind == EndpointKinds.SubscriptionsAPI,
  Response == SuperwallProductsResponse {
  /// Fetches all products from the subscriptions API.
  /// The application is inferred from the SDK's public API key.
  static func superwallProducts() -> Self {
    return Endpoint(
      components: Components(
        host: .subscriptionsApi,
        path: "products"
      ),
      method: .get
    )
  }
}

// MARK: - MMP
extension Endpoint where
  Kind == EndpointKinds.SubscriptionsAPI,
  Response == MMPMatchResponse {
  static func matchMMPInstall(request: MMPMatchRequest) -> Self {
    let bodyData = try? Kind.jsonEncoder.encode(request)

    return Endpoint(
      retryCount: 2,
      components: Components(
        host: .mmp,
        path: "api/match",
        bodyData: bodyData
      ),
      method: .post
    )
  }
}
