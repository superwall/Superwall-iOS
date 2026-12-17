//
//  File.swift
//
//
//  Created by Yusuf Tör on 22/06/2022.
//
// swiftlint:disable type_body_length file_length

import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

class ConfigManager {
  /// Holds the config state.
  let store = ConfigStore(initial: ConfigManagerState())

  /// Runs fetches and refreshes one at a time, in the order they were called,
  /// since each applies a new config.
  let configTaskCoordinator = SerialTaskCoordinator()

  /// The configuration of the Superwall dashboard.
  ///
  /// Mirrors the store, so change it through `store.update(_:)` with a
  /// ``ConfigUpdate`` rather than by sending to it. Sent changes with the
  /// store unlocked, so it can lag the store while another thread is
  /// sending: read ``config`` for the current config.
  let configState = CurrentValueSubject<ConfigState, Error>(.retrieving)

  /// Convenience variable to access config.
  var config: Config? {
    store.state.config
  }

  /// Options for configuring the SDK.
  var options: SuperwallOptions

  /// A dictionary of triggers by their placement name.
  var triggersByPlacementName: [String: Trigger] {
    store.state.triggersByPlacementName
  }

  var configRetryCount: Int {
    store.state.retryCount
  }

  /// The purchases load that `fetchConfiguration` published `configState` ahead
  /// of, when the saved customer info proved the user was still entitled. Trial
  /// eligibility waits on it so an upgrade during the load still sees the active
  /// subscription groups.
  var initialPurchasesLoad: Task<Void, Never>? {
    store.state.initialPurchasesLoad
  }

  private unowned let storeKitManager: StoreKitManager
  unowned let storage: Storage
  private unowned let network: Network
  private unowned let paywallManager: PaywallManager
  private unowned let deviceHelper: DeviceHelper
  private unowned let entitlementsInfo: EntitlementsInfo
  private unowned let webEntitlementRedeemer: WebEntitlementRedeemer
  let expressionEvaluator: CELEvaluator

  /// Runs preloads and unloads one at a time, in the order they were asked
  /// for, so an unload never runs in the middle of an earlier preload and
  /// leaves its paywalls loaded.
  let preloadingCoordinator = SerialTaskCoordinator()

  typealias Factory = RequestFactory
    & AudienceFilterAttributesFactory
    & ReceiptFactory
    & DeviceHelperFactory
    & TestModeManagerFactory
    & HasExternalPurchaseControllerFactory
    & EventIdentityFactory
  private let factory: Factory

  /// Tracks the user's experiment assignments in the order they were chosen.
  private let experimentAssignmentsTracking = SerialTaskCoordinator()

  /// Held while assignments are chosen or replaced, so each change is saved
  /// and tracked before the next one starts.
  private let assignmentsLock = NSLock()

  /// The triggers of the config applied last, which is ahead of `config`
  /// until that config has finished loading. Guarded by `assignmentsLock`.
  private var assignmentTriggers: Set<Trigger>?

  /// Tracks an event. Replaced in tests to observe what's tracked.
  var trackEvent: (Trackable) async -> Void = { event in
    _ = await Superwall.shared.track(event)
  }

  init(
    options: SuperwallOptions,
    storeKitManager: StoreKitManager,
    storage: Storage,
    network: Network,
    paywallManager: PaywallManager,
    deviceHelper: DeviceHelper,
    entitlementsInfo: EntitlementsInfo,
    webEntitlementRedeemer: WebEntitlementRedeemer,
    factory: Factory
  ) {
    self.options = options
    self.storeKitManager = storeKitManager
    self.storage = storage
    self.network = network
    self.paywallManager = paywallManager
    self.deviceHelper = deviceHelper
    self.entitlementsInfo = entitlementsInfo
    self.webEntitlementRedeemer = webEntitlementRedeemer
    self.factory = factory
    self.expressionEvaluator = CELEvaluator(
      storage: self.storage,
      factory: self.factory
    )

    // Subscribers can take other locks, so they're sent changes once the
    // store is unlocked, in the order the changes were applied. A failure is
    // sent as a value and doesn't complete `configState`, so subscribers hear
    // about the config when it's fetched again. Code that waits for a config
    // uses `configOrThrow()`, which throws on a failure.
    let publications = OrderedDelivery<ConfigState> { [weak self] state in
      self?.configState.send(state)
    }
    store.observe { [weak store] before, after in
      guard after.publications != before.publications else {
        return
      }
      publications.add(after.configState)
      store?.deferUntilUnlocked {
        publications.deliver()
      }
    }
  }

  /// This refreshes config, requiring paywalls to reload and removing unused paywall view controllers.
  /// It fails quietly, falling back to the old config.
  ///
  /// - Parameters:
  ///   - oldConfig: If provided, uses this config. Otherwise uses stored config.
  ///   - isUserInitiated: If `true`, bypasses the feature flag check. Defaults to `false`.
  func refreshConfiguration(
    oldConfig: Config? = nil,
    isUserInitiated: Bool = false
  ) async {
    // Without a config there's nothing to refresh. Checked before queueing
    // too, so a refresh called while the first fetch is running stays a no-op
    // rather than fetching again once that's done. A refresh the app asks for
    // after the config failed to load fetches it again instead, or waits for
    // the fetch that's already doing so.
    if oldConfig == nil,
      config == nil {
      if isUserInitiated {
        fetchConfigurationIfFailed()
        if failureBeingRetried != nil {
          _ = try? await configOrThrow()
        }
      }
      return
    }
    await configTaskCoordinator.run { [weak self] in
      await self?.performRefreshConfiguration(
        oldConfig: oldConfig,
        isUserInitiated: isUserInitiated
      )
    }
  }

  /// Runs on `configTaskCoordinator`. See
  /// ``refreshConfiguration(oldConfig:isUserInitiated:)``.
  private func performRefreshConfiguration(
    oldConfig: Config?,
    isUserInitiated: Bool
  ) async {
    let wasConfigProvided = oldConfig != nil

    // If oldConfig is provided, use it. Otherwise, make sure config already exists.
    guard let oldConfig = oldConfig ?? config else {
      return
    }

    // Ensure the config refresh feature flag is enabled (skip check if oldConfig was provided or user-initiated)
    let shouldBypassFeatureFlagCheck = wasConfigProvided || isUserInitiated
    guard shouldBypassFeatureFlagCheck || oldConfig.featureFlags.enableConfigRefresh == true else {
      return
    }

    do {
      Task {
        try? await deviceHelper.getEnrichment()
      }
      let startAt = Date()
      let newConfig = try await network.getConfig { [weak self] attempt in
        self?.store.update(ConfigUpdate.retryCount(attempt))
      }
      let fetchDuration = Date().timeIntervalSince(startAt)

      // Remove all paywalls and paywall vcs that have either been removed or changed.
      let removedOrChangedPaywallIds = ConfigLogic.getRemovedOrChangedPaywallIds(
        oldConfig: oldConfig,
        newConfig: newConfig
      )
      await paywallManager.removePaywalls(withIds: removedOrChangedPaywallIds)

      await processConfig(newConfig, isFirstTime: false)

      let configRefresh = InternalSuperwallEvent.ConfigRefresh(
        buildId: newConfig.buildId,
        retryCount: configRetryCount,
        cacheStatus: .notCached,
        fetchDuration: fetchDuration
      )
      await Superwall.shared.track(configRefresh)
      Task { await preloadPaywalls() }
    } catch {
      Logger.debug(
        logLevel: .warn,
        scope: .superwallCore,
        message: "Failed to refresh configuration.",
        info: nil,
        error: error
      )
    }
  }

  /// Waits for a config, and throws the error of the fetch if it fails or has
  /// already failed. A failure published by a fetch that a newer one has
  /// replaced is ignored, so a caller that starts a fetch with
  /// ``fetchConfigurationIfFailed()`` waits for that fetch.
  func configOrThrow() async throws -> Config {
    try await configState.configOrThrow { [store] in
      store.state.configState
    }
  }

  /// Whether `state`, received from `configState`, is a failure that still
  /// stands. A failure can still be on its way to subscribers after
  /// ``fetchConfigurationIfFailed()`` has started another fetch, and then it
  /// says nothing about that fetch.
  func isCurrentFailure(_ state: ConfigState) -> Bool {
    state.failure != nil && store.state.configState.failure != nil
  }

  /// The failure that the fetch started by ``fetchConfigurationIfFailed()``
  /// is recovering from, until that fetch finishes.
  var failureBeingRetried: Error? {
    store.read { $0.failureBeingRetried }
  }

  /// Fetches the config again if the last fetch failed.
  ///
  /// Called when the app becomes active and when `register` needs the config,
  /// so a temporary outage at launch doesn't leave the SDK without a config
  /// until the app restarts. The state is `.retrieving` again before this
  /// returns, so a caller can wait on the fetch straight away. The fetch is
  /// queued rather than awaited, so this can be called from anywhere, including
  /// work running on `configTaskCoordinator`.
  ///
  /// - Returns: Whether it started a fetch.
  @discardableResult
  func fetchConfigurationIfFailed() -> Bool {
    let didClaimFetch = store.read { state -> Bool in
      guard state.configState.failure != nil else {
        return false
      }
      store.update(ConfigUpdate.retrievingAfterFailure)
      return true
    }
    guard didClaimFetch else {
      return false
    }
    // One attempt, without the retries of the launch fetch: `register` waits
    // for this fetch, and each later call can start another.
    configTaskCoordinator.enqueue { [weak self] in
      await self?.performFetchConfiguration(maxRetry: 0)
    }
    return true
  }

  /// Fetches the config and applies it. Waits for any fetch or refresh
  /// already running to finish first.
  func fetchConfiguration() async {
    await configTaskCoordinator.run { [weak self] in
      await self?.performFetchConfiguration()
    }
  }

  /// Runs on `configTaskCoordinator`. See ``fetchConfiguration()``.
  ///
  /// - Parameter maxRetry: How many times a failed request is retried, or `nil`
  ///   for `SuperwallOptions.maxConfigRetryCount`.
  private func performFetchConfiguration(maxRetry: Int? = nil) async {
    do {
      let startAt = Date()

      // Step 1: Determine fetch strategy based on subscription status and cached data
      let cachedConfig = cachedConfigForLaunch()
      let isSubscribed = hasActiveCachedSubscription()

      let shouldFetchAsync = cachedConfig != nil && isSubscribed

      // Step 2: Fetch or use cached config
      let fetchResult = try await fetchConfig(
        cachedConfig: cachedConfig,
        shouldFetchAsync: shouldFetchAsync,
        maxRetry: maxRetry,
        startAt: startAt
      )
      let config = fetchResult.config
      let isUsingCachedConfig = fetchResult.isUsingCached
      let configFetchDuration = fetchResult.fetchDuration

      // Step 3: Handle enrichment (use cached if async, fetch with timeout if sync)
      let usingCachedEnrichment = await handleEnrichment(
        shouldFetchAsync: shouldFetchAsync,
        cachedConfig: cachedConfig
      )

      // Step 4: Track config fetch event (only for sync path)
      if !shouldFetchAsync {
        trackConfigFetch(
          config: config,
          isUsingCachedConfig: isUsingCachedConfig,
          configFetchDuration: configFetchDuration
        )
      }

      // Step 5: Track device attributes
      let deviceAttributes = await factory.makeSessionDeviceAttributes()
      await Superwall.shared.track(
        InternalSuperwallEvent.DeviceAttributes(deviceAttributes: deviceAttributes)
      )

      // Step 6: Process config and set state.
      //
      // `processConfig` reads StoreKit, which can take many seconds on a weak
      // network, and every `register` call waits on `configState`. When the
      // customer info saved by the previous launch proves the user is entitled
      // through a date that hasn't arrived yet, config is published before that
      // read and the in-memory purchase state is rebuilt from the saved copy.
      // Only changes made since the last launch can then be missed, and the
      // read corrects those when it lands.
      await processConfig(
        config,
        isFirstTime: true,
        publishingEarlyFrom: shouldFetchAsync ? savedCustomerInfoForEarlyPublish() : nil
      )

      // Step 7: Schedule background tasks
      scheduleBackgroundTasks(
        shouldFetchAsync: shouldFetchAsync,
        isUsingCachedConfig: isUsingCachedConfig,
        usingCachedEnrichment: usingCachedEnrichment,
        config: config
      )
    } catch {
      handleConfigFetchError(error)
    }
  }

  // MARK: - Config Fetch Helpers

  /// Whether the cached subscription state indicates an active subscriber.
  ///
  /// The persisted status is the assigned value, before developer-granted
  /// entitlements are merged in, so those are checked from their own storage.
  private func hasActiveCachedSubscription() -> Bool {
    if storage.get(IsTestModeActiveSubscription.self) ?? false {
      return false
    }
    // isActive rather than a bare `case .active` match: the persisted status
    // can be .active with no active entitlement (e.g. a developer-assigned
    // .active([])).
    if storage.get(SubscriptionStatusKey.self)?.isActive == true {
      return true
    }
    return entitlementsInfo.granted.contains { $0.isActive }
  }

  /// The saved customer info when it proves the user is still entitled, so
  /// config can be published before this launch's StoreKit read. `expiresAt` is
  /// a date the store asserted, and a subscription can't lapse before it, so a
  /// future date is a guarantee, not a guess. Refunds are the one thing it can't
  /// see, and the read catches those seconds later. A purchase controller
  /// changes nothing here: the read never sets the status in that setup, and
  /// the saved entitlements it preserves carry the same expiry.
  private func savedCustomerInfoForEarlyPublish() -> CustomerInfo? {
    // StoreKit 2 only: its read is the slow one, and it is the only one that
    // saves the device rows the restore rebuilds from. A StoreKit 1 receipt is
    // parsed locally and saves no rows, so there would be nothing to restore.
    guard options.storeKitVersion == .storeKit2 else {
      return nil
    }
    guard let customerInfo = storage.get(LatestCustomerInfo.self) else {
      return nil
    }
    // A developer-granted entitlement is the developer's own verdict. The read
    // merges it back in on every load, so nothing it learns can change it.
    if entitlementsInfo.granted.contains(where: { $0.isActive }) {
      return customerInfo
    }
    // A lifetime purchase has no expiry to check and can only be refunded,
    // which is the same risk the expiry case already accepts.
    let isStillEntitled = customerInfo.entitlements.contains {
      $0.isActive && ($0.isLifetime == true || ($0.expiresAt ?? .distantPast) > Date())
    }
    return isStillEntitled ? customerInfo : nil
  }

  private struct ConfigFetchResult {
    let config: Config
    let isUsingCached: Bool
    let fetchDuration: TimeInterval
  }

  private func fetchConfig(
    cachedConfig: Config?,
    shouldFetchAsync: Bool,
    maxRetry: Int?,
    startAt: Date
  ) async throws -> ConfigFetchResult {
    if shouldFetchAsync {
      // Use cached config immediately for subscribed users
      guard let cachedConfig = cachedConfig else {
        throw NSError(
          domain: "ConfigManager",
          code: -1,
          userInfo: [NSLocalizedDescriptionKey: "Cached config unexpectedly nil"]
        )
      }
      return ConfigFetchResult(
        config: cachedConfig,
        isUsingCached: true,
        fetchDuration: 0
      )
    } else {
      // Fetch config synchronously
      let enableConfigRefresh = cachedConfig?.featureFlags.enableConfigRefresh ?? false

      let isActiveSubscription = hasActiveCachedSubscription()
      let timeout: TimeInterval = isActiveSubscription ? 0.5 : 1

      if let cachedConfig = cachedConfig,
        enableConfigRefresh {
        do {
          let result = try await network.getConfig(maxRetry: 0, timeout: timeout)
          return ConfigFetchResult(
            config: result,
            isUsingCached: false,
            fetchDuration: Date().timeIntervalSince(startAt)
          )
        } catch {
          return ConfigFetchResult(
            config: cachedConfig,
            isUsingCached: true,
            fetchDuration: Date().timeIntervalSince(startAt)
          )
        }
      } else {
        let config = try await network.getConfig(maxRetry: maxRetry) { [weak self] attempt in
          self?.store.update(ConfigUpdate.retrying(attempt: attempt))
        }
        return ConfigFetchResult(
          config: config,
          isUsingCached: false,
          fetchDuration: Date().timeIntervalSince(startAt)
        )
      }
    }
  }

  private func handleEnrichment(
    shouldFetchAsync: Bool,
    cachedConfig: Config?
  ) async -> Bool {
    if shouldFetchAsync {
      // Use cached enrichment for async path - refreshConfiguration will fetch fresh
      if let cachedEnrichment = storage.get(LatestEnrichment.self) {
        deviceHelper.enrichment = cachedEnrichment
        return true
      }
      return false
    } else {
      // Fetch enrichment with timeout for sync path
      let enableConfigRefresh = cachedConfig?.featureFlags.enableConfigRefresh ?? false

      let isActiveSubscription = hasActiveCachedSubscription()
      let timeout: TimeInterval = isActiveSubscription ? 0.5 : 1

      let cachedEnrichment = storage.get(LatestEnrichment.self)

      guard
        let cachedEnrichment = cachedEnrichment,
        enableConfigRefresh
      else {
        try? await deviceHelper.getEnrichment(maxRetry: 0, timeout: timeout)
        return false
      }

      do {
        try await deviceHelper.getEnrichment(maxRetry: 0, timeout: timeout)
        return false
      } catch {
        deviceHelper.enrichment = cachedEnrichment
        return true
      }
    }
  }

  private func trackConfigFetch(
    config: Config,
    isUsingCachedConfig: Bool,
    configFetchDuration: TimeInterval
  ) {
    Task {
      let cacheStatus: InternalSuperwallEvent.ConfigCacheStatus =
        isUsingCachedConfig ? .cached : .notCached
      let configRefresh = InternalSuperwallEvent.ConfigRefresh(
        buildId: config.buildId,
        retryCount: configRetryCount,
        cacheStatus: cacheStatus,
        fetchDuration: configFetchDuration
      )
      await Superwall.shared.track(configRefresh)
    }
  }

  private func scheduleBackgroundTasks(
    shouldFetchAsync: Bool,
    isUsingCachedConfig: Bool,
    usingCachedEnrichment: Bool,
    config: Config
  ) {
    Task {
      await preloadPaywalls()
    }

    // Refreshes are queued to run once this fetch has finished. Waiting on
    // them here would deadlock, since this runs inside the fetch.
    if shouldFetchAsync {
      // Async path: refresh config in background (also fetches enrichment)
      enqueueRefresh(oldConfig: config)
    } else {
      // Sync path: fetch enrichment if needed, refresh config if using cached
      if usingCachedEnrichment {
        Task {
          try? await deviceHelper.getEnrichment()
        }
      }
      if isUsingCachedConfig {
        enqueueRefresh(oldConfig: nil)
      }
    }
  }

  private func enqueueRefresh(oldConfig: Config?) {
    configTaskCoordinator.enqueue { [weak self] in
      await self?.performRefreshConfiguration(
        oldConfig: oldConfig,
        isUserInitiated: false
      )
    }
  }

  private func handleConfigFetchError(_ error: Error) {
    store.update(ConfigUpdate.failed(error))

    Task {
      let configFallback = InternalSuperwallEvent.ConfigFail(
        message: error.localizedDescription
      )
      await Superwall.shared.track(configFallback)
    }

    Logger.debug(
      logLevel: .error,
      scope: .superwallCore,
      message: "Failed to Fetch Configuration",
      info: nil,
      error: error
    )
  }

  /// The config the previous launch saved, unless it would put this launch in
  /// test mode.
  ///
  /// A subscriber launches from the saved config without waiting on the
  /// network, and the refresh that replaces it is only scheduled once that
  /// config has been processed. A saved config that turns test mode on would
  /// therefore do so on every launch, even after the dashboard setting behind
  /// it had been corrected. So test mode is only ever entered from a config
  /// fetched during the current launch. Versions before 4.18.0 saved these
  /// configs, which is why one can still be found here.
  private func cachedConfigForLaunch() -> Config? {
    guard let cachedConfig = storage.get(LatestConfig.self) else {
      return nil
    }
    let testModeManager = factory.makeTestModeManager()
    if testModeManager.isPutInTestMode(by: cachedConfig, options: options) {
      storage.delete(LatestConfig.self)
      return nil
    }
    return cachedConfig
  }

  /// Applies the parts of `config` that don't depend on purchases, and saves
  /// it for the next launch to start from when `keepingForNextLaunch` is true.
  private func storeAndApply(_ config: Config, keepingForNextLaunch: Bool) {
    storage.save(
      config.featureFlags.disableVerbosePlacements, forType: DisableVerbosePlacements.self)
    if keepingForNextLaunch {
      storage.save(config, forType: LatestConfig.self)
    } else {
      // Also drops the config saved before this one. Starting the next launch
      // from that would show paywalls with real products for a moment, before
      // the refresh turned test mode back on.
      storage.delete(LatestConfig.self)
    }
    store.update(ConfigUpdate.triggers(ConfigLogic.getTriggersByPlacementName(from: config.triggers)))
    choosePaywallVariants(from: config.triggers, isNewConfig: true)
    deviceHelper.startIPCollectionIfEnabled(for: config)
  }

  /// Applies `config`, loads purchases from StoreKit, and sends `configState`.
  ///
  /// - Parameter savedCustomerInfo: When given, `configState` is sent before the
  ///   StoreKit read starts, with the in-memory purchase state rebuilt from this
  ///   saved copy. Ignored in test mode, where products come from the API.
  private func processConfig(
    _ config: Config,
    isFirstTime: Bool,
    publishingEarlyFrom savedCustomerInfo: CustomerInfo? = nil
  ) async {
    let testModeManager = factory.makeTestModeManager()

    // Evaluate test mode before loading products
    let testMode = testModeManager.evaluateTestMode(config: config, options: options)
    let isTestMode = testMode.after.isActive
    storeAndApply(
      config,
      keepingForNextLaunch: testMode.after.reason?.comesFromConfig != true
    )
    // Turning test mode off hands the status back to the SDK. That has to
    // land before the purchases below set the real one.
    await testModeManager.finishPublishing()

    var hasPublishedConfig = false
    if isTestMode {
      // In test mode, fetch products from API instead of StoreKit
      await fetchTestModeProducts(testModeManager: testModeManager)
    } else {
      // The saved copy from a test-mode launch can still hold test
      // entitlements, so it isn't restored when test mode just turned off.
      if let savedCustomerInfo = savedCustomerInfo, !testMode.justDeactivated {
        await factory.restorePurchases(
          from: savedCustomerInfo,
          grantedEntitlements: entitlementsInfo.granted,
          config: config
        )
        // Stored before the send so anything that presents on this config can
        // wait for the load through `initialPurchasesLoad`.
        let purchasesLoad = Task { [factory] in
          await factory.loadPurchasedProducts(config: config)
        }
        store.update(ConfigUpdate.initialPurchasesLoad(purchasesLoad))
        store.update(ConfigUpdate.retrieved(config))
        hasPublishedConfig = true
        await purchasesLoad.value
      } else {
        await factory.loadPurchasedProducts(config: config)
      }
    }

    if !isTestMode {
      Task {
        await webEntitlementRedeemer.pollWebEntitlements(config: config, isFirstTime: isFirstTime)
      }
    }
    if isFirstTime {
      await checkForTouchesBeganTrigger(in: config.triggers)
    }

    // Show test mode alert if it's the first time OR if test mode just became active
    if isFirstTime || testMode.justActivated,
      let reason = testMode.after.reason {
      if DevMode.isActive(options) {
        await applyDefaultTestModeState(testModeManager: testModeManager)
      } else {
        await presentTestModeModal(reason: reason, config: config)
      }
    }

    // Last on purpose: the test mode modal above waits for the tester to pick
    // entitlements, and anything waiting on config must see that choice.
    if !hasPublishedConfig {
      store.update(ConfigUpdate.retrieved(config))
    }
  }

  /// Reassigns variants and preloads paywalls again.
  func reset() async {
    do {
      let config = try await self.configOrThrow()

      choosePaywallVariants(from: config.triggers, isNewConfig: false)

      await webEntitlementRedeemer.redeem(.existingCodes)
      await preloadPaywalls()
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .superwallCore,
        message: "There was an error awaiting config. Couldn't reset paywall variants.",
        error: error
      )
    }
  }

  /// Watches for the first touch, or the first click on macOS, if config's
  /// triggers contain `touches_began`.
  private func checkForTouchesBeganTrigger(in triggers: Set<Trigger>) async {
    if triggers.contains(where: { $0.placementName == SuperwallEvent.touchesBegan.description }) {
      #if os(macOS)
      await FirstClickMonitor.start()
      #elseif canImport(WebKit)
      await UIWindow.swizzleSendEvent()
      #endif
    }
  }

  // MARK: - Assignments

  /// Chooses a variant for each experiment that has none.
  ///
  /// - Parameters:
  ///   - triggers: The triggers of the config the caller has.
  ///   - isNewConfig: Whether that config is only now being applied. Otherwise
  ///     the triggers of the config applied last are used, which can be newer
  ///     than the caller's.
  private func choosePaywallVariants(
    from triggers: Set<Trigger>,
    isNewConfig: Bool
  ) {
    assignmentsLock.withLock {
      if isNewConfig {
        assignmentTriggers = triggers
      }
      let triggers = assignmentTriggers ?? triggers
      let assignments = ConfigLogic.chooseAssignments(
        fromTriggers: triggers,
        assignments: storage.getAssignments()
      )

      storage.overwriteAssignments(assignments)
      trackExperimentAssignments(assignments, in: triggers)
    }
  }

  /// Tracks the variant the user has for each experiment in `triggers`.
  ///
  /// Assignments are kept for experiments that have left the config, so those
  /// are left out.
  private func trackExperimentAssignments(
    _ assignments: Set<Assignment>,
    in triggers: Set<Trigger>
  ) {
    let experimentIds = Set(triggers.flatMap { $0.audiences.map { $0.experiment.id } })
    let currentAssignments = assignments.filter { experimentIds.contains($0.experimentId) }
    // Read with the assignments, since another user may have replaced this
    // one by the time they're tracked.
    let identity = factory.makeEventIdentity()
    let firstSeenDate = storage.firstSeenDate()

    // One at a time, so the last one tracked is the latest set of assignments.
    experimentAssignmentsTracking.enqueue { [weak self] in
      guard let self = self else {
        return
      }
      let experimentAssignments = InternalSuperwallEvent.ExperimentAssignments(
        assignments: currentAssignments,
        identity: identity,
        appTransactionId: ReceiptManager.appTransactionId,
        appInstallDate: self.deviceHelper.appInstallDateValue,
        firstSeenDate: firstSeenDate
      )
      await self.trackEvent(experimentAssignments)
    }
  }

  /// Gets the assignments from the server and saves them to disk, overwriting any that already exist on disk/in memory.
  func getAssignments() async throws {
    let config =
      try await configOrThrow()

    let triggers = config.triggers

    guard !triggers.isEmpty else {
      return
    }

    do {
      let serverAssignments = try await network.getAssignments()

      assignmentsLock.withLock {
        // A config applied while the request was out has its own experiments.
        let triggers = assignmentTriggers ?? triggers
        let localAssignments = storage.getAssignments()

        let transferredAssignments = ConfigLogic.transferAssignments(
          fromServer: serverAssignments,
          toDisk: localAssignments,
          triggers: triggers
        )

        storage.overwriteAssignments(transferredAssignments)
        if !transferredAssignments.isFullyEqual(to: localAssignments) {
          trackExperimentAssignments(transferredAssignments, in: triggers)
        }
      }

      Task { await preloadPaywalls() }
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .configManager,
        message: "Error retrieving assignments.",
        error: error
      )
    }
  }

  /// Posts back an assignment to the server and updates on-device confirmed assignments.
  func postbackAssignment(_ assignment: Assignment) {
    Task { [weak self] in
      guard let self = self else {
        return
      }
      let confirmedAssignment = await self.network.confirmAssignment(assignment)
      self.storage.updateAssignment(confirmedAssignment)
    }
  }

  // MARK: - Preloading Paywalls
  private func getTreatmentPaywallIds(from triggers: Set<Trigger>) async -> Set<String> {
    guard let config = config else {
      return []
    }
    let preloadableTriggers = ConfigLogic.filterTriggers(
      triggers,
      removing: config.preloadingDisabled
    )
    if preloadableTriggers.isEmpty {
      return []
    }
    let assignments = storage.getAssignments()
    return await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: preloadableTriggers,
      assignments: assignments,
      expressionEvaluator: expressionEvaluator
    )
  }

  /// Preloads paywalls.
  ///
  /// A developer can disable preloading of paywalls by setting ``SuperwallOptions/shouldPreloadPaywalls``.
  private func preloadPaywalls() async {
    guard
      Superwall.shared.options.paywalls.shouldPreload,
      !DevMode.isActive(Superwall.shared.options)
    else {
      return
    }
    preloadAllPaywalls()
  }

  /// Preloads paywalls referenced by triggers.
  ///
  /// watchOS and tvOS can't show paywalls, so they preload nothing.
  func preloadAllPaywalls() {
    #if canImport(WebKit)
    // Queue the preload behind any that's already in flight and return. It's
    // kicked off from several places (config refresh, retry, reset, public
    // API), so the queue has to be safe to add to from any thread.
    preloadingCoordinator.enqueue { [weak self] in
      guard let self = self else {
        return
      }
      guard
        let config = try? await self.configOrThrow()
      else {
        return
      }

      // If there's a prioritized campaign, preload its paywalls first.
      if let prioritizedCampaignId = config.prioritizedCampaignId {
        let prioritizedTriggers = config.triggers.filter { trigger in
          trigger.audiences.contains { $0.experiment.groupId == prioritizedCampaignId }
        }
        if !prioritizedTriggers.isEmpty {
          var prioritizedIds = await getTreatmentPaywallIds(from: Set(prioritizedTriggers))
          if let presentedPaywallId = await self.paywallManager.presentedViewController?.paywall.identifier {
            prioritizedIds.remove(presentedPaywallId)
          }
          await self.preloadPaywalls(withIdentifiers: prioritizedIds)

          // Delay before preloading the rest to avoid contention.
          try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
      }

      // Then preload all remaining paywalls.
      var paywallIds = await getTreatmentPaywallIds(from: config.triggers)

      // Do not preload the presented paywall. This is because if config refreshes, we
      // don't want to refresh the presented paywall until it's dismissed and presented again.
      if let presentedPaywallId = await self.paywallManager.presentedViewController?.paywall.identifier {
        paywallIds.remove(presentedPaywallId)
      }
      await self.preloadPaywalls(withIdentifiers: paywallIds)
    }
    #endif
  }

  /// Preloads paywalls referenced by the provided triggers.
  ///
  /// watchOS and tvOS can't show paywalls, so they preload nothing.
  func preloadPaywalls(for placementNames: Set<String>) {
    #if canImport(WebKit)
    preloadingCoordinator.enqueue { [weak self] in
      guard let self = self else {
        return
      }
      guard let config = try? await self.configOrThrow() else {
        return
      }
      let triggersToPreload = config.triggers.filter { placementNames.contains($0.placementName) }
      var paywallIds = await self.getTreatmentPaywallIds(from: triggersToPreload)
      // Do not preload the presented paywall.
      if let presentedPaywallId = await self.paywallManager.presentedViewController?.paywall.identifier {
        paywallIds.remove(presentedPaywallId)
      }
      await self.preloadPaywalls(withIdentifiers: paywallIds)
    }
    #endif
  }

  // MARK: - Unloading Paywalls

  /// Unloads the paywalls the user is assigned to for the given placements,
  /// apart from any that's on screen.
  ///
  /// watchOS and tvOS load no paywalls, so there's nothing to unload.
  func unloadPaywalls(for placementNames: Set<String>) {
    #if canImport(WebKit)
    preloadingCoordinator.enqueue { [weak self] in
      guard let self = self else {
        return
      }
      // Any preload queued before this has finished, so with no config
      // nothing is loaded.
      guard let config = self.config else {
        return
      }
      let triggers = config.triggers.filter { placementNames.contains($0.placementName) }
      let paywallIds = ConfigLogic.getAssignedPaywallIds(
        fromTriggers: triggers,
        assignments: self.storage.getAssignments()
      )
      await self.paywallManager.unloadViewControllers(forPaywallIds: paywallIds)
    }
    #endif
  }

  /// Unloads every paywall, apart from any that's on screen.
  ///
  /// watchOS and tvOS load no paywalls, so there's nothing to unload.
  func unloadAllPaywalls() {
    #if canImport(WebKit)
    preloadingCoordinator.enqueue { [weak self] in
      await self?.paywallManager.unloadViewControllers(forPaywallIds: nil)
    }
    #endif
  }

  #if canImport(WebKit)
  /// Preloads paywalls referenced by triggers.
  private func preloadPaywalls(withIdentifiers paywallIdentifiers: Set<String>) async {
    let paywallCount = paywallIdentifiers.count
    let preloadStart = InternalSuperwallEvent.PaywallPreload(
      state: .start,
      paywallCount: paywallCount
    )
    await Superwall.shared.track(preloadStart)

    await withTaskGroup(of: Void.self) { group in
      for identifier in paywallIdentifiers {
        group.addTask { [weak self] in
          guard let self = self else {
            return
          }
          let request = self.factory.makePaywallRequest(
            placementData: nil,
            responseIdentifiers: .init(paywallId: identifier),
            overrides: nil,
            isDebuggerLaunched: false,
            presentationSourceType: nil
          )
          guard let paywall = try? await self.paywallManager.getPaywall(from: request) else {
            return
          }

          await self.paywallManager.attemptToPreloadArchive(from: paywall)

          _ = try? await self.paywallManager.getViewController(
            for: paywall,
            isDebuggerLaunched: request.isDebuggerLaunched,
            isForPresentation: true,
            delegate: nil
          )
        }
      }
    }

    let preloadComplete = InternalSuperwallEvent.PaywallPreload(
      state: .complete,
      paywallCount: paywallCount
    )
    await Superwall.shared.track(preloadComplete)
  }
  #endif

  // MARK: - Test Mode

  private func fetchTestModeProducts(testModeManager: TestModeManager) async {
    do {
      let response = try await network.getSuperwallProducts()
      testModeManager.dispatch(.productsLoaded(response.data))

      // Also populate storeKitManager.productsById with test products
      for superwallProduct in response.data {
        let entitlements = Set(superwallProduct.entitlements.map {
          Entitlement(id: $0.identifier)
        })
        let apiProduct = APIStoreProduct(
          superwallProduct: superwallProduct,
          entitlements: entitlements
        )
        let storeProduct = StoreProduct(testProduct: apiProduct)
        await storeKitManager.setProduct(storeProduct, forIdentifier: superwallProduct.identifier)
      }
    } catch {
      Logger.debug(
        logLevel: .error,
        scope: .superwallCore,
        message: "Test mode: failed to fetch products",
        error: error
      )
    }
  }

  /// Seeds the state the test mode modal would otherwise collect, without
  /// presenting it. Used when a dev server drives the SDK: every entitlement
  /// starts inactive so paywalls present, and purchases flip them for real.
  @MainActor
  private func applyDefaultTestModeState(testModeManager: TestModeManager) async {
    testModeManager.dispatch(.defaultsApplied)
    await testModeManager.finishPublishing()
  }

  /// Test mode never turns on where the SDK has no screens to show, so this
  /// is never reached on watchOS or tvOS.
  @MainActor
  private func presentTestModeModal(reason: TestModeReason, config: Config) async {
    #if canImport(WebKit)
    let testModeManager = factory.makeTestModeManager()
    let allEntitlementIds = config.products.flatMap { $0.entitlements.map { $0.id } }
    let availableEntitlements = Array(Set(allEntitlementIds)).sorted()
    #if os(macOS)
    // Without a window to attach to, as in a menu bar app, the modal opens a window of its own.
    let rootVC = PlatformApplication.sharedApplication?.activeWindow?.rootViewController
    #else
    guard let rootVC = PlatformApplication.sharedApplication?.activeWindow?.rootViewController else {
      Logger.debug(
        logLevel: .warn,
        scope: .superwallCore,
        message: "There's no window to show the test mode sheet on, so using the saved test mode settings."
      )
      await applySavedTestModeSettings(
        testModeManager: testModeManager,
        availableEntitlements: availableEntitlements
      )
      return
    }
    #endif

    let identityManager = testModeManager.identityManager
    let userId = identityManager.userId
    let isIdentified = identityManager.isLoggedIn
    let hasPurchaseController = factory.makeHasExternalPurchaseController()

    await Superwall.shared.track(InternalSuperwallEvent.TestModeModalOpen())

    let result = await TestModeModal.present(
      reason: reason,
      userId: userId,
      isIdentified: isIdentified,
      hasPurchaseController: hasPurchaseController,
      availableEntitlements: availableEntitlements,
      initialFreeTrialOverride: testModeManager.freeTrialOverride,
      apiKey: storage.apiKey,
      networkEnvironment: options.networkEnvironment,
      defaults: testModeManager.defaults,
      from: rootVC
    )

    await Superwall.shared.track(InternalSuperwallEvent.TestModeModalClose(
      entitlements: result.entitlements,
      freeTrialOverride: result.freeTrialOverride.rawValue
    ))

    testModeManager.dispatch(.modalClosed(
      entitlements: result.entitlements,
      freeTrialOverride: result.freeTrialOverride
    ))
    await testModeManager.finishPublishing()
    #endif
  }

  #if canImport(WebKit) && !os(macOS)
  /// Applies what the tester chose the last time the test mode modal closed,
  /// for a launch with no window to show it on, such as one in the
  /// background. Test mode loads no real purchases, so without this nothing
  /// would set the subscription status and paywalls would wait on it.
  @MainActor
  func applySavedTestModeSettings(
    testModeManager: TestModeManager,
    availableEntitlements: [String]
  ) async {
    let saved = TestModeModalResult.saved(
      in: testModeManager.defaults,
      availableEntitlements: availableEntitlements,
      initialFreeTrialOverride: testModeManager.freeTrialOverride
    )
    testModeManager.dispatch(.modalClosed(
      entitlements: saved.entitlements,
      freeTrialOverride: saved.freeTrialOverride
    ))
    await testModeManager.finishPublishing()
  }
  #endif
}
