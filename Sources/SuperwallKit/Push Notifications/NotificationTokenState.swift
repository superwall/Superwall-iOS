//
//  NotificationTokenState.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 23/11/2026.
//

import Foundation

typealias NotificationTokenStore = StateStore<NotificationTokenContext, NotificationReportingState>

/// What the SDK knows about the device's push registration. Persisted so it
/// survives launches, and so it can be sent as soon as notifications are
/// turned on for the app.
struct NotificationTokenState: Codable, Equatable {
  /// The lowercase hex of the APNs device token, once the app has passed it in.
  var address: String?
  /// `false` once the app opts the device out of Superwall notifications.
  var enabled = true
  var apnsEnvironment: ApnsEnvironment?
  var apnsTopic: String?
  var authorizationOptions: Int?
  var permissionStatus: NotificationPermissionStatus?
  /// The vendor ID of the device `address` was issued to, if it was known. A
  /// backup restored onto another device brings the saved registration with
  /// it, and the token in it isn't that device's.
  var deviceId: String?
  /// The API key of the Superwall project the SDK was last configured with.
  /// Nothing sent to one project reaches another, so what was sent is
  /// forgotten when the app is configured with a different one.
  var apiKey: String?
  /// The newest opt-in whose upload began. Superwall may be able to send to
  /// its token, whether or not the upload was heard back from, until an
  /// opt-out of that token sent after it lands.
  var uploadedOptIn: NotificationTokenPayload?
  /// The `created_at` of the newest token event. Superwall keeps the token
  /// event with the latest one and drops a tie, so each event is given a
  /// later time than the last, whatever the device's clock says.
  var lastEventCreatedAt: Date?
}

/// The last `notification_token` event Superwall answered for: one that reached
/// it, or one it turned down, which isn't worth sending again until the state
/// changes or a day has passed.
struct NotificationTokenLastSent: Codable, Equatable {
  /// A hash of the event's parameters and the identity it was sent for.
  let fingerprint: String
  let sentAt: Date
}

/// What earlier launches saved to storage.
struct SavedNotificationState: Equatable {
  var registration: NotificationTokenState?
  var lastSent: NotificationTokenLastSent?
  var heldOpens: [PrivateSuperwallEvent.NotificationOpen] = []
}

// MARK: - State

/// Everything ``NotificationTokenManager`` keeps track of. Changed only by
/// ``NotificationReportingUpdate`` reducers, which ``NotificationTokenAction``s
/// apply.
struct NotificationReportingState: Equatable {
  /// A token event that was queued and hasn't been heard back about.
  struct PendingEvent: Equatable {
    /// Each event gets its own number, since the same state can be queued
    /// more than once.
    let number: Int
    let fingerprint: String
  }

  /// The most opens kept while config hasn't arrived.
  static let maxHeldOpens = 50

  /// The least time between two token events' `created_at`. It's sent to the
  /// millisecond, so this keeps them apart however each is rounded.
  static let minimumEventGap: TimeInterval = 0.002

  /// Whether what earlier launches saved has been read from storage.
  private(set) var isLoaded = false
  /// The device's registration. Saved to storage.
  private(set) var registration = NotificationTokenState()
  /// The last token event Superwall answered for, unless another has been
  /// queued since. Saved to storage.
  private(set) var lastSent: NotificationTokenLastSent?
  /// The latest token event queued but not yet delivered. Superwall ends up
  /// with its state once it lands, so the same state isn't queued twice.
  private(set) var pendingEvent: PendingEvent?
  /// The number given to the last token event queued.
  private(set) var lastEventNumber = 0
  /// The number of the newest opt-in whose upload began this launch.
  private(set) var lastUploadedOptInNumber = 0
  /// Opens waiting for config to say whether notifications are on, oldest
  /// first. Saved to storage.
  private(set) var heldOpens: [PrivateSuperwallEvent.NotificationOpen] = []
}

/// The ways ``NotificationReportingState`` can change.
enum NotificationReportingUpdate: Reducer {
  /// What earlier launches saved was read from storage. `deviceId` is this
  /// device's vendor ID, if it's known: a token saved for another device is
  /// forgotten, along with what was sent for it. `apiKey` is the Superwall
  /// project's, if it's known: what was sent to another project is forgotten,
  /// but the token is kept for this one.
  case loaded(SavedNotificationState, deviceId: String?, apiKey: String?)
  /// The app passed in the device's token. `deviceId` is the device's vendor
  /// ID, if it's known.
  case tokenReceived(address: String, deviceId: String?)
  /// The app opted the device out of Superwall notifications.
  case optedOut
  /// The app opted the device back in.
  case optedIn
  /// The system's notification settings were read for a token event.
  case settingsRead(NotificationTokenPayload)
  /// A token event was queued at `date`. Superwall's state isn't known again
  /// until it lands, so the last one sent is forgotten.
  case eventQueued(fingerprint: String, date: Date)
  /// A token event was handed to the network.
  case eventUploadStarted(number: Int, payload: NotificationTokenPayload)
  /// A token event's upload finished, or it was dropped before being sent.
  ///
  /// Only the latest event's result says what Superwall ends up with, so an
  /// older one changes nothing but whether Superwall may still have the
  /// device opted in.
  case eventFinished(
    number: Int,
    payload: NotificationTokenPayload,
    result: EventUploadResult,
    date: Date
  )
  /// A notification was opened before config arrived.
  case openHeld(PrivateSuperwallEvent.NotificationOpen)
  /// The held opens were taken, to be sent or dropped.
  case heldOpensTaken

  func reduce(_ state: NotificationReportingState) -> NotificationReportingState {
    state.applying(self)
  }
}

extension NotificationReportingState {
  /// The state after `update`. The only place the fields change, along with
  /// the helpers below that it calls.
  func applying(_ update: NotificationReportingUpdate) -> NotificationReportingState {
    var state = self
    switch update {
    case let .loaded(saved, deviceId, apiKey):
      state.isLoaded = true
      state.registration = saved.registration ?? NotificationTokenState()
      state.lastSent = saved.lastSent
      state.heldOpens = saved.heldOpens
      if let deviceId = deviceId,
        let savedDeviceId = state.registration.deviceId,
        savedDeviceId != deviceId {
        state.forgetToken()
      }
      if let apiKey = apiKey {
        state.useProject(withApiKey: apiKey)
      }
    case let .tokenReceived(address, deviceId):
      state.registration.address = address
      state.registration.deviceId = deviceId
    case .optedOut:
      state.registration.enabled = false
    case .optedIn:
      state.registration.enabled = true
    case .settingsRead(let payload):
      state.registration.apnsEnvironment = payload.apnsEnvironment
      state.registration.apnsTopic = payload.apnsTopic
      state.registration.authorizationOptions = payload.authorizationOptions
      state.registration.permissionStatus = payload.permissionStatus
    case let .eventQueued(fingerprint, date):
      state.queueEvent(fingerprint: fingerprint, at: date)
    case let .eventUploadStarted(number, payload):
      if payload.enabled,
        number > state.lastUploadedOptInNumber {
        state.lastUploadedOptInNumber = number
        state.registration.uploadedOptIn = payload
      }
    case let .eventFinished(number, payload, result, date):
      state.finishEvent(number, payload: payload, result: result, at: date)
    case .openHeld(let open):
      state.heldOpens.append(open)
      let extra = state.heldOpens.count - Self.maxHeldOpens
      if extra > 0 {
        state.heldOpens.removeFirst(extra)
      }
    case .heldOpensTaken:
      state.heldOpens = []
    }
    return state
  }

  /// Forgets the token and what was sent for it. The opt-out is the app's
  /// choice, so it stays.
  private mutating func forgetToken() {
    registration.address = nil
    registration.deviceId = nil
    registration.uploadedOptIn = nil
    registration.lastEventCreatedAt = nil
    lastSent = nil
  }

  /// Forgets what was sent to another project, and the opens of its
  /// notifications. The token and the opt-out are the device's, so they stay
  /// and are sent to this one.
  private mutating func useProject(withApiKey apiKey: String) {
    if let savedApiKey = registration.apiKey,
      savedApiKey != apiKey {
      registration.uploadedOptIn = nil
      lastSent = nil
      heldOpens = []
    }
    registration.apiKey = apiKey
  }

  private mutating func queueEvent(
    fingerprint: String,
    at date: Date
  ) {
    lastEventNumber += 1
    pendingEvent = PendingEvent(
      number: lastEventNumber,
      fingerprint: fingerprint
    )
    lastSent = nil
    var createdAt = date
    if let lastEventCreatedAt = registration.lastEventCreatedAt {
      createdAt = max(date, lastEventCreatedAt.addingTimeInterval(Self.minimumEventGap))
    }
    registration.lastEventCreatedAt = createdAt
  }

  private mutating func finishEvent(
    _ number: Int,
    payload: NotificationTokenPayload,
    result: EventUploadResult,
    at date: Date
  ) {
    // An opt-in handed to the network after this opt-out is newer, so it
    // stands.
    if result == .delivered,
      !payload.enabled,
      number > lastUploadedOptInNumber,
      registration.uploadedOptIn?.address == payload.address {
      registration.uploadedOptIn = nil
    }
    guard
      let pendingEvent = pendingEvent,
      pendingEvent.number == number
    else {
      return
    }
    self.pendingEvent = nil
    if result != .failed {
      lastSent = NotificationTokenLastSent(
        fingerprint: pendingEvent.fingerprint,
        sentAt: date
      )
    }
  }

  /// What a token event reporting `payload` should carry, or `nil` if none may
  /// be sent.
  ///
  /// With tracking off that's only an opt-out of the token Superwall may have
  /// opted in, carrying what that opt-in did, so it tells Superwall nothing
  /// but the opt-out.
  func payloadToSend(
    for payload: NotificationTokenPayload,
    isTrackingAllowed: Bool
  ) -> NotificationTokenPayload? {
    if isTrackingAllowed {
      return payload
    }
    guard
      !payload.enabled,
      let uploadedOptIn = registration.uploadedOptIn,
      uploadedOptIn.address == payload.address
    else {
      return nil
    }
    return uploadedOptIn.optedOut
  }

  /// Whether a token event with `fingerprint` should be queued.
  func shouldQueueEvent(
    fingerprint: String,
    now: Date
  ) -> Bool {
    if let pendingEvent = pendingEvent {
      // The same state is on its way. A different one would land after the
      // last one sent, so this has to follow it even if it matches that.
      return pendingEvent.fingerprint != fingerprint
    }
    return NotificationTokenManager.shouldSend(
      fingerprint: fingerprint,
      lastSent: lastSent,
      now: now
    )
  }
}
