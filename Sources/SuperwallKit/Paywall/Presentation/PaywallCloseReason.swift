//
//  File.swift
//  
//
//  Created by Jake Mor on 4/29/23.
//

import Foundation

/// An enum whose cases indicate why the paywall was closed.
@objc(SWKPaywallCloseReason)
public enum PaywallCloseReason: Int, Codable, Equatable, Sendable, CustomStringConvertible {
  /// The paywall was closed by the SDK or by your app, rather than by the user
  /// closing a paywall that had loaded.
  ///
  /// This is the reason after a purchase or a restore, when the paywall closes to
  /// open a deep link, when your app calls `Superwall.shared.dismiss()`, when the
  /// user closes a paywall before it has finished loading and, on macOS, when the
  /// window the paywall is shown over closes. The ``PaywallResult`` tells a
  /// purchase or a restore from the others, which all give ``PaywallResult/declined``.
  case systemLogic

  /// The paywall was automatically closed because another paywall will show.
  ///
  /// This prevents ``Superwall/register(placement:params:handler:feature:)`` `feature`
  /// block from executing on dismiss of the paywall, because another paywall is set to show
  case forNextPaywall

  /// The paywall was closed because the webview couldn't be loaded.
  ///
  /// If this happens for a gated paywall, the ``PaywallPresentationHandler/onError(_:)``
  /// handler will be called. If it's for a non-gated paywall, the feature block will be called.
  case webViewFailedToLoad

  /// The paywall was closed because the user tapped the close button or dragged to dismiss.
  case manualClose

  /// The paywall hasn't been closed yet.
  case none

  public var description: String {
    switch self {
    case .systemLogic:
      return "systemLogic"
    case .forNextPaywall:
      return "forNextPaywall"
    case .webViewFailedToLoad:
      return "webViewFailedToLoad"
    case .manualClose:
      return "manualClose"
    case .none:
      return "none"
    }
  }

  /// Indicates whether the paywall state publisher should receive a completion.
  var stateShouldComplete: Bool {
    switch self {
    case .forNextPaywall:
      return false
    default:
      return true
    }
  }
}
