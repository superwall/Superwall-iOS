//
//  NotificationTokenManagerTests.swift
//  SuperwallKit
//
//  Created by Brian Anglin on 27/10/2026.
//
// swiftlint:disable all

import Testing
import Foundation
import UserNotifications
import Combine
@testable import SuperwallKit

/// Controls everything `NotificationTokenManager` reads, and records what it tracks.
private final class Harness: @unchecked Sendable {
  private let lock = NSLock()

  var hasConfig = true
  var featureEnabled = true
  var trackingAllowed = true
  var identity = NotificationTokenManager.Identity(aliasId: "$SuperwallAlias:1", appUserId: nil)
  var settings = NotificationSettingsSnapshot(
    authorizationStatus: .authorized,
    alertSetting: .enabled,
    badgeSetting: .enabled,
    soundSetting: .enabled
  )
  var now = Date(timeIntervalSince1970: 1_800_000_000)
  var settingsReads = 0
  /// Whether the queue accepts the events it's given.
  var isQueueAccepting = true
  /// Whether queued events reach Superwall straight away. When `false`, they
  /// wait in `pendingDeliveries` without their upload having started.
  var deliversImmediately = true
  var pendingDeliveries: [PlacementsQueue.DeliveryHandler] = []
  var deviceId = "device-1"

  /// Uploads the oldest waiting event, which ends as `result`.
  func uploadNext(_ result: EventUploadResult) {
    let handler = pendingDeliveries.removeFirst()
    handler(.started)
    handler(.finished(result))
  }

  /// Drops the oldest waiting event from the queue before it's uploaded.
  func dropNext() {
    pendingDeliveries.removeFirst()(.finished(.failed))
  }

  private var _tracked: [Trackable] = []
  var tracked: [Trackable] {
    lock.withLock { _tracked }
  }
  func recordForTest(_ event: Trackable) {
    lock.withLock { _tracked.append(event) }
  }
  var tokenEvents: [PrivateSuperwallEvent.NotificationToken] {
    tracked.compactMap { $0 as? PrivateSuperwallEvent.NotificationToken }
  }
  var opens: [PrivateSuperwallEvent.NotificationOpen] {
    tracked.compactMap { $0 as? PrivateSuperwallEvent.NotificationOpen }
  }

  let storage: StorageMock

  init(storage: StorageMock = StorageMock(cache: CacheMock())) {
    self.storage = storage
  }

  func makeManager(storage: StorageMock? = nil) -> NotificationTokenManager {
    return NotificationTokenManager(
      storage: storage ?? self.storage,
      notificationSettings: { [unowned self] in
        self.settingsReads += 1
        return self.settings
      },
      hasConfig: { [unowned self] in self.hasConfig },
      isFeatureEnabled: { [unowned self] in self.featureEnabled },
      isTrackingAllowed: { [unowned self] in self.trackingAllowed },
      identity: { [unowned self] in self.identity },
      deviceId: { [unowned self] in self.deviceId },
      track: { [unowned self] event, onDelivery in
        self.lock.withLock { self._tracked.append(event) }
        if !self.isQueueAccepting {
          return false
        }
        if self.deliversImmediately {
          onDelivery(.started)
          onDelivery(.finished(.delivered))
        } else {
          self.pendingDeliveries.append(onDelivery)
        }
        return true
      },
      apnsEnvironment: { .sandbox },
      apnsTopic: "com.example.app",
      appVersion: "2.3.4",
      sdkVersion: "4.18.3",
      now: { [unowned self] in self.now }
    )
  }
}

private let token = Data([0xde, 0xad, 0xbe, 0xef, 0x00, 0x01])

@Suite(.serialized)
struct NotificationTokenManagerTests {
  @Test func sendsTokenWithExactParameters() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.count == 1)
    let event = harness.tokenEvents[0]
    #expect(event.rawName == "notification_token")
    #expect(event.canImplicitlyTriggerPaywall == false)

    let params = event.audienceFilterParams
    #expect(Set(params.keys) == [
      "channel", "address", "apnsEnvironment", "apnsTopic", "authorizationOptions",
      "permissionStatus", "enabled", "appVersion", "sdkVersion"
    ])
    #expect(params["channel"] as? String == "apns")
    #expect(params["address"] as? String == "deadbeef0001")
    #expect(params["apnsEnvironment"] as? String == "SANDBOX")
    #expect(params["apnsTopic"] as? String == "com.example.app")
    #expect(params["authorizationOptions"] as? Int == 7)
    #expect(params["permissionStatus"] as? String == "AUTHORIZED")
    #expect(params["enabled"] as? Bool == true)
    #expect(params["appVersion"] as? String == "2.3.4")
    #expect(params["sdkVersion"] as? String == "4.18.3")
  }

  @Test func withoutToken_sendsNothingAndDoesNotReadSettings() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.refresh()
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tracked.isEmpty)
    #expect(harness.settingsReads == 0)
  }

  // MARK: - Dedup and heartbeat

  @Test func unchangedState_isNotResentWithinADay() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()

    harness.now = harness.now.addingTimeInterval(23 * 60 * 60)
    manager.refresh()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.count == 1)
  }

  @Test func unchangedState_isResentAfterADay() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()

    harness.now = harness.now.addingTimeInterval(24 * 60 * 60)
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)

    // The heartbeat restarts the clock.
    harness.now = harness.now.addingTimeInterval(60 * 60)
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)
  }

  @Test func heartbeatSurvivesRelaunch() async {
    let harness = Harness()
    let first = harness.makeManager()
    first.setPushToken(token)
    await first.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)

    // A new launch with the same storage and nothing changed.
    harness.now = harness.now.addingTimeInterval(60)
    let relaunched = harness.makeManager()
    relaunched.refresh()
    await relaunched.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)
  }

  @Test func tokenChange_isSent() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.setPushToken(token)
    manager.setPushToken(Data([0x01, 0x02]))
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.address } == ["deadbeef0001", "0102"])
  }

  @Test func authorizationChange_isSent() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()

    harness.settings = NotificationSettingsSnapshot(authorizationStatus: .denied)
    manager.refresh()
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.count == 2)
    #expect(harness.tokenEvents[1].payload.permissionStatus == .denied)
    #expect(harness.tokenEvents[1].payload.authorizationOptions == 0)
  }

  @Test func identify_isSent() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()

    harness.identity = .init(aliasId: "$SuperwallAlias:1", appUserId: "user_1")
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)

    // Same user again: nothing new.
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)
  }

  @Test func reset_isSent() async {
    let harness = Harness()
    harness.identity = .init(aliasId: "$SuperwallAlias:1", appUserId: "user_1")
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // `reset()` drops the user id and generates a new alias.
    harness.identity = .init(aliasId: "$SuperwallAlias:2", appUserId: nil)
    manager.refresh()
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.count == 2)
  }

  @Test func optOutAndOptIn_areSent() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.setPushToken(token)
    manager.setEnabled(false)
    manager.setEnabled(false)
    manager.setEnabled(true)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false, true])
  }

  @Test func optOut_persistsAcrossLaunches() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    let relaunched = harness.makeManager()
    harness.now = harness.now.addingTimeInterval(25 * 60 * 60)
    relaunched.refresh()
    await relaunched.waitUntilIdle()

    #expect(harness.storage.get(NotificationTokenStateStorage.self)?.enabled == false)
    #expect(harness.tokenEvents.last?.payload.enabled == false)
  }

  @Test func optOutBeforeToken_appliesToFirstSend() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.setEnabled(false)
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [false])
  }

  // MARK: - Feature flag

  @Test func flagOff_cachesStateAndSendsNothing() async {
    let harness = Harness()
    harness.featureEnabled = false
    let manager = harness.makeManager()

    manager.setPushToken(token)
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tracked.isEmpty)
    #expect(harness.storage.get(NotificationTokenLastSentStorage.self) == nil)
    let state = harness.storage.get(NotificationTokenStateStorage.self)
    #expect(state?.address == "deadbeef0001")
    #expect(state?.enabled == false)
    #expect(state?.apnsEnvironment == .sandbox)
    #expect(state?.apnsTopic == "com.example.app")
    #expect(state?.authorizationOptions == 7)
    #expect(state?.permissionStatus == .authorized)
  }

  @Test func flagTurningOn_flushesCachedStateOnce() async {
    let harness = Harness()
    harness.featureEnabled = false
    let flagOff = harness.makeManager()
    flagOff.setPushToken(token)
    await flagOff.waitUntilIdle()
    #expect(harness.tracked.isEmpty)

    // Next launch: config arrives with the flag on, and the app doesn't pass
    // the token in again.
    harness.featureEnabled = true
    let manager = harness.makeManager()
    manager.refresh()
    manager.refresh()
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.count == 1)
    #expect(harness.tokenEvents.first?.payload.address == "deadbeef0001")
  }

  @Test func flagTurningOn_viaConfig_triggersSend() async throws {
    let harness = Harness()
    harness.featureEnabled = false
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    let configState = CurrentValueSubject<ConfigState, Error>(.retrieving)
    let identity = PassthroughSubject<Bool, Error>()
    manager.listen(
      configState: configState,
      hasIdentity: identity.eraseToAnyPublisher(),
      notificationCenter: NotificationCenter()
    )

    var config = Config.stub()
    config.featureFlags.userNotifications = true
    harness.featureEnabled = true
    configState.send(.retrieved(config))

    // The sink queues the refresh as the value is sent.
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)
  }

  @Test func trackingNotAllowed_sendsWhenAllowedAgain() async {
    let harness = Harness()
    harness.trackingAllowed = false
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()
    #expect(harness.tracked.isEmpty)

    harness.trackingAllowed = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)
  }

  @Test func eventDroppedByQueue_isNotMarkedAsSent() async {
    let harness = Harness()
    // The options allow tracking but the queue hasn't heard yet, so it drops it.
    harness.isQueueAccepting = false
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)
    #expect(harness.storage.get(NotificationTokenLastSentStorage.self) == nil)

    harness.isQueueAccepting = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)
    #expect(harness.storage.get(NotificationTokenLastSentStorage.self) != nil)
  }

  @Test func failedDelivery_isResent() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()

    manager.setEnabled(false)
    manager.setPushToken(token)
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)

    // Still on its way, so it isn't queued again.
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)

    // The upload fails, or the queue is emptied by a tracking change.
    harness.dropNext()
    #expect(harness.storage.get(NotificationTokenLastSentStorage.self) == nil)

    harness.deliversImmediately = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.map { $0.payload.enabled } == [false, false])
    #expect(harness.storage.get(NotificationTokenLastSentStorage.self) != nil)
  }

  @Test func optOutInOut_whileUndelivered_endsOptedOut() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()

    manager.setPushToken(token)
    manager.setEnabled(false)
    manager.setEnabled(true)
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false, true, false])

    // They land in order; only the last one is recorded as sent.
    while !harness.pendingDeliveries.isEmpty {
      harness.uploadNext(.delivered)
    }
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 4)
  }

  @Test func revertingToTheSentState_whileAnotherIsUndelivered_isSent() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // Opting out is on its way when the app opts back in.
    harness.deliversImmediately = false
    manager.setEnabled(false)
    manager.setEnabled(true)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false, true])
  }

  @Test func repeatedState_onlyTheLatestDeliveryCounts() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()

    manager.setPushToken(token)
    await manager.waitUntilIdle()
    harness.uploadNext(.delivered)

    // Opt out, in and out again; the first opt-out lands but the last one's
    // upload fails.
    manager.setEnabled(false)
    manager.setEnabled(true)
    manager.setEnabled(false)
    await manager.waitUntilIdle()
    harness.uploadNext(.delivered)
    harness.uploadNext(.delivered)
    harness.uploadNext(.failed)
    #expect(harness.storage.get(NotificationTokenLastSentStorage.self) == nil)

    harness.deliversImmediately = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.last?.payload.enabled == false)
    #expect(harness.tokenEvents.count == 5)
  }

  @Test func failedReversion_isResent() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    // Opt in lands, then the opt-out back to the sent state fails.
    harness.deliversImmediately = false
    manager.setEnabled(true)
    manager.setEnabled(false)
    await manager.waitUntilIdle()
    harness.uploadNext(.delivered)
    harness.uploadNext(.failed)

    harness.deliversImmediately = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false, true, false, false])
  }

  @Test func undeliveredEvent_isResentAfterRelaunch() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // The app quits before the queue is flushed.
    harness.deliversImmediately = true
    let relaunched = harness.makeManager()
    relaunched.refresh()
    await relaunched.waitUntilIdle()

    #expect(harness.tokenEvents.count == 2)
  }

  // MARK: - Tracking off

  @Test func optOut_whileTrackingIsOff_isSentIfSuperwallHasTheToken() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    harness.trackingAllowed = false
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false])
    #expect(harness.tokenEvents.last?.isSentWhenTrackingIsOff == true)

    // Superwall has the opt-out now, so nothing more is sent with tracking off.
    harness.now = harness.now.addingTimeInterval(25 * 60 * 60)
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)
  }

  @Test func optOut_whileTrackingIsOff_isNotSentIfSuperwallNeverHadTheToken() async {
    let harness = Harness()
    harness.trackingAllowed = false
    let manager = harness.makeManager()

    manager.setPushToken(token)
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tracked.isEmpty)
  }

  @Test func optOut_withATokenSuperwallNeverHad_isNotMarkedToSendWithTrackingOff() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()

    // Queued while tracking is on. If tracking is turned off before it's
    // uploaded, the queue has to drop it: the token would be new to Superwall.
    manager.setEnabled(false)
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [false])
    #expect(harness.tokenEvents.first?.isSentWhenTrackingIsOff == false)
  }

  @Test func optOut_queuedWithTrackingOn_isReplacedIfTrackingIsTurnedOffFirst() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // The user turns notifications off in Settings and the app opts out. With
    // tracking on, the opt-out carries the new permission.
    harness.deliversImmediately = false
    harness.settings = NotificationSettingsSnapshot(authorizationStatus: .denied)
    manager.setEnabled(false)
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.last?.payload.permissionStatus == .denied)
    #expect(harness.tokenEvents.last?.isSentWhenTrackingIsOff == false)

    // Tracking is turned off before it's uploaded: the queue drops it, and
    // the refresh that follows sends one that says nothing but the opt-out.
    harness.trackingAllowed = false
    harness.dropNext()
    harness.deliversImmediately = true
    manager.refresh()
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false, false])
    #expect(harness.tokenEvents.last?.payload.permissionStatus == .authorized)
    #expect(harness.tokenEvents.last?.isSentWhenTrackingIsOff == true)
  }

  @Test func optOut_whileTrackingIsOff_carriesWhatTheOptInDid() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()
    let optIn = harness.tokenEvents[0].payload

    // With tracking off the user turns notifications off in Settings, then
    // the app opts out.
    harness.trackingAllowed = false
    harness.settings = NotificationSettingsSnapshot(authorizationStatus: .denied)
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.count == 2)
    #expect(harness.tokenEvents[1].payload == optIn.optedOut)
    #expect(harness.tokenEvents[1].isSentWhenTrackingIsOff == true)

    // Tracking comes back on, so what changed meanwhile is sent.
    harness.trackingAllowed = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 3)
    #expect(harness.tokenEvents[2].payload.permissionStatus == .denied)
    #expect(harness.tokenEvents[2].payload.enabled == false)
  }

  @Test func optOut_whileTrackingIsOff_isSentIfTheOptInWasNeverHeardBackFrom() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // The opt-in is handed to the network and the app quits before the
    // response arrives. It may have reached Superwall.
    harness.pendingDeliveries.removeFirst()(.started)

    harness.deliversImmediately = true
    harness.trackingAllowed = false
    let relaunched = harness.makeManager()
    relaunched.setEnabled(false)
    await relaunched.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false])
    #expect(harness.tokenEvents.last?.isSentWhenTrackingIsOff == true)
    #expect(harness.storage.get(NotificationTokenStateStorage.self)?.uploadedOptIn == nil)
  }

  @Test func optOut_whileTrackingIsOff_isSentIfTheOptInUploadFailed() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // The request went out and its response never came back or couldn't be
    // read, so Superwall may have the token.
    harness.uploadNext(.failed)

    harness.deliversImmediately = true
    harness.trackingAllowed = false
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false])
  }

  @Test func optOut_whileTrackingIsOff_isNotSentIfTheOptInWasDroppedBeforeUpload() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // Tracking is turned off before the opt-in leaves the queue.
    harness.dropNext()
    harness.trackingAllowed = false
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true])
  }

  @Test func optOut_whileTrackingIsOff_isNotSentForANewToken() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // The device gets a new token, which Superwall hasn't had.
    harness.trackingAllowed = false
    manager.setPushToken(Data([0x01, 0x02]))
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.count == 1)
  }

  @Test func optOut_whileTheOptInIsUploading_isSentStraightAway() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()
    let optIn = harness.pendingDeliveries.removeFirst()
    optIn(.started)

    // Tracking is turned off and the app opts out while the opt-in is being
    // uploaded. It may land, so the opt-out follows it.
    harness.trackingAllowed = false
    manager.setEnabled(false)
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false])
    #expect(harness.tokenEvents.last?.isSentWhenTrackingIsOff == true)

    // Both land, the older one last.
    harness.uploadNext(.delivered)
    optIn(.finished(.delivered))
    #expect(harness.storage.get(NotificationTokenStateStorage.self)?.uploadedOptIn == nil)

    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)
  }

  @Test func optOut_thatFailedToSend_isSentOnceTrackingIsOff() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // The opt-out is dropped before it's uploaded, then tracking is turned off.
    harness.deliversImmediately = false
    manager.setEnabled(false)
    await manager.waitUntilIdle()
    harness.dropNext()

    harness.trackingAllowed = false
    harness.deliversImmediately = true
    manager.refresh()
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false, false])
    #expect(harness.storage.get(NotificationTokenStateStorage.self)?.uploadedOptIn == nil)
  }

  @Test func optIn_whileTrackingIsOff_waitsForTracking() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    manager.setEnabled(false)
    await manager.waitUntilIdle()

    harness.trackingAllowed = false
    manager.setEnabled(true)
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false])

    harness.trackingAllowed = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false, true])
  }

  @Test func olderEventLandingLate_stillSaysWhetherSuperwallCanSend() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()

    // Opted in, then out. The opt-in lands; the opt-out's upload fails.
    manager.setPushToken(token)
    manager.setEnabled(false)
    await manager.waitUntilIdle()
    harness.uploadNext(.delivered)
    harness.uploadNext(.failed)
    #expect(harness.storage.get(NotificationTokenStateStorage.self)?.uploadedOptIn?.address == "deadbeef0001")

    // So the opt-out still goes out with tracking off.
    harness.trackingAllowed = false
    harness.deliversImmediately = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false, false])
  }

  // MARK: - Rejected events

  @Test func rejectedEvent_isNotSentAgainUntilTheHeartbeat() async {
    let harness = Harness()
    harness.deliversImmediately = false
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()
    harness.uploadNext(.rejected)

    // Every refresh would be turned down the same way.
    manager.refresh()
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)

    // A changed state is worth sending.
    manager.setEnabled(false)
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)
    harness.uploadNext(.rejected)

    harness.now = harness.now.addingTimeInterval(24 * 60 * 60)
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tokenEvents.count == 3)
  }

  // MARK: - Event times

  @Test func eachTokenEvent_isCreatedLaterThanTheLast() async {
    let harness = Harness()
    let manager = harness.makeManager()
    manager.setPushToken(token)
    await manager.waitUntilIdle()

    // The device's clock was ahead and has been put right, then the app opts
    // out in a new launch.
    harness.now = harness.now.addingTimeInterval(-60 * 60)
    let relaunched = harness.makeManager()
    relaunched.setEnabled(false)
    relaunched.setEnabled(true)
    await relaunched.waitUntilIdle()

    let times = harness.tokenEvents.compactMap { $0.occurredAt }
    #expect(times.count == 3)
    #expect(times[0] < times[1])
    #expect(times[1] < times[2])
    // They're still apart at the millisecond they're sent to.
    #expect(Set(times.map { $0.isoString }).count == 3)
  }

  // MARK: - Another device

  @Test func tokenFromARestoredBackup_isNotSent() async {
    let harness = Harness()
    let oldDevice = harness.makeManager()
    oldDevice.setPushToken(token)
    oldDevice.setEnabled(false)
    await oldDevice.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)

    // The backup is restored onto a new device, which hasn't been given a
    // token yet.
    harness.deviceId = "device-2"
    harness.now = harness.now.addingTimeInterval(25 * 60 * 60)
    let newDevice = harness.makeManager()
    newDevice.refresh()
    await newDevice.waitUntilIdle()

    #expect(harness.tokenEvents.count == 2)
    let saved = harness.storage.get(NotificationTokenStateStorage.self)
    #expect(saved?.address == nil)
    #expect(saved?.uploadedOptIn == nil)
    #expect(harness.storage.get(NotificationTokenLastSentStorage.self) == nil)

    // The new device's token is sent with the opt-out, which is kept.
    newDevice.setPushToken(Data([0x01, 0x02]))
    await newDevice.waitUntilIdle()
    #expect(harness.tokenEvents.count == 3)
    #expect(harness.tokenEvents.last?.payload.address == "0102")
    #expect(harness.tokenEvents.last?.payload.enabled == false)
    #expect(harness.storage.get(NotificationTokenStateStorage.self)?.deviceId == "device-2")
  }

  @Test func tokenFromARestoredBackup_isNotOptedOutWithTrackingOff() async {
    let harness = Harness()
    let oldDevice = harness.makeManager()
    oldDevice.setPushToken(token)
    await oldDevice.waitUntilIdle()

    harness.deviceId = "device-2"
    harness.trackingAllowed = false
    let newDevice = harness.makeManager()
    newDevice.setEnabled(false)
    await newDevice.waitUntilIdle()

    #expect(harness.tokenEvents.count == 1)
  }

  @Test func token_isKeptWhileTheVendorIdIsNotKnown() async {
    let harness = Harness()
    let first = harness.makeManager()
    first.setPushToken(token)
    await first.waitUntilIdle()

    // Launched before the device's first unlock, when there's no vendor ID.
    harness.deviceId = ""
    harness.now = harness.now.addingTimeInterval(25 * 60 * 60)
    let relaunched = harness.makeManager()
    relaunched.refresh()
    await relaunched.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.address } == ["deadbeef0001", "deadbeef0001"])
  }

  @Test func token_isSentToANewProject() async {
    let harness = Harness()
    harness.storage.apiKey = "pk_first"
    let first = harness.makeManager()
    first.setPushToken(token)
    await first.waitUntilIdle()

    // The same project has it, so the next launch sends nothing.
    let relaunched = harness.makeManager()
    relaunched.refresh()
    await relaunched.waitUntilIdle()
    #expect(harness.tokenEvents.count == 1)

    // The app is configured with another project, which has been sent nothing.
    harness.storage.apiKey = "pk_second"
    let switched = harness.makeManager()
    switched.refresh()
    await switched.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.address } == ["deadbeef0001", "deadbeef0001"])
    #expect(harness.storage.get(NotificationTokenStateStorage.self)?.apiKey == "pk_second")

    // Which then has it too.
    let relaunchedAgain = harness.makeManager()
    relaunchedAgain.refresh()
    await relaunchedAgain.waitUntilIdle()
    #expect(harness.tokenEvents.count == 2)
  }

  @Test func tokenSentToAnotherProject_isNotOptedOutWithTrackingOff() async {
    let harness = Harness()
    harness.storage.apiKey = "pk_first"
    let first = harness.makeManager()
    first.setPushToken(token)
    await first.waitUntilIdle()

    harness.storage.apiKey = "pk_second"
    harness.trackingAllowed = false
    let switched = harness.makeManager()
    switched.setEnabled(false)
    await switched.waitUntilIdle()

    #expect(harness.tokenEvents.count == 1)
  }

  @Test func opensHeldForAnotherProject_areDropped() async {
    let harness = Harness()
    harness.storage.apiKey = "pk_first"
    harness.hasConfig = false
    let first = harness.makeManager()
    first.trackOpen(userInfo: ["sw": ["sendId": "send_1"]])
    await first.waitUntilIdle()
    #expect(harness.storage.get(NotificationHeldOpensStorage.self)?.count == 1)

    harness.storage.apiKey = "pk_second"
    harness.hasConfig = true
    let switched = harness.makeManager()
    switched.refresh()
    await switched.waitUntilIdle()

    #expect(harness.opens.isEmpty)
    #expect(harness.storage.get(NotificationHeldOpensStorage.self) == nil)
  }

  // MARK: - Storage

  @Test func workQueuedAfterStorageIsGone_doesNothing() async {
    let harness = Harness()
    var storage: StorageMock? = StorageMock(cache: CacheMock())
    weak var weakStorage = storage
    let manager = harness.makeManager(storage: storage)
    storage = nil
    #expect(weakStorage == nil)

    manager.setPushToken(token)
    manager.setEnabled(false)
    manager.trackOpen(userInfo: ["sw": ["sendId": "send_1"]])
    await manager.waitUntilIdle()

    #expect(harness.tracked.isEmpty)
  }

  // MARK: - Opens

  @Test func trackOpen_onlyForSuperwallNotifications() async {
    let harness = Harness()
    let manager = harness.makeManager()

    manager.trackOpen(userInfo: ["aps": ["alert": "Hi"]])
    manager.trackOpen(userInfo: ["sw": ["sendId": "send_1", "cpId": "cp_1"]])
    await manager.waitUntilIdle()

    #expect(harness.tracked.count == 1)
    #expect(harness.opens.first?.sendId == "send_1")
    #expect(harness.opens.first?.contactPointId == "cp_1")
  }

  @Test func trackOpen_waitsForConfig() async {
    let harness = Harness()
    harness.hasConfig = false
    let manager = harness.makeManager()

    // A tap launches the app before config has arrived.
    manager.trackOpen(userInfo: ["sw": ["sendId": "send_1"]])
    await manager.waitUntilIdle()
    #expect(harness.tracked.isEmpty)

    harness.hasConfig = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.opens.map { $0.sendId } == ["send_1"])

    // It's only sent once.
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.opens.count == 1)
  }

  @Test func trackOpen_withoutConfig_isSentOnALaterLaunchWithTheTapTime() async {
    let harness = Harness()
    harness.hasConfig = false
    let manager = harness.makeManager()
    let openedAt = Date(timeIntervalSince1970: 1_799_000_000)

    manager.trackOpen(userInfo: ["sw": ["sendId": "send_1", "cpId": "cp_1"]], openedAt: openedAt)
    await manager.waitUntilIdle()
    #expect(harness.tracked.isEmpty)

    // The app quits before config arrives. It arrives on the next launch.
    harness.hasConfig = true
    let relaunched = harness.makeManager()
    relaunched.refresh()
    await relaunched.waitUntilIdle()

    #expect(harness.opens.count == 1)
    #expect(harness.opens.first?.sendId == "send_1")
    #expect(harness.opens.first?.contactPointId == "cp_1")
    #expect(harness.opens.first?.occurredAt == openedAt)
    #expect(harness.storage.get(NotificationHeldOpensStorage.self) == nil)
  }

  @Test func trackOpen_heldUntilConfig_isDroppedIfTheFlagIsOff() async {
    let harness = Harness()
    harness.hasConfig = false
    harness.featureEnabled = false
    let manager = harness.makeManager()

    manager.trackOpen(userInfo: ["sw": ["sendId": "send_1"]])
    await manager.waitUntilIdle()

    harness.hasConfig = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.tracked.isEmpty)

    // It isn't kept for when the flag turns on.
    harness.featureEnabled = true
    manager.refresh()
    await manager.waitUntilIdle()
    #expect(harness.opens.isEmpty)
  }

  @Test func trackOpen_flagOff_sendsNothing() async {
    let harness = Harness()
    harness.featureEnabled = false
    let manager = harness.makeManager()

    manager.trackOpen(userInfo: ["sw": ["sendId": "send_1", "cpId": "cp_1"]])
    await manager.waitUntilIdle()

    #expect(harness.tracked.isEmpty)
  }

  // MARK: - Calls before configure

  @Test func callsBeforeConfigure_areAppliedOnceTheManagerExists() async {
    let harness = Harness()
    let router = NotificationCallRouter()
    let openedAt = Date(timeIntervalSince1970: 1_799_000_000)

    // The app registers for notifications and is opened from one before it
    // configures Superwall.
    router.setPushToken(Data([0x01]))
    router.setPushToken(token)
    router.setEnabled(false)
    router.trackOpen(.init(sendId: "send_1", contactPointId: nil, openedAt: openedAt))

    let manager = harness.makeManager()
    router.attach(manager)
    await manager.waitUntilIdle()

    // The latest token, sent once with the opt-out applied.
    #expect(harness.tokenEvents.map { $0.payload.address } == ["deadbeef0001"])
    #expect(harness.tokenEvents.map { $0.payload.enabled } == [false])
    #expect(harness.opens.map { $0.sendId } == ["send_1"])
    #expect(harness.opens.first?.occurredAt == openedAt)
  }

  @Test func opensBeforeConfigure_keepTheNewestUpToTheLimit() async {
    let harness = Harness()
    let router = NotificationCallRouter()
    let limit = NotificationReportingState.maxHeldOpens

    for index in 0...limit {
      router.trackOpen(.init(sendId: "\(index)", contactPointId: nil, openedAt: harness.now))
    }
    let manager = harness.makeManager()
    router.attach(manager)
    await manager.waitUntilIdle()

    #expect(harness.opens.count == limit)
    #expect(harness.opens.first?.sendId == "1")
    #expect(harness.opens.last?.sendId == "\(limit)")
  }

  @Test func callsAfterConfigure_goStraightToTheManager() async {
    let harness = Harness()
    let router = NotificationCallRouter()
    let manager = harness.makeManager()
    router.attach(manager)

    router.setPushToken(token)
    router.setEnabled(false)
    router.trackOpen(.init(sendId: "send_1", contactPointId: nil, openedAt: harness.now))
    await manager.waitUntilIdle()

    #expect(harness.tokenEvents.map { $0.payload.enabled } == [true, false])
    #expect(harness.opens.count == 1)

    // Nothing is replayed if the manager is attached again.
    router.attach(manager)
    await manager.waitUntilIdle()
    #expect(harness.tracked.count == 3)
  }

  // MARK: - Fingerprint

  @Test func fingerprint_changesWithIdentityAndParameters() {
    let payload = NotificationTokenPayload(
      address: "ab",
      apnsEnvironment: .production,
      apnsTopic: "t",
      authorizationOptions: 4,
      permissionStatus: .authorized,
      enabled: true,
      appVersion: "1",
      sdkVersion: "2"
    )
    let anonymous = NotificationTokenManager.Identity(aliasId: "a", appUserId: nil)
    let identified = NotificationTokenManager.Identity(aliasId: "a", appUserId: "u")
    let base = NotificationTokenManager.fingerprint(of: payload, for: anonymous)

    #expect(base == NotificationTokenManager.fingerprint(of: payload, for: anonymous))
    #expect(base != NotificationTokenManager.fingerprint(of: payload, for: identified))
    #expect(base.count == 64)
  }
}
