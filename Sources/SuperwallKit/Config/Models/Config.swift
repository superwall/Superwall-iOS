//
//  Config.swift
//  Superwall
//
//  Created by Yusuf Tör on 02/03/2022.
//

import Foundation

struct Config: Codable, Equatable {
  var buildId: String
  var triggers: Set<Trigger>
  var paywalls: [Paywall]
  var logLevel: Int
  var locales: Set<String>
  var appSessionTimeout: Milliseconds
  var featureFlags: FeatureFlags
  var preloadingDisabled: PreloadingDisabled
  var requestId: String?
  var attribution: Attribution?
  var products: [Product]
  var web2appConfig: Web2AppConfig?
  var allComputedProperties: [ComputedPropertyRequest] {
    return triggers.flatMap {
      $0.audiences.flatMap {
        $0.computedPropertyRequests
      }
    }
  }
  var prioritizedCampaignId: String?
  var iosAppId: String?
  var bundleIdConfig: String?
  var testModeUserIds: [TestStoreUser]?

  struct Web2AppConfig: Codable, Equatable {
    let entitlementsMaxAge: Seconds
    let restoreAccessURL: URL

    enum CodingKeys: String, CodingKey {
      case entitlementsMaxAgeMs = "entitlementsMaxAgeMs"
      case restoreAccessURL = "restoreAccessUrl"
    }

    init(
      entitlementsMaxAge: Seconds,
      restoreAccessURL: URL
    ) {
      self.entitlementsMaxAge = entitlementsMaxAge
      self.restoreAccessURL = restoreAccessURL
    }

    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      let entitlementsMaxAgeMs = try values.decode(Milliseconds.self, forKey: .entitlementsMaxAgeMs)
      entitlementsMaxAge = entitlementsMaxAgeMs / 1000

      let restoreAccessURLString = try values.decode(String.self, forKey: .restoreAccessURL)
      if let url = URL(string: restoreAccessURLString) {
        restoreAccessURL = url
      } else {
        // Should never reach here but just incase.
        // swiftlint:disable:next force_unwrapping
        restoreAccessURL = URL(string: "https://superwall.com")!
      }
    }

    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode((entitlementsMaxAge * 1000), forKey: .entitlementsMaxAgeMs)
      try container.encode(restoreAccessURL.absoluteString, forKey: .restoreAccessURL)
    }
  }

  enum CodingKeys: String, CodingKey {
    case requestId
    case buildId
    case triggers = "triggerOptions"
    case paywalls = "paywallResponses"
    case logLevel
    case localization
    case appSessionTimeout = "appSessionTimeoutMs"
    case featureFlags = "toggles"
    case preloadingDisabled = "disablePreload"
    case attribution = "attributionOptions"
    case products = "productsV3"
    case web2appConfig
    case iosAppId
    case prioritizedCampaignId
    case bundleIdConfig
    case testModeUserIds
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)

    buildId = try values.decode(String.self, forKey: .buildId)
    // A trigger that can't be decoded is dropped whole (never one of its audiences, which could
    // let a later, broader audience match) rather than failing the config.
    // Its placement then behaves as if it isn't in a campaign, so the drop is logged.
    // Each trigger keeps its position in the config, so the last of several sharing a
    // placement name wins.
    let throwableTriggers = try values.decode([Throwable<Trigger>].self, forKey: .triggers)
    var triggers = Set<Trigger>()
    for (index, throwableTrigger) in throwableTriggers.enumerated() {
      switch throwableTrigger.result {
      case .success(var trigger):
        trigger.documentOrder = index
        triggers.update(with: trigger)
      case .failure(let error):
        Logger.debug(
          logLevel: .warn,
          scope: .configManager,
          message: "Skipped a campaign placement in the config because it couldn't be read.",
          error: error
        )
      }
    }
    self.triggers = triggers
    paywalls = try values.decode([Paywall].self, forKey: .paywalls)
    logLevel = try values.decode(Int.self, forKey: .logLevel)
    appSessionTimeout = try values.decode(Milliseconds.self, forKey: .appSessionTimeout)
    featureFlags = try FeatureFlags(from: decoder)
    preloadingDisabled = try values.decode(PreloadingDisabled.self, forKey: .preloadingDisabled)
    attribution = try values.decodeIfPresent(Attribution.self, forKey: .attribution)
    do {
      web2appConfig = try values.decodeIfPresent(Web2AppConfig.self, forKey: .web2appConfig)
    } catch {
      // Web checkout then uses its default entitlement refresh time and has no restore link.
      Logger.debug(
        logLevel: .warn,
        scope: .configManager,
        message: "Ignored the web checkout settings in the config because they couldn't be read.",
        error: error
      )
      web2appConfig = nil
    }
    prioritizedCampaignId = try values.decodeIfPresent(String.self, forKey: .prioritizedCampaignId)
    iosAppId = try values.decodeIfPresent(String.self, forKey: .iosAppId)
    bundleIdConfig = try values.decodeIfPresent(String.self, forKey: .bundleIdConfig)
    testModeUserIds = try values.decodeIfPresent([TestStoreUser].self, forKey: .testModeUserIds)

    let localization = try values.decode(LocalizationConfig.self, forKey: .localization)
    locales = Set(localization.locales.map { $0.locale })
    requestId = try values.decodeIfPresent(String.self, forKey: .requestId)

    let products = try values.decodeIfPresent(
      [Throwable<Product>].self,
      forKey: .products
    ) ?? []
    self.products = products.compactMap { try? $0.result.get() }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encode(buildId, forKey: .buildId)
    try container.encode(triggers.sorted { $0.documentOrder < $1.documentOrder }, forKey: .triggers)
    try container.encode(paywalls, forKey: .paywalls)
    try container.encode(logLevel, forKey: .logLevel)
    try container.encode(appSessionTimeout, forKey: .appSessionTimeout)
    try container.encode(preloadingDisabled, forKey: .preloadingDisabled)
    try container.encodeIfPresent(attribution, forKey: .attribution)
    try container.encodeIfPresent(prioritizedCampaignId, forKey: .prioritizedCampaignId)

    if !products.isEmpty {
      try container.encode(products, forKey: .products)
    }

    let localizationConfig = LocalizationConfig(locales: locales.map { LocalizationConfig.LocaleConfig(locale: $0) })
    try container.encode(localizationConfig, forKey: .localization)

    try featureFlags.encode(to: encoder)
    try container.encodeIfPresent(requestId, forKey: .requestId)
    try container.encodeIfPresent(web2appConfig, forKey: .web2appConfig)
    try container.encodeIfPresent(iosAppId, forKey: .iosAppId)
    try container.encodeIfPresent(bundleIdConfig, forKey: .bundleIdConfig)
    try container.encodeIfPresent(testModeUserIds, forKey: .testModeUserIds)
  }

  init(
    buildId: String,
    triggers: Set<Trigger>,
    paywalls: [Paywall],
    logLevel: Int,
    locales: Set<String>,
    appSessionTimeout: Milliseconds,
    featureFlags: FeatureFlags,
    preloadingDisabled: PreloadingDisabled,
    attribution: Attribution,
    products: [Product]
  ) {
    self.buildId = buildId
    self.triggers = triggers
    self.paywalls = paywalls
    self.logLevel = logLevel
    self.locales = locales
    self.appSessionTimeout = appSessionTimeout
    self.featureFlags = featureFlags
    self.preloadingDisabled = preloadingDisabled
    self.attribution = attribution
    self.products = products
  }
}

// MARK: - Stubbable
extension Config: Stubbable {
  static func stub() -> Config {
    return Config(
      buildId: "poWduJZYQbCA8QbWLrjJC",
      triggers: [.stub()],
      paywalls: [.stub()],
      logLevel: 0,
      locales: [],
      appSessionTimeout: 3600000,
      featureFlags: .stub(),
      preloadingDisabled: .stub(),
      attribution: .init(appleSearchAds: .init(enabled: true)),
      products: []
    )
  }
}
