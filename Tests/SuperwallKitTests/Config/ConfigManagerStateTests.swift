//
//  ConfigManagerStateTests.swift
//  SuperwallKit
//
//  Created by Superwall on 03/11/2026.
//
// swiftlint:disable all

import Combine
import Foundation
import Testing
@testable import SuperwallKit

@Suite("ConfigUpdate reducers")
struct ConfigUpdateTests {
  @Test("retrying sets the state and the retry count")
  func retrying() {
    let state = ConfigUpdate.retrying(attempt: 2).reduce(ConfigManagerState())
    #expect(state.configState == .retrying)
    #expect(state.retryCount == 2)
  }

  @Test("retryCount changes only the count")
  func retryCount() {
    var start = ConfigManagerState()
    start.configState = .retrieved(.stub())
    let state = ConfigUpdate.retryCount(3).reduce(start)
    #expect(state.retryCount == 3)
    #expect(state.config != nil)
  }

  @Test("retrieved sets the config")
  func retrieved() {
    let config = Config.stub().setting(\.buildId, to: "build")
    let state = ConfigUpdate.retrieved(config).reduce(ConfigManagerState())
    #expect(state.config?.buildId == "build")
  }

  @Test("failed records the error and drops the config")
  func failed() {
    var start = ConfigManagerState()
    start.configState = .retrieved(.stub())
    let state = ConfigUpdate.failed(TestError("boom")).reduce(start)
    #expect(state.configState == .failed(TestError("any")))
    #expect(state.config == nil)
    #expect((state.configState.failure as? TestError)?.message == "boom")
  }

  @Test("triggers and the purchases load leave the config state alone")
  func sideFields() {
    var start = ConfigManagerState()
    start.configState = .retrieving
    let trigger = Trigger.stub().setting(\.placementName, to: "placement")
    let withTriggers = ConfigUpdate.triggers(["placement": trigger]).reduce(start)
    #expect(withTriggers.triggersByPlacementName["placement"]?.placementName == "placement")
    #expect(withTriggers.configState == .retrieving)

    let load = Task<Void, Never> {}
    let withLoad = ConfigUpdate.initialPurchasesLoad(load).reduce(start)
    #expect(withLoad.initialPurchasesLoad != nil)
    #expect(withLoad.configState == .retrieving)
  }

  @Test("retrievingAfterFailure moves only a failed state back to retrieving")
  func retrievingAfterFailure() {
    var failed = ConfigManagerState()
    failed.configState = .failed(TestError("offline"))
    failed.retryCount = 4
    let retried = ConfigUpdate.retrievingAfterFailure.reduce(failed)
    #expect(retried.configState == .retrieving)
    #expect(retried.retryCount == 0)
    #expect(retried.publications == failed.publications + 1)
    #expect((retried.failureBeingRetried as? TestError)?.message == "offline")

    var retrieved = ConfigManagerState()
    retrieved.configState = .retrieved(.stub())
    let unchanged = ConfigUpdate.retrievingAfterFailure.reduce(retrieved)
    #expect(unchanged.config != nil)
    #expect(unchanged.publications == retrieved.publications)
    #expect(unchanged.failureBeingRetried == nil)
  }

  @Test("The failure being retried is forgotten once the fetch ends")
  func failureBeingRetriedEndsWithTheFetch() {
    var failed = ConfigManagerState()
    failed.configState = .failed(TestError("offline"))
    let retried = ConfigUpdate.retrievingAfterFailure.reduce(failed)

    #expect(ConfigUpdate.retrying(attempt: 1).reduce(retried).failureBeingRetried != nil)
    #expect(ConfigUpdate.retrieved(.stub()).reduce(retried).failureBeingRetried == nil)
    #expect(ConfigUpdate.failed(TestError("still offline")).reduce(retried).failureBeingRetried == nil)
  }

  @Test("Only config state updates count as publications")
  func publications() {
    let start = ConfigManagerState()
    #expect(ConfigUpdate.retryCount(1).reduce(start).publications == 0)
    #expect(ConfigUpdate.triggers([:]).reduce(start).publications == 0)
    #expect(ConfigUpdate.initialPurchasesLoad(Task {}).reduce(start).publications == 0)
    #expect(ConfigUpdate.retrying(attempt: 1).reduce(start).publications == 1)
    #expect(ConfigUpdate.retrieved(.stub()).reduce(start).publications == 1)
    #expect(ConfigUpdate.failed(TestError("e")).reduce(start).publications == 1)
  }
}

@Suite("ConfigManager store")
struct ConfigManagerStoreTests {
  /// The container owns what the config manager holds unowned references to,
  /// so tests keep it alive until they finish.
  private func makeConfigManager() -> (ConfigManager, NetworkMock, DependencyContainer) {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: dependencyContainer.storeKitManager,
      storage: StorageMock(),
      network: network,
      paywallManager: dependencyContainer.paywallManager,
      deviceHelper: dependencyContainer.deviceHelper,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      factory: dependencyContainer
    )
    return (configManager, network, dependencyContainer)
  }

  @Test("configState mirrors every config state change, in order")
  func configStateMirrorsTheStore() {
    let (configManager, _, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    var received: [ConfigState] = []
    let cancellable = configManager.configState.sink(
      receiveCompletion: { _ in },
      receiveValue: { received.append($0) }
    )
    defer { cancellable.cancel() }

    let config = Config.stub().setting(\.buildId, to: "build")
    configManager.store.update(ConfigUpdate.retrying(attempt: 1))
    configManager.store.update(ConfigUpdate.triggers([:]))
    configManager.store.update(ConfigUpdate.retrieved(config))

    #expect(received == [.retrieving, .retrying, .retrieved(config)])
    #expect(configManager.config?.buildId == "build")
    #expect(configManager.configRetryCount == 1)
  }

  @Test("Waiting for a config throws the error of a failed fetch")
  func failureThrowsToWaiters() async {
    let (configManager, _, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    configManager.store.update(ConfigUpdate.failed(TestError("offline")))

    await #expect(throws: TestError.self) {
      _ = try await configManager.configOrThrow()
    }
  }

  @Test("An update that leaves the config state as it was is still published")
  func republishesUnchangedState() {
    let (configManager, _, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    var received: [ConfigState] = []
    let cancellable = configManager.configState.sink(
      receiveCompletion: { _ in },
      receiveValue: { received.append($0) }
    )
    defer { cancellable.cancel() }

    let config = Config.stub()
    configManager.store.update(ConfigUpdate.retrieved(config))
    configManager.store.update(ConfigUpdate.retrieved(config))

    #expect(received == [.retrieving, .retrieved(config), .retrieved(config)])
  }

  @Test("A failure is sent without completing configState, so a later config is sent too")
  func setFailedDoesNotComplete() {
    let (configManager, _, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    var received: [ConfigState] = []
    var completion: Subscribers.Completion<Error>?
    let cancellable = configManager.configState.sink(
      receiveCompletion: { completion = $0 },
      receiveValue: { received.append($0) }
    )
    defer { cancellable.cancel() }

    let config = Config.stub()
    configManager.store.update(ConfigUpdate.failed(TestError("offline")))
    configManager.store.update(ConfigUpdate.retrievingAfterFailure)
    configManager.store.update(ConfigUpdate.retrieved(config))

    #expect(received == [.retrieving, .failed(TestError("offline")), .retrieving, .retrieved(config)])
    #expect(completion == nil)
  }

  @available(iOS 16.0, macOS 13.0, watchOS 9.0, *)
  @Test(
    "A failed fetch is fetched again by fetchConfigurationIfFailed, and only then",
    .timeLimit(.minutes(1))
  )
  func fetchConfigurationIfFailed() async {
    let container = DependencyContainer()
    defer { withExtendedLifetime(container) {} }
    let storage = StorageMock()
    let network = NetworkMock(options: SuperwallOptions(), factory: container)
    let deviceHelper = DeviceHelperMock(
      api: container.api,
      storage: storage,
      network: network,
      entitlementsInfo: container.entitlementsInfo,
      receiptManager: container.receiptManager,
      factory: container
    )
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: container.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: container.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: container.entitlementsInfo,
      webEntitlementRedeemer: container.webEntitlementRedeemer,
      factory: container
    )
    let lock = NSLock()
    var calls = 0
    var failures: [Bool] = [true, false]
    network.getConfigHandler = {
      let shouldFail = lock.withLock { () -> Bool in
        calls += 1
        return failures.removeFirst()
      }
      if shouldFail {
        throw TestError("offline")
      }
      return Config.stub().setting(\.buildId, to: "recovered")
    }

    await configManager.fetchConfiguration()
    #expect(configManager.store.state.configState.failure != nil)
    // Nothing fetches again on its own.
    await configManager.configTaskCoordinator.flush()
    #expect(lock.withLock { calls } == 1)

    #expect(configManager.fetchConfigurationIfFailed())
    // Waiters see the new fetch straight away, not the failure.
    #expect(configManager.store.state.configState.failure == nil)
    #expect(!configManager.fetchConfigurationIfFailed())

    let config = try? await configManager.configOrThrow()
    #expect(config?.buildId == "recovered")
    #expect(lock.withLock { calls } == 2)
    #expect(!configManager.fetchConfigurationIfFailed())
  }

  @available(iOS 16.0, macOS 13.0, watchOS 9.0, tvOS 16.0, *)
  @Test(
    "A refresh the app asks for fetches a config that failed to load, and the SDK's own doesn't",
    .timeLimit(.minutes(1)),
    arguments: [false, true]
  )
  func userInitiatedRefreshFetchesAFailedConfig(isAlreadyBeingFetchedAgain: Bool) async {
    let container = DependencyContainer()
    defer { withExtendedLifetime(container) {} }
    let storage = StorageMock()
    let network = NetworkMock(options: SuperwallOptions(), factory: container)
    let deviceHelper = DeviceHelperMock(
      api: container.api,
      storage: storage,
      network: network,
      entitlementsInfo: container.entitlementsInfo,
      receiptManager: container.receiptManager,
      factory: container
    )
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: container.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: container.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: container.entitlementsInfo,
      webEntitlementRedeemer: container.webEntitlementRedeemer,
      factory: container
    )
    let lock = NSLock()
    var calls = 0
    network.getConfigHandler = {
      lock.withLock { calls += 1 }
      return Config.stub().setting(\.buildId, to: "recovered")
    }
    configManager.store.update(ConfigUpdate.failed(TestError("offline")))

    await configManager.refreshConfiguration()
    await configManager.configTaskCoordinator.flush()
    #expect(lock.withLock { calls } == 0)
    #expect(configManager.config == nil)

    if isAlreadyBeingFetchedAgain {
      // As when the app became active just before.
      #expect(configManager.fetchConfigurationIfFailed())
    }
    // The config is there by the time the refresh returns.
    await configManager.refreshConfiguration(isUserInitiated: true)
    #expect(configManager.config?.buildId == "recovered")
    #expect(lock.withLock { calls } == 1)
  }

  @Test("A received failure only counts while the store still holds a failure")
  func isCurrentFailure() {
    let (configManager, _, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    let failure = ConfigState.failed(TestError("offline"))

    configManager.store.update(ConfigUpdate.failed(TestError("offline")))
    #expect(configManager.isCurrentFailure(failure))
    #expect(!configManager.isCurrentFailure(.retrieving))

    // Another fetch has started, so a failure still being delivered is stale.
    configManager.store.update(ConfigUpdate.retrievingAfterFailure)
    #expect(!configManager.isCurrentFailure(failure))
  }

  @available(iOS 16.0, macOS 13.0, watchOS 9.0, *)
  @Test(
    "A fetch after a failure makes one attempt, so a caller waiting on it isn't held up by retries",
    .timeLimit(.minutes(1))
  )
  func recoveryFetchMakesOneAttempt() async {
    let (configManager, network, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    network.configReturnValue = .failure(TestError("offline"))
    configManager.store.update(ConfigUpdate.failed(TestError("offline")))

    #expect(configManager.fetchConfigurationIfFailed())
    await #expect(throws: TestError.self) {
      _ = try await configManager.configOrThrow()
    }
    #expect(network.getConfigMaxRetries == [0])
  }

  @available(iOS 16.0, macOS 13.0, watchOS 9.0, *)
  @Test(
    "A recovery fetch isn't failed by the earlier failure still being delivered",
    .timeLimit(.minutes(1))
  )
  func recoveryIgnoresFailureStillBeingDelivered() async throws {
    let container = DependencyContainer()
    defer { withExtendedLifetime(container) {} }
    let storage = StorageMock()
    let network = NetworkMock(options: SuperwallOptions(), factory: container)
    let deviceHelper = DeviceHelperMock(
      api: container.api,
      storage: storage,
      network: network,
      entitlementsInfo: container.entitlementsInfo,
      receiptManager: container.receiptManager,
      factory: container
    )
    let configManager = ConfigManager(
      options: SuperwallOptions(),
      storeKitManager: container.storeKitManager,
      storage: storage,
      network: network,
      paywallManager: container.paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: container.entitlementsInfo,
      webEntitlementRedeemer: container.webEntitlementRedeemer,
      factory: container
    )
    network.getConfigHandler = {
      Config.stub().setting(\.buildId, to: "recovered")
    }

    // A subscriber holds up the delivery of the first failure, on another thread.
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let holdLock = NSLock()
    var didHold = false
    let holder = configManager.configState.sink(
      receiveCompletion: { _ in },
      receiveValue: { state in
        guard state.failure != nil else {
          return
        }
        let shouldHold = holdLock.withLock { () -> Bool in
          defer { didHold = true }
          return !didHold
        }
        guard shouldHold else {
          return
        }
        entered.signal()
        release.wait()
      }
    )
    defer { holder.cancel() }
    Thread {
      configManager.store.update(ConfigUpdate.failed(TestError("offline")))
    }.start()
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        entered.wait()
        continuation.resume()
      }
    }

    // The recovery starts while the failure is being delivered, so its
    // `.retrieving` is queued behind it and subscribers still see the failure.
    #expect(configManager.fetchConfigurationIfFailed())
    #expect(configManager.store.state.configState.failure == nil)
    #expect(configManager.configState.value.failure != nil)

    let waiter = Task {
      try await configManager.configOrThrow()
    }
    // Lets the waiter subscribe and receive the failure before it's released.
    try await Task.sleep(nanoseconds: 300_000_000)
    release.signal()

    let config = try await waiter.value
    #expect(config.buildId == "recovered")
  }

  @Test("configurationStatus becomes failed when the config can't be fetched")
  func configurationStatusFails() async {
    let dependencyContainer = DependencyContainer()
    let superwall = Superwall(dependencyContainer: dependencyContainer)
    superwall.listenToConfig()
    #expect(superwall.configurationStatus == .pending)

    dependencyContainer.configManager.store.update(ConfigUpdate.failed(TestError("offline")))

    // The status is set on the main queue.
    for _ in 0..<200 where superwall.configurationStatus != .failed {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(superwall.configurationStatus == .failed)
  }

  @Test("Updates from many threads are sent in the order they were applied")
  func concurrentUpdatesArePublishedInOrder() async {
    let (configManager, _, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    let lock = NSLock()
    var received: [String] = []
    let cancellable = configManager.configState.sink(
      receiveCompletion: { _ in },
      receiveValue: { state in
        lock.lock()
        received.append(state.getConfig()?.buildId ?? "none")
        lock.unlock()
      }
    )
    defer { cancellable.cancel() }

    let configs = (0..<200).map { Config.stub().setting(\.buildId, to: "\($0)") }
    await withTaskGroup(of: Void.self) { group in
      for config in configs {
        group.addTask {
          configManager.store.update(ConfigUpdate.retrieved(config))
        }
      }
    }

    let sent = lock.withLock { received }
    // Every update was sent once, and the last one sent is the store's state.
    #expect(sent.count == configs.count + 1)
    #expect(Set(sent.dropFirst()).count == configs.count)
    #expect(sent.last == configManager.config?.buildId)
    #expect(configManager.configState.value == configManager.store.state.configState)
  }

  @Test("A subscriber that takes a lock can't deadlock with a thread holding it that reads the config")
  func publishingDoesNotHoldTheStoreLock() {
    // As with the MMP manager: its subscriber takes its lock, and it reads
    // `config` while holding that lock.
    let (configManager, _, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    let otherLock = NSLock()
    let subscriberWaiting = DispatchSemaphore(value: 0)
    let cancellable = configManager.configState
      .dropFirst()
      .sink(
        receiveCompletion: { _ in },
        receiveValue: { _ in
          subscriberWaiting.signal()
          otherLock.lock()
          otherLock.unlock()
        }
      )
    defer { cancellable.cancel() }

    otherLock.lock()
    let updated = DispatchSemaphore(value: 0)
    let config = Config.stub().setting(\.buildId, to: "build")
    Thread {
      configManager.store.update(ConfigUpdate.retrieved(config))
      updated.signal()
    }
    .start()
    subscriberWaiting.wait()

    // The publishing thread waits for `otherLock` in the subscriber. If it
    // still held the store's lock, this read would never return.
    let read = DispatchSemaphore(value: 0)
    var buildId: String?
    Thread {
      buildId = configManager.config?.buildId
      read.signal()
    }
    .start()
    let didRead = read.wait(timeout: .now() + 2) == .success
    otherLock.unlock()

    #expect(didRead)
    #expect(buildId == "build")
    #expect(updated.wait(timeout: .now() + 2) == .success)
  }

  @Test("Refreshing without a config does nothing")
  func refreshWithoutConfig() async {
    let (configManager, network, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    await configManager.refreshConfiguration(isUserInitiated: true)
    #expect(network.getConfigCalled == false)
  }

  @Test("Refreshes called together run one after the other")
  func refreshesAreSerialized() async {
    let (configManager, network, container) = makeConfigManager()
    defer { withExtendedLifetime(container) {} }
    configManager.store.update(ConfigUpdate.retrieved(.stub().setting(\.buildId, to: "old")))

    // The first request is held open until the test releases it. If the
    // refreshes overlapped, the second request would start meanwhile.
    let firstResponse = ResponseGate()
    let requests = RequestCounter()
    network.getConfigHandler = {
      switch requests.next() {
      case 1:
        await firstResponse.wait()
        return .stub().setting(\.buildId, to: "first")
      default:
        return .stub().setting(\.buildId, to: "second")
      }
    }
    let published = PublishedBuildIds()
    let cancellable = configManager.configState.sink(
      receiveCompletion: { _ in },
      receiveValue: { published.append($0.getConfig()?.buildId ?? "none") }
    )
    defer { cancellable.cancel() }

    async let first: Void = configManager.refreshConfiguration(isUserInitiated: true)
    async let second: Void = configManager.refreshConfiguration(isUserInitiated: true)

    for _ in 0..<1_000 where requests.count == 0 {
      try? await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(requests.count == 1)
    // Give an overlapping second refresh every chance to start.
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(requests.count == 1)
    #expect(configManager.config?.buildId == "old")

    await firstResponse.open()
    _ = await (first, second)

    #expect(requests.count == 2)
    // Each refresh's config is published in turn, the first's before the
    // second's.
    let inOrder = published.values.reduce(into: [String]()) { result, value in
      if result.last != value {
        result.append(value)
      }
    }
    #expect(inOrder == ["old", "first", "second"])
    #expect(configManager.config?.buildId == "second")
  }
}

/// Holds a request open until it's opened.
actor ResponseGate {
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
    let waiters = self.waiters
    self.waiters = []
    for waiter in waiters {
      waiter.resume()
    }
  }
}

/// Counts requests across threads.
final class RequestCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var _count = 0

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return _count
  }

  /// Counts a request and returns its number, from 1.
  func next() -> Int {
    lock.lock()
    defer { lock.unlock() }
    _count += 1
    return _count
  }
}

/// The build ids `configState` sent, from any thread.
private final class PublishedBuildIds: @unchecked Sendable {
  private let lock = NSLock()
  private var _values: [String] = []

  var values: [String] {
    lock.lock()
    defer { lock.unlock() }
    return _values
  }

  func append(_ value: String) {
    lock.lock()
    _values.append(value)
    lock.unlock()
  }
}
