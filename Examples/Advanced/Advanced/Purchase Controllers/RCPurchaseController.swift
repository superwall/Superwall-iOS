// swiftlint:disable all
//
//  RCPurchaseController.swift
//  Advanced
//
//  Created by Yusuf Tor on 13/12/24.
//

import Combine
import StoreKit
import SuperwallKit
import RevenueCat

enum PurchasingError: LocalizedError {
  case sk2ProductNotFound
  case monthlyPlanNotFound(String)

  var errorDescription: String? {
    switch self {
    case .sk2ProductNotFound:
      return "Superwall didn't pass a StoreKit 2 product to purchase. Are you sure you're not "
        + "configuring Superwall with a SuperwallOption to use StoreKit 1?"
    case .monthlyPlanNotFound(let productId):
      return "RevenueCat didn't return a monthly billing plan for \(productId)."
    }
  }
}

// MARK: Quickstart (v4.0.0+)
/// 1. Copy this file into your app
/// 2. Create an `RCPurchaseController` wherever Superwall and RevenueCat are being initialized.
///   `let purchaseController = RCPurchaseController()`
/// 3. First, configure Superwall. Pass in the `purchaseController` you just created.
///   `Superwall.configure(apiKey: "superwall_api_key", purchaseController: purchaseController)`
/// 4. Second, configure RevenueCat.
///   `Purchases.configure(withAPIKey: "revenuecat_api_key")`
/// 5. Third, Keep Superwall's subscription status up-to-date with RevenueCat's.
///   `purchaseController.syncSubscriptionStatus()`
final class RCPurchaseController: PurchaseController {
  // MARK: Sync Subscription Status
  /// Makes sure that Superwall knows the customer's subscription status by
  /// changing `Superwall.shared.subscriptionStatus`
  func syncSubscriptionStatus() {
    assert(Purchases.isConfigured, "You must configure RevenueCat before calling this method.")

    // Listen to RevenueCat customerInfo changes
    Task {
      for await customerInfo in Purchases.shared.customerInfoStream {
        let rcEntitlements = Set(customerInfo.entitlements.activeInCurrentEnvironment.keys.map {
          Entitlement(id: $0)
        })
        await updateSubscriptionStatus(with: rcEntitlements)
      }
    }

    // Listen to Superwall customerInfo changes (for web entitlements)
    Task {
      for await _ in Superwall.shared.customerInfoStream {
        // Get current RC entitlements
        guard let currentRCCustomerInfo = try? await Purchases.shared.customerInfo() else {
          continue
        }
        let rcEntitlements = Set(currentRCCustomerInfo.entitlements.activeInCurrentEnvironment.keys.map {
          Entitlement(id: $0)
        })
        await updateSubscriptionStatus(with: rcEntitlements)
      }
    }
  }

  /// Merges RevenueCat entitlements with Superwall web entitlements and updates subscription status
  private func updateSubscriptionStatus(with rcEntitlements: Set<Entitlement>) async {
    // Get web entitlements from Superwall
    let webEntitlements = Superwall.shared.entitlements.web

    // Merge them
    let allEntitlements = rcEntitlements.union(webEntitlements)

    await MainActor.run {
      Superwall.shared.subscriptionStatus = .active(allEntitlements)
    }
  }

  // MARK: Handle Purchases
  /// Makes a purchase with RevenueCat and returns its result. This gets called when
  /// someone tries to purchase a product on one of your paywalls.
  func purchase(product: SuperwallKit.StoreProduct) async -> PurchaseResult {
    do {
      guard let sk2Product = product.sk2Product else {
        throw PurchasingError.sk2ProductNotFound
      }
      let storeProduct = try await revenueCatProduct(for: product, sk2Product: sk2Product)
      let revenueCatResult = try await Purchases.shared.purchase(product: storeProduct)
      if revenueCatResult.userCancelled {
        return .cancelled
      } else {
        return .purchased
      }
    } catch let error as ErrorCode {
      if error == .paymentPendingError {
        return .pending
      } else {
        return .failed(error)
      }
    } catch {
      return .failed(error)
    }
  }

  /// Returns the RevenueCat product to purchase.
  ///
  /// A yearly subscription paid monthly is the same App Store product as the one paid up front,
  /// so RevenueCat tells them apart by the identifier: `product_id:monthly` is the monthly
  /// billing plan. Needs RevenueCat 5.76.0+.
  private func revenueCatProduct(
    for product: SuperwallKit.StoreProduct,
    sk2Product: StoreKit.Product
  ) async throws -> RevenueCat.StoreProduct {
    if product.billingPlanType != .monthly {
      return RevenueCat.StoreProduct(sk2Product: sk2Product)
    }
    let monthlyPlanId = "\(product.productIdentifier):monthly"
    guard let storeProduct = await Purchases.shared.products([monthlyPlanId]).first else {
      throw PurchasingError.monthlyPlanNotFound(product.productIdentifier)
    }
    return storeProduct
  }

  // MARK: Handle Restores
  /// Makes a restore with RevenueCat and returns `.restored`, unless an error is thrown.
  /// This gets called when someone tries to restore purchases on one of your paywalls.
  func restorePurchases() async -> RestorationResult {
    do {
      _ = try await Purchases.shared.restorePurchases()
      return .restored
    } catch let error {
      return .failed(error)
    }
  }
}

