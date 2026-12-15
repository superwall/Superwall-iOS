//
//  File.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 19/09/2024.
//
// swiftlint:disable function_body_length

import Foundation
import StoreKit

protocol ReceiptManagerType: AnyObject {
  var purchases: Set<Purchase> { get async }
  var transactionReceipts: [TransactionReceipt] { get async }
  var latestSubscriptionPeriodType: LatestSubscription.PeriodType? { get async }
  var latestSubscriptionWillAutoRenew: Bool? { get async }
  var latestSubscriptionState: LatestSubscription.State? { get async }
  /// Whether the active subscription groups have to be read off fetched products.
  /// StoreKit 1 receipts don't carry a subscription group ID, so SK1 fetches the
  /// purchased products to find them (and to seed its intro-offer eligibility).
  /// StoreKit 2 transactions carry the group ID, so SK2 skips that fetch.
  var loadsSubscriptionGroupsFromProducts: Bool { get }

  func loadIntroOfferEligibility(forProducts storeProducts: Set<StoreProduct>) async
  /// Replaces the in-memory purchases with ones rebuilt from the previous launch's
  /// customer info. The next `loadPurchases` overwrites them.
  func seedPurchases(_ purchases: Set<Purchase>) async
  func loadPurchases(serverEntitlementsByProductId: [String: Set<Entitlement>]) async -> PurchaseSnapshot
  func isEligibleForIntroOffer(_ storeProduct: StoreProduct) async -> Bool
}

struct PurchaseSnapshot {
  let purchases: Set<Purchase>
  let customerInfo: CustomerInfo
}

actor SK2ReceiptManager: ReceiptManagerType {
  nonisolated let loadsSubscriptionGroupsFromProducts = false
  /// Resolves intro-offer eligibility live from StoreKit. Injectable so tests can
  /// verify eligibility is re-evaluated on every call rather than cached.
  private let resolveIntroOfferEligibility: @Sendable (StoreProduct) async -> Bool
  var purchases: Set<Purchase>
  var transactionReceipts: [TransactionReceipt]
  var latestSubscriptionPeriodType: LatestSubscription.PeriodType?
  var latestSubscriptionWillAutoRenew: Bool?
  var latestSubscriptionState: LatestSubscription.State?

  init(
    purchases: Set<Purchase> = [],
    transactionReceipts: [TransactionReceipt] = [],
    latestSubscriptionPeriodType: LatestSubscription.PeriodType? = nil,
    latestSubscriptionWillAutoRenew: Bool? = nil,
    latestSubscriptionState: LatestSubscription.State? = nil,
    resolveIntroOfferEligibility: @escaping @Sendable (StoreProduct) async -> Bool
      = { await SK2ReceiptManager.liveIntroOfferEligibility(for: $0) }
  ) {
    self.purchases = purchases
    self.transactionReceipts = transactionReceipts
    self.latestSubscriptionPeriodType = latestSubscriptionPeriodType
    self.latestSubscriptionWillAutoRenew = latestSubscriptionWillAutoRenew
    self.latestSubscriptionState = latestSubscriptionState
    self.resolveIntroOfferEligibility = resolveIntroOfferEligibility
  }

  /// No-op for StoreKit 2.
  ///
  /// Eligibility is resolved live in `isEligibleForIntroOffer(_:)` on every call
  /// rather than pre-warmed into a cache. The previous cache froze eligibility for
  /// the lifetime of the process — it survived `reset()` and user identity switches —
  /// which could surface a free trial that Apple would not actually grant.
  func loadIntroOfferEligibility(forProducts _: Set<StoreProduct>) async {}

  func seedPurchases(_ purchases: Set<Purchase>) {
    self.purchases = purchases
  }

  func loadPurchases(serverEntitlementsByProductId: [String: Set<Entitlement>]) async -> PurchaseSnapshot {
    var purchases: Set<Purchase> = []
    var originalTransactionIds: Set<UInt64> = []
    transactionReceipts = []
    let enableExperimentalDeviceVariables = Superwall.shared.options.enableExperimentalDeviceVariables

    // per-entitlement groupings
    var entitlementsByProductId: [String: Set<Entitlement>] = [:]
    var productIdsByEntitlementId: [String: Set<String>] = [:]
    var txnsPerEntitlement: [String: [Transaction]] = [:]
    var nonSubscriptions: [NonSubscriptionTransaction] = []
    var subscriptions: [SubscriptionTransaction] = []

    for (productId, serverEntitlements) in serverEntitlementsByProductId {
      for entitlement in serverEntitlements {
        // Collect all productIds for this entitlement ID
        productIdsByEntitlementId[entitlement.id, default: []].insert(productId)

        let allProductIds = productIdsByEntitlementId[entitlement.id] ?? [productId]

        entitlementsByProductId[productId, default: []].insert(
          Entitlement(
            id: entitlement.id,
            type: entitlement.type,
            isActive: false,  // Will be set to true by EntitlementProcessor if there are transactions
            productIds: allProductIds,
            store: entitlement.store
          )
        )
      }
    }

    // 1️⃣ FIRST PASS: collect txns & receipts & purchases
    var allVerifiedTransactions: [Transaction] = []

    for await verificationResult in Transaction.all {
      switch verificationResult {
      case .verified(let txn):
        allVerifiedTransactions.append(txn)

        // Get the entitlements for a purchased product.
        if let serverEntitlements = serverEntitlementsByProductId[txn.productID] {
          // Map transactions and their product IDs to each entitlement.
          for entitlement in serverEntitlements {
            txnsPerEntitlement[entitlement.id, default: []].append(txn)
          }
        }

        // first receipt per original txn
        let originalTxnId = verificationResult.underlyingTransaction.originalID
        if originalTxnId == txn.id,
          !originalTransactionIds.contains(originalTxnId) {
          transactionReceipts.append(
            TransactionReceipt(jwsRepresentation: verificationResult.jwsRepresentation)
          )
          originalTransactionIds.insert(originalTxnId)
        }

        // record purchase
        let isActive = isAnyTransactionActive([txn])
        purchases.insert(
          Purchase(
            id: txn.productID,
            isActive: isActive,
            purchaseDate: txn.purchaseDate
          )
        )
      case let .unverified(txn, error):
        Logger.debug(
          logLevel: .warn,
          scope: .transactions,
          message: "The purchased transactions contain an unverified transaction"
            + ": \(txn.debugDescription). \(error.localizedDescription)"
        )
      }
    }

    // Process transactions using shared EntitlementProcessor
    let (processedNonSubscriptions, processedSubscriptions) = EntitlementProcessor.processTransactions(
      from: allVerifiedTransactions
    )
    nonSubscriptions = processedNonSubscriptions
    subscriptions = processedSubscriptions

    // 2️⃣ & 3️⃣ SECOND AND THIRD PASS: use enhanced EntitlementProcessor
    var capturedState: LatestSubscription.State?
    var capturedWillRenew: Bool?
    var capturedOfferType: LatestSubscription.OfferType?

    var lapsedProductIds: Set<String> = []

    entitlementsByProductId = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: txnsPerEntitlement,
      rawEntitlementsByProductId: entitlementsByProductId,
      productIdsByEntitlementId: productIdsByEntitlementId,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: StoreKitSubscriptionStatusProvider(),
      enableExperimentalDeviceVariables: enableExperimentalDeviceVariables,
      onLatestSubscriptionUpdate: { state, willRenew, offerType in
        capturedState = state
        capturedWillRenew = willRenew
        capturedOfferType = offerType
      },
      onLapsedProductIds: { lapsedProductIds = $0 }
    )

    purchases = Self.correctPurchases(
      purchases,
      entitlementsByProductId: entitlementsByProductId,
      subscriptions: subscriptions,
      lapsedProductIds: lapsedProductIds
    )

    // Update actor-isolated properties after the async call
    if enableExperimentalDeviceVariables {
      latestSubscriptionState = capturedState
      latestSubscriptionWillAutoRenew = capturedWillRenew
      latestSubscriptionPeriodType = capturedOfferType
    }

    var entitlements = entitlementsByProductId.values
      .flatMap { $0 }
    entitlements = Array(Entitlement.mergePrioritized(entitlements))
      .sorted { $0.id < $1.id }

    self.purchases = purchases
    let customerInfo = CustomerInfo(
      subscriptions: subscriptions.reversed(),
      nonSubscriptions: nonSubscriptions.reversed(),
      entitlements: entitlements
    )

    return PurchaseSnapshot(
      purchases: purchases,
      customerInfo: customerInfo
    )
  }


  /// Corrects purchase active status using subscription-level state.
  ///
  /// A refund may revoke the subscription but individual transactions in
  /// Transaction.all may still appear active (no revocationDate). The
  /// state from subscriptionStatus is authoritative for its subscription
  /// group, so a purchase is marked inactive if its group grants nothing
  /// (`lapsedProductIds`) or all entitlements for its product are
  /// revoked/expired. Another group keeping the same entitlement active
  /// doesn't make a refunded purchase active.
  ///
  /// The reverse holds in a billing grace period: the latest transaction
  /// has expired, but Apple keeps the subscriber's access, so its purchase
  /// is marked active. The subscription status is derived from purchases.
  static func correctPurchases(
    _ purchases: Set<Purchase>,
    entitlementsByProductId: [String: Set<Entitlement>],
    subscriptions: [SubscriptionTransaction],
    lapsedProductIds: Set<String>
  ) -> Set<Purchase> {
    var correctedPurchases: Set<Purchase> = []
    for purchase in purchases {
      let productEntitlements = entitlementsByProductId[purchase.id] ?? []
      let allRevokedOrExpired = !productEntitlements.isEmpty && productEntitlements.allSatisfy {
        !$0.isActive
      }
      let isLapsed = allRevokedOrExpired || lapsedProductIds.contains(purchase.id)
      let isInGracePeriod = subscriptions.contains {
        $0.isInGracePeriod
          && $0.productId == purchase.id
          && $0.purchaseDate == purchase.purchaseDate
      }
      if isInGracePeriod && !purchase.isActive {
        correctedPurchases.insert(
          Purchase(id: purchase.id, isActive: true, purchaseDate: purchase.purchaseDate)
        )
      } else if isLapsed && purchase.isActive {
        correctedPurchases.insert(
          Purchase(id: purchase.id, isActive: false, purchaseDate: purchase.purchaseDate)
        )
      } else {
        correctedPurchases.insert(purchase)
      }
    }
    return correctedPurchases
  }

  private func isAnyTransactionActive(_ transactions: [Transaction]) -> Bool {
    let now = Date()

    return transactions.contains { txn in
      guard txn.revocationDate == nil else {
        return false
      }
      if let expiration = txn.expirationDate {
        return expiration > now
      }
      return txn.productType == .nonConsumable
    }
  }

  private func latestExpirationDate(from transactions: [Transaction]) -> Date? {
    var latestExpiration: Date?

    for txn in transactions {
      switch txn.productType {
      case .autoRenewable,
        .nonRenewable:
        guard txn.revocationDate == nil else { continue }
        if let expiration = txn.expirationDate {
          latestExpiration = latestExpiration.map { max($0, expiration) } ?? expiration
        }
      case .nonConsumable:
        // If it's lifetime, it never expires - return nil
        return nil
      default:
        continue
      }
    }

    return latestExpiration
  }

  /// Determines whether `storeProduct` is eligible for an introductory offer.
  ///
  /// Always resolved live (never cached): eligibility can change after a purchase
  /// or a user identity switch via `reset()`, and a stale value would surface a
  /// free trial that Apple won't grant.
  func isEligibleForIntroOffer(_ storeProduct: StoreProduct) async -> Bool {
    return await resolveIntroOfferEligibility(storeProduct)
  }

  /// Live intro-offer eligibility query backed by StoreKit 2. This is the default
  /// resolver injected into `init`; tests can substitute their own.
  static func liveIntroOfferEligibility(for storeProduct: StoreProduct) async -> Bool {
    guard let product = storeProduct.product as? SK2StoreProduct else {
      return false
    }
    guard product.hasFreeTrial else {
      return false
    }
    let sk2Product = product.underlyingSK2Product
    guard let renewableSubscription = sk2Product.subscription else {
      // Technically this is covered in hasFreeTrial, but good for unwrapping subscription
      return false
    }
    return await renewableSubscription.isEligibleForIntroOffer
  }
}
