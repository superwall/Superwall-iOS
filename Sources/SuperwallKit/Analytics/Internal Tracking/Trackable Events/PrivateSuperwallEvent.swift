//
//  PrivateSuperwallEvent.swift
//  SuperwallKit
//
//  Created by Jake Mor on 23/10/2026.
//

import Foundation

/// An event the SDK sends to Superwall only.
///
/// Unlike a ``TrackableSuperwallEvent``, it has no public ``SuperwallEvent`` case,
/// never reaches `SuperwallDelegate.handleSuperwallEvent(withInfo:)` and can't
/// trigger a paywall. Apps often forward every delegate event to their own
/// analytics, so anything that's only useful to Superwall goes here.
///
/// Its ``Trackable/audienceFilterParams`` are sent with the event exactly as
/// they're keyed: unlike Superwall parameters they aren't given a `$` prefix,
/// and the events encoder leaves dictionary keys alone.
protocol TrackablePrivateEvent: Trackable {
  /// Whether the event is still sent while `eventTrackingBehavior` is `.none`.
  ///
  /// Only for an event that makes Superwall do less with the device, such as
  /// an opt-out of notifications. Defaults to `false`.
  var isSentWhenTrackingIsOff: Bool { get }

  /// The event's `created_at`, when that isn't the time it's tracked: when what
  /// it reports happened, or a time that orders it against others of its kind.
  /// Defaults to `nil`.
  var occurredAt: Date? { get }
}

extension TrackablePrivateEvent {
  var isSentWhenTrackingIsOff: Bool {
    return false
  }

  var occurredAt: Date? {
    return nil
  }

  var canImplicitlyTriggerPaywall: Bool {
    return false
  }

  func getSuperwallParameters() async -> [String: Any] {
    return [:]
  }
}

enum PrivateSuperwallEvent {
  /// The names of every private event. Their parameters are left out of the logs,
  /// which reach the app's logging delegate.
  static let names: Set<String> = [
    SDKEnvironment.name,
    NotificationToken.name,
    NotificationOpen.name
  ]

  /// The private event names an app can't use for a placement of its own. The
  /// notification events aren't among them: apps may already have placements
  /// with those names, which the collector tells apart from the SDK's.
  static let reservedNames: Set<String> = [SDKEnvironment.name]

  /// The third-party SDKs linked into the app, sent on app open when they've
  /// changed. See ``SDKEnvironmentInfo``.
  struct SDKEnvironment: TrackablePrivateEvent {
    static let name = "sdk_environment"
    let rawName = SDKEnvironment.name
    /// With every class name's hash in it, it can run to hundreds of kilobytes.
    let isSentInOwnRequest = true
    let info: SDKEnvironmentInfo
    var audienceFilterParams: [String: Any] = [:]

    func getSuperwallParameters() async -> [String: Any] {
      return info.toDictionary()
    }
  }

  /// Reports the device's push token and notification permission, so
  /// Superwall can send the device notifications.
  ///
  /// The collector routes this by name to its own topic, keeping the token out
  /// of the analytics tables.
  struct NotificationToken: TrackablePrivateEvent {
    static let name = "notification_token"

    let payload: NotificationTokenPayload
    /// Superwall keeps the token event with the latest `created_at`, so the
    /// manager gives each one a later time than the last.
    let occurredAt: Date?
    /// `true` only for an opt-out of a token already sent to Superwall while
    /// tracking was on, carrying what that event did: it stops Superwall
    /// sending to the device and tells it nothing new.
    let isSentWhenTrackingIsOff: Bool

    init(
      payload: NotificationTokenPayload,
      occurredAt: Date? = nil,
      isSentWhenTrackingIsOff: Bool = false
    ) {
      self.payload = payload
      self.occurredAt = occurredAt
      self.isSentWhenTrackingIsOff = isSentWhenTrackingIsOff
    }

    var rawName: String {
      return Self.name
    }

    var audienceFilterParams: [String: Any] {
      return payload.parameters
    }
  }

  /// Tracked when the user opens a notification that Superwall sent.
  struct NotificationOpen: TrackablePrivateEvent, Codable, Equatable {
    static let name = "notification_open"

    let sendId: String
    let contactPointId: String?
    /// When the user opened the notification. The open can be sent later than
    /// this, once config has arrived.
    let openedAt: Date

    var rawName: String {
      return Self.name
    }

    var occurredAt: Date? {
      return openedAt
    }

    var audienceFilterParams: [String: Any] {
      var parameters: [String: Any] = ["sendId": sendId]
      if let contactPointId = contactPointId {
        parameters["contactPointId"] = contactPointId
      }
      return parameters
    }
  }
}
