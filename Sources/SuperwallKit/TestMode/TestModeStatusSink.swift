//
//  TestModeStatusSink.swift
//  SuperwallKit
//
//  Created by Superwall on 06/11/2026.
//

import Foundation

/// Where ``TestModeManager`` sends the subscription status and customer info
/// test mode keeps. Replaced in tests.
protocol TestModeStatusSink {
  @MainActor
  func send(customerInfo: CustomerInfo, status: SubscriptionStatus)

  /// Test mode turned off, so its entitlements must not stay as the status.
  @MainActor
  func sendTestModeEnded()
}

/// Sends test mode's status and customer info to `Superwall.shared`.
struct SuperwallTestModeStatusSink: TestModeStatusSink {
  /// Replaced in tests.
  var superwall: () -> Superwall = { Superwall.shared }
  /// An external purchase controller owns the assigned status. Test mode
  /// only covers it, so the status goes back to what the controller last
  /// assigned once test mode turns off.
  var hasExternalPurchaseController: () -> Bool = { false }
  var grantedEntitlements: () -> Set<Entitlement> = { [] }

  @MainActor
  func send(customerInfo: CustomerInfo, status: SubscriptionStatus) {
    let superwall = superwall()
    superwall.customerInfo = customerInfo
    if hasExternalPurchaseController() {
      superwall.publishSubscriptionStatus(.testModeChange)
      return
    }
    superwall.setSubscriptionStatus(assigned: status)
  }

  @MainActor
  func sendTestModeEnded() {
    let superwall = superwall()
    if hasExternalPurchaseController() {
      // The purchase controller may only assign a status when its own
      // purchases change, so the one it last assigned is published again.
      superwall.publishSubscriptionStatus(.testModeChange)
      return
    }
    superwall.setSubscriptionStatus(assigned: .inactive)
    // Granted entitlements survive test mode, so the customer info has to
    // keep carrying them while the status does.
    superwall.customerInfo = CustomerInfo(
      subscriptions: [],
      nonSubscriptions: [],
      entitlements: []
    ).merging(with: .blank(), granting: grantedEntitlements())
  }
}
