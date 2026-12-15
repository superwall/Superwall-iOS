//
//  File.swift
//  
//
//  Created by Yusuf Tör on 20/04/2022.
//

import Foundation

/// A protocol that defines a placement that is trackable.
protocol Trackable {
  /// The string representation of the name.
  ///
  /// For  a `TrackableSuperwallEvent`,  this is the raw value of a ``SuperwallEvent`` assigned to it.
  var rawName: String { get }
  /// Parameters that can be used in audience filters. Do not include $ signs in parameter names as they will be dropped.
  var audienceFilterParams: [String: Any] { get }
  /// Determines whether the placement has the potential to trigger a paywall. Defaults to true.
  var canImplicitlyTriggerPaywall: Bool { get }
  /// Whether the event goes up as soon as it's tracked, in a request of its own,
  /// instead of with the next batch. For an event big enough that a request the
  /// server turns away shouldn't take other events with it. Defaults to false.
  var isSentInOwnRequest: Bool { get }
  /// The user the event is for, when it's tracked some time after what it
  /// reports and another user may have replaced them by then. Defaults to
  /// `nil`, which is the user when it's tracked.
  var identity: EventIdentity? { get }

  /// Parameters that are marked with a $ when sent back to the server to be recognised as Superwall parameters.
  func getSuperwallParameters() async -> [String: Any]
}

extension Trackable {
  var isSentInOwnRequest: Bool {
    return false
  }

  var identity: EventIdentity? {
    return nil
  }
}
