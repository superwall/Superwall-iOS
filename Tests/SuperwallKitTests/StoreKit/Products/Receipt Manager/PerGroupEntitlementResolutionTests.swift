//
//  PerGroupEntitlementResolutionTests.swift
//  SuperwallKitTests
//
//  Created by Claude on 03/09/2026.
//

import Testing
import Foundation
import StoreKit
@testable import SuperwallKit

/// Covers entitlements that are granted by more than one independent source —
/// two subscription groups, or a subscription alongside a lifetime purchase.
/// Each source has to resolve on its own: a refund in one group must not cancel
/// out a paid, active subscription in another.
@Suite("Per-group entitlement resolution")
struct PerGroupEntitlementResolutionTests {
  // MARK: - Helpers

  private struct MockTransaction: EntitlementTransaction {
    let productId: String
    let transactionId: String
    let purchaseDate: Date
    let originalPurchaseDate: Date
    let expirationDate: Date?
    let isRevoked: Bool
    let entitlementProductType: EntitlementTransactionType
    let willRenew: Bool
    let renewedAt: Date?
    let isInGracePeriod: Bool
    let isInBillingRetryPeriod: Bool
    let isActive: Bool
    let offerType: LatestSubscription.OfferType?
    let subscriptionGroupId: String?
  }

  private func makeTransaction(
    productId: String,
    transactionId: String,
    subscriptionGroupId: String?,
    purchaseDate: Date,
    originalPurchaseDate: Date? = nil,
    expirationDate: Date? = nil,
    isRevoked: Bool = false,
    productType: EntitlementTransactionType = .autoRenewable,
    willRenew: Bool = true,
    offerType: LatestSubscription.OfferType? = nil
  ) -> MockTransaction {
    return MockTransaction(
      productId: productId,
      transactionId: transactionId,
      purchaseDate: purchaseDate,
      originalPurchaseDate: originalPurchaseDate ?? purchaseDate,
      expirationDate: expirationDate,
      isRevoked: isRevoked,
      entitlementProductType: productType,
      willRenew: willRenew,
      renewedAt: nil,
      isInGracePeriod: false,
      isInBillingRetryPeriod: false,
      isActive: !isRevoked && (expirationDate ?? .distantPast) > Date(),
      offerType: offerType,
      subscriptionGroupId: subscriptionGroupId
    )
  }

  private func makeEntitlement(
    id: String = "premium",
    productIds: Set<String>
  ) -> Entitlement {
    return Entitlement(
      id: id,
      type: .serviceLevel,
      isActive: false,
      productIds: productIds
    )
  }

  private func fixtures(
    for products: Set<String>,
    entitlementId: String = "premium"
  ) -> (raw: [String: Set<Entitlement>], productIds: [String: Set<String>]) {
    let entitlement = makeEntitlement(id: entitlementId, productIds: products)
    var raw: [String: Set<Entitlement>] = [:]
    for product in products {
      raw[product] = Set([entitlement])
    }
    return (raw, [entitlementId: products])
  }

  // MARK: - Grant source partitioning

  @Test("Products in the same subscription group resolve as one source")
  func sameGroupIsOneSource() {
    let baseDate = Date()
    let transactions: [any EntitlementTransaction] = [
      makeTransaction(
        productId: "monthly",
        transactionId: "txn_1",
        subscriptionGroupId: "group_1",
        purchaseDate: baseDate.addingTimeInterval(-7200),
        expirationDate: baseDate.addingTimeInterval(-3600)
      ),
      makeTransaction(
        productId: "yearly",
        transactionId: "txn_2",
        subscriptionGroupId: "group_1",
        purchaseDate: baseDate,
        expirationDate: baseDate.addingTimeInterval(3600)
      )
    ]

    let sources = EntitlementProcessor.grantSources(for: transactions)

    #expect(sources.count == 1)
    #expect(sources.first?.isActive == true)
    // The upgrade replaced the monthly plan, so the source describes the yearly one.
    #expect(sources.first?.latestProductId == "yearly")
    #expect(sources.first?.expiresAt == baseDate.addingTimeInterval(3600))
  }

  @Test("Separate subscription groups resolve as separate sources")
  func separateGroupsAreSeparateSources() {
    let baseDate = Date()
    let transactions: [any EntitlementTransaction] = [
      makeTransaction(
        productId: "monthly",
        transactionId: "txn_1",
        subscriptionGroupId: "group_1",
        purchaseDate: baseDate.addingTimeInterval(-7200),
        expirationDate: baseDate.addingTimeInterval(3600)
      ),
      makeTransaction(
        productId: "yearly",
        transactionId: "txn_2",
        subscriptionGroupId: "group_2",
        purchaseDate: baseDate,
        expirationDate: baseDate.addingTimeInterval(7200)
      )
    ]

    let sources = EntitlementProcessor.grantSources(for: transactions)

    #expect(sources.count == 2)
    #expect(sources.allSatisfy { $0.isActive })
  }

  @Test("Transactions with no subscription group stand alone per product")
  func missingGroupIdFallsBackToProductId() {
    let baseDate = Date()
    let transactions: [any EntitlementTransaction] = [
      makeTransaction(
        productId: "pass_a",
        transactionId: "txn_1",
        subscriptionGroupId: nil,
        purchaseDate: baseDate,
        expirationDate: baseDate.addingTimeInterval(3600),
        productType: .nonRenewable
      ),
      makeTransaction(
        productId: "pass_b",
        transactionId: "txn_2",
        subscriptionGroupId: nil,
        purchaseDate: baseDate,
        expirationDate: baseDate.addingTimeInterval(7200),
        productType: .nonRenewable
      )
    ]

    let sources = EntitlementProcessor.grantSources(for: transactions)

    #expect(sources.count == 2)
  }

  // MARK: - The refund-across-groups scenario

  @Test("A refund in one group leaves the other group's grant intact")
  func refundInOneGroupDoesNotCancelAnother() async {
    let baseDate = Date()

    // Bought first, stalled in billing retry, then refunded. The refund revokes
    // the transaction but leaves its expiry in the future.
    let refunded = makeTransaction(
      productId: "monthly",
      transactionId: "txn_refunded",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-7200),
      expirationDate: baseDate.addingTimeInterval(1800),
      isRevoked: true,
      willRenew: false
    )

    // Bought while the first plan was stuck. Still paid for and active.
    let paid = makeTransaction(
      productId: "yearly",
      transactionId: "txn_paid",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-3600),
      expirationDate: baseDate.addingTimeInterval(86_400)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [refunded, paid])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .revoked, willRenew: false, offerType: nil),
        "group_2": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil)
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [refunded, paid]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == true)
    // The scalars describe the subscription that is actually granting access.
    #expect(entitlement?.latestProductId == "yearly")
    #expect(entitlement?.state == .subscribed)
    #expect(entitlement?.willRenew == true)
    #expect(entitlement?.expiresAt == baseDate.addingTimeInterval(86_400))

    // Both products report the same entitlement.
    #expect(result["monthly"]?.first == entitlement)

    // Each group was resolved on its own rather than one standing in for both.
    #expect(Set(provider.resolvedTransactionIds.all) == Set(["txn_refunded", "txn_paid"]))
  }

  @Test("A refunded group stays harmless even when it holds the newest purchase")
  func refundedGroupWithNewestPurchaseDoesNotCancelAnother() async {
    let baseDate = Date()

    // The yearly plan was bought first...
    let paid = makeTransaction(
      productId: "yearly",
      transactionId: "txn_paid",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-7200),
      expirationDate: baseDate.addingTimeInterval(86_400)
    )

    // ...then the other group recovered from billing retry and renewed *after*
    // it, and only then was refunded. This is the ordering that makes a
    // most-recent-transaction rule pick the revoked group.
    let refunded = makeTransaction(
      productId: "monthly",
      transactionId: "txn_refunded",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-60),
      originalPurchaseDate: baseDate.addingTimeInterval(-100_000),
      expirationDate: baseDate.addingTimeInterval(1800),
      isRevoked: true,
      willRenew: false
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [paid, refunded])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .revoked, willRenew: false, offerType: nil),
        "group_2": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil)
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [paid, refunded]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == true)
    #expect(entitlement?.latestProductId == "yearly")
    #expect(entitlement?.state == .subscribed)
    #expect(entitlement?.willRenew == true)
    #expect(entitlement?.expiresAt == baseDate.addingTimeInterval(86_400))
  }

  @Test("A refund across groups is caught without live status, from dates alone")
  func refundAcrossGroupsResolvesFromDatesAlone() {
    let baseDate = Date()

    // The revoked transaction holds the furthest expiry and the newest purchase.
    let refunded = makeTransaction(
      productId: "monthly",
      transactionId: "txn_refunded",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-60),
      expirationDate: baseDate.addingTimeInterval(200_000),
      isRevoked: true,
      willRenew: false
    )
    let paid = makeTransaction(
      productId: "yearly",
      transactionId: "txn_paid",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-7200),
      expirationDate: baseDate.addingTimeInterval(86_400)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])

    let result = EntitlementProcessor.buildEntitlementsFromTransactions(
      from: ["premium": [refunded, paid]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == true)
    #expect(entitlement?.latestProductId == "yearly")
    // The revoked transaction's expiry must not leak into the entitlement.
    #expect(entitlement?.expiresAt == baseDate.addingTimeInterval(86_400))
  }

  @Test("Every group revoked leaves the entitlement inactive")
  func allGroupsRevokedIsInactive() async {
    let baseDate = Date()
    // Both were refunded, but neither transaction has a revocation date and
    // both still have a future expiry date. Only the groups' statuses say so.
    let first = makeTransaction(
      productId: "monthly",
      transactionId: "txn_1",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-7200),
      expirationDate: baseDate.addingTimeInterval(1800),
      willRenew: false
    )
    let second = makeTransaction(
      productId: "yearly",
      transactionId: "txn_2",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-3600),
      expirationDate: baseDate.addingTimeInterval(86_400),
      willRenew: false
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [first, second])

    let provider = MockSubscriptionStatusProvider(
      mockWillAutoRenew: false,
      mockState: .revoked
    )

    var lapsedProductIds: Set<String> = []
    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [first, second]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider,
      onLapsedProductIds: { lapsedProductIds = $0 }
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == false)
    #expect(entitlement?.state == .revoked)
    #expect(lapsedProductIds == ["monthly", "yearly"])
    #expect(subscriptions.allSatisfy { !$0.isActive })
    // With nothing granting access, the scalars fall back to the most recent
    // purchase so the entitlement still reports its last known state.
    #expect(entitlement?.latestProductId == "yearly")
  }

  @Test("A revoked subscription cannot cancel a lifetime purchase")
  func lifetimeSurvivesRevokedSubscription() async {
    let baseDate = Date()
    let lifetime = makeTransaction(
      productId: "lifetime",
      transactionId: "txn_lifetime",
      subscriptionGroupId: nil,
      purchaseDate: baseDate.addingTimeInterval(-100_000),
      productType: .nonConsumable,
      willRenew: false
    )
    let refunded = makeTransaction(
      productId: "monthly",
      transactionId: "txn_refunded",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-60),
      expirationDate: baseDate.addingTimeInterval(1800),
      isRevoked: true,
      willRenew: false
    )

    let (raw, productIds) = fixtures(for: ["lifetime", "monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [lifetime, refunded])

    let provider = MockSubscriptionStatusProvider(
      mockWillAutoRenew: false,
      mockState: .revoked
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [lifetime, refunded]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["lifetime"]?.first
    #expect(entitlement?.isActive == true)
    #expect(entitlement?.isLifetime == true)
    #expect(entitlement?.latestProductId == "lifetime")
    // A lifetime purchase has no subscription group, so its status is never
    // queried and the revoked group's state must not be stamped onto it.
    #expect(entitlement?.state == nil)
    #expect(provider.resolvedTransactionIds.all == ["txn_refunded"])
  }

  // MARK: - Grace period

  @Test("A lapsed subscription in its grace period is still active")
  func gracePeriodIsActive() async {
    let baseDate = Date()

    // In a grace period the expiry has already passed — only the live status
    // says the person still has access.
    let lapsed = makeTransaction(
      productId: "monthly",
      transactionId: "txn_grace",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(-60)
    )

    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [lapsed])

    let provider = MockSubscriptionStatusProvider(
      mockWillAutoRenew: true,
      mockState: .inGracePeriod
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [lapsed]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["monthly"]?.first
    #expect(entitlement?.isActive == true)
    #expect(entitlement?.state == .inGracePeriod)
    #expect(subscriptions.first?.isInGracePeriod == true)
  }

  @Test("A grace period on another product in the group doesn't bring back an entitlement it doesn't unlock")
  func gracePeriodAfterAMoveWithinTheGroup() async {
    let baseDate = Date()
    let gracePeriodExpiresAt = baseDate.addingTimeInterval(259_200)
    // The customer had the pro product, then moved down to basic in the same
    // group. A basic renewal has now failed to bill.
    let oldPro = makeTransaction(
      productId: "pro_monthly",
      transactionId: "txn_pro",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-5_184_000),
      expirationDate: baseDate.addingTimeInterval(-2_592_000),
      willRenew: false
    )
    let lapsedBasic = makeTransaction(
      productId: "basic_monthly",
      transactionId: "txn_basic",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_592_000),
      expirationDate: baseDate.addingTimeInterval(-60)
    )

    let pro = makeEntitlement(id: "pro", productIds: ["pro_monthly"])
    let basic = makeEntitlement(id: "basic", productIds: ["basic_monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [oldPro, lapsedBasic])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          gracePeriodExpiresAt: gracePeriodExpiresAt,
          productId: "basic_monthly"
        )
      ]
    )

    var lapsedProductIds: Set<String> = []
    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["pro": [oldPro], "basic": [lapsedBasic]],
      rawEntitlementsByProductId: ["pro_monthly": Set([pro]), "basic_monthly": Set([basic])],
      productIdsByEntitlementId: ["pro": ["pro_monthly"], "basic": ["basic_monthly"]],
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider,
      onLapsedProductIds: { lapsedProductIds = $0 }
    )

    // The grace period is on basic, so it neither keeps nor describes pro.
    let proEntitlement = result["pro_monthly"]?.first
    #expect(proEntitlement?.isActive == false)
    #expect(proEntitlement?.state == nil)
    #expect(proEntitlement?.isInGracePeriod == nil)
    #expect(proEntitlement?.willRenew == false)

    let basicEntitlement = result["basic_monthly"]?.first
    #expect(basicEntitlement?.isActive == true)
    #expect(basicEntitlement?.state == .inGracePeriod)
    #expect(basicEntitlement?.willRenew == true)
    #expect(basicEntitlement?.expiresAt == gracePeriodExpiresAt)
    #expect(lapsedProductIds == ["pro_monthly"])

    let proRow = subscriptions.first { $0.transactionId == "txn_pro" }
    #expect(proRow?.isActive == false)
    #expect(proRow?.isInGracePeriod == false)
    #expect(proRow?.willRenew == false)
    let basicRow = subscriptions.first { $0.transactionId == "txn_basic" }
    #expect(basicRow?.isActive == true)
    #expect(basicRow?.isInGracePeriod == true)
  }

  @Test("A grace period keeps every entitlement its product unlocks")
  func gracePeriodKeepsEveryEntitlementOfItsProduct() async {
    let baseDate = Date()
    // Pro unlocks both entitlements. The customer moved up from basic, and a
    // pro renewal has now failed to bill.
    let oldBasic = makeTransaction(
      productId: "basic_monthly",
      transactionId: "txn_basic",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-5_184_000),
      expirationDate: baseDate.addingTimeInterval(-2_592_000)
    )
    let lapsedPro = makeTransaction(
      productId: "pro_monthly",
      transactionId: "txn_pro",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_592_000),
      expirationDate: baseDate.addingTimeInterval(-60)
    )

    let pro = makeEntitlement(id: "pro", productIds: ["pro_monthly"])
    let basic = makeEntitlement(id: "basic", productIds: ["basic_monthly", "pro_monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [oldBasic, lapsedPro])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          productId: "pro_monthly"
        )
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["pro": [lapsedPro], "basic": [oldBasic, lapsedPro]],
      rawEntitlementsByProductId: ["pro_monthly": Set([pro, basic]), "basic_monthly": Set([basic])],
      productIdsByEntitlementId: ["pro": ["pro_monthly"], "basic": ["basic_monthly", "pro_monthly"]],
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["pro_monthly"]?.count == 2)
    #expect(result["pro_monthly"]?.allSatisfy { $0.isActive } == true)
    #expect(subscriptions.first { $0.transactionId == "txn_pro" }?.isInGracePeriod == true)
    #expect(subscriptions.first { $0.transactionId == "txn_basic" }?.isActive == false)
  }

  @Test("A grace period after moving down keeps only what the new product unlocks")
  func gracePeriodAfterMovingDownFromAProductThatUnlockedBoth() async {
    let baseDate = Date()
    // Pro unlocks both entitlements and basic unlocks one. The customer moved
    // down to basic, and a basic renewal has now failed to bill.
    let oldPro = makeTransaction(
      productId: "pro_monthly",
      transactionId: "txn_pro",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-5_184_000),
      expirationDate: baseDate.addingTimeInterval(-2_592_000),
      willRenew: false
    )
    let lapsedBasic = makeTransaction(
      productId: "basic_monthly",
      transactionId: "txn_basic",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_592_000),
      expirationDate: baseDate.addingTimeInterval(-60)
    )

    let pro = makeEntitlement(id: "pro", productIds: ["pro_monthly"])
    let basic = makeEntitlement(id: "basic", productIds: ["basic_monthly", "pro_monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [oldPro, lapsedBasic])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          productId: "basic_monthly"
        )
      ]
    )

    var lapsedProductIds: Set<String> = []
    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["pro": [oldPro], "basic": [oldPro, lapsedBasic]],
      rawEntitlementsByProductId: ["pro_monthly": Set([pro, basic]), "basic_monthly": Set([basic])],
      productIdsByEntitlementId: ["pro": ["pro_monthly"], "basic": ["basic_monthly", "pro_monthly"]],
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider,
      onLapsedProductIds: { lapsedProductIds = $0 }
    )

    let entitlements = result["pro_monthly"] ?? []
    #expect(entitlements.first { $0.id == "pro" }?.isActive == false)
    #expect(entitlements.first { $0.id == "basic" }?.isActive == true)
    #expect(entitlements.first { $0.id == "basic" }?.latestProductId == "basic_monthly")
    #expect(lapsedProductIds == ["pro_monthly"])
    #expect(subscriptions.first { $0.transactionId == "txn_pro" }?.isInGracePeriod == false)
    #expect(subscriptions.first { $0.transactionId == "txn_basic" }?.isInGracePeriod == true)
  }

  @Test("A grace period on a product that unlocks the entitlement applies even before its transaction is seen")
  func gracePeriodOnAnUnseenProductThatUnlocksTheEntitlement() async {
    let baseDate = Date()
    let lapsedMonthly = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_592_000),
      expirationDate: baseDate.addingTimeInterval(-60)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [lapsedMonthly])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          productId: "yearly"
        )
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [lapsedMonthly]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["monthly"]?.first?.isActive == true)
    #expect(result["monthly"]?.first?.state == .inGracePeriod)
  }

  @Test("A status for a product that unlocks nothing doesn't describe the old entitlement")
  func statusForAnotherProductDoesNotDescribeTheOldEntitlement() async {
    let baseDate = Date()
    // The customer moved from pro to a product no entitlement is set up for,
    // and is subscribed to that.
    let oldPro = makeTransaction(
      productId: "pro_monthly",
      transactionId: "txn_pro",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-5_184_000),
      expirationDate: baseDate.addingTimeInterval(-2_592_000),
      willRenew: false
    )

    let (raw, productIds) = fixtures(for: ["pro_monthly"], entitlementId: "pro")
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [oldPro])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .subscribed,
          willRenew: true,
          offerType: nil,
          productId: "other_monthly"
        )
      ]
    )

    var capturedState: LatestSubscription.State?
    var capturedWillRenew: Bool?

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["pro": [oldPro]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    ) { state, willRenew, _ in
      capturedState = state
      capturedWillRenew = willRenew
    }

    let entitlement = result["pro_monthly"]?.first
    #expect(entitlement?.isActive == false)
    #expect(entitlement?.state == nil)
    #expect(entitlement?.willRenew == false)
    #expect(subscriptions.first?.willRenew == false)
    // The latest subscription variables still follow the customer's
    // subscription, whichever product it's on.
    #expect(capturedState == .subscribed)
    #expect(capturedWillRenew == true)
  }

  @Test("A grace period in one group keeps the entitlement active on its own")
  func gracePeriodGrantsAlongsideAnExpiredGroup() async {
    let baseDate = Date()
    let expired = makeTransaction(
      productId: "yearly",
      transactionId: "txn_expired",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-100_000),
      expirationDate: baseDate.addingTimeInterval(-1000),
      willRenew: false
    )
    let inGrace = makeTransaction(
      productId: "monthly",
      transactionId: "txn_grace",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(-60)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [expired, inGrace])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .inGracePeriod, willRenew: true, offerType: nil),
        "group_2": ResolvedSubscriptionStatus(state: .expired, willRenew: false, offerType: nil)
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [expired, inGrace]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["monthly"]?.first
    #expect(entitlement?.isActive == true)
    #expect(entitlement?.state == .inGracePeriod)
    #expect(entitlement?.latestProductId == "monthly")
  }

  @Test("An expired group cannot cancel a subscribed group")
  func expiredGroupDoesNotCancelSubscribedGroup() async {
    let baseDate = Date()
    let expired = makeTransaction(
      productId: "monthly",
      transactionId: "txn_expired",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-60),
      expirationDate: baseDate.addingTimeInterval(3600),
      willRenew: false
    )
    let subscribed = makeTransaction(
      productId: "yearly",
      transactionId: "txn_subscribed",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-7200),
      expirationDate: baseDate.addingTimeInterval(86_400)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [expired, subscribed])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        // StoreKit says this group has lapsed even though the transaction's own
        // expiry is still in the future.
        "group_1": ResolvedSubscriptionStatus(state: .expired, willRenew: false, offerType: nil),
        "group_2": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil)
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [expired, subscribed]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == true)
    #expect(entitlement?.state == .subscribed)
    #expect(entitlement?.latestProductId == "yearly")
    #expect(entitlement?.expiresAt == baseDate.addingTimeInterval(86_400))
  }

  // MARK: - Billing retry

  @Test("Billing retry leaves the dates in charge")
  func billingRetryDefersToDates() async {
    let baseDate = Date()
    let stillPaidFor = makeTransaction(
      productId: "monthly",
      transactionId: "txn_paid_for",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(3600)
    )
    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [stillPaidFor])

    let provider = MockSubscriptionStatusProvider(
      mockWillAutoRenew: true,
      mockState: .inBillingRetryPeriod
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [stillPaidFor]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    // The paid-for period has not run out yet, so access continues.
    #expect(result["monthly"]?.first?.isActive == true)
    #expect(result["monthly"]?.first?.state == .inBillingRetryPeriod)
    #expect(subscriptions.first?.isInBillingRetryPeriod == true)
  }

  @Test("Billing retry past the expiry date is inactive")
  func billingRetryPastExpiryIsInactive() async {
    let baseDate = Date()
    let lapsed = makeTransaction(
      productId: "monthly",
      transactionId: "txn_lapsed",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(-60)
    )
    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [lapsed])

    let provider = MockSubscriptionStatusProvider(
      mockWillAutoRenew: true,
      mockState: .inBillingRetryPeriod
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [lapsed]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["monthly"]?.first?.isActive == false)
  }

  // MARK: - Status lookups

  @Test("Each subscription group costs one status lookup")
  func statusIsResolvedOncePerGroup() async {
    let baseDate = Date()
    let older = makeTransaction(
      productId: "monthly",
      transactionId: "txn_1",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-100_000),
      expirationDate: baseDate.addingTimeInterval(-90_000)
    )
    let newer = makeTransaction(
      productId: "monthly",
      transactionId: "txn_2",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-3600),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [older, newer])
    let provider = MockSubscriptionStatusProvider()

    _ = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [older, newer]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    // One group, one lookup — against its newest transaction.
    #expect(provider.resolvedTransactionIds.all == ["txn_2"])
  }

  @Test("Entitlements sharing a subscription group share its status lookup")
  func statusLookupIsSharedAcrossEntitlements() async {
    let baseDate = Date()
    let transaction = makeTransaction(
      productId: "monthly",
      transactionId: "txn_1",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-3600),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let premium = makeEntitlement(id: "premium", productIds: ["monthly"])
    let proTools = makeEntitlement(id: "pro_tools", productIds: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [transaction])
    let provider = MockSubscriptionStatusProvider()

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [transaction], "pro_tools": [transaction]],
      rawEntitlementsByProductId: ["monthly": Set([premium, proTools])],
      productIdsByEntitlementId: ["premium": ["monthly"], "pro_tools": ["monthly"]],
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["monthly"]?.count == 2)
    #expect(result["monthly"]?.allSatisfy { $0.isActive } == true)
    #expect(provider.resolvedTransactionIds.all == ["txn_1"])
  }

  @Test("An unavailable status leaves the date-based resolution alone")
  func missingStatusFallsBackToDates() async {
    let baseDate = Date()
    let active = makeTransaction(
      productId: "monthly",
      transactionId: "txn_1",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-3600),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [active])
    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [:],
      defaultStatus: nil
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [active]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["monthly"]?.first?.isActive == true)
    #expect(result["monthly"]?.first?.state == nil)
  }

  // MARK: - Latest subscription device variables

  @Test("The latest subscription is the most recently bought one, not the longest one")
  func latestSubscriptionFollowsPurchaseRecency() async {
    let baseDate = Date()
    // Bought a year ago, but it runs the furthest into the future.
    let oldYearly = makeTransaction(
      productId: "yearly",
      transactionId: "txn_yearly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-31_536_000),
      expirationDate: baseDate.addingTimeInterval(86_400),
      willRenew: false
    )
    // Bought yesterday, so this is the latest subscription.
    let newMonthly = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [oldYearly, newMonthly])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        // Still active, and with the furthest expiry: picking by time left would
        // report this one's `false` / `.promotional`.
        "group_1": ResolvedSubscriptionStatus(state: .subscribed, willRenew: false, offerType: .promotional),
        "group_2": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: .trial)
      ]
    )

    var capturedState: LatestSubscription.State?
    var capturedWillRenew: Bool?
    var capturedOfferType: LatestSubscription.OfferType?

    _ = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [oldYearly, newMonthly]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    ) { state, willRenew, offerType in
      capturedState = state
      capturedWillRenew = willRenew
      capturedOfferType = offerType
    }

    #expect(capturedState == .subscribed)
    #expect(capturedWillRenew == true)
    #expect(capturedOfferType == .trial)
  }

  @Test("A lapsed group's offer is the offer of the purchase that describes it", arguments: [
    LatestSubscription.OfferType?.none,
    .promotional
  ])
  func lapsedGroupReportsTheOfferOfItsLatestPurchase(
    paidOfferType: LatestSubscription.OfferType?
  ) async {
    let baseDate = Date()
    // A trial that ran out, then a paid purchase that was refunded.
    let trial = makeTransaction(
      productId: "monthly",
      transactionId: "txn_trial",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(-7200),
      offerType: .trial
    )
    let refundedPaid = makeTransaction(
      productId: "yearly",
      transactionId: "txn_paid",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-7200),
      expirationDate: baseDate.addingTimeInterval(86_400),
      isRevoked: true,
      offerType: paidOfferType
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [trial, refundedPaid])

    // The group is asked about through the trial, the purchase that still
    // counts, so the status has the trial's offer.
    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .revoked, willRenew: false, offerType: .trial)
      ]
    )

    var capturedOfferType: LatestSubscription.OfferType? = .trial
    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [trial, refundedPaid]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    ) { _, _, offerType in
      capturedOfferType = offerType
    }

    #expect(provider.resolvedTransactionIds.all == ["txn_trial"])
    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == false)
    #expect(entitlement?.latestProductId == "yearly")
    #expect(entitlement?.offerType == paidOfferType)
    #expect(capturedOfferType == paidOfferType)
  }

  @Test("An active group's offer is the offer of the purchase granting access, not of a newer refund")
  func activeGroupReportsTheOfferOfThePurchaseGrantingAccess() async {
    let baseDate = Date()
    let active = makeTransaction(
      productId: "monthly",
      transactionId: "txn_active",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(86_400),
      offerType: .trial
    )
    let refunded = makeTransaction(
      productId: "yearly",
      transactionId: "txn_refunded",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-3600),
      expirationDate: baseDate.addingTimeInterval(172_800),
      isRevoked: true,
      offerType: .promotional
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [active, refunded])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: .trial)
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [active, refunded]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["monthly"]?.first
    #expect(entitlement?.isActive == true)
    #expect(entitlement?.latestProductId == "monthly")
    #expect(entitlement?.offerType == .trial)
  }

  @Test("The latest subscription is picked across entitlements, not by iteration order")
  func latestSubscriptionIsPickedAcrossEntitlements() async {
    let baseDate = Date()
    let older = makeTransaction(
      productId: "pro_monthly",
      transactionId: "txn_pro",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(3600)
    )
    let newer = makeTransaction(
      productId: "plus_monthly",
      transactionId: "txn_plus",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-60),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let pro = makeEntitlement(id: "pro", productIds: ["pro_monthly"])
    let plus = makeEntitlement(id: "plus", productIds: ["plus_monthly"])
    let raw: [String: Set<Entitlement>] = ["pro_monthly": [pro], "plus_monthly": [plus]]
    let productIds: [String: Set<String>] = ["pro": ["pro_monthly"], "plus": ["plus_monthly"]]

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .inBillingRetryPeriod, willRenew: false, offerType: .code),
        "group_2": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: .winback)
      ]
    )

    // Run it repeatedly: the two entitlements come out of a dictionary, so a
    // last-one-wins pick would only sometimes land on the wrong one.
    for _ in 0..<10 {
      var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [older, newer])
      var capturedState: LatestSubscription.State?
      var capturedOfferType: LatestSubscription.OfferType?

      _ = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
        from: ["pro": [older], "plus": [newer]],
        rawEntitlementsByProductId: raw,
        productIdsByEntitlementId: productIds,
        subscriptions: &subscriptions,
        subscriptionStatusProvider: provider
      ) { state, _, offerType in
        capturedState = state
        capturedOfferType = offerType
      }

      #expect(capturedState == .subscribed)
      #expect(capturedOfferType == .winback)
    }
  }

  @Test("A refunded purchase still makes its group the latest subscription")
  func latestSubscriptionCountsARefundedPurchase() async {
    let baseDate = Date()
    // Group 1 is still active through the yearly, and its newest purchase was
    // refunded.
    let oldYearly = makeTransaction(
      productId: "yearly",
      transactionId: "txn_yearly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_592_000),
      expirationDate: baseDate.addingTimeInterval(86_400),
      willRenew: false
    )
    let refundedMonthly = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-3600),
      expirationDate: baseDate.addingTimeInterval(2_592_000),
      isRevoked: true
    )
    // Bought between the two.
    let weekly = makeTransaction(
      productId: "weekly",
      transactionId: "txn_weekly",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let transactions = [oldYearly, refundedMonthly, weekly]
    let (raw, productIds) = fixtures(for: ["yearly", "monthly", "weekly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: transactions)

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .subscribed, willRenew: false, offerType: .promotional),
        "group_2": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: .trial)
      ]
    )

    var capturedWillRenew: Bool?
    var capturedOfferType: LatestSubscription.OfferType?

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": transactions],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    ) { _, willRenew, offerType in
      capturedWillRenew = willRenew
      capturedOfferType = offerType
    }

    #expect(capturedWillRenew == false)
    #expect(capturedOfferType == .promotional)
    // The refund still doesn't name the product unlocking the entitlement.
    #expect(result["yearly"]?.first?.latestProductId == "yearly")
  }

  @Test("A lifetime purchase is never reported as the latest subscription")
  func lifetimeIsNotTheLatestSubscription() async {
    let baseDate = Date()
    let subscription = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(3600)
    )
    let lifetime = makeTransaction(
      productId: "lifetime",
      transactionId: "txn_lifetime",
      subscriptionGroupId: nil,
      purchaseDate: baseDate,
      productType: .nonConsumable,
      willRenew: false
    )

    let (raw, productIds) = fixtures(for: ["monthly", "lifetime"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [subscription, lifetime])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: .trial)
      ]
    )

    var captured: LatestSubscription.State?
    var callCount = 0

    _ = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [subscription, lifetime]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    ) { state, _, _ in
      captured = state
      callCount += 1
    }

    #expect(callCount == 1)
    #expect(captured == .subscribed)
  }

  // MARK: - Revoked sources

  @Test("A grace period cannot turn on a fully refunded group")
  func gracePeriodDoesNotTurnOnARefundedGroup() async {
    let baseDate = Date()
    let revoked = makeTransaction(
      productId: "monthly",
      transactionId: "txn_revoked",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(-60),
      isRevoked: true
    )
    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [revoked])

    // A Family Sharing member whose access was taken away, in a group that is
    // still in its grace period for its owner.
    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          gracePeriodExpiresAt: baseDate.addingTimeInterval(1_209_600)
        )
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [revoked]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["monthly"]?.first?.isActive == false)
    #expect(subscriptions.first?.isInGracePeriod == false)
    #expect(subscriptions.first?.isActive == false)
  }

  @Test("A revoked group cannot outrank the group actually paying")
  func revokedSourceDoesNotDescribeTheEntitlement() async {
    let baseDate = Date()
    let revoked = makeTransaction(
      productId: "monthly",
      transactionId: "txn_revoked",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate,
      expirationDate: baseDate.addingTimeInterval(86_400),
      isRevoked: true
    )
    let paying = makeTransaction(
      productId: "yearly",
      transactionId: "txn_paying",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-7200),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [revoked, paying])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil),
        "group_2": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil)
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [revoked, paying]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == true)
    #expect(entitlement?.latestProductId == "yearly")
    #expect(entitlement?.expiresAt == baseDate.addingTimeInterval(3600))
  }

  @Test("A refund never describes a group that is still granting access")
  func refundInsideAGroupDoesNotDescribeIt() async {
    let baseDate = Date()
    // Still paid for, but not the newest purchase in the group.
    let paying = makeTransaction(
      productId: "yearly",
      transactionId: "txn_yearly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(31_536_000)
    )
    // Newest in the group, and refunded.
    let refunded = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-60),
      expirationDate: baseDate.addingTimeInterval(2_678_400),
      isRevoked: true
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [paying, refunded])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil)
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [paying, refunded]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == true)
    // Naming the refunded product here would go on to mark its purchase active.
    #expect(entitlement?.latestProductId == "yearly")
  }

  @Test("A fully refunded group still reports its last known product")
  func fullyRefundedGroupStillDescribesItself() {
    let baseDate = Date()
    let older = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(3600),
      isRevoked: true
    )
    let newer = makeTransaction(
      productId: "yearly",
      transactionId: "txn_yearly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-60),
      expirationDate: baseDate.addingTimeInterval(31_536_000),
      isRevoked: true
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])

    let result = EntitlementProcessor.buildEntitlementsFromTransactions(
      from: ["premium": [older, newer]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.isActive == false)
    #expect(entitlement?.latestProductId == "yearly")
  }

  // MARK: - Expiry date of an active entitlement

  @Test("A grace period moves the expiry date to the end of the grace period")
  func gracePeriodCarriesItsOwnExpiry() async {
    let baseDate = Date()
    let gracePeriodEnd = baseDate.addingTimeInterval(1_209_600)
    let lapsed = makeTransaction(
      productId: "monthly",
      transactionId: "txn_lapsed",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_678_400),
      expirationDate: baseDate.addingTimeInterval(-60)
    )
    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [lapsed])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          gracePeriodExpiresAt: gracePeriodEnd
        )
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [lapsed]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["monthly"]?.first
    #expect(entitlement?.isActive == true)
    // An active entitlement whose expiry has already passed reads as inactive to
    // every "good until" check downstream, so the two have to move together.
    #expect(entitlement?.expiresAt == gracePeriodEnd)
    #expect(entitlement?.renewsAt == gracePeriodEnd)
  }

  @Test("A group in grace stays active even when another group describes the entitlement")
  func gracePeriodGroupStaysActiveBesideALongerGroup() async {
    let baseDate = Date()
    let gracePeriodEnd = baseDate.addingTimeInterval(1_209_600)
    // Lapsed on its own dates, but the group is in its billing grace period.
    let inGrace = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_678_400),
      expirationDate: baseDate.addingTimeInterval(-60)
    )
    // More time left, so this is the one describing the entitlement.
    let longer = makeTransaction(
      productId: "yearly",
      transactionId: "txn_yearly",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(2_592_000)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [inGrace, longer])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          gracePeriodExpiresAt: gracePeriodEnd
        ),
        "group_2": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil)
      ]
    )

    var lapsedProductIds: Set<String> = []
    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [inGrace, longer]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider,
      onLapsedProductIds: { lapsedProductIds = $0 }
    )

    // The yearly describes the entitlement, but the monthly still has access,
    // so its transaction is marked active for `activeProducts` and
    // `isSubscribed(to:)`.
    #expect(result["yearly"]?.first?.latestProductId == "yearly")
    #expect(result["yearly"]?.first?.expiresAt == baseDate.addingTimeInterval(2_592_000))
    let monthly = subscriptions.first { $0.transactionId == "txn_monthly" }
    #expect(monthly?.isInGracePeriod == true)
    #expect(monthly?.isActive == true)
    #expect(monthly?.expirationDate == gracePeriodEnd)
    #expect(lapsedProductIds.isEmpty)
  }

  @Test("A refunded group's products lapse even while another group grants the entitlement")
  func refundedGroupLapsesAlongsideAnActiveGroup() async {
    let baseDate = Date()
    let paying = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(2_592_000)
    )
    // Refunded, but `Transaction.all` still shows no revocation date and a
    // future expiry. Only the group status knows.
    let refunded = makeTransaction(
      productId: "yearly",
      transactionId: "txn_yearly",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-172_800),
      expirationDate: baseDate.addingTimeInterval(31_536_000)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [paying, refunded])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil),
        "group_2": ResolvedSubscriptionStatus(state: .revoked, willRenew: false, offerType: nil)
      ]
    )

    var lapsedProductIds: Set<String> = []
    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [paying, refunded]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider,
      onLapsedProductIds: { lapsedProductIds = $0 }
    )

    #expect(result["monthly"]?.first?.isActive == true)
    #expect(result["monthly"]?.first?.latestProductId == "monthly")
    #expect(lapsedProductIds == ["yearly"])
    #expect(subscriptions.first { $0.transactionId == "txn_monthly" }?.isActive == true)
    #expect(subscriptions.first { $0.transactionId == "txn_yearly" }?.isActive == false)
  }

  @Test("An expired group's transactions aren't active, whatever their dates say")
  func expiredGroupTransactionsAreInactive() async {
    let baseDate = Date()
    let renewal = makeTransaction(
      productId: "monthly",
      transactionId: "txn_renewal",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      originalPurchaseDate: baseDate.addingTimeInterval(-2_678_400),
      expirationDate: baseDate.addingTimeInterval(2_592_000)
    )
    let first = makeTransaction(
      productId: "monthly",
      transactionId: "txn_first",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_678_400),
      expirationDate: baseDate.addingTimeInterval(-86_400)
    )

    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [renewal, first])
    #expect(subscriptions.first { $0.transactionId == "txn_renewal" }?.isActive == true)

    let provider = MockSubscriptionStatusProvider(
      mockWillAutoRenew: false,
      mockState: .expired
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [renewal, first]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["monthly"]?.first?.isActive == false)
    #expect(subscriptions.count == 2)
    #expect(subscriptions.allSatisfy { !$0.isActive })
  }

  @Test("A refund describes a lapsed group even when an older purchase survives")
  func refundDescribesALapsedGroup() async {
    let baseDate = Date()
    // Bought long ago, lapsed, never refunded.
    let legacy = makeTransaction(
      productId: "legacy_monthly",
      transactionId: "txn_legacy",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-94_608_000),
      expirationDate: baseDate.addingTimeInterval(-63_072_000)
    )
    // Re-subscribed in the same group recently, then refunded.
    let refunded = makeTransaction(
      productId: "premium_monthly",
      transactionId: "txn_premium",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_592_000),
      expirationDate: baseDate.addingTimeInterval(-1_728_000),
      isRevoked: true
    )

    let (raw, productIds) = fixtures(for: ["legacy_monthly", "premium_monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [legacy, refunded])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .revoked, willRenew: false, offerType: nil)
      ]
    )

    var lapsedProductIds: Set<String> = []
    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [legacy, refunded]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider,
      onLapsedProductIds: { lapsedProductIds = $0 }
    )

    let entitlement = result["premium_monthly"]?.first
    #expect(entitlement?.isActive == false)
    // The group grants nothing, so the most recent purchase names it — which is
    // what lets a refund be told apart from a plain lapse.
    #expect(entitlement?.latestProductId == "premium_monthly")
    #expect(entitlement?.isRevoked == true)
    #expect(lapsedProductIds == ["legacy_monthly", "premium_monthly"])
    // The refund names the entitlement, but the live flags still go to the
    // transaction that was never refunded — the two are chosen separately.
    #expect(subscriptions.first { $0.transactionId == "txn_legacy" }?.willRenew == false)
    #expect(subscriptions.first { $0.transactionId == "txn_premium" }?.willRenew == true)
  }

  @Test("A grace period never names the group's refunded purchase")
  func gracePeriodGroupIsNotNamedByARefund() async {
    let baseDate = Date()
    let gracePeriodEnd = baseDate.addingTimeInterval(1_209_600)
    // Still counts, but its own dates have lapsed.
    // Both are on file as not renewing, so the status's `willRenew: true`
    // shows which transaction it was written to.
    let lapsed = makeTransaction(
      productId: "monthly_a",
      transactionId: "txn_a",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-5_184_000),
      expirationDate: baseDate.addingTimeInterval(-60),
      willRenew: false
    )
    // A later purchase in the same group that was refunded.
    let refunded = makeTransaction(
      productId: "monthly_b",
      transactionId: "txn_b",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(-30),
      isRevoked: true,
      willRenew: false
    )

    let (raw, productIds) = fixtures(for: ["monthly_a", "monthly_b"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [lapsed, refunded])

    // The group is in its grace period while every transaction on file looks
    // dead.
    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          gracePeriodExpiresAt: gracePeriodEnd
        )
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [lapsed, refunded]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    let entitlement = result["monthly_a"]?.first
    #expect(entitlement?.isActive == true)
    // The group grants access, so a purchase that still counts has to name it.
    // The refunded one would otherwise reach `isSubscribed(to:)`.
    #expect(entitlement?.latestProductId == "monthly_a")
    #expect(entitlement?.expiresAt == gracePeriodEnd)
    // The status belongs to the purchase that still counts, not the refund.
    let counted = subscriptions.first { $0.transactionId == "txn_a" }
    #expect(counted?.willRenew == true)
    #expect(counted?.isInGracePeriod == true)
    #expect(counted?.isActive == true)
    let refund = subscriptions.first { $0.transactionId == "txn_b" }
    #expect(refund?.willRenew == false)
    #expect(refund?.isInGracePeriod == false)
    #expect(refund?.isActive == false)
  }

  @Test("A subscribed group doesn't turn on an entitlement whose own purchases ran out")
  func subscribedDoesNotTurnOnALapsedSource() async {
    let baseDate = Date()
    // The customer moved to another product in the same group, one that
    // doesn't unlock this entitlement. The group is subscribed, but nothing
    // that unlocks the entitlement is paid for any more.
    let lapsed = makeTransaction(
      productId: "pro_monthly",
      transactionId: "txn_pro",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-2_678_400),
      expirationDate: baseDate.addingTimeInterval(-60)
    )
    let (raw, productIds) = fixtures(for: ["pro_monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [lapsed])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(state: .subscribed, willRenew: true, offerType: nil)
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [lapsed]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["pro_monthly"]?.first?.isActive == false)
    #expect(result["pro_monthly"]?.first?.expiresAt == baseDate.addingTimeInterval(-60))
    #expect(subscriptions.first?.isActive == false)
  }

  @Test("A grace period never pulls the expiry date backwards")
  func gracePeriodNeverShortensTheExpiry() async {
    let baseDate = Date()
    let paidFor = makeTransaction(
      productId: "monthly",
      transactionId: "txn_paid_for",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-60),
      expirationDate: baseDate.addingTimeInterval(86_400)
    )
    let (raw, productIds) = fixtures(for: ["monthly"])
    var (_, subscriptions) = EntitlementProcessor.processTransactions(from: [paidFor])

    let provider = MockSubscriptionStatusProvider(
      statusesByGroupId: [
        "group_1": ResolvedSubscriptionStatus(
          state: .inGracePeriod,
          willRenew: true,
          offerType: nil,
          gracePeriodExpiresAt: baseDate.addingTimeInterval(3600)
        )
      ]
    )

    let result = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["premium": [paidFor]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds,
      subscriptions: &subscriptions,
      subscriptionStatusProvider: provider
    )

    #expect(result["monthly"]?.first?.expiresAt == baseDate.addingTimeInterval(86_400))
    #expect(subscriptions.first?.expirationDate == baseDate.addingTimeInterval(86_400))
  }

  // MARK: - Scalar fields

  @Test("The entitlement is dated by its most recent renewal in any group")
  func renewedAtIsTheLatestRenewalAcrossGroups() {
    let baseDate = Date()
    let renewal = makeTransaction(
      productId: "yearly",
      transactionId: "txn_renewal",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-3600),
      originalPurchaseDate: baseDate.addingTimeInterval(-31_536_000),
      expirationDate: baseDate.addingTimeInterval(31_536_000)
    )
    let otherGroup = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-600),
      originalPurchaseDate: baseDate.addingTimeInterval(-2_678_400),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])

    let result = EntitlementProcessor.buildEntitlementsFromTransactions(
      from: ["premium": [renewal, otherGroup]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds
    )

    let entitlement = result["yearly"]?.first
    // The yearly has the most time left on it, so it describes the entitlement.
    #expect(entitlement?.latestProductId == "yearly")
    // Both groups renewed; the monthly did so more recently.
    #expect(entitlement?.renewedAt == baseDate.addingTimeInterval(-600))
    // The entitlement started with the earliest purchase that unlocked it.
    #expect(entitlement?.startsAt == baseDate.addingTimeInterval(-31_536_000))
  }

  @Test("An entitlement with nothing but refunds has no start date")
  func startsAtIsNilWhenEverythingIsRefunded() {
    let baseDate = Date()
    let refunded = makeTransaction(
      productId: "monthly",
      transactionId: "txn_refunded",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(3600),
      isRevoked: true
    )

    let (raw, productIds) = fixtures(for: ["monthly"])

    let result = EntitlementProcessor.buildEntitlementsFromTransactions(
      from: ["premium": [refunded]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds
    )

    let entitlement = result["monthly"]?.first
    #expect(entitlement?.isActive == false)
    // Nothing here ever unlocked the entitlement, so it never started.
    #expect(entitlement?.startsAt == nil)
  }

  @Test("A renewal in one group survives another group describing the entitlement")
  func renewedAtSurvivesAcrossGroups() {
    let baseDate = Date()
    // First period, no renewal yet, but it runs the furthest into the future so
    // it describes the entitlement.
    let firstPeriod = makeTransaction(
      productId: "yearly",
      transactionId: "txn_yearly",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-600),
      expirationDate: baseDate.addingTimeInterval(31_536_000)
    )
    // Renewed last week, in a group of its own.
    let renewed = makeTransaction(
      productId: "monthly",
      transactionId: "txn_monthly",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-604_800),
      originalPurchaseDate: baseDate.addingTimeInterval(-2_678_400),
      expirationDate: baseDate.addingTimeInterval(3600)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "yearly"])

    let result = EntitlementProcessor.buildEntitlementsFromTransactions(
      from: ["premium": [firstPeriod, renewed]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds
    )

    let entitlement = result["yearly"]?.first
    #expect(entitlement?.latestProductId == "yearly")
    // The entitlement has renewed, even though the group describing it hasn't.
    #expect(entitlement?.renewedAt == baseDate.addingTimeInterval(-604_800))
  }

  @Test("A refund and a consumable never date the start of an entitlement")
  func startsAtIgnoresRefundsAndConsumables() {
    let baseDate = Date()
    let refunded = makeTransaction(
      productId: "monthly",
      transactionId: "txn_refunded",
      subscriptionGroupId: "group_1",
      purchaseDate: baseDate.addingTimeInterval(-31_536_000),
      expirationDate: baseDate.addingTimeInterval(-30_000_000),
      isRevoked: true
    )
    let consumable = makeTransaction(
      productId: "coins",
      transactionId: "txn_coins",
      subscriptionGroupId: nil,
      purchaseDate: baseDate.addingTimeInterval(-20_000_000),
      productType: .consumable,
      willRenew: false
    )
    let paying = makeTransaction(
      productId: "yearly",
      transactionId: "txn_paying",
      subscriptionGroupId: "group_2",
      purchaseDate: baseDate.addingTimeInterval(-86_400),
      expirationDate: baseDate.addingTimeInterval(86_400)
    )

    let (raw, productIds) = fixtures(for: ["monthly", "coins", "yearly"])

    let result = EntitlementProcessor.buildEntitlementsFromTransactions(
      from: ["premium": [refunded, consumable, paying]],
      rawEntitlementsByProductId: raw,
      productIdsByEntitlementId: productIds
    )

    #expect(result["yearly"]?.first?.startsAt == baseDate.addingTimeInterval(-86_400))
  }
}
