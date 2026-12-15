//
//  AutomaticPurchaseControllerTests.swift
//  SuperwallKit
//
//  Created on 15/08/2026.
//

import Testing
@testable import SuperwallKit
import Foundation

/// Tests for the anti-downgrade guard in `AutomaticPurchaseController`.
///
/// These tests reproduce a production failure. A user who pays through
/// Stripe has no App Store purchases. On every cold launch, the automatic
/// StoreKit sync reads zero purchases. Before the guard, that empty read
/// set the status to `.inactive` and persisted it, even though the cached
/// status said `.active`. Recovery needed a network poll, so features
/// gated on entitlements broke on weak internet.
@Suite(.serialized)
struct AutomaticPurchaseControllerTests {
  let dependencyContainer = DependencyContainer()

  init() {
    // Clear state that a previous test may have left on disk.
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    dependencyContainer.storage.delete(SubscriptionStatusKey.self)
    dependencyContainer.storage.delete(LastWebEntitlementsFetchDate.self)
    dependencyContainer.storage.delete(EntitlementsByProductId.self)
  }

  /// A web entitlement like the one a Stripe subscriber holds.
  private func stripeEntitlement(expiresAt: Date?) -> Entitlement {
    return entitlement(store: .stripe, expiresAt: expiresAt)
  }

  private func entitlement(store: EntitlementStore, expiresAt: Date?) -> Entitlement {
    return Entitlement(
      id: "pro",
      type: .serviceLevel,
      isActive: true,
      productIds: [],
      latestProductId: nil,
      store: store,
      startsAt: Date().addingTimeInterval(-90 * 86_400),
      renewedAt: nil,
      expiresAt: expiresAt,
      isLifetime: false,
      willRenew: true,
      state: nil,
      offerType: nil
    )
  }

  private func makeController() -> AutomaticPurchaseController {
    return AutomaticPurchaseController(
      factory: dependencyContainer,
      entitlementsInfo: dependencyContainer.entitlementsInfo
    )
  }

  // MARK: - The observed production bug

  @Test("Cold launch with empty device read keeps an unexpired active status")
  func testEmptyDeviceRead_keepsUnexpiredActiveStatus() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // A months-long Stripe subscriber. The last session persisted `.active`.
    let entitlement = stripeEntitlement(expiresAt: Date().addingTimeInterval(30 * 86_400))
    dependencyContainer.storage.save(
      SubscriptionStatus.active([entitlement]),
      forType: SubscriptionStatusKey.self
    )

    // The web cache is missing. This happens after a poisoned poll response,
    // a storage reset, or a failed cache migration. Without the guard, the
    // web-entitlement merge cannot rescue the status.
    dependencyContainer.storage.delete(LatestRedeemResponse.self)

    // Cold launch restores the persisted status, as `configure` does.
    await MainActor.run {
      superwall.subscriptionStatus =
        dependencyContainer.storage.get(SubscriptionStatusKey.self) ?? .unknown
    }

    // The automatic StoreKit sync reads zero purchases. This is correct for
    // a Stripe subscriber: they have no App Store transactions.
    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    // Before the fix, the status flipped to `.inactive` here. The user's
    // event stream showed this flip 10 times, 0.8s after cold launch.
    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(entitlement))
    } else {
      Issue.record("A paying subscriber must not flip to \(status) on an empty device read")
    }
  }

  @Test("Full cold launch on weak internet keeps access for a Stripe subscriber")
  func testStripeSubscriberColdLaunchOnWeakInternet_keepsAccess() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // Step 1: a previous session persisted `.active` for the Stripe subscriber.
    let entitlement = stripeEntitlement(expiresAt: Date().addingTimeInterval(30 * 86_400))
    dependencyContainer.storage.save(
      SubscriptionStatus.active([entitlement]),
      forType: SubscriptionStatusKey.self
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)

    // Step 2: cold launch restores the status from disk.
    await MainActor.run {
      superwall.subscriptionStatus =
        dependencyContainer.storage.get(SubscriptionStatusKey.self) ?? .unknown
    }

    // Step 3: the web entitlement poll fails. The network is unreachable.
    // NetworkMock throws when no response is set.
    let options = dependencyContainer.makeSuperwallOptions()
    let mockNetwork = NetworkMock(
      options: options,
      factory: dependencyContainer
    )
    let redeemer = WebEntitlementRedeemer(
      network: mockNetwork,
      storage: dependencyContainer.storage,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      delegate: dependencyContainer.delegateAdapter,
      purchaseController: MockPurchaseController(),
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      superwall: superwall
    )
    let config = Config
      .stub()
      .setting(
        \.web2appConfig,
        to: .init(entitlementsMaxAge: 60, restoreAccessURL: URL(string: "https://superwall.com")!)
      )
    await redeemer.pollWebEntitlements(config: config, isFirstTime: true)

    // Step 4: the StoreKit sync reads zero purchases.
    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    // The subscriber keeps access with zero network on the critical path.
    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(entitlement))
    } else {
      Issue.record("Status was \(status); a weak-internet cold launch must not remove access")
    }
  }

  // MARK: - The guard must not block real deactivation

  @Test("Empty device read deactivates an expired status")
  func testEmptyDeviceRead_expiredStatus_becomesInactive() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // The subscription lapsed a day ago.
    let entitlement = stripeEntitlement(expiresAt: Date().addingTimeInterval(-86_400))
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([entitlement])
    }

    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    #expect(status == .inactive, "An expired status must not survive an empty device read")
  }

  @Test("Empty device read deactivates a status with no expiry date")
  func testEmptyDeviceRead_nilExpiry_becomesInactive() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // No expiry date means the guard cannot bound the protection, so it
    // does not apply. A revoked lifetime purchase deactivates this way.
    let entitlement = Entitlement(
      id: "pro",
      type: .serviceLevel,
      isActive: true,
      productIds: ["lifetime_product"],
      latestProductId: "lifetime_product",
      store: .appStore,
      startsAt: Date(),
      renewedAt: nil,
      expiresAt: nil,
      isLifetime: true,
      willRenew: nil,
      state: nil,
      offerType: nil
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([entitlement])
    }

    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    #expect(status == .inactive, "A status with no expiry date must not hold the guard")
  }

  @Test("Inactive purchases deactivate an unexpired App Store status")
  func testInactivePurchases_appStoreStatus_becomesInactive() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // A refunded subscription: the transaction stays in the purchases set
    // as inactive (SK2 reads Transaction.all; the SK1 receipt keeps
    // cancelled purchases). That is an authoritative answer, so the guard
    // must not hold, even though the cached expiry date is in the future.
    let appStoreEntitlement = entitlement(
      store: .appStore,
      expiresAt: Date().addingTimeInterval(300 * 86_400)
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([appStoreEntitlement])
    }

    let controller = makeController()
    let refundedPurchase = Purchase(
      id: "annual_product",
      isActive: false,
      purchaseDate: Date().addingTimeInterval(-30 * 86_400)
    )
    await controller.syncSubscriptionStatus(withPurchases: [refundedPurchase], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    #expect(
      status == .inactive,
      "A refunded App Store subscription must deactivate on the next device read"
    )
  }

  @Test("Inactive purchases cannot refute an unexpired web entitlement")
  func testInactivePurchases_webStatus_staysActive() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // A Stripe subscriber with old, inactive App Store transactions (for
    // example an expired trial from years ago). The device read is
    // authoritative about the App Store only, so it must not demote the
    // web entitlement — even with the web cache missing.
    let webEntitlement = stripeEntitlement(expiresAt: Date().addingTimeInterval(30 * 86_400))
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([webEntitlement])
    }

    let controller = makeController()
    let oldPurchase = Purchase(
      id: "old_trial_product",
      isActive: false,
      purchaseDate: Date().addingTimeInterval(-700 * 86_400)
    )
    await controller.syncSubscriptionStatus(withPurchases: [oldPurchase], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(webEntitlement))
    } else {
      Issue.record("An App Store read must not refute a web entitlement; got \(status)")
    }
  }

  @Test("An active purchase with no entitlement mapping cannot demote its entitlement")
  func testActiveUnmappedPurchase_matchingCachedEntitlement_staysActive() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // The cached App Store entitlement was unlocked by "annual_product".
    // The config has since lost the product (undecodable product dropped,
    // or a stale cached config), so the active purchase maps to no
    // entitlements. That is a mapping failure, not an authoritative
    // "nothing is active" — the read just confirmed the purchase.
    let appStoreEntitlement = Entitlement(
      id: "pro",
      type: .serviceLevel,
      isActive: true,
      productIds: ["annual_product"],
      latestProductId: "annual_product",
      store: .appStore,
      startsAt: Date().addingTimeInterval(-90 * 86_400),
      renewedAt: nil,
      expiresAt: Date().addingTimeInterval(30 * 86_400),
      isLifetime: false,
      willRenew: true,
      state: nil,
      offerType: nil
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([appStoreEntitlement])
    }

    let controller = makeController()
    let activePurchase = Purchase(
      id: "annual_product",
      isActive: true,
      purchaseDate: Date().addingTimeInterval(-30 * 86_400)
    )
    await controller.syncSubscriptionStatus(withPurchases: [activePurchase], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(appStoreEntitlement))
    } else {
      Issue.record("An active purchase must not demote the entitlement it unlocks; got \(status)")
    }
  }

  @Test("An unrelated active purchase cannot hold a refunded subscription")
  func testRefundedSubscription_withUnrelatedActivePurchase_becomesInactive() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // The subscription for "annual_product" was refunded. The user also
    // owns an unrelated non-consumable that maps to no entitlement. The
    // active-but-unmapped purchase unlocks nothing in the cached status,
    // so the refund still deactivates immediately.
    let appStoreEntitlement = Entitlement(
      id: "pro",
      type: .serviceLevel,
      isActive: true,
      productIds: ["annual_product"],
      latestProductId: "annual_product",
      store: .appStore,
      startsAt: Date().addingTimeInterval(-90 * 86_400),
      renewedAt: nil,
      expiresAt: Date().addingTimeInterval(300 * 86_400),
      isLifetime: false,
      willRenew: true,
      state: nil,
      offerType: nil
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([appStoreEntitlement])
    }

    let controller = makeController()
    let refundedPurchase = Purchase(
      id: "annual_product",
      isActive: false,
      purchaseDate: Date().addingTimeInterval(-30 * 86_400)
    )
    let unrelatedPurchase = Purchase(
      id: "coin_doubler",
      isActive: true,
      purchaseDate: Date().addingTimeInterval(-700 * 86_400)
    )
    await controller.syncSubscriptionStatus(
      withPurchases: [refundedPurchase, unrelatedPurchase],
      superwall: superwall
    )

    let status = await MainActor.run { superwall.subscriptionStatus }
    #expect(
      status == .inactive,
      "An unrelated active purchase must not hold a refunded subscription's status"
    )
  }

  @Test("A live web entitlement cannot hold a refunded App Store entitlement in place")
  func testRefundedAppStoreEntitlement_besideWebEntitlement_isDropped() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // A Stripe subscriber who also bought "annual_product" on the App Store
    // and then got it refunded. The device read has no authority over the
    // web entitlement, so the status stays active, but it is authoritative
    // about the App Store one: that must not survive alongside the web one.
    let webEntitlement = Entitlement(
      id: "web_pro",
      type: .serviceLevel,
      isActive: true,
      productIds: [],
      latestProductId: nil,
      store: .stripe,
      startsAt: Date().addingTimeInterval(-90 * 86_400),
      renewedAt: nil,
      expiresAt: Date().addingTimeInterval(30 * 86_400),
      isLifetime: false,
      willRenew: true,
      state: nil,
      offerType: nil
    )
    let refundedEntitlement = Entitlement(
      id: "pro",
      type: .serviceLevel,
      isActive: true,
      productIds: ["annual_product"],
      latestProductId: "annual_product",
      store: .appStore,
      startsAt: Date().addingTimeInterval(-90 * 86_400),
      renewedAt: nil,
      expiresAt: Date().addingTimeInterval(300 * 86_400),
      isLifetime: false,
      willRenew: true,
      state: nil,
      offerType: nil
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([webEntitlement, refundedEntitlement])
    }

    let controller = makeController()
    let refundedPurchase = Purchase(
      id: "annual_product",
      isActive: false,
      purchaseDate: Date().addingTimeInterval(-30 * 86_400)
    )
    await controller.syncSubscriptionStatus(withPurchases: [refundedPurchase], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(webEntitlement))
      #expect(
        !entitlements.contains { $0.id == refundedEntitlement.id },
        "A refunded App Store entitlement must not keep granting access beside a web one"
      )
    } else {
      Issue.record("A web entitlement must survive an App Store refund; got \(status)")
    }
  }

  @Test("An empty device read keeps a lifetime App Store entitlement beside a held one")
  func testEmptyDeviceRead_lifetimeBesideHeldEntitlement_keepsBoth() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // A lifetime unlock has no expiry, so it can't hold the status up on its
    // own. But an empty read is a non-answer about it too, so while the web
    // subscription holds, the lifetime entitlement must not be dropped and
    // persisted as gone.
    let webEntitlement = stripeEntitlement(expiresAt: Date().addingTimeInterval(30 * 86_400))
    let lifetimeEntitlement = Entitlement(
      id: "lifetime",
      type: .serviceLevel,
      isActive: true,
      productIds: ["lifetime_product"],
      latestProductId: "lifetime_product",
      store: .appStore,
      startsAt: Date().addingTimeInterval(-90 * 86_400),
      renewedAt: nil,
      expiresAt: nil,
      isLifetime: true,
      willRenew: nil,
      state: nil,
      offerType: nil
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([webEntitlement, lifetimeEntitlement])
    }

    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(webEntitlement))
      #expect(
        entitlements.contains(lifetimeEntitlement),
        "An empty read has no authority over a lifetime unlock, so it must survive"
      )
    } else {
      Issue.record("A held web entitlement must keep the status active; got \(status)")
    }
  }

  @Test("An empty device read drops an App Store entitlement whose own expiry has passed")
  func testEmptyDeviceRead_lapsedAppStoreBesideHeldEntitlement_dropsLapsed() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // The web subscription holds the status. The App Store subscription's
    // cached expiry was yesterday: an empty read says nothing about it, but
    // the clock does, so it must not keep granting access beside the web one.
    let webEntitlement = stripeEntitlement(expiresAt: Date().addingTimeInterval(30 * 86_400))
    let lapsedEntitlement = Entitlement(
      id: "app_store_pro",
      type: .serviceLevel,
      isActive: true,
      productIds: ["annual_product"],
      latestProductId: "annual_product",
      store: .appStore,
      startsAt: Date().addingTimeInterval(-400 * 86_400),
      renewedAt: nil,
      expiresAt: Date().addingTimeInterval(-86_400),
      isLifetime: false,
      willRenew: false,
      state: nil,
      offerType: nil
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([webEntitlement, lapsedEntitlement])
    }

    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(webEntitlement))
      #expect(
        !entitlements.contains { $0.id == lapsedEntitlement.id },
        "A subscription past its own expiry must not survive on an empty read"
      )
    } else {
      Issue.record("A held web entitlement must keep the status active; got \(status)")
    }
  }

  @Test("Inactive purchases cannot refute a nil-store entitlement")
  func testInactivePurchases_nilStoreStatus_staysActive() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // A nil store means no App Store transaction unlocks the entitlement:
    // a web or manual grant whose payload omitted `store`. Both receipt
    // managers stamp `.appStore` on device-derived entitlements, so a
    // device read has no authority here and must not demote it.
    let nilStoreEntitlement = Entitlement(
      id: "pro",
      type: .serviceLevel,
      isActive: true,
      productIds: [],
      latestProductId: nil,
      store: nil,
      startsAt: Date().addingTimeInterval(-90 * 86_400),
      renewedAt: nil,
      expiresAt: Date().addingTimeInterval(30 * 86_400),
      isLifetime: false,
      willRenew: true,
      state: nil,
      offerType: nil
    )
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([nilStoreEntitlement])
    }

    let controller = makeController()
    let oldPurchase = Purchase(
      id: "old_trial_product",
      isActive: false,
      purchaseDate: Date().addingTimeInterval(-700 * 86_400)
    )
    await controller.syncSubscriptionStatus(withPurchases: [oldPurchase], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(nilStoreEntitlement))
    } else {
      Issue.record("A device read must not refute a nil-store entitlement; got \(status)")
    }
  }

  @Test("SK1 stamps .appStore only on entitlements a receipt transaction unlocks")
  func testSK1Entitlements_storeReflectsReceiptTransactions() async {
    // The guard protects nil-store entitlements, so refund enforcement on
    // StoreKit 1 depends on the receipt manager stamping `.appStore` on
    // purchased entitlements — while never-purchased entitlements keep a
    // nil store, per the `Entitlement.store` contract and the SK2 path.
    let receiptManager = SK1ReceiptManager(receiptData: { MockReceiptData.newReceipt })
    let snapshot = await receiptManager.loadPurchases(
      serverEntitlementsByProductId: [
        // `newReceipt` contains a transaction for this product.
        "CYCLEMAPS_PREMIUM": [Entitlement(id: "pro")],
        // No transaction in the receipt unlocks this one.
        "com.example.never_purchased": [Entitlement(id: "plus")]
      ]
    )

    let purchased = snapshot.customerInfo.entitlements.first { $0.id == "pro" }
    #expect(
      purchased?.store == .appStore,
      "A receipt transaction unlocks `pro`, so it must carry .appStore"
    )

    let neverPurchased = snapshot.customerInfo.entitlements.first { $0.id == "plus" }
    #expect(neverPurchased != nil)
    #expect(
      neverPurchased?.store == nil,
      "No transaction unlocks `plus`, so its store must be nil"
    )
  }

  @Test("Empty device read from an inactive status stays inactive")
  func testEmptyDeviceRead_inactiveStatus_staysInactive() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .inactive
    }

    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    #expect(status == .inactive)
  }

  // MARK: - Existing behavior is unchanged

  @Test("Empty device read still rescues via cached web entitlements")
  func testEmptyDeviceRead_withCachedWebEntitlements_staysActiveViaMerge() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    // The status starts inactive, so the guard does not apply. The cached
    // web entitlements alone must rescue the user, as before the fix.
    let entitlement = stripeEntitlement(expiresAt: Date().addingTimeInterval(30 * 86_400))
    let redeemResponse = RedeemResponse.stub()
      .setting(
        \.customerInfo,
        to: CustomerInfo(subscriptions: [], nonSubscriptions: [], entitlements: [entitlement])
      )
    dependencyContainer.storage.save(redeemResponse, forType: LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .inactive
    }

    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(entitlement))
    } else {
      Issue.record("Cached web entitlements must rescue an empty device read")
    }

    dependencyContainer.storage.delete(LatestRedeemResponse.self)
  }

  @Test("Active purchases set an active status")
  func testActivePurchases_setActiveStatus() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)

    let entitlement = Entitlement(id: "premium")
    dependencyContainer.entitlementsInfo.entitlementsByProductId = [
      "monthly_product": [entitlement]
    ]
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .unknown
    }

    let controller = makeController()
    let purchase = Purchase(
      id: "monthly_product",
      isActive: true,
      purchaseDate: Date()
    )
    await controller.syncSubscriptionStatus(withPurchases: [purchase], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    if case .active(let entitlements) = status {
      #expect(entitlements.contains(entitlement))
    } else {
      Issue.record("An active purchase must produce an active status")
    }
  }

  // MARK: - Billing grace period

  /// Runs a StoreKit 2 read the way `SK2ReceiptManager.loadPurchases` does:
  /// the latest transaction of an annual subscription expired an hour ago
  /// and StoreKit reports `state` for it. Returns the purchases and the
  /// entitlement map the status sync reads.
  private func readExpiredSubscription(
    state: LatestSubscription.State,
    gracePeriodExpirationDate: Date? = nil
  ) async -> (purchases: Set<Purchase>, entitlementsByProductId: [String: Set<Entitlement>]) {
    let productId = "annual_product"
    let expiredAt = Date().addingTimeInterval(-3600)
    let purchaseDate = expiredAt.addingTimeInterval(-3 * 86_400)
    let transaction = EntitlementProcessorTests.MockTransaction(
      productId: productId,
      transactionId: "trial",
      purchaseDate: purchaseDate,
      originalPurchaseDate: purchaseDate,
      expirationDate: expiredAt,
      isRevoked: false,
      entitlementProductType: .autoRenewable,
      willRenew: true,
      renewedAt: nil,
      isInGracePeriod: false,
      isInBillingRetryPeriod: false,
      isActive: false,
      offerType: .trial,
      subscriptionGroupId: "group"
    )
    let configEntitlement = Entitlement(
      id: "pro",
      isActive: false,
      productIds: [productId],
      store: .appStore
    )

    var subscriptions = EntitlementProcessor.processTransactions(from: [transaction]).subscriptions
    let entitlementsByProductId = await EntitlementProcessor.buildEntitlementsWithLiveSubscriptionData(
      from: ["pro": [transaction]],
      rawEntitlementsByProductId: [productId: [configEntitlement]],
      productIdsByEntitlementId: ["pro": [productId]],
      subscriptions: &subscriptions,
      subscriptionStatusProvider: MockSubscriptionStatusProvider(
        mockWillAutoRenew: true,
        mockState: state,
        mockGracePeriodExpirationDate: gracePeriodExpirationDate
      )
    )
    // The read records the purchase as inactive: its expiry has passed.
    let purchases = SK2ReceiptManager.correctPurchases(
      [Purchase(id: productId, isActive: false, purchaseDate: purchaseDate)],
      entitlementsByProductId: entitlementsByProductId,
      subscriptions: subscriptions,
      lapsedProductIds: []
    )
    let customerInfo = CustomerInfo(
      subscriptions: subscriptions,
      nonSubscriptions: [],
      entitlements: Array(entitlementsByProductId.values.flatMap { $0 })
    )
    return (purchases, customerInfo.entitlementsByProductId)
  }

  /// The status from before the renewal failed: the trial was active.
  private func setTrialStatus(on superwall: Superwall) async {
    let trial = entitlement(store: .appStore, expiresAt: Date().addingTimeInterval(86_400))
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    await MainActor.run {
      superwall.subscriptionStatus = .active([trial])
    }
  }

  @Test("A subscription in a billing grace period keeps an active status after its expiry")
  func testGracePeriod_keepsActiveStatus() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)
    await setTrialStatus(on: superwall)

    // The trial failed to convert and Apple granted a grace period. The
    // user is still subscribed, so gated placements must not show paywalls.
    let gracePeriodEndsAt = Date().addingTimeInterval(16 * 86_400)
    let read = await readExpiredSubscription(
      state: .inGracePeriod,
      gracePeriodExpirationDate: gracePeriodEndsAt
    )
    dependencyContainer.entitlementsInfo.entitlementsByProductId = read.entitlementsByProductId

    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: read.purchases, superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    #expect(status.isActive)
    if case .active(let entitlements) = status {
      let pro = entitlements.first { $0.id == "pro" }
      #expect(pro?.isActive == true)
      #expect(pro?.isInGracePeriod == true)
      #expect(pro?.expiresAt == gracePeriodEndsAt)
    } else {
      Issue.record("A subscriber in a grace period must stay active, got \(status)")
    }
  }

  @Test("An empty read keeps a subscriber in a billing grace period active")
  func testGracePeriod_emptyReadKeepsActiveStatus() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)
    dependencyContainer.storage.delete(LatestRedeemResponse.self)

    let read = await readExpiredSubscription(
      state: .inGracePeriod,
      gracePeriodExpirationDate: Date().addingTimeInterval(16 * 86_400)
    )
    let graceEntitlements = Set(read.entitlementsByProductId.values.flatMap { $0 })
    dependencyContainer.entitlementsInfo.entitlementsByProductId = read.entitlementsByProductId
    await MainActor.run {
      superwall.subscriptionStatus = .active(graceEntitlements)
    }

    // StoreKit returns nothing at cold launch before it has loaded.
    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: [], superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    #expect(status == .active(graceEntitlements))
  }

  @Test("A subscription in billing retry after its expiry sets an inactive status")
  func testBillingRetry_setsInactiveStatus() async {
    let superwall = Superwall(dependencyContainer: dependencyContainer)
    await setTrialStatus(on: superwall)

    // No grace period: Apple doesn't grant access while it retries the charge.
    let read = await readExpiredSubscription(state: .inBillingRetryPeriod)
    dependencyContainer.entitlementsInfo.entitlementsByProductId = read.entitlementsByProductId

    let controller = makeController()
    await controller.syncSubscriptionStatus(withPurchases: read.purchases, superwall: superwall)

    let status = await MainActor.run { superwall.subscriptionStatus }
    #expect(status == .inactive)
  }
}
