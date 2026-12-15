//
//  NotificationTokenAction.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 23/11/2026.
//

import Foundation

/// Everything the manager's actions need. ``NotificationTokenManager``
/// provides it in the SDK, and tests provide a fake.
protocol NotificationTokenContext: AnyObject {
  var store: NotificationTokenStore { get }

  /// The current time.
  var currentDate: Date { get }

  /// Saves the registration. Called with the store locked, in the order the
  /// changes were applied, so it mustn't wait.
  func save(_ registration: NotificationTokenState)

  /// Saves the last token event sent, or removes it when `nil`. Called with
  /// the store locked, so it mustn't wait.
  func save(lastSent: NotificationTokenLastSent?)

  /// Saves the opens waiting for config. Called with the store locked, so it
  /// mustn't wait.
  func save(heldOpens: [PrivateSuperwallEvents.NotificationOpen])
}

/// Every change to what the manager keeps track of. Each runs with the store
/// locked and saves what it changed.
enum NotificationTokenAction: StoreAction {
  /// What an action reports back, read in the same locked step as its change.
  enum Outcome: Equatable {
    case done
    /// A token event was claimed and should be tracked.
    case sendEvent(QueuedEvent)
    /// The opens that were held, oldest first.
    case opens([PrivateSuperwallEvents.NotificationOpen])
  }

  /// A token event to track.
  struct QueuedEvent: Equatable {
    /// Matches the event's upload steps to it.
    let number: Int
    let payload: NotificationTokenPayload
    /// The event's `created_at`, later than the last token event's.
    let createdAt: Date
    /// Whether it's still uploaded while tracking is off.
    let isSentWhenTrackingIsOff: Bool
  }

  /// Takes on what earlier launches saved, apart from a token that was saved
  /// for another device.
  case load(
    registration: NotificationTokenState?,
    lastSent: NotificationTokenLastSent?,
    heldOpens: [PrivateSuperwallEvents.NotificationOpen],
    deviceId: String?
  )
  /// Stores the device's token.
  case receiveToken(address: String, deviceId: String?)
  /// Opts the device in to or out of Superwall notifications.
  case setEnabled(Bool)
  /// Stores the settings read for a token event.
  case recordSettings(NotificationTokenPayload)
  /// Claims a token event reporting `payload` for `identity` if one should be
  /// sent, returning ``Outcome/sendEvent(_:)`` if so.
  case queueEvent(
    payload: NotificationTokenPayload,
    identity: NotificationTokenManager.Identity,
    isTrackingAllowed: Bool
  )
  /// Records that a token event was handed to the network.
  case startUpload(number: Int, payload: NotificationTokenPayload)
  /// Records how sending a token event ended.
  case finishEvent(
    number: Int,
    payload: NotificationTokenPayload,
    result: EventUploadResult
  )
  /// Keeps an open until config arrives.
  case holdOpen(PrivateSuperwallEvents.NotificationOpen)
  /// Hands back the held opens and forgets them.
  case takeHeldOpens

  @discardableResult
  func execute(in context: NotificationTokenContext) -> Outcome {
    let store = context.store
    let before = store.state
    let outcome = apply(in: context, to: before)

    var savedRegistration = before.registration
    var savedLastSent = before.lastSent
    var savedHeldOpens = before.heldOpens
    // What `load` took on is what storage already holds, unless it forgot a
    // token that was saved for another device.
    if case let .load(registration, lastSent, heldOpens, _) = self {
      savedRegistration = registration ?? NotificationTokenState()
      savedLastSent = lastSent
      savedHeldOpens = heldOpens
    }
    let after = store.state
    if after.registration != savedRegistration {
      context.save(after.registration)
    }
    if after.lastSent != savedLastSent {
      context.save(lastSent: after.lastSent)
    }
    if after.heldOpens != savedHeldOpens {
      context.save(heldOpens: after.heldOpens)
    }
    return outcome
  }

  /// Makes the action's change to the store, whose state was `state`, and
  /// returns what it reports back.
  private func apply(
    in context: NotificationTokenContext,
    to state: NotificationReportingState
  ) -> Outcome {
    let store = context.store

    switch self {
    case let .load(registration, lastSent, heldOpens, deviceId):
      store.update(
        NotificationReportingUpdate.loaded(
          registration: registration,
          lastSent: lastSent,
          heldOpens: heldOpens,
          deviceId: deviceId
        )
      )
    case let .receiveToken(address, deviceId):
      store.update(
        NotificationReportingUpdate.tokenReceived(
          address: address,
          deviceId: deviceId
        )
      )
    case .setEnabled(let isEnabled):
      store.update(isEnabled ? NotificationReportingUpdate.optedIn : .optedOut)
    case .recordSettings(let payload):
      store.update(NotificationReportingUpdate.settingsRead(payload))
    case let .queueEvent(payload, identity, isTrackingAllowed):
      return queueEvent(
        reporting: payload,
        for: identity,
        isTrackingAllowed: isTrackingAllowed,
        in: context,
        from: state
      )
    case let .startUpload(number, payload):
      store.update(
        NotificationReportingUpdate.eventUploadStarted(
          number: number,
          payload: payload
        )
      )
    case let .finishEvent(number, payload, result):
      store.update(
        NotificationReportingUpdate.eventFinished(
          number: number,
          payload: payload,
          result: result,
          date: context.currentDate
        )
      )
    case .holdOpen(let open):
      store.update(NotificationReportingUpdate.openHeld(open))
    case .takeHeldOpens:
      store.update(NotificationReportingUpdate.heldOpensTaken)
      return .opens(state.heldOpens)
    }
    return .done
  }

  private func queueEvent(
    reporting payload: NotificationTokenPayload,
    for identity: NotificationTokenManager.Identity,
    isTrackingAllowed: Bool,
    in context: NotificationTokenContext,
    from state: NotificationReportingState
  ) -> Outcome {
    guard let payloadToSend = state.payloadToSend(
      for: payload,
      isTrackingAllowed: isTrackingAllowed
    ) else {
      return .done
    }
    let now = context.currentDate
    let fingerprint = NotificationTokenManager.fingerprint(
      of: payloadToSend,
      for: identity
    )
    if !state.shouldQueueEvent(fingerprint: fingerprint, now: now) {
      return .done
    }
    let store = context.store
    store.update(
      NotificationReportingUpdate.eventQueued(
        fingerprint: fingerprint,
        date: now
      )
    )
    let queued = store.state
    return .sendEvent(
      QueuedEvent(
        number: queued.lastEventNumber,
        payload: payloadToSend,
        createdAt: queued.registration.lastEventCreatedAt ?? now,
        // Queued with tracking on, it's dropped if tracking is turned off
        // before it's uploaded, and what may still go is queued in its place.
        isSentWhenTrackingIsOff: !isTrackingAllowed
      )
    )
  }
}
