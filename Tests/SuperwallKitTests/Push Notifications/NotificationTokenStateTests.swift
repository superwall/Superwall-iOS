//
//  NotificationTokenStateTests.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 23/11/2026.
//
// swiftlint:disable all

import Foundation
import Testing
@testable import SuperwallKit

private typealias Open = PrivateSuperwallEvent.NotificationOpen
private typealias QueuedEvent = NotificationTokenAction.QueuedEvent

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let gap = NotificationReportingState.minimumEventGap
private let identity = NotificationTokenManager.Identity(aliasId: "$SuperwallAlias:1", appUserId: nil)

private func payload(
  enabled: Bool = true,
  address: String = "deadbeef",
  permissionStatus: NotificationPermissionStatus = .authorized
) -> NotificationTokenPayload {
  NotificationTokenPayload(
    address: address,
    apnsEnvironment: .sandbox,
    apnsTopic: "com.example.app",
    authorizationOptions: 7,
    permissionStatus: permissionStatus,
    enabled: enabled,
    appVersion: "2.3.4",
    sdkVersion: "4.19.2"
  )
}

private func fingerprint(_ payload: NotificationTokenPayload) -> String {
  NotificationTokenManager.fingerprint(of: payload, for: identity)
}

private func open(_ sendId: String) -> Open {
  Open(sendId: sendId, contactPointId: nil, openedAt: now)
}

/// Applies `updates` in order to an empty state.
private func state(_ updates: NotificationReportingUpdate...) -> NotificationReportingState {
  updates.reduce(NotificationReportingState()) { $1.reduce($0) }
}

@Suite("NotificationReportingUpdate reducers")
struct NotificationReportingUpdateTests {
  @Test("loaded takes on what storage held")
  func loaded() {
    var registration = NotificationTokenState()
    registration.address = "ab"
    registration.enabled = false
    let lastSent = NotificationTokenLastSent(fingerprint: "f", sentAt: now)

    let loaded = state(
      .loaded(
        .init(registration: registration, lastSent: lastSent, heldOpens: [open("1")]),
        deviceId: "device",
        apiKey: nil
      )
    )
    #expect(loaded.isLoaded)
    #expect(loaded.registration == registration)
    #expect(loaded.lastSent == lastSent)
    #expect(loaded.heldOpens == [open("1")])

    let empty = state(.loaded(.init(), deviceId: nil, apiKey: nil))
    #expect(empty.isLoaded)
    #expect(empty.registration == NotificationTokenState())
  }

  @Test("loaded forgets a token saved for another device, but not the opt-out")
  func loaded_anotherDevice() {
    var registration = NotificationTokenState()
    registration.address = "ab"
    registration.enabled = false
    registration.deviceId = "old device"
    registration.uploadedOptIn = payload(address: "ab")
    registration.lastEventCreatedAt = now
    let lastSent = NotificationTokenLastSent(fingerprint: "f", sentAt: now)

    let restored = state(
      .loaded(
        .init(registration: registration, lastSent: lastSent, heldOpens: [open("1")]),
        deviceId: "new device",
        apiKey: nil
      )
    )
    var expected = NotificationTokenState()
    expected.enabled = false
    #expect(restored.registration == expected)
    #expect(restored.lastSent == nil)
    #expect(restored.heldOpens == [open("1")])

    // The same device, or one whose vendor ID isn't known yet, keeps it.
    for deviceId in ["old device", nil] {
      let kept = state(
        .loaded(
          .init(registration: registration, lastSent: lastSent, heldOpens: []),
          deviceId: deviceId,
          apiKey: nil
        )
      )
      #expect(kept.registration == registration)
      #expect(kept.lastSent == lastSent)
    }

    // So does a token saved while the vendor ID wasn't known.
    registration.deviceId = nil
    let unmarked = state(
      .loaded(
        .init(registration: registration, lastSent: lastSent, heldOpens: []),
        deviceId: "new device",
        apiKey: nil
      )
    )
    #expect(unmarked.registration == registration)
  }

  @Test("loaded forgets what was sent to another project, but not the token or the opt-out")
  func loaded_anotherProject() {
    var registration = NotificationTokenState()
    registration.address = "ab"
    registration.enabled = false
    registration.deviceId = "device"
    registration.apiKey = "old project"
    registration.uploadedOptIn = payload(address: "ab")
    registration.lastEventCreatedAt = now
    let lastSent = NotificationTokenLastSent(fingerprint: "f", sentAt: now)

    let switched = state(
      .loaded(
        .init(registration: registration, lastSent: lastSent, heldOpens: [open("1")]),
        deviceId: "device",
        apiKey: "new project"
      )
    )
    var expected = registration
    expected.apiKey = "new project"
    expected.uploadedOptIn = nil
    #expect(switched.registration == expected)
    #expect(switched.lastSent == nil)
    #expect(switched.heldOpens.isEmpty)

    // The same project, or one whose API key isn't known, keeps it all.
    for apiKey in ["old project", nil] {
      let kept = state(
        .loaded(
          .init(registration: registration, lastSent: lastSent, heldOpens: [open("1")]),
          deviceId: "device",
          apiKey: apiKey
        )
      )
      #expect(kept.registration == registration)
      #expect(kept.lastSent == lastSent)
      #expect(kept.heldOpens == [open("1")])
    }

    // So does a registration saved without a project, which takes this one.
    registration.apiKey = nil
    let unmarked = state(
      .loaded(
        .init(registration: registration, lastSent: lastSent, heldOpens: [open("1")]),
        deviceId: "device",
        apiKey: "new project"
      )
    )
    expected = registration
    expected.apiKey = "new project"
    #expect(unmarked.registration == expected)
    #expect(unmarked.lastSent == lastSent)
    #expect(unmarked.heldOpens == [open("1")])
  }

  @Test("tokenReceived, optedOut and optedIn change only their own fields")
  func registrationChanges() {
    let optedOut = state(.tokenReceived(address: "ab", deviceId: "device"), .optedOut)
    #expect(optedOut.registration.address == "ab")
    #expect(optedOut.registration.deviceId == "device")
    #expect(optedOut.registration.enabled == false)

    let optedIn = optedOut.applying(.optedIn)
    #expect(optedIn.registration.address == "ab")
    #expect(optedIn.registration.enabled == true)

    // A token received while the vendor ID isn't known isn't left marked as
    // another device's.
    let unmarked = optedIn.applying(.tokenReceived(address: "cd", deviceId: nil))
    #expect(unmarked.registration.address == "cd")
    #expect(unmarked.registration.deviceId == nil)
  }

  @Test("settingsRead stores the environment and permission, not the token or opt-out")
  func settingsRead() {
    let result = state(.optedOut, .settingsRead(payload(enabled: true, address: "other")))
    #expect(result.registration.apnsEnvironment == .sandbox)
    #expect(result.registration.apnsTopic == "com.example.app")
    #expect(result.registration.authorizationOptions == 7)
    #expect(result.registration.permissionStatus == .authorized)
    #expect(result.registration.address == nil)
    #expect(result.registration.enabled == false)
  }

  @Test("eventQueued numbers the event and forgets the last one sent")
  func eventQueued() {
    let sent = state(
      .eventQueued(fingerprint: "a", date: now),
      .eventFinished(number: 1, payload: payload(enabled: true), result: .delivered, date: now)
    )
    #expect(sent.lastSent == NotificationTokenLastSent(fingerprint: "a", sentAt: now))

    let queued = sent.applying(.eventQueued(fingerprint: "b", date: now.addingTimeInterval(60)))
    #expect(queued.pendingEvent == NotificationReportingState.PendingEvent(number: 2, fingerprint: "b"))
    #expect(queued.lastEventNumber == 2)
    #expect(queued.lastSent == nil)
    #expect(queued.registration.lastEventCreatedAt == now.addingTimeInterval(60))
  }

  @Test("eventQueued gives each event a later time than the last, whatever the clock says")
  func eventQueued_createdAt() {
    let first = state(.eventQueued(fingerprint: "a", date: now))
    #expect(first.registration.lastEventCreatedAt == now)

    // Queued in the same instant.
    let sameInstant = first.applying(.eventQueued(fingerprint: "b", date: now))
    #expect(sameInstant.registration.lastEventCreatedAt == now.addingTimeInterval(gap))

    // The clock was ahead and has been put back an hour.
    let clockPutBack = sameInstant.applying(
      .eventQueued(fingerprint: "c", date: now.addingTimeInterval(-60 * 60))
    )
    #expect(clockPutBack.registration.lastEventCreatedAt == now.addingTimeInterval(2 * gap))

    // The times stay apart once they're cut to the millisecond they're sent at.
    let times = [first, sameInstant, clockPutBack].compactMap { $0.registration.lastEventCreatedAt?.isoString }
    #expect(Set(times).count == 3)
    #expect(times == times.sorted())
  }

  @Test("eventUploadStarted remembers the newest opt-in handed to the network")
  func eventUploadStarted() {
    let optOut = state(.eventUploadStarted(number: 1, payload: payload(enabled: false)))
    #expect(optOut.registration.uploadedOptIn == nil)

    let optIn = optOut.applying(.eventUploadStarted(number: 2, payload: payload(address: "ab")))
    #expect(optIn.registration.uploadedOptIn == payload(address: "ab"))

    let newer = optIn.applying(.eventUploadStarted(number: 3, payload: payload(address: "cd")))
    #expect(newer.registration.uploadedOptIn == payload(address: "cd"))

    // It's kept whether or not the upload is heard back from.
    for result in [EventUploadResult.delivered, .rejected, .failed] {
      let finished = newer.applying(
        .eventFinished(number: 3, payload: payload(address: "cd"), result: result, date: now)
      )
      #expect(finished.registration.uploadedOptIn == payload(address: "cd"))
    }
  }

  @Test("eventFinished records the latest event as sent unless its upload failed")
  func eventFinished() {
    let delivered = state(
      .eventQueued(fingerprint: "a", date: now),
      .eventFinished(number: 1, payload: payload(), result: .delivered, date: now)
    )
    #expect(delivered.pendingEvent == nil)
    #expect(delivered.lastSent?.fingerprint == "a")

    let failed = state(
      .eventQueued(fingerprint: "a", date: now),
      .eventFinished(number: 1, payload: payload(), result: .failed, date: now)
    )
    #expect(failed.pendingEvent == nil)
    #expect(failed.lastSent == nil)

    // One Superwall turned down isn't worth sending again as it is.
    let rejected = state(
      .eventQueued(fingerprint: "a", date: now),
      .eventFinished(number: 1, payload: payload(), result: .rejected, date: now)
    )
    #expect(rejected.pendingEvent == nil)
    #expect(rejected.lastSent == NotificationTokenLastSent(fingerprint: "a", sentAt: now))
  }

  @Test("eventFinished for an older event leaves the latest one pending")
  func eventFinished_olderEvent() {
    let result = state(
      .eventQueued(fingerprint: "a", date: now),
      .eventQueued(fingerprint: "b", date: now),
      .eventFinished(number: 1, payload: payload(), result: .delivered, date: now)
    )
    #expect(result.pendingEvent == NotificationReportingState.PendingEvent(number: 2, fingerprint: "b"))
    #expect(result.lastSent == nil)
  }

  @Test("only an opt-out of the same token, sent after the opt-in and delivered, forgets the opt-in")
  func eventFinished_uploadedOptIn() {
    let optedIn = state(.eventUploadStarted(number: 1, payload: payload()))

    let optedOut = optedIn.applying(
      .eventFinished(number: 2, payload: payload(enabled: false), result: .delivered, date: now)
    )
    #expect(optedOut.registration.uploadedOptIn == nil)

    for result in [EventUploadResult.rejected, .failed] {
      let notDelivered = optedIn.applying(
        .eventFinished(number: 2, payload: payload(enabled: false), result: result, date: now)
      )
      #expect(notDelivered.registration.uploadedOptIn == payload())
    }

    let otherToken = optedIn.applying(
      .eventFinished(number: 2, payload: payload(enabled: false, address: "new"), result: .delivered, date: now)
    )
    #expect(otherToken.registration.uploadedOptIn == payload())

    // Opted out, then back in: the opt-out reports back after the opt-in was
    // handed over, and Superwall keeps the opt-in.
    let optedBackIn = state(
      .eventUploadStarted(number: 2, payload: payload()),
      .eventFinished(number: 1, payload: payload(enabled: false), result: .delivered, date: now)
    )
    #expect(optedBackIn.registration.uploadedOptIn == payload())

    // The older opt-in reporting back after the opt-out changes nothing.
    let lateOptIn = optedOut.applying(
      .eventFinished(number: 1, payload: payload(), result: .delivered, date: now)
    )
    #expect(lateOptIn.registration.uploadedOptIn == nil)
  }

  @Test("openHeld keeps the newest opens up to the limit")
  func openHeld() {
    var result = NotificationReportingState()
    for index in 0...NotificationReportingState.maxHeldOpens {
      result = result.applying(.openHeld(open("\(index)")))
    }
    #expect(result.heldOpens.count == NotificationReportingState.maxHeldOpens)
    #expect(result.heldOpens.first?.sendId == "1")
    #expect(result.heldOpens.last?.sendId == "\(NotificationReportingState.maxHeldOpens)")

    #expect(result.applying(.heldOpensTaken).heldOpens.isEmpty)
  }
}

@Suite("NotificationReportingState.payloadToSend")
struct NotificationPayloadToSendTests {
  private let uploaded = state(.eventUploadStarted(number: 1, payload: payload()))

  @Test("with tracking on the state is sent as it is")
  func trackingOn() {
    let denied = payload(enabled: false, permissionStatus: .denied)
    #expect(NotificationReportingState().payloadToSend(for: denied, isTrackingAllowed: true) == denied)
    #expect(uploaded.payloadToSend(for: payload(), isTrackingAllowed: true) == payload())
  }

  @Test("with tracking off only an opt-out of the token handed to Superwall is sent")
  func trackingOff() {
    #expect(uploaded.payloadToSend(for: payload(enabled: false), isTrackingAllowed: false) != nil)

    // An opt-in tells Superwall something new.
    #expect(uploaded.payloadToSend(for: payload(), isTrackingAllowed: false) == nil)

    // Superwall never had the token.
    #expect(
      NotificationReportingState().payloadToSend(for: payload(enabled: false), isTrackingAllowed: false) == nil
    )

    // The device's token has changed to one Superwall hasn't had.
    #expect(
      uploaded.payloadToSend(for: payload(enabled: false, address: "new"), isTrackingAllowed: false) == nil
    )

    // Superwall already has the opt-out.
    let optedOut = uploaded.applying(
      .eventFinished(number: 2, payload: payload(enabled: false), result: .delivered, date: now)
    )
    #expect(optedOut.payloadToSend(for: payload(enabled: false), isTrackingAllowed: false) == nil)
  }

  @Test("the opt-out sent with tracking off carries what the opt-in did, not what was read since")
  func trackingOff_carriesTheOptIn() {
    // The user has turned notifications off in Settings since.
    let current = payload(enabled: false, permissionStatus: .denied)
    let toSend = uploaded.payloadToSend(for: current, isTrackingAllowed: false)

    #expect(toSend == payload(enabled: false, permissionStatus: .authorized))
  }
}

@Suite("NotificationReportingState.shouldQueueEvent")
struct NotificationShouldQueueEventTests {
  private func shouldQueue(
    _ state: NotificationReportingState,
    fingerprint: String = "a",
    at date: Date = now
  ) -> Bool {
    state.shouldQueueEvent(fingerprint: fingerprint, now: date)
  }

  private let sentA = state(
    .eventQueued(fingerprint: "a", date: now),
    .eventFinished(number: 1, payload: payload(), result: .delivered, date: now)
  )

  @Test("a state that was never sent is queued")
  func neverSent() {
    #expect(shouldQueue(NotificationReportingState()))
  }

  @Test("the state last sent is queued again only after a day")
  func lastSent() {
    #expect(shouldQueue(sentA) == false)
    #expect(shouldQueue(sentA, fingerprint: "b"))
    #expect(shouldQueue(sentA, at: now.addingTimeInterval(NotificationTokenManager.heartbeatInterval)))
  }

  @Test("a state Superwall turned down is queued again only after a day")
  func rejected() {
    let rejectedA = state(
      .eventQueued(fingerprint: "a", date: now),
      .eventFinished(number: 1, payload: payload(), result: .rejected, date: now)
    )
    #expect(shouldQueue(rejectedA) == false)
    #expect(shouldQueue(rejectedA, fingerprint: "b"))
    #expect(shouldQueue(rejectedA, at: now.addingTimeInterval(NotificationTokenManager.heartbeatInterval)))
  }

  @Test("a state on its way isn't queued twice, but a different one follows it")
  func pending() {
    let pendingB = sentA.applying(.eventQueued(fingerprint: "b", date: now))
    #expect(shouldQueue(pendingB, fingerprint: "b") == false)
    // Back to the state last sent, which has to land after the pending one.
    #expect(shouldQueue(pendingB, fingerprint: "a"))
  }
}

/// Records what the actions save.
private final class FakeNotificationContext: NotificationTokenContext {
  enum Save: Equatable {
    case registration(NotificationTokenState)
    case lastSent(NotificationTokenLastSent?)
    case heldOpens([Open])
  }

  let store = NotificationTokenStore(initial: NotificationReportingState())
  var currentDate = now
  private(set) var saves: [Save] = []

  func save(_ registration: NotificationTokenState) {
    saves.append(.registration(registration))
  }

  func save(lastSent: NotificationTokenLastSent?) {
    saves.append(.lastSent(lastSent))
  }

  func save(heldOpens: [Open]) {
    saves.append(.heldOpens(heldOpens))
  }

  @discardableResult
  func dispatch(_ action: NotificationTokenAction) -> NotificationTokenAction.Outcome {
    store.dispatch(action, in: self)
  }

  @discardableResult
  func queue(
    _ payload: NotificationTokenPayload,
    isTrackingAllowed: Bool = true
  ) -> NotificationTokenAction.Outcome {
    dispatch(.queueEvent(payload: payload, identity: identity, isTrackingAllowed: isTrackingAllowed))
  }
}

@Suite("NotificationTokenAction")
struct NotificationTokenActionTests {
  @Test("load takes on storage's values without saving them back")
  func load() {
    let context = FakeNotificationContext()
    var registration = NotificationTokenState()
    registration.address = "ab"
    registration.deviceId = "device"

    context.dispatch(
      .load(
        .init(registration: registration, lastSent: nil, heldOpens: [open("1")]),
        deviceId: "device",
        apiKey: nil
      )
    )

    #expect(context.store.state.registration == registration)
    #expect(context.store.state.heldOpens == [open("1")])
    #expect(context.saves.isEmpty)
  }

  @Test("load saves what's left after forgetting another device's token")
  func load_anotherDevice() {
    let context = FakeNotificationContext()
    var registration = NotificationTokenState()
    registration.address = "ab"
    registration.enabled = false
    registration.deviceId = "old device"
    let lastSent = NotificationTokenLastSent(fingerprint: "f", sentAt: now)

    context.dispatch(
      .load(
        .init(registration: registration, lastSent: lastSent, heldOpens: [open("1")]),
        deviceId: "new device",
        apiKey: nil
      )
    )

    var expected = NotificationTokenState()
    expected.enabled = false
    #expect(context.saves == [.registration(expected), .lastSent(nil)])
  }

  @Test("load saves what's left after forgetting what another project was sent")
  func load_anotherProject() {
    let context = FakeNotificationContext()
    var registration = NotificationTokenState()
    registration.address = "ab"
    registration.apiKey = "old project"
    registration.uploadedOptIn = payload(address: "ab")
    let lastSent = NotificationTokenLastSent(fingerprint: "f", sentAt: now)

    context.dispatch(
      .load(
        .init(registration: registration, lastSent: lastSent, heldOpens: [open("1")]),
        deviceId: nil,
        apiKey: "new project"
      )
    )

    var expected = NotificationTokenState()
    expected.address = "ab"
    expected.apiKey = "new project"
    #expect(context.saves == [.registration(expected), .lastSent(nil), .heldOpens([])])
  }

  @Test("a registration change is saved only when something changed")
  func registrationIsSavedOnChange() {
    let context = FakeNotificationContext()

    context.dispatch(.receiveToken(address: "ab", deviceId: "device"))
    context.dispatch(.receiveToken(address: "ab", deviceId: "device"))
    context.dispatch(.setEnabled(true))
    context.dispatch(.setEnabled(false))

    var expected = NotificationTokenState()
    expected.address = "ab"
    expected.deviceId = "device"
    var optedOut = expected
    optedOut.enabled = false
    #expect(context.saves == [.registration(expected), .registration(optedOut)])
  }

  @Test("queueEvent claims a numbered, timed event and removes the saved last-sent")
  func queueEvent() {
    let context = FakeNotificationContext()
    let first = context.queue(payload())
    #expect(first == .sendEvent(
      QueuedEvent(number: 1, payload: payload(), createdAt: now, isSentWhenTrackingIsOff: false)
    ))

    // The same state again is already on its way.
    #expect(context.queue(payload()) == .done)

    context.dispatch(.startUpload(number: 1, payload: payload()))
    context.dispatch(.finishEvent(number: 1, payload: payload(), result: .delivered))
    var queued = NotificationTokenState()
    queued.lastEventCreatedAt = now
    var uploaded = queued
    uploaded.uploadedOptIn = payload()
    #expect(context.saves == [
      .registration(queued),
      .registration(uploaded),
      .lastSent(NotificationTokenLastSent(fingerprint: fingerprint(payload()), sentAt: now))
    ])

    // Queued in the same instant, it's still created later than the last one.
    let next = context.queue(payload(enabled: false))
    #expect(next == .sendEvent(
      QueuedEvent(
        number: 2,
        payload: payload(enabled: false),
        createdAt: now.addingTimeInterval(gap),
        // With tracking on it carries what was just read, so it's dropped
        // with everything else if tracking is turned off before it's sent.
        isSentWhenTrackingIsOff: false
      )
    ))
    #expect(context.saves.last == .lastSent(nil))
  }

  @Test("queueEvent with tracking off claims nothing for a state that isn't an owed opt-out")
  func queueEvent_trackingOff() {
    let context = FakeNotificationContext()
    #expect(context.queue(payload(), isTrackingAllowed: false) == .done)
    #expect(context.queue(payload(enabled: false), isTrackingAllowed: false) == .done)
    #expect(context.store.state.pendingEvent == nil)
    #expect(context.saves.isEmpty)
  }

  @Test("queueEvent with tracking off claims an opt-out of the opt-in that was handed over")
  func queueEvent_trackingOff_owedOptOut() {
    let context = FakeNotificationContext()
    context.queue(payload())
    // Handed to the network and never heard back from.
    context.dispatch(.startUpload(number: 1, payload: payload()))

    let current = payload(enabled: false, permissionStatus: .denied)
    let optOut = context.queue(current, isTrackingAllowed: false)
    #expect(optOut == .sendEvent(
      QueuedEvent(
        number: 2,
        payload: payload(enabled: false, permissionStatus: .authorized),
        createdAt: now.addingTimeInterval(gap),
        isSentWhenTrackingIsOff: true
      )
    ))

    // Once it lands there's nothing more to send with tracking off.
    context.dispatch(
      .finishEvent(number: 2, payload: payload(enabled: false), result: .delivered)
    )
    #expect(context.store.state.registration.uploadedOptIn == nil)
    #expect(context.queue(current, isTrackingAllowed: false) == .done)
  }

  @Test("finishEvent that fails saves nothing")
  func finishEvent_failed() {
    let context = FakeNotificationContext()
    context.queue(payload())
    let saves = context.saves
    context.dispatch(.finishEvent(number: 1, payload: payload(), result: .failed))

    #expect(context.store.state.pendingEvent == nil)
    #expect(context.saves == saves)
  }

  @Test("finishEvent for an event Superwall turned down saves it as sent")
  func finishEvent_rejected() {
    let context = FakeNotificationContext()
    context.queue(payload())
    context.dispatch(.finishEvent(number: 1, payload: payload(), result: .rejected))

    #expect(context.saves.last == .lastSent(
      NotificationTokenLastSent(fingerprint: fingerprint(payload()), sentAt: now)
    ))
    #expect(context.queue(payload()) == .done)
  }

  @Test("holdOpen saves the opens and takeHeldOpens hands them back once")
  func heldOpens() {
    let context = FakeNotificationContext()
    context.dispatch(.holdOpen(open("1")))
    context.dispatch(.holdOpen(open("2")))

    #expect(context.dispatch(.takeHeldOpens) == .opens([open("1"), open("2")]))
    #expect(context.dispatch(.takeHeldOpens) == .opens([]))
    #expect(context.saves == [
      .heldOpens([open("1")]),
      .heldOpens([open("1"), open("2")]),
      .heldOpens([])
    ])
  }
}
