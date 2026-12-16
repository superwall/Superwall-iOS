//
//  File.swift
//
//
//  Created by Yusuf Tör on 23/06/2022.
//
// swiftlint:disable all

import Foundation
@testable import SuperwallKit
import Testing

@Suite(.serialized)
struct ConfigManagerTests {
  @Test
  func refreshConfiguration() async {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let newConfig: Config = .stub()
      .setting(\.buildId, to: "123")
    network.configReturnValue = .success(newConfig)

    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: dependencyContainer.storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    let oldConfig: Config = .stub()
      .setting(\.buildId, to: "abc")
    configManager.store.update(ConfigUpdate.retrieved(oldConfig))

    await configManager.refreshConfiguration()

    #expect(configManager.config?.buildId == "123")
  }

  @Test
  func configEncodedCorrectly() async {
    let dependencyContainer = DependencyContainer()

    let paywall = Paywall.stub()
      .setting(\.products, to: [.init(name: "abc", type: .appStore(.init(id: "abc")), id: "abc", entitlements: [.stub()])])
    let config: Config = Config(
      buildId: "buildId",
      triggers: [
        .init(
          placementName: "event",
          audiences: [.stub()]
        )
      ],
      paywalls: [paywall],
      logLevel: 2,
      locales: ["fr"],
      appSessionTimeout: 2202,
      featureFlags: .stub(),
      preloadingDisabled: .stub(),
      attribution: .init(appleSearchAds: .init(enabled: true)),
      products: paywall.products
    )
    dependencyContainer.storage.save(config, forType: LatestConfig.self)
    let newConfig = dependencyContainer.storage.get(LatestConfig.self)
    #expect(config == newConfig)
  }

  @Test
  func configWithPrioritizedCampaignIdEncodedCorrectly() async {
    let dependencyContainer = DependencyContainer()

    let paywall = Paywall.stub()
      .setting(\.products, to: [.init(name: "abc", type: .appStore(.init(id: "abc")), id: "abc", entitlements: [.stub()])])
    var config: Config = Config(
      buildId: "buildId",
      triggers: [
        .init(
          placementName: "event",
          audiences: [.stub()]
        )
      ],
      paywalls: [paywall],
      logLevel: 2,
      locales: ["fr"],
      appSessionTimeout: 2202,
      featureFlags: .stub(),
      preloadingDisabled: .stub(),
      attribution: .init(appleSearchAds: .init(enabled: true)),
      products: paywall.products
    )
    config.prioritizedCampaignId = "42"
    dependencyContainer.storage.save(config, forType: LatestConfig.self)
    let newConfig = dependencyContainer.storage.get(LatestConfig.self)
    #expect(config == newConfig)
  }

  // MARK: - Confirm Assignments
  @Test
  func confirmAssignment() async {
    let experimentId = "abc"
    let variantId = "def"
    let variant: Experiment.Variant = .init(id: variantId, type: .treatment, paywallId: "jkl")
    let assignment = Assignment(
      experimentId: experimentId,
      variant: variant,
      isSentToServer: false
    )
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let storage = StorageMock()
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
    configManager.postbackAssignment(assignment)

    try? await Task.sleep(nanoseconds: UInt64(1 * 1_000_000_000))

    #expect(network.assignmentsConfirmed)
    #expect(storage.getAssignments().first(where: { $0.experimentId == experimentId })?.variant == variant)
  }

  @Test
  func confirmAssignmentUpdateNewVariant() async {
    let experimentId = "abc"
    let variantId = "def"
    let variant: Experiment.Variant = .init(id: variantId, type: .treatment, paywallId: "jkl")
    let assignment = Assignment(
      experimentId: experimentId,
      variant: variant,
      isSentToServer: false
    )
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let storage = StorageMock()
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
    configManager.postbackAssignment(assignment)

    try? await Task.sleep(nanoseconds: UInt64(1 * 1_000_000_000))

    #expect(network.assignmentsConfirmed)
    #expect(storage.getAssignments().first(where: { $0.experimentId == experimentId })?.variant == variant)
  }

  /// A confirmation that answers after `reset()` concerns the previous user only.
  @Test(arguments: [true, false])
  func confirmAssignmentAnsweringAfterResetLeavesNewUsersAssignment(succeeds: Bool) async {
    let experimentId = UUID().uuidString
    let dependencyContainer = DependencyContainer()
    let network = HeldConfirmationNetwork(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let storage = Storage(factory: dependencyContainer)
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    let previousUsers = Assignment(
      experimentId: experimentId,
      variant: .init(id: "a", type: .treatment, paywallId: "pa"),
      isSentToServer: false
    )
    storage.overwriteAssignments([previousUsers])
    configManager.postbackAssignment(previousUsers)
    await network.waitForConfirmation()

    // The user changes while the confirmation is in flight. The new user's own
    // assignment is confirmed when the previous user's answer arrives late, if it
    // fails; when it succeeds, the new user's is still unsent.
    storage.reset()
    let newUsers = Assignment(
      experimentId: experimentId,
      variant: .init(id: "b", type: .treatment, paywallId: "pb"),
      isSentToServer: !succeeds
    )
    storage.overwriteAssignments([newUsers])

    await network.answer(succeeds: succeeds)

    let stored = storage.getAssignments().first { $0.experimentId == experimentId }
    #expect(stored === newUsers)
    #expect(stored?.variant.id == "b")
    #expect(stored?.isSentToServer == !succeeds)
  }

  @Test
  func confirmAssignmentMarksTheUsersAssignmentAsSent() async {
    let experimentId = UUID().uuidString
    let dependencyContainer = DependencyContainer()
    let network = HeldConfirmationNetwork(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let storage = Storage(factory: dependencyContainer)
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
    let assignment = Assignment(
      experimentId: experimentId,
      variant: .init(id: "a", type: .treatment, paywallId: "pa"),
      isSentToServer: false
    )
    storage.overwriteAssignments([assignment])
    configManager.postbackAssignment(assignment)
    await network.waitForConfirmation()

    await network.answer(succeeds: true)

    let saved = storage.get(Assignments.self)?.first { $0.experimentId == experimentId }
    #expect(saved?.variant.id == "a")
    #expect(saved?.isSentToServer == true)
  }

  // MARK: - Load Assignments

  @Test
  func loadAssignmentsNoConfig() async {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let storage = StorageMock()
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    // When there's no config, getAssignments should block waiting for config
    // Start the task but cancel it after a short delay to verify it doesn't complete
    let task = Task {
      try? await configManager.getAssignments()
    }

    try? await Task.sleep(nanoseconds: UInt64(0.1 * 1_000_000_000))
    task.cancel()

    #expect(storage.getAssignments().isEmpty)
  }

  @Test
  func loadAssignmentsNoTriggers() async {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let storage = StorageMock()
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
    configManager.store.update(ConfigUpdate.retrieved(.stub()
      .setting(\.triggers, to: [])))

    try? await configManager.getAssignments()

    #expect(storage.getAssignments().isEmpty)
  }

  @Test
  func loadAssignmentsSaveAssignmentsFromServer() async {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let storage = StorageMock()
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    let variantId = "variantId"
    let experimentId = "experimentId"

    let assignments: [PostbackAssignment] = [
      PostbackAssignment(experimentId: experimentId, variantId: variantId)
    ]
    network.assignments = assignments

    let variantOption: VariantOption = .stub()
      .setting(\.id, to: variantId)
    configManager.store.update(ConfigUpdate.retrieved(.stub()
      .setting(\.triggers, to: [
        .stub()
        .setting(\.audiences, to: [
          .stub()
          .setting(\.experiment.id, to: experimentId)
          .setting(\.experiment.variants, to: [
            variantOption
          ])
        ])
      ])
    ))

    try? await configManager.getAssignments()

    try? await Task.sleep(nanoseconds: 1_000_000)

    #expect(storage.getAssignments().first(where: { $0.experimentId == experimentId })?.variant == variantOption.toExperimentVariant())
  }

  // MARK: - Experiment assignments event

  private final class TrackedAssignments: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [InternalSuperwallEvent.ExperimentAssignments] = []

    /// Returns how many have been tracked, this one included.
    @discardableResult
    func record(_ event: Trackable) -> Int {
      guard let event = event as? InternalSuperwallEvent.ExperimentAssignments else {
        return lock.withLock { events.count }
      }
      return lock.withLock {
        events.append(event)
        return events.count
      }
    }

    /// The events tracked so far, once there are at least `count` of them.
    func events(atLeast count: Int) async throws -> [InternalSuperwallEvent.ExperimentAssignments] {
      let deadline = Date().addingTimeInterval(5)
      while Date() < deadline {
        let events = lock.withLock { self.events }
        if events.count >= count {
          return events
        }
        try await Task.sleep(nanoseconds: 1_000_000)
      }
      return lock.withLock { self.events }
    }
  }

  private func makeConfigManager(
    dependencyContainer: DependencyContainer,
    network: NetworkMock,
    storage: StorageMock,
    tracked: TrackedAssignments
  ) -> ConfigManager {
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
    configManager.trackEvent = { tracked.record($0) }
    return configManager
  }

  private func makeConfig(experimentId: String, variants: [VariantOption]) -> Config {
    return .stub()
      .setting(\.triggers, to: [
        .stub()
        .setting(\.audiences, to: [
          .stub()
          .setting(\.experiment.id, to: experimentId)
          .setting(\.experiment.variants, to: variants)
        ])
      ])
  }

  @Test
  func refreshConfiguration_tracksTheChosenAssignments() async throws {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(options: SuperwallOptions(), factory: dependencyContainer)
    let storage = StorageMock()
    let tracked = TrackedAssignments()
    let configManager = makeConfigManager(
      dependencyContainer: dependencyContainer,
      network: network,
      storage: storage,
      tracked: tracked
    )

    let variant: VariantOption = .stub()
    // An assignment for an experiment that has left the config.
    storage.overwriteAssignments([
      Assignment(
        experimentId: "removed_experiment",
        variant: VariantOption.stub().toExperimentVariant(),
        isSentToServer: true
      )
    ])
    network.configReturnValue = .success(
      makeConfig(experimentId: "experiment", variants: [variant])
        .setting(\.buildId, to: "new")
    )
    configManager.store.update(ConfigUpdate.retrieved(.stub()))

    await configManager.refreshConfiguration()

    let events = try await tracked.events(atLeast: 1)
    let event = try #require(events.last)
    #expect(event.assignments.map { $0.experimentId } == ["experiment"])
    #expect(event.assignments.first?.variant == variant.toExperimentVariant())
    #expect(event.assignments.first?.isSentToServer == false)
    #expect(event.firstSeenDate != nil)
  }

  @Test
  func getAssignments_tracksTheVariantsTheServerReplaced() async throws {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(options: SuperwallOptions(), factory: dependencyContainer)
    let storage = StorageMock()
    let tracked = TrackedAssignments()
    let configManager = makeConfigManager(
      dependencyContainer: dependencyContainer,
      network: network,
      storage: storage,
      tracked: tracked
    )

    let localVariant: VariantOption = .stub()
    let serverVariant: VariantOption = .stub()
    storage.overwriteAssignments([
      Assignment(
        experimentId: "experiment",
        variant: localVariant.toExperimentVariant(),
        isSentToServer: false
      )
    ])
    network.assignments = [
      PostbackAssignment(experimentId: "experiment", variantId: serverVariant.id)
    ]
    configManager.store.update(ConfigUpdate.retrieved(
      makeConfig(experimentId: "experiment", variants: [localVariant, serverVariant])
    ))

    try await configManager.getAssignments()

    let events = try await tracked.events(atLeast: 1)
    #expect(events.count == 1)
    let assignment = try #require(events.first?.assignments.first)
    #expect(assignment.experimentId == "experiment")
    #expect(assignment.variant == serverVariant.toExperimentVariant())
    #expect(assignment.isSentToServer)
  }

  @Test
  func getAssignments_reportsForAConfigAppliedWhileTheRequestWasOut() async throws {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(options: SuperwallOptions(), factory: dependencyContainer)
    let storage = StorageMock()
    let tracked = TrackedAssignments()
    let configManager = makeConfigManager(
      dependencyContainer: dependencyContainer,
      network: network,
      storage: storage,
      tracked: tracked
    )

    let localVariant: VariantOption = .stub()
    let serverVariant: VariantOption = .stub()
    let newVariant: VariantOption = .stub()
    storage.overwriteAssignments([
      Assignment(
        experimentId: "old_experiment",
        variant: localVariant.toExperimentVariant(),
        isSentToServer: false
      )
    ])
    network.assignments = [
      PostbackAssignment(experimentId: "old_experiment", variantId: serverVariant.id)
    ]
    configManager.store.update(ConfigUpdate.retrieved(
      makeConfig(experimentId: "old_experiment", variants: [localVariant, serverVariant])
    ))
    // The config is refreshed while the assignments request is out, and the
    // new one has a different experiment.
    network.configReturnValue = .success(
      makeConfig(experimentId: "new_experiment", variants: [newVariant])
        .setting(\.buildId, to: "new")
    )
    network.whileGettingAssignments = { [configManager] in
      await configManager.refreshConfiguration()
    }

    try await configManager.getAssignments()
    try await Task.sleep(nanoseconds: 100_000_000)

    let events = try await tracked.events(atLeast: 1)
    let lastEvent = try #require(events.last)
    #expect(lastEvent.assignments.map { $0.experimentId } == ["new_experiment"])
    #expect(lastEvent.assignments.first?.variant == newVariant.toExperimentVariant())
  }

  @Test
  func getAssignments_tracksNothingWhenTheServerChangesNothing() async throws {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(options: SuperwallOptions(), factory: dependencyContainer)
    let storage = StorageMock()
    let tracked = TrackedAssignments()
    let configManager = makeConfigManager(
      dependencyContainer: dependencyContainer,
      network: network,
      storage: storage,
      tracked: tracked
    )

    let variant: VariantOption = .stub()
    storage.overwriteAssignments([
      Assignment(
        experimentId: "experiment",
        variant: variant.toExperimentVariant(),
        isSentToServer: true
      )
    ])
    network.assignments = [
      PostbackAssignment(experimentId: "experiment", variantId: variant.id)
    ]
    configManager.store.update(ConfigUpdate.retrieved(
      makeConfig(experimentId: "experiment", variants: [variant])
    ))

    try await configManager.getAssignments()
    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(try await tracked.events(atLeast: 0).isEmpty)
  }

  @Test
  func getAssignments_tracksThemForTheUserTheyWereReadFor() async throws {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(options: SuperwallOptions(), factory: dependencyContainer)
    let storage = StorageMock()
    let tracked = TrackedAssignments()
    let configManager = makeConfigManager(
      dependencyContainer: dependencyContainer,
      network: network,
      storage: storage,
      tracked: tracked
    )
    // Holds the first event in tracking, so the second waits behind it.
    let (firstEventReleased, releaseFirstEvent) = AsyncStream<Void>.makeStream()
    configManager.trackEvent = { event in
      if tracked.record(event) == 1 {
        for await _ in firstEventReleased {
          break
        }
      }
    }

    let localVariant: VariantOption = .stub()
    let firstServerVariant: VariantOption = .stub()
    let secondServerVariant: VariantOption = .stub()
    storage.overwriteAssignments([
      Assignment(
        experimentId: "experiment",
        variant: localVariant.toExperimentVariant(),
        isSentToServer: false
      )
    ])
    configManager.store.update(ConfigUpdate.retrieved(
      makeConfig(
        experimentId: "experiment",
        variants: [localVariant, firstServerVariant, secondServerVariant]
      )
    ))

    network.assignments = [
      PostbackAssignment(experimentId: "experiment", variantId: firstServerVariant.id)
    ]
    try await configManager.getAssignments()
    _ = try await tracked.events(atLeast: 1)

    let previousUser = dependencyContainer.makeEventIdentity()
    let previousFirstSeenDate = Date(timeIntervalSince1970: 1_700_000_000)
    storage.save(previousFirstSeenDate, forType: FirstSeenDate.self)
    network.assignments = [
      PostbackAssignment(experimentId: "experiment", variantId: secondServerVariant.id)
    ]
    try await configManager.getAssignments()

    // Another user replaces them before those assignments are tracked.
    dependencyContainer.identityManager.store.update(
      IdentityUpdate.reset(aliasId: "$SuperwallAlias:new", seed: 1)
    )
    storage.save(Date(), forType: FirstSeenDate.self)
    #expect(dependencyContainer.makeEventIdentity().aliasId != previousUser.aliasId)
    releaseFirstEvent.yield()

    let events = try await tracked.events(atLeast: 2)
    #expect(events.count == 2)
    let lastEvent = try #require(events.last)
    #expect(lastEvent.assignments.first?.variant == secondServerVariant.toExperimentVariant())
    #expect(lastEvent.identity == previousUser)
    #expect(lastEvent.firstSeenDate == previousFirstSeenDate)
  }

  // MARK: - Fetch Configuration

  @Test
  func fetchConfigurationAsyncPathSubscribedWithCache() async throws {
    // Given: User is subscribed and has cached config
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let deviceHelper = DeviceHelperMock(
      api: dependencyContainer.api,
      storage: storage,
      network: network,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer
    )

    let cachedConfig: Config = .stub()
      .setting(\.buildId, to: "cached_123")
      .setting(\.featureFlags, to: .stub())
    storage.save(cachedConfig, forType: LatestConfig.self)

    let activeEntitlements: Set<Entitlement> = [.stub()]
    storage.save(SubscriptionStatus.active(activeEntitlements), forType: SubscriptionStatusKey.self)

    let enrichment = Enrichment(
      user: JSON(["test_user_key": "test_user_value"]),
      device: JSON(["test_device_key": "test_device_value"])
    )
    storage.save(enrichment, forType: LatestEnrichment.self)

    let newConfig: Config = .stub()
      .setting(\.buildId, to: "fresh_456")
    network.configReturnValue = .success(newConfig)

    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    // When: fetchConfiguration is called
    await configManager.fetchConfiguration()

    // Then: Should immediately use cached config (async path)
    #expect(configManager.config?.buildId == "cached_123", "Should use cached config immediately")

    // And: Should use cached enrichment immediately
    #expect(deviceHelper.enrichment != nil, "Should use cached enrichment")

    // Note: We don't test the background refresh here to avoid timing issues with deallocated references
    // The background refresh is tested separately in refreshConfiguration test

    // Wait for background tasks to complete before test ends
    try await Task.sleep(nanoseconds: UInt64(0.3 * 1_000_000_000))
  }

  @Test
  func fetchConfigurationSyncPathNotSubscribed() async {
    // Given: User is not subscribed
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let deviceHelper = DeviceHelperMock(
      api: dependencyContainer.api,
      storage: storage,
      network: network,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer
    )

    storage.save(SubscriptionStatus.inactive, forType: SubscriptionStatusKey.self)

    let newConfig: Config = .stub()
      .setting(\.buildId, to: "sync_789")
    network.configReturnValue = .success(newConfig)

    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    // When: fetchConfiguration is called
    await configManager.fetchConfiguration()

    // Then: Should fetch config synchronously
    #expect(network.getConfigCalled, "Should call network to fetch config")
    #expect(configManager.config?.buildId == "sync_789", "Should use freshly fetched config")

    // Wait for background tasks to complete before test ends
    try? await Task.sleep(nanoseconds: UInt64(0.2 * 1_000_000_000))
  }

  @Test
  func fetchConfigurationSyncPathNoCachedConfig() async {
    // Given: No cached config (first launch)
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let deviceHelper = DeviceHelperMock(
      api: dependencyContainer.api,
      storage: storage,
      network: network,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer
    )

    let newConfig: Config = .stub()
      .setting(\.buildId, to: "first_launch_999")
    network.configReturnValue = .success(newConfig)

    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    // When: fetchConfiguration is called
    await configManager.fetchConfiguration()

    // Then: Should fetch config synchronously
    #expect(network.getConfigCalled, "Should call network to fetch config")
    #expect(configManager.config?.buildId == "first_launch_999", "Should use freshly fetched config")

    // Wait for background tasks to complete before test ends
    try? await Task.sleep(nanoseconds: UInt64(0.2 * 1_000_000_000))
  }

  @Test
  func fetchConfigurationSyncPathSubscribedButNoCachedConfig() async {
    // Given: User is subscribed but no cached config
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let deviceHelper = DeviceHelperMock(
      api: dependencyContainer.api,
      storage: storage,
      network: network,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer
    )

    // User is subscribed
    let activeEntitlements: Set<Entitlement> = [.stub()]
    storage.save(SubscriptionStatus.active(activeEntitlements), forType: SubscriptionStatusKey.self)

    let newConfig: Config = .stub()
      .setting(\.buildId, to: "subscribed_no_cache_789")
    network.configReturnValue = .success(newConfig)

    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    // When: fetchConfiguration is called
    await configManager.fetchConfiguration()

    // Then: Should fetch config synchronously (no cached config means sync path)
    #expect(network.getConfigCalled, "Should call network to fetch config")
    #expect(configManager.config?.buildId == "subscribed_no_cache_789", "Should use freshly fetched config")

    // Wait for background tasks to complete before test ends
    try? await Task.sleep(nanoseconds: UInt64(0.2 * 1_000_000_000))
  }

  @Test
  func fetchConfigurationSyncPathCachedConfigButNotSubscribed() async {
    // Given: Has cached config but user is not subscribed
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let deviceHelper = DeviceHelperMock(
      api: dependencyContainer.api,
      storage: storage,
      network: network,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer
    )

    // Has cached config
    let cachedConfig: Config = .stub()
      .setting(\.buildId, to: "cached_old")
      .setting(\.featureFlags, to: .stub())
    storage.save(cachedConfig, forType: LatestConfig.self)

    // But user is NOT subscribed
    storage.save(SubscriptionStatus.inactive, forType: SubscriptionStatusKey.self)

    let newConfig: Config = .stub()
      .setting(\.buildId, to: "cached_but_not_subscribed_999")
    network.configReturnValue = .success(newConfig)

    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    // When: fetchConfiguration is called
    await configManager.fetchConfiguration()

    // Then: Should fetch config synchronously (not subscribed means sync path)
    #expect(network.getConfigCalled, "Should call network to fetch config")
    #expect(configManager.config?.buildId == "cached_but_not_subscribed_999", "Should use freshly fetched config, not cached")

    // Wait for background tasks to complete before test ends
    try? await Task.sleep(nanoseconds: UInt64(0.2 * 1_000_000_000))
  }

  @Test
  func fetchConfigurationFallbackToCachedConfigOnNetworkError() async {
    // Given: Has cached config with enableConfigRefresh feature flag
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let deviceHelper = DeviceHelperMock(
      api: dependencyContainer.api,
      storage: storage,
      network: network,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer
    )

    // Has cached config with enableConfigRefresh enabled
    let cachedConfig: Config = .stub()
      .setting(\.buildId, to: "cached_fallback_123")
      .setting(\.featureFlags, to: .stub()
        .setting(\.enableConfigRefresh, to: true))
    storage.save(cachedConfig, forType: LatestConfig.self)

    // User is NOT subscribed (sync path)
    storage.save(SubscriptionStatus.inactive, forType: SubscriptionStatusKey.self)

    // Network will fail
    network.configReturnValue = .failure(NetworkError.unknown)

    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )

    // When: fetchConfiguration is called and network fails
    await configManager.fetchConfiguration()

    // Then: Should fall back to cached config
    #expect(network.getConfigCalled, "Should attempt to call network")
    #expect(configManager.config?.buildId == "cached_fallback_123", "Should fall back to cached config on network error")

    // Wait for background tasks to complete before test ends
    try? await Task.sleep(nanoseconds: UInt64(0.2 * 1_000_000_000))
  }

  // MARK: - Configs that turn test mode on

  /// A config the dashboard would send while the app's bundle ID is set wrongly.
  private func testModeConfig(buildId: String) -> Config {
    return Config.stub()
      .setting(\.buildId, to: buildId)
      .setting(\.featureFlags, to: .stub())
      .setting(\.testModeUserIds, to: [])
      .setting(\.bundleIdConfig, to: "com.some.other.bundle")
  }

  private func makeConfigManager(
    dependencyContainer: DependencyContainer,
    storage: StorageMock,
    network: NetworkMock
  ) -> (ConfigManager, DeviceHelperMock) {
    let deviceHelper = DeviceHelperMock(
      api: dependencyContainer.api,
      storage: storage,
      network: network,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer
    )
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
    return (configManager, deviceHelper)
  }

  @Test
  func fetchConfiguration_subscriberDoesNotLaunchFromASavedConfigThatTurnsTestModeOn() async throws {
    // Given: a subscriber whose previous launch saved a config that turns
    // test mode on, and a dashboard that has since been corrected.
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    storage.save(testModeConfig(buildId: "cached_123"), forType: LatestConfig.self)
    storage.save(SubscriptionStatus.active([.stub()]), forType: SubscriptionStatusKey.self)

    let newConfig: Config = .stub()
      .setting(\.buildId, to: "fresh_456")
    network.configReturnValue = .success(newConfig)

    let (configManager, deviceHelper) = makeConfigManager(
      dependencyContainer: dependencyContainer,
      storage: storage,
      network: network
    )

    // When
    await configManager.fetchConfiguration()

    // Then: the saved config is thrown away and the launch waits for a fresh one.
    #expect(network.getConfigCalled, "Should fetch a fresh config instead of using the saved one")
    #expect(configManager.config?.buildId == "fresh_456")
    #expect(storage.get(LatestConfig.self)?.buildId == "fresh_456")
    #expect(dependencyContainer.testModeManager.isTestMode == false)

    _ = deviceHelper
    try await Task.sleep(nanoseconds: UInt64(0.3 * 1_000_000_000))
  }

  @Test
  func fetchConfiguration_doesNotSaveAConfigThatTurnsTestModeOn() async throws {
    // Given: an ordinary saved config, and a dashboard that now sends one
    // that turns test mode on.
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let cachedConfig: Config = .stub()
      .setting(\.buildId, to: "cached_123")
      .setting(\.featureFlags, to: .stub())
    storage.save(cachedConfig, forType: LatestConfig.self)
    storage.save(SubscriptionStatus.inactive, forType: SubscriptionStatusKey.self)
    network.configReturnValue = .success(testModeConfig(buildId: "testmode_789"))

    let (configManager, deviceHelper) = makeConfigManager(
      dependencyContainer: dependencyContainer,
      storage: storage,
      network: network
    )

    // When
    await configManager.fetchConfiguration()

    // Then: test mode is on for this launch, and the next launch has no saved
    // config to start from, so it fetches one.
    #expect(dependencyContainer.testModeManager.isTestMode == true)
    #expect(configManager.config?.buildId == "testmode_789")
    #expect(storage.get(LatestConfig.self) == nil)

    _ = deviceHelper
    try await Task.sleep(nanoseconds: UInt64(0.3 * 1_000_000_000))
  }

  @Test
  func fetchConfiguration_savesAnOrdinaryConfig() async throws {
    let storage = StorageMock()
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    storage.save(SubscriptionStatus.inactive, forType: SubscriptionStatusKey.self)
    let newConfig: Config = .stub()
      .setting(\.buildId, to: "fresh_456")
    network.configReturnValue = .success(newConfig)

    let (configManager, deviceHelper) = makeConfigManager(
      dependencyContainer: dependencyContainer,
      storage: storage,
      network: network
    )

    await configManager.fetchConfiguration()

    #expect(storage.get(LatestConfig.self)?.buildId == "fresh_456")

    _ = deviceHelper
    try await Task.sleep(nanoseconds: UInt64(0.3 * 1_000_000_000))
  }
}

/// Holds each assignment confirmation until the test answers it.
private final class HeldConfirmationNetwork: Network {
  private let lock = NSLock()
  private var pending: [CheckedContinuation<Bool, Never>] = []
  private var finished = 0

  override func confirmAssignment(_ assignment: Assignment) async -> Assignment {
    let succeeds = await withCheckedContinuation { continuation in
      lock.withLock { pending.append(continuation) }
    }
    if succeeds {
      assignment.markAsSent()
    }
    // `postbackAssignment` saves the answer right after this returns.
    defer { lock.withLock { finished += 1 } }
    return assignment
  }

  func waitForConfirmation() async {
    while lock.withLock({ pending.isEmpty }) {
      await Task.yield()
    }
  }

  /// Answers every confirmation waiting, then waits for their answers to be saved.
  func answer(succeeds: Bool) async {
    let (due, target) = lock.withLock {
      let due = pending
      pending = []
      return (due, finished + due.count)
    }
    for continuation in due {
      continuation.resume(returning: succeeds)
    }
    while lock.withLock({ finished < target }) {
      await Task.yield()
    }
    // The save follows the return in the same task.
    try? await Task.sleep(nanoseconds: 50_000_000)
  }
}
