//
//  TestModeTransactionHandler.swift
//  Superwall
//
//  Created by Claude on 2026-01-27.
//

#if canImport(WebKit)
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Handles purchase and restore flows in test mode.
///
/// Instead of calling StoreKit or the purchase controller, this presents
/// a UI for the user to choose the simulated outcome (purchase/abandon/fail).
final class TestModeTransactionHandler {
  private let testModeManager: TestModeManager

  init(testModeManager: TestModeManager) {
    self.testModeManager = testModeManager
  }

  /// Handles a purchase in test mode by presenting the drawer and returning a `PurchaseResult`.
  @MainActor
  func handlePurchase(
    product: StoreProduct,
    purchaseSource: PurchaseSource
  ) async -> PurchaseResult {
    guard let viewController = PlatformViewController.topMostViewController else {
      return .failed(PurchaseError.productUnavailable)
    }

    // Read once, so the products and the override come from the same state.
    let session = testModeManager.state.session

    // Find entitlements for this product from test mode products
    let productEntitlements = session?.products
      .first { $0.identifier == product.productIdentifier }?
      .entitlements ?? []
    let entitlementIds = productEntitlements.map { $0.identifier }

    let freeTrialOverride = session?.freeTrialOverride ?? .useDefault
    let showFreeTrial = freeTrialOverride.showsFreeTrial(for: product)

    let result = await withCheckedContinuation { (continuation: CheckedContinuation<TestModePurchaseResult, Never>) in
      TestModePurchaseDrawer.present(
        product: product,
        entitlements: entitlementIds,
        showFreeTrial: showFreeTrial,
        from: viewController
      ) { result in
        continuation.resume(returning: result)
      }
    }

    return await finishPurchase(
      result,
      of: product,
      entitlementIds: entitlementIds,
      showFreeTrial: showFreeTrial
    )
  }

  /// Applies what the tester chose in the purchase drawer.
  @MainActor
  func finishPurchase(
    _ result: TestModePurchaseResult,
    of product: StoreProduct,
    entitlementIds: [String],
    showFreeTrial: Bool
  ) async -> PurchaseResult {
    switch result {
    case .purchased:
      let change = testModeManager.dispatch(.purchased(entitlementIds: Set(entitlementIds)))
      // Test mode turned off while the drawer was open, so nothing was bought.
      if !change.before.isActive {
        return .cancelled
      }
      await testModeManager.finishPublishing()
      // Test mode turned off while the purchase was being sent to the rest of
      // the SDK, so the tester doesn't have what they bought.
      if testModeManager.sessionId != change.after.session?.id {
        return .cancelled
      }

      // Track free trial start if free trial is shown (respecting override)
      if showFreeTrial {
        await Superwall.shared.track(
          InternalSuperwallEvent.FreeTrialStart(
            paywallInfo: .empty(),
            product: product,
            transaction: nil
          )
        )
      }

      return .purchased
    case .abandoned:
      return .cancelled
    case .failed:
      return .failed(PurchaseError.testModeFailure)
    }
  }

  /// Handles a restore in test mode by presenting an entitlement picker drawer.
  ///
  /// Returns `.restored` when the user confirms (with or without entitlements),
  /// or `.failed(nil)` when the user cancels.
  @MainActor
  func handleRestore() async -> RestorationResult {
    guard let viewController = PlatformViewController.topMostViewController else {
      return .failed(nil)
    }

    // Collect unique entitlement IDs across all products
    var seen = Set<String>()
    var uniqueEntitlementIds: [String] = []
    for product in testModeManager.products {
      for entitlement in product.entitlements where seen.insert(entitlement.identifier).inserted {
        uniqueEntitlementIds.append(entitlement.identifier)
      }
    }

    let result = await withCheckedContinuation { (continuation: CheckedContinuation<TestModeRestoreResult, Never>) in
      TestModeRestoreDrawer.present(
        availableEntitlements: uniqueEntitlementIds,
        from: viewController
      ) { result in
        continuation.resume(returning: result)
      }
    }

    return await finishRestore(result)
  }

  /// Applies what the tester chose in the restore drawer.
  @MainActor
  func finishRestore(_ result: TestModeRestoreResult) async -> RestorationResult {
    switch result {
    case .restored(let entitlements):
      let change = testModeManager.dispatch(.restored(entitlements))
      // Test mode turned off while the drawer was open, so nothing was restored.
      if !change.before.isActive {
        return .failed(nil)
      }
      await testModeManager.finishPublishing()
      // Test mode turned off while the restore was being sent to the rest of
      // the SDK, so the tester doesn't have what they restored.
      if testModeManager.sessionId != change.after.session?.id {
        return .failed(nil)
      }

      // Only count as restored if there are active entitlements
      let hasActive = entitlements.contains { $0.isActive }
      return hasActive ? .restored : .failed(nil)
    case .cancelled:
      return .failed(nil)
    }
  }
}
#endif
