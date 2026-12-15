//
//  ConfigManagerUnloadPaywallsTests.swift
//  SuperwallKit
//
//  Created by Superwall on 09/12/2026.
//
// swiftlint:disable all

import Foundation
import Testing
@testable import SuperwallKit

/// Holds callers at ``wait()`` until it's opened.
private actor Gate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    if isOpen {
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    waiters.forEach { $0.resume() }
    waiters = []
  }
}

/// Loads a paywall's view controller into the cache, unless one is cached,
/// without a network request or loading its page, and only once its gate is
/// open.
private final class GatedPaywallManager: PaywallManager, @unchecked Sendable {
  let gate = Gate()
  private let dependencyContainer: DependencyContainer
  private let lock = NSLock()
  private var _loadedPaywallIds: [String] = []

  var loadedPaywallIds: [String] {
    lock.withLock { _loadedPaywallIds }
  }

  init(dependencyContainer: DependencyContainer) {
    self.dependencyContainer = dependencyContainer
    super.init(
      factory: dependencyContainer,
      paywallRequestManager: dependencyContainer.paywallRequestManager
    )
  }

  override func getPaywall(from request: PaywallRequest) async throws -> Paywall {
    await gate.wait()
    return Paywall.stub()
      .setting(\.identifier, to: request.responseIdentifiers.paywallId ?? "")
  }

  override func attemptToPreloadArchive(from paywall: Paywall) async {}

  @MainActor
  override func getViewController(
    for paywall: Paywall,
    isDebuggerLaunched: Bool,
    isForPresentation: Bool,
    delegate: PaywallViewControllerDelegateAdapter?
  ) async throws -> PaywallViewController {
    let key = PaywallCacheLogic.key(
      identifier: paywall.identifier,
      locale: dependencyContainer.makeDeviceInfo().locale
    )
    if let cached = cache.getPaywallViewController(forKey: key) {
      return cached
    }
    let viewController = dependencyContainer.makePaywallViewController(
      for: paywall,
      withCache: cache,
      withPaywallArchiveManager: nil,
      delegate: delegate
    )
    cache.save(viewController, forKey: key)
    lock.withLock { _loadedPaywallIds.append(paywall.identifier) }
    return viewController
  }
}

@Suite("ConfigManager unloading paywalls")
struct ConfigManagerUnloadPaywallsTests {
  private let dependencyContainer = DependencyContainer()
  private let storage: StorageMock
  private let configManager: ConfigManager
  private let paywallManager: PaywallManager

  /// The user is assigned `pw_car` for `car`, `pw_moto` for `moto` and
  /// `pw_shared` for both `cdl` and `bus`.
  init() {
    let assignments: Set<Assignment> = [
      Self.assignment("exp_car", paywallId: "pw_car"),
      Self.assignment("exp_moto", paywallId: "pw_moto"),
      Self.assignment("exp_cdl", paywallId: "pw_shared"),
      Self.assignment("exp_bus", paywallId: "pw_shared")
    ]
    storage = StorageMock(confirmedAssignments: assignments)
    let paywallManager = GatedPaywallManager(dependencyContainer: dependencyContainer)
    self.paywallManager = paywallManager
    configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: NetworkMock(options: SuperwallOptions(), factory: dependencyContainer),
      paywallManager: paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
  }

  private static func assignment(_ experimentId: String, paywallId: String) -> Assignment {
    return Assignment(
      experimentId: experimentId,
      variant: .init(id: "v_\(experimentId)", type: .treatment, paywallId: paywallId),
      isSentToServer: true
    )
  }

  private static func trigger(_ placementName: String) -> Trigger {
    return Trigger.stub()
      .setting(\.placementName, to: placementName)
      .setting(
        \.audiences,
        to: [
          TriggerRule.stub()
            .setting(
              \.experiment,
              to: .stub()
                .setting(\.id, to: "exp_\(placementName)")
                .setting(\.groupId, to: "campaign_\(placementName)")
            )
            .setting(\.preload, to: .init(behavior: .always))
        ]
      )
  }

  private func configArrives() {
    var config = Config.stub()
    config.triggers = [
      Self.trigger("car"),
      Self.trigger("moto"),
      Self.trigger("cdl"),
      Self.trigger("bus")
    ]
    configManager.store.update(ConfigUpdate.retrieved(config))
  }

  private func key(_ paywallId: String) -> String {
    return PaywallCacheLogic.key(
      identifier: paywallId,
      locale: dependencyContainer.makeDeviceInfo().locale
    )
  }

  /// Puts a view controller for each paywall in the cache, as a preload or a
  /// presentation would.
  @MainActor
  private func load(_ paywallIds: String...) {
    for paywallId in paywallIds {
      let viewController = dependencyContainer.makePaywallViewController(
        for: .stub().setting(\.identifier, to: paywallId),
        withCache: paywallManager.cache,
        withPaywallArchiveManager: nil,
        delegate: nil
      )
      paywallManager.cache.save(viewController, forKey: key(paywallId))
    }
  }

  private func isLoaded(_ paywallId: String) -> Bool {
    return paywallManager.cache.getPaywallViewController(forKey: key(paywallId)) != nil
  }

  @Test("Unloading placements unloads the paywalls the user is assigned to for them, and no others")
  func unloadPlacements() async {
    configArrives()
    await load("pw_car", "pw_moto", "pw_shared")

    configManager.unloadPaywalls(for: ["car", "not a placement"])
    await configManager.preloadingCoordinator.flush()

    #expect(!isLoaded("pw_car"))
    #expect(isLoaded("pw_moto"))
    #expect(isLoaded("pw_shared"))
  }

  @Test("Unloading placements unloads a paywall loaded before the app changed locale")
  func unloadPlacementsAfterLocaleChange() async {
    configArrives()
    await MainActor.run {
      let viewController = dependencyContainer.makePaywallViewController(
        for: .stub().setting(\.identifier, to: "pw_car"),
        withCache: paywallManager.cache,
        withPaywallArchiveManager: nil,
        delegate: nil
      )
      paywallManager.cache.save(viewController, forKey: "pw_car_another_locale")
    }

    configManager.unloadPaywalls(for: ["car"])
    await configManager.preloadingCoordinator.flush()

    #expect(paywallManager.cache.getPaywallViewController(forKey: "pw_car_another_locale") == nil)
  }

  @Test("Unloading a placement unloads a paywall another placement also shows")
  func unloadSharedPaywall() async {
    configArrives()
    await load("pw_car", "pw_shared")

    configManager.unloadPaywalls(for: ["cdl"])
    await configManager.preloadingCoordinator.flush()

    #expect(isLoaded("pw_car"))
    #expect(!isLoaded("pw_shared"))
  }

  @Test("Unloading placements leaves the paywall on screen loaded")
  func unloadPlacementsKeepsPresented() async throws {
    configArrives()
    await load("pw_car", "pw_moto")
    let cache = paywallManager.cache
    let onScreen = try #require(cache.getPaywallViewController(forKey: key("pw_car")))
    cache.markPresented(onScreen, forKey: key("pw_car"))

    configManager.unloadPaywalls(for: ["car", "moto"])
    await configManager.preloadingCoordinator.flush()

    #expect(isLoaded("pw_car"))
    #expect(!isLoaded("pw_moto"))
  }

  @Test("Unloading placements before the config has loaded does nothing")
  func unloadPlacementsWithoutConfig() async {
    await load("pw_car")

    configManager.unloadPaywalls(for: ["car"])
    await configManager.preloadingCoordinator.flush()

    #expect(isLoaded("pw_car"))
  }

  @Test("Unloading all paywalls unloads every one, with or without a config", arguments: [true, false])
  func unloadAll(hasConfig: Bool) async {
    if hasConfig {
      configArrives()
    }
    await load("pw_car", "pw_moto", "pw_not_in_config")

    configManager.unloadAllPaywalls()
    await configManager.preloadingCoordinator.flush()

    #expect(!isLoaded("pw_car"))
    #expect(!isLoaded("pw_moto"))
    #expect(!isLoaded("pw_not_in_config"))
  }

  @Test("An unload asked for while a preload is still loading waits for it, so its paywalls don't stay loaded")
  func unloadWaitsForEarlierPreload() async throws {
    let paywallManager = try #require(self.paywallManager as? GatedPaywallManager)
    configArrives()

    configManager.preloadPaywalls(for: ["car"])
    configManager.unloadPaywalls(for: ["car"])
    configManager.preloadPaywalls(for: ["moto"])
    await paywallManager.gate.open()
    await configManager.preloadingCoordinator.flush()

    #expect(paywallManager.loadedPaywallIds == ["pw_car", "pw_moto"])
    #expect(!isLoaded("pw_car"))
    #expect(isLoaded("pw_moto"))
  }

  @Test("Unloading a set of placements and preloading another reloads a paywall both show")
  func swapReloadsSharedPaywall() async throws {
    let paywallManager = try #require(self.paywallManager as? GatedPaywallManager)
    await paywallManager.gate.open()
    configArrives()
    await load("pw_shared")
    let old = paywallManager.cache.getPaywallViewController(forKey: key("pw_shared"))

    configManager.unloadPaywalls(for: ["cdl"])
    configManager.preloadPaywalls(for: ["bus"])
    await configManager.preloadingCoordinator.flush()

    let new = paywallManager.cache.getPaywallViewController(forKey: key("pw_shared"))
    #expect(paywallManager.loadedPaywallIds == ["pw_shared"])
    #expect(new != nil)
    #expect(new !== old)
  }
}
