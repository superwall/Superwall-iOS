//
//  SubscriptionStatusChange.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 2026-09-03.
//

import Foundation

/// What prompted a publish of ``Superwall/subscriptionStatus``.
///
/// The four cases are the only ways the published status can change, and
/// each carries exactly what that path knows: the two assignments carry a
/// new status, a grant change carries the new granted entitlements, which
/// leave the assigned status alone and only change what merges into it, and
/// a test mode change carries nothing.
enum SubscriptionStatusChange {
  /// The developer assigned ``Superwall/subscriptionStatus`` directly.
  case developerAssignment(SubscriptionStatus)

  /// The SDK assigned a status it worked out itself — device + web
  /// entitlements, the cold-launch restore, or test mode.
  case sdkAssignment(SubscriptionStatus)

  /// ``Superwall/grantedEntitlements`` changed, so the status is republished
  /// from the assigned value it already had.
  case grantChange(Set<Entitlement>)

  /// Test mode changed what it replaces the status with, or turned off, so
  /// the status is republished from the assigned value it already had. Used
  /// with a purchase controller, whose assigned status test mode leaves
  /// alone.
  case testModeChange
}
