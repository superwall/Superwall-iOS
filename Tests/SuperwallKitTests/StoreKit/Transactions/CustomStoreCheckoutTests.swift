//
//  CustomStoreCheckoutTests.swift
//  SuperwallKitTests
//
//  Created by Superwall on 2026-10-21.
//
// swiftlint:disable all

import Foundation
import Testing
import UIKit
@testable import SuperwallKit

/// Records the purchases and restores it's asked for.
private final class RecordingPurchaseController: PurchaseController, @unchecked Sendable {
  private(set) var purchaseCount = 0
  private(set) var restoreCount = 0
  /// How long each purchase takes.
  var purchaseDurationNs: UInt64 = 0
  var result: PurchaseResult = .purchased
  private let lock = NSLock()
  private var running = 0
  /// The most purchases that were running at once.
  private(set) var mostRunningAtOnce = 0

  func purchase(product: StoreProduct) async -> PurchaseResult {
    lock.lock()
    purchaseCount += 1
    running += 1
    mostRunningAtOnce = max(mostRunningAtOnce, running)
    lock.unlock()
    try? await Task.sleep(nanoseconds: purchaseDurationNs)
    lock.lock()
    running -= 1
    lock.unlock()
    return result
  }

  func restorePurchases() async -> RestorationResult {
    restoreCount += 1
    return .restored
  }
}

/// Records the post-purchase redeems `TransactionManager` starts.
private actor RecordingPostPurchaseRedeemer: PostPurchaseRedeeming {
  private(set) var redeemCount = 0

  func redeemAfterPurchase() async {
    redeemCount += 1
  }
}

/// Records the transaction events `TransactionManager` tracks.
private actor TrackedTransactions {
  private(set) var events: [InternalSuperwallEvent.Transaction] = []

  func record(_ event: Trackable) {
    if let transaction = event as? InternalSuperwallEvent.Transaction {
      events.append(transaction)
    }
  }

  /// Gives events tracked from a detached task time to land.
  func waitForEvents(count: Int) async -> [InternalSuperwallEvent.Transaction] {
    for _ in 0..<40 where events.count < count {
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
    return events
  }
}

/// Decodes the `event_name`s of the messages passed to a paywall's page.
@MainActor
private func pageEvents(in webView: FakeWebView) -> [String] {
  return webView.evaluatedScripts.flatMap { script -> [String] in
    guard
      let start = script.range(of: "accept64('"),
      let end = script.range(of: "')", range: start.upperBound..<script.endIndex),
      let data = Data(base64Encoded: String(script[start.upperBound..<end.lowerBound])),
      let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else {
      return []
    }
    return events.compactMap { $0["event_name"] as? String }
  }
}

/// Records the checkout steps a paywall hands over, taking a while over each start.
@MainActor
private final class SlowStartEventDelegate: PaywallViewControllerEventDelegate {
  private(set) var log: [String] = []

  func eventDidOccur(_ paywallEvent: PaywallWebEvent, on paywallViewController: PaywallViewController) async {
    guard case .customStoreCheckout(let checkout) = paywallEvent else {
      return
    }
    switch checkout {
    case .start:
      log.append("start began")
      try? await Task.sleep(nanoseconds: 200_000_000)
      log.append("start ended")
    default:
      log.append("\(checkout)")
    }
  }

  func waitForLog(count: Int) async -> [String] {
    for _ in 0..<40 where log.count < count {
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
    return log
  }
}

/// Records the alerts a paywall presents. It counts as open, as a paywall
/// running a checkout is, until `isOpen` says otherwise.
@MainActor
private final class AlertRecordingPaywallViewController: PaywallViewController {
  private(set) var alertMessages: [String?] = []
  var isOpen = true
  /// Whether UIKit is dismissing the paywall.
  var isDismissing = false

  override var isActive: Bool {
    return isOpen
  }

  override var isBeingDismissed: Bool {
    return isDismissing
  }

  override func presentAlert(
    title: String? = nil,
    message: String? = nil,
    actionTitle: String? = nil,
    closeActionTitle: String = "Done",
    action: (() -> Void)? = nil,
    onClose: (() -> Void)? = nil
  ) {
    alertMessages.append(message)
  }
}

/// A container, such as SwiftUI's sheet, that UIKit is dismissing.
@MainActor
private final class DismissingContainerViewController: UIViewController {
  override var isBeingDismissed: Bool {
    return true
  }
}

/// Tests for finishing the custom store checkouts a paywall runs itself.
@Suite(.serialized)
@MainActor
struct CustomStoreCheckoutTests {
  let dependencyContainer: DependencyContainer
  private let purchaseController: RecordingPurchaseController
  private let redeemer = RecordingPostPurchaseRedeemer()
  private let tracked = TrackedTransactions()

  private let productId = "pro_monthly"
  private let serverTransactionId = "9b2f6a8e-6a2c-4d4b-9f5e-2f2b7c1d0e11"

  init() {
    purchaseController = RecordingPurchaseController()
    dependencyContainer = DependencyContainer()
    dependencyContainer.storage.delete(LatestRedeemResponse.self)
    dependencyContainer.storage.delete(LastWebEntitlementsFetchDate.self)
  }

  // MARK: - Helpers

  private func makeCustomStoreProduct(id: String? = nil) -> StoreProduct {
    let superwallProduct = SuperwallProduct(
      object: "product",
      identifier: id ?? productId,
      platform: .custom,
      price: SuperwallProductPrice(amount: 999, currency: "USD"),
      subscription: SuperwallProductSubscription(
        period: .month,
        periodCount: 1,
        trialPeriodDays: nil,
        trialPeriodPrice: nil
      ),
      entitlements: [],
      storefront: "USA"
    )
    let apiProduct = APIStoreProduct(
      superwallProduct: superwallProduct,
      entitlements: [Entitlement(id: "pro", type: .serviceLevel, isActive: false)]
    )
    return StoreProduct(customProduct: apiProduct)
  }

  /// A checkout handler selling `productId` as a custom product.
  private func makeCheckoutHandler(
    in dependencyContainer: DependencyContainer? = nil,
    postPurchaseRedeemer: PostPurchaseRedeeming? = nil
  ) async -> (CustomStoreCheckoutHandler, StoreProduct) {
    let dependencyContainer = dependencyContainer ?? self.dependencyContainer
    let product = makeCustomStoreProduct()
    await dependencyContainer.storeKitManager.setProduct(product, forIdentifier: productId)
    let transactionManager = TransactionManager(
      storeKitManager: dependencyContainer.storeKitManager,
      receiptManager: dependencyContainer.receiptManager,
      purchaseController: purchaseController,
      placementsQueue: dependencyContainer.placementsQueue,
      purchaseManager: dependencyContainer.purchaseManager,
      productsManager: dependencyContainer.productsManager,
      postPurchaseRedeemer: postPurchaseRedeemer ?? redeemer,
      factory: dependencyContainer
    )
    let tracked = tracked
    transactionManager.trackEvents { event in
      await tracked.record(event)
    }
    let checkoutHandler = CustomStoreCheckoutHandler(
      transactionManager: transactionManager,
      storeKitManager: dependencyContainer.storeKitManager,
      factory: dependencyContainer
    )
    return (checkoutHandler, product)
  }

  private func makePaywall(
    in dependencyContainer: DependencyContainer? = nil,
    eventDelegate: PaywallViewControllerEventDelegate? = nil
  ) -> (AlertRecordingPaywallViewController, PaywallFinishRecorder) {
    let dependencyContainer = dependencyContainer ?? self.dependencyContainer
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let paywallVc = AlertRecordingPaywallViewController(
      paywall: .stub(),
      eventDelegate: eventDelegate,
      deviceHelper: dependencyContainer.deviceHelper,
      factory: dependencyContainer,
      storage: dependencyContainer.storage,
      network: dependencyContainer.network,
      webView: webView,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      cache: dependencyContainer.paywallManager.cache,
      paywallArchiveManager: nil,
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    messageHandler.delegate = paywallVc
    let finishes = PaywallFinishRecorder()
    paywallVc.delegate = PaywallViewControllerDelegateAdapter(
      swiftDelegate: finishes,
      objcDelegate: nil
    )
    return (paywallVc, finishes)
  }

  private func webView(of paywallVc: PaywallViewController) -> FakeWebView {
    return paywallVc.webView as! FakeWebView
  }

  /// Gives a message sent to the page from a task time to land.
  private func waitForPageEvent(_ name: String, in paywallVc: PaywallViewController) async -> [String] {
    for _ in 0..<40 where !pageEvents(in: webView(of: paywallVc)).contains(name) {
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
    return pageEvents(in: webView(of: paywallVc))
  }

  /// The transaction states tracked so far, by name.
  private func trackedStates() async -> [String] {
    return await tracked.events.map { event in
      switch event.state {
      case .start: return "start"
      case .complete: return "complete"
      case .abandon: return "abandon"
      case .fail: return "fail"
      default: return "\(event.state)"
      }
    }
  }

  private func store(of event: InternalSuperwallEvent.Transaction) async -> String? {
    return await event.getSuperwallParameters()["store"] as? String
  }

  private func isInternal(_ event: InternalSuperwallEvent.Transaction) -> Bool {
    if case .internal = event.source {
      return true
    }
    return false
  }

  // MARK: - Start

  @Test("Start tracks transaction_start for the product with the server's transaction id")
  func start_tracksTransactionStart() async throws {
    let (checkoutHandler, product) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()
    paywallVc.updateLoading(.finished)

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )

    let events = await tracked.events
    let event = try #require(events.first)
    #expect(events.count == 1)
    guard case .start(let startedProduct) = event.state else {
      Issue.record("Expected transaction_start, got \(event.state)")
      return
    }
    #expect(startedProduct.productIdentifier == productId)
    #expect(isInternal(event))
    #expect(await store(of: event) == "CUSTOM")
    #expect(product.customTransactionId == serverTransactionId)
    // The checkout's browser owns the loading state, not the purchase spinner.
    #expect(paywallVc.loadingState == .ready)
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == productId)
    #expect(await waitForPageEvent("transaction_start", in: paywallVc).contains("transaction_start"))
    #expect(purchaseController.purchaseCount == 0)
    dependencyContainer.makePurchasingCoordinator().reset()
  }

  // MARK: - Complete

  @Test("Complete finishes the purchase like a purchase controller's, with the server's transaction id")
  func complete_finishesPurchase() async throws {
    let (checkoutHandler, product) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: true),
      paywallViewController: paywallVc
    )

    let events = await tracked.events
    let completes = events.filter {
      if case .complete = $0.state { return true }
      return false
    }
    let complete = try #require(completes.first)
    #expect(completes.count == 1)
    guard case let .complete(completedProduct, transaction, _) = complete.state else {
      return
    }
    #expect(completedProduct.productIdentifier == productId)
    #expect(transaction?.originalTransactionIdentifier == serverTransactionId)
    #expect(isInternal(complete))
    #expect(await store(of: complete) == "CUSTOM")

    #expect(await redeemer.redeemCountEventually() == 1)
    #expect(await finishes.waitForResults() == [.purchased(product)])
    #expect(await waitForPageEvent("transaction_complete", in: paywallVc).contains("transaction_complete"))
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == nil)
    #expect(purchaseController.purchaseCount == 0)
    #expect(dependencyContainer.makePurchasingCoordinator().purchase?.source == nil)
  }

  @Test("Complete keeps the paywall open when the purchase action doesn't close it")
  func complete_withoutShouldDismiss_keepsPaywallOpen() async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: false),
      paywallViewController: paywallVc
    )

    let events = await tracked.events
    #expect(events.contains {
      if case .complete = $0.state { return true }
      return false
    })
    #expect(await finishes.waitForResults().isEmpty)
    #expect(purchaseController.purchaseCount == 0)
  }

  @Test("Complete without a start, e.g. after another purchase replaced it, still finishes the purchase")
  func complete_withoutStart_finishesPurchase() async throws {
    let (checkoutHandler, product) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: true),
      paywallViewController: paywallVc
    )

    let events = await tracked.events
    // No transaction_start: the paywall reported it, or didn't, when it opened the checkout.
    #expect(events.count == 1)
    guard case let .complete(_, transaction, _) = try #require(events.first).state else {
      Issue.record("Expected transaction_complete")
      return
    }
    #expect(transaction?.originalTransactionIdentifier == serverTransactionId)
    #expect(product.customTransactionId == serverTransactionId)
    #expect(await finishes.waitForResults() == [.purchased(product)])
  }

  @Test("A complete the page sends again isn't counted as a second purchase")
  func repeatedComplete_isIgnored() async throws {
    let (checkoutHandler, product) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()
    let complete = CustomStoreCheckout.complete(
      productId: productId,
      customTransactionId: serverTransactionId,
      shouldDismiss: true
    )

    await checkoutHandler.handle(complete, paywallViewController: paywallVc)
    await checkoutHandler.handle(complete, paywallViewController: paywallVc)

    let events = await tracked.events
    #expect(events.count == 1)
    #expect(await finishes.waitForResults() == [.purchased(product)])
  }

  // MARK: - Abandon

  @Test("Abandon tracks transaction_abandon for the custom product")
  func abandon_tracksTransactionAbandon() async throws {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    await checkoutHandler.handle(
      .abandon(productId: productId),
      paywallViewController: paywallVc
    )

    let events = await tracked.events
    #expect(events.count == 2)
    let abandon = try #require(events.last)
    guard case .abandon(let abandonedProduct) = abandon.state else {
      Issue.record("Expected transaction_abandon, got \(abandon.state)")
      return
    }
    #expect(abandonedProduct?.productIdentifier == productId)
    #expect(abandon.canImplicitlyTriggerPaywall)
    #expect(isInternal(abandon))
    #expect(await store(of: abandon) == "CUSTOM")
    #expect(paywallVc.loadingState == .ready)
    #expect(await waitForPageEvent("transaction_abandon", in: paywallVc).contains("transaction_abandon"))
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == nil)
    #expect(await finishes.waitForResults().isEmpty)
    #expect(purchaseController.purchaseCount == 0)
    #expect(dependencyContainer.makePurchasingCoordinator().purchase?.source == nil)
  }

  @Test("An abandon the buyer didn't choose doesn't present a paywall", arguments: [
    CustomStoreCheckout.AbandonReason.paywallClosed,
    .timeout
  ])
  func abandon_notBuyersChoice_doesNotTriggerPaywall(reason: CustomStoreCheckout.AbandonReason) async throws {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    await checkoutHandler.handle(
      .abandon(productId: productId, reason: reason),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start", "abandon"])
    let abandon = try #require(await tracked.events.last)
    #expect(abandon.canImplicitlyTriggerPaywall == false)
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == nil)
    #expect(dependencyContainer.makePurchasingCoordinator().purchase?.source == nil)
  }

  @Test("Closing a checkout sheet left open by a timeout isn't a second abandon")
  func timeoutAbandon_sheetLeftOpen_closingItIsNotAnAbandon() async throws {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    // The checkout's sheet is open when the paywall gives up on it.
    let checkoutId = UUID()
    paywallVc.dispatch(.openCheckout(checkoutId))
    await checkoutHandler.handle(
      .abandon(productId: productId, reason: .timeout),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start", "abandon"])
    #expect(paywallVc.store.read { $0.checkoutSheet(checkoutId) }?.settled == .customStoreCheckoutEnded)
    #expect(paywallVc.dispatch(.closeCheckout(checkoutId)) == .checkoutClosed(wasAbandon: false))
    #expect(!paywallVc.isBrowserOpen)
  }

  @Test("A buyer's abandon that arrives as the paywall closes doesn't present a paywall")
  func abandon_whilePaywallCloses_doesNotTriggerPaywall() async throws {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    // The page sends its abandon, then the close it was tapped for.
    paywallVc.isDismissing = true
    await checkoutHandler.handle(
      .abandon(productId: productId),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start", "abandon"])
    let abandon = try #require(await tracked.events.last)
    #expect(abandon.canImplicitlyTriggerPaywall == false)
  }

  @Test("A second start of the checkout in progress is ignored")
  func start_ofCheckoutInProgress_isIgnored() async throws {
    let (checkoutHandler, product) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: "another_id"),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start"])
    #expect(product.customTransactionId == serverTransactionId)
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == productId)
    dependencyContainer.makePurchasingCoordinator().reset()
  }

  // MARK: - Fail

  @Test("Fail tracks transaction_fail and shows the purchase failure alert")
  func fail_tracksTransactionFailAndAlerts() async throws {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()

    await checkoutHandler.handle(
      .fail(productId: productId, message: "Checkout is unavailable"),
      paywallViewController: paywallVc
    )

    let events = await tracked.waitForEvents(count: 1)
    let fail = try #require(events.first)
    guard case .fail(.failure(let message, let failedProduct)) = fail.state else {
      Issue.record("Expected transaction_fail, got \(fail.state)")
      return
    }
    #expect(message == "Checkout is unavailable")
    #expect(failedProduct.productIdentifier == productId)
    #expect(isInternal(fail))
    #expect(await store(of: fail) == "CUSTOM")
    #expect(paywallVc.alertMessages == ["Checkout is unavailable"])
    #expect(purchaseController.purchaseCount == 0)
  }

  // MARK: - Start time

  @Test("Complete reports the checkout's start as its purchase date")
  func complete_keepsStartAsPurchaseDate() async throws {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    let startedAt = try #require(dependencyContainer.makePurchasingCoordinator().purchase?.purchaseDate)
    try? await Task.sleep(nanoseconds: 100_000_000)
    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: false),
      paywallViewController: paywallVc
    )

    let complete = try #require(await tracked.events.last)
    guard case let .complete(_, transaction, _) = complete.state else {
      Issue.record("Expected transaction_complete, got \(complete.state)")
      return
    }
    #expect(transaction?.transactionDate == startedAt)
  }

  // MARK: - Another purchase in progress

  @Test("A step other than a complete doesn't take over another purchase in progress", arguments: [
    CustomStoreCheckout.start(productId: "pro_monthly", customTransactionId: "txn"),
    .abandon(productId: "pro_monthly"),
    .fail(productId: "pro_monthly", message: "Unavailable")
  ])
  func otherPurchaseInProgress_isLeftAlone(checkout: CustomStoreCheckout) async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()
    let appStoreProduct = StoreProduct(
      sk1Product: MockSkProduct(productIdentifier: "app_store_product"),
      entitlements: [.stub()]
    )
    let coordinator = dependencyContainer.makePurchasingCoordinator()
    // An App Store purchase from the same paywall, waiting on the App Store.
    coordinator.beginPurchase(
      of: appStoreProduct,
      source: .internal("app_store_product", paywallVc, true),
      isFreeTrialAvailable: false
    )

    await checkoutHandler.handle(checkout, paywallViewController: paywallVc)

    #expect(await tracked.waitForEvents(count: 1).isEmpty)
    #expect(coordinator.purchase?.product.productIdentifier == "app_store_product")
    #expect(coordinator.purchase?.isCustomStoreCheckout == false)
    #expect(await finishes.waitForResults().isEmpty)
    #expect(paywallVc.alertMessages.isEmpty)
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == nil)
    coordinator.reset()
  }

  @Test("Purchases from two paywalls run one after the other")
  func purchasesFromTwoPaywalls_runOneAtATime() async {
    let appStoreProduct = StoreProduct(
      sk1Product: MockSkProduct(productIdentifier: "app_store_product"),
      entitlements: [.stub()]
    )
    await dependencyContainer.storeKitManager.setProduct(appStoreProduct, forIdentifier: "app_store_product")
    purchaseController.purchaseDurationNs = 200_000_000
    purchaseController.result = .cancelled
    let transactionManager = TransactionManager(
      storeKitManager: dependencyContainer.storeKitManager,
      receiptManager: dependencyContainer.receiptManager,
      purchaseController: purchaseController,
      placementsQueue: dependencyContainer.placementsQueue,
      purchaseManager: dependencyContainer.purchaseManager,
      productsManager: dependencyContainer.productsManager,
      postPurchaseRedeemer: redeemer,
      factory: dependencyContainer
    )
    let tracked = tracked
    transactionManager.trackEvents { event in
      await tracked.record(event)
    }
    let (firstPaywall, _) = makePaywall()
    let (secondPaywall, _) = makePaywall()

    async let first = transactionManager.purchase(.internal("app_store_product", firstPaywall, false))
    async let second = transactionManager.purchase(.internal("app_store_product", secondPaywall, false))
    let results = await [first, second]

    #expect(results == [.cancelled, .cancelled])
    #expect(purchaseController.purchaseCount == 2)
    #expect(purchaseController.mostRunningAtOnce == 1)
    dependencyContainer.makePurchasingCoordinator().reset()
  }

  @Test("A complete is handled during another purchase, since the buyer paid, and leaves it in progress")
  func complete_duringOtherPurchase_finishesPurchase() async throws {
    let (checkoutHandler, product) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()
    let coordinator = dependencyContainer.makePurchasingCoordinator()
    let appStoreProduct = StoreProduct(
      sk1Product: MockSkProduct(productIdentifier: "app_store_product"),
      entitlements: [.stub()]
    )
    // An App Store purchase made outside the paywall, or one observer mode never released.
    coordinator.beginPurchase(
      of: appStoreProduct,
      source: .purchaseFunc(appStoreProduct),
      isFreeTrialAvailable: false
    )
    let otherPurchaseDate = coordinator.purchase?.purchaseDate

    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: true),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["complete"])
    guard case let .complete(_, transaction, _) = try #require(await tracked.events.last).state else {
      Issue.record("Expected transaction_complete")
      return
    }
    #expect(transaction?.originalTransactionIdentifier == serverTransactionId)
    #expect(await redeemer.redeemCountEventually() == 1)
    #expect(await finishes.waitForResults() == [.purchased(product)])
    guard case let .purchaseFunc(otherProduct) = coordinator.purchase?.source else {
      Issue.record("Expected the other purchase to stay in progress")
      return
    }
    #expect(otherProduct.productIdentifier == "app_store_product")
    #expect(coordinator.purchase?.product.productIdentifier == "app_store_product")
    #expect(coordinator.purchase?.isCustomStoreCheckout == false)
    #expect(coordinator.purchase?.purchaseDate == otherPurchaseDate)
    coordinator.reset()
  }

  @Test("A step waits for a purchase started from the paywall, then finishes the checkout")
  func step_waitsForPaywallPurchase() async throws {
    let purchaseController = RecordingPurchaseController()
    purchaseController.purchaseDurationNs = 300_000_000
    let dependencyContainer = DependencyContainer(purchaseController: purchaseController)
    let superwall = Superwall(dependencyContainer: dependencyContainer)
    let product = makeCustomStoreProduct()
    await dependencyContainer.storeKitManager.setProduct(product, forIdentifier: productId)
    let tracked = TrackedTransactions()
    dependencyContainer.transactionManager.trackEvents { event in
      await tracked.record(event)
    }
    let (paywallVc, _) = makePaywall(in: dependencyContainer)

    // A purchase through the purchase controller, then the checkout completes while it's in flight.
    let purchase = Task { @MainActor in
      await superwall.eventDidOccur(
        .initiatePurchase(productId: productId, shouldDismiss: false),
        on: paywallVc
      )
    }
    try? await Task.sleep(nanoseconds: 50_000_000)
    await superwall.eventDidOccur(
      .customStoreCheckout(
        .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: false)
      ),
      on: paywallVc
    )
    await purchase.value

    let completedIds = await tracked.events.compactMap { event -> String? in
      guard case let .complete(_, transaction, _) = event.state else {
        return nil
      }
      return transaction?.originalTransactionIdentifier
    }
    // The purchase finished with its own transaction, then the checkout with the server's.
    #expect(completedIds.count == 2)
    #expect(completedIds.first != serverTransactionId)
    #expect(completedIds.last == serverTransactionId)
    #expect(purchaseController.purchaseCount == 1)
  }

  // MARK: - Ordering

  @Test("The paywall hands over checkout steps one at a time, in order")
  func steps_areHandedOverInOrder() async {
    let eventDelegate = SlowStartEventDelegate()
    let (paywallVc, _) = makePaywall(eventDelegate: eventDelegate)

    paywallVc.handleCustomStoreCheckout(.start(productId: productId, customTransactionId: serverTransactionId))
    paywallVc.handleCustomStoreCheckout(.abandon(productId: productId))

    let log = await eventDelegate.waitForLog(count: 3)
    #expect(log == ["start began", "start ended", "\(CustomStoreCheckout.abandon(productId: productId))"])
  }

  // MARK: - Paywall closed mid-checkout

  @Test("Ending a paywall's checkout mid-way abandons it once, without a paywall, and frees the coordinator")
  func paywallClosed_endsCheckout() async {
    let dependencyContainer = DependencyContainer()
    let superwall = Superwall(dependencyContainer: dependencyContainer)
    await dependencyContainer.storeKitManager.setProduct(makeCustomStoreProduct(), forIdentifier: productId)
    let tracked = tracked
    dependencyContainer.transactionManager.trackEvents { event in
      await tracked.record(event)
    }
    let (paywallVc, finishes) = makePaywall(in: dependencyContainer, eventDelegate: superwall)

    // The paywall closes right after handing over the start, before it has run.
    paywallVc.handleCustomStoreCheckout(.start(productId: productId, customTransactionId: serverTransactionId))
    paywallVc.endCustomStoreCheckout()
    // Presenting it again ends nothing more.
    paywallVc.endCustomStoreCheckout()

    let events = await tracked.waitForEvents(count: 3)
    #expect(events.count == 2)
    #expect(await trackedStates() == ["start", "abandon"])
    #expect(await store(of: events[1]) == "CUSTOM")
    // The SDK concluded this abandon, so no transaction_abandon campaign shows a paywall.
    #expect(events[1].canImplicitlyTriggerPaywall == false)
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == nil)
    // Nothing holds the purchasing coordinator, so observer mode sees App Store purchases again.
    #expect(dependencyContainer.makePurchasingCoordinator().purchase?.source == nil)
    #expect(await finishes.waitForResults().isEmpty)
  }

  @Test("A checkout ended with its paywall doesn't block a later checkout on another paywall")
  func endedCheckout_doesNotBlockLaterCheckout() async throws {
    let (checkoutHandler, product) = await makeCheckoutHandler()
    let (closedPaywall, _) = makePaywall()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: "first"),
      paywallViewController: closedPaywall
    )
    await checkoutHandler.endCheckout(of: closedPaywall)
    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: true),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start", "abandon", "start", "complete"])
    guard case let .complete(_, transaction, _) = try #require(await tracked.events.last).state else {
      Issue.record("Expected transaction_complete")
      return
    }
    #expect(transaction?.originalTransactionIdentifier == serverTransactionId)
    #expect(await redeemer.redeemCountEventually() == 1)
    #expect(await finishes.waitForResults() == [.purchased(product)])
    #expect(dependencyContainer.makePurchasingCoordinator().purchase?.source == nil)
  }

  @Test("Ending a paywall's checkout leaves other paywalls' checkouts and App Store purchases alone")
  func endCheckout_leavesOtherPurchasesAlone() async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()
    let (otherPaywall, _) = makePaywall()
    let coordinator = dependencyContainer.makePurchasingCoordinator()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    await checkoutHandler.endCheckout(of: otherPaywall)
    #expect(coordinator.purchase?.isCustomStoreCheckout == true)
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == productId)
    coordinator.reset()

    coordinator.beginPurchase(
      of: StoreProduct(sk1Product: MockSkProduct(productIdentifier: "app_store_product"), entitlements: [.stub()]),
      source: .internal("app_store_product", paywallVc, true),
      isFreeTrialAvailable: false
    )
    await checkoutHandler.endCheckout(of: paywallVc)
    #expect(coordinator.purchase?.product.productIdentifier == "app_store_product")

    #expect(await trackedStates() == ["start"])
    coordinator.reset()
  }

  @Test(
    "A new checkout replaces one that never ended, abandoning it",
    arguments: ["another product", "another paywall"], [true, false]
  )
  func newCheckout_replacesStaleCheckout(staleCheckoutOn: String, newCheckoutStarts: Bool) async throws {
    let (checkoutHandler, product) = await makeCheckoutHandler()
    let otherProductId = "pro_annual"
    await dependencyContainer.storeKitManager.setProduct(
      makeCustomStoreProduct(id: otherProductId),
      forIdentifier: otherProductId
    )
    let (paywallVc, finishes) = makePaywall()
    let (otherPaywall, _) = makePaywall()
    let isOtherPaywall = staleCheckoutOn == "another paywall"

    // A checkout whose end never arrives, e.g. its sheet was swiped away.
    await checkoutHandler.handle(
      .start(productId: isOtherPaywall ? productId : otherProductId, customTransactionId: "stale"),
      paywallViewController: isOtherPaywall ? otherPaywall : paywallVc
    )
    if newCheckoutStarts {
      await checkoutHandler.handle(
        .start(productId: productId, customTransactionId: serverTransactionId),
        paywallViewController: paywallVc
      )
      #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == productId)
      #expect(otherPaywall.store.read { $0.customStoreCheckoutProductId } == nil)
    }
    // Or only its completion arrives, e.g. its start was ignored.
    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: true),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start", "abandon"] + (newCheckoutStarts ? ["start"] : []) + ["complete"])
    // Replacing the stale checkout doesn't present a paywall over the one being bought from.
    #expect(await tracked.events[1].canImplicitlyTriggerPaywall == false)
    // Only another paywall's page hears of the stale checkout's abandon. This one has moved on.
    if isOtherPaywall {
      #expect(await waitForPageEvent("transaction_abandon", in: otherPaywall).contains("transaction_abandon"))
    } else {
      #expect(await waitForPageEvent("transaction_complete", in: paywallVc).contains("transaction_complete"))
      #expect(!pageEvents(in: webView(of: paywallVc)).contains("transaction_abandon"))
    }
    guard case let .complete(_, transaction, _) = try #require(await tracked.events.last).state else {
      Issue.record("Expected transaction_complete")
      return
    }
    #expect(transaction?.originalTransactionIdentifier == serverTransactionId)
    #expect(await finishes.waitForResults() == [.purchased(product)])
    #expect(dependencyContainer.makePurchasingCoordinator().purchase?.source == nil)
  }

  @Test("A fail of another checkout leaves the checkout in progress alone")
  func failOfOtherCheckout_isIgnored() async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let otherProductId = "pro_annual"
    await dependencyContainer.storeKitManager.setProduct(
      makeCustomStoreProduct(id: otherProductId),
      forIdentifier: otherProductId
    )
    let (paywallVc, _) = makePaywall()
    let coordinator = dependencyContainer.makePurchasingCoordinator()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    await checkoutHandler.handle(
      .fail(productId: otherProductId, message: "Unavailable"),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start"])
    #expect(coordinator.purchase?.product.productIdentifier == productId)
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == productId)
    #expect(paywallVc.alertMessages.isEmpty)
    coordinator.reset()
  }

  @Test("A checkout that completes after its paywall closed still counts, without a dismissal")
  func completeAfterPaywallClosed_finishesPurchase() async throws {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    paywallVc.isOpen = false
    await checkoutHandler.endCheckout(of: paywallVc)
    // The buyer paid in the browser anyway.
    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: true),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start", "abandon", "complete"])
    guard case let .complete(_, transaction, _) = try #require(await tracked.events.last).state else {
      Issue.record("Expected transaction_complete")
      return
    }
    #expect(transaction?.originalTransactionIdentifier == serverTransactionId)
    #expect(await redeemer.redeemCountEventually() == 1)
    // There's no paywall left to dismiss.
    #expect(await finishes.waitForResults().isEmpty)
    #expect(dependencyContainer.makePurchasingCoordinator().purchase?.source == nil)
  }

  @Test("A checkout that completes as its paywall closes isn't dismissed again")
  func completeWhilePaywallCloses_doesNotDismiss() async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    paywallVc.isDismissing = true
    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: true),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start", "complete"])
    #expect(await finishes.waitForResults().isEmpty)
  }

  @Test("A fail after the paywall began to close is ignored", arguments: [true, false])
  func failAfterPaywallClosed_isIgnored(hasClosed: Bool) async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    paywallVc.isDismissing = true
    if hasClosed {
      paywallVc.isOpen = false
      await checkoutHandler.endCheckout(of: paywallVc)
    }
    await checkoutHandler.handle(
      .fail(productId: productId, message: "Unavailable"),
      paywallViewController: paywallVc
    )

    #expect(await tracked.waitForEvents(count: hasClosed ? 3 : 2).count == (hasClosed ? 2 : 1))
    #expect(await trackedStates() == (hasClosed ? ["start", "abandon"] : ["start"]))
    #expect(paywallVc.alertMessages.isEmpty)
    #expect(await finishes.waitForResults().isEmpty)
    dependencyContainer.makePurchasingCoordinator().reset()
  }

  @Test("A paywall inside a container that's being dismissed is closing")
  func paywallInDismissingContainer_isClosing() {
    let (paywallVc, _) = makePaywall()
    #expect(paywallVc.isClosing == false)
    let container = DismissingContainerViewController()

    container.addChild(paywallVc)

    #expect(paywallVc.isClosing)
    paywallVc.removeFromParent()
  }

  @Test("Closing the in-app browser when none is open returns straight away")
  func closeSafari_withNothingOpen_returnsImmediately() async {
    let (paywallVc, _) = makePaywall()
    let start = Date()

    // A long timeout and a loose limit: on a busy machine the main thread can be held up for
    // seconds, which says nothing about whether this waited for the timeout.
    await paywallVc.closeSafari(timeoutNs: 120_000_000_000)

    #expect(Date().timeIntervalSince(start) < 60)
  }

  @Test("An abandon after the checkout already ended is ignored", arguments: [true, false])
  func lateAbandon_isIgnored(afterCompletion: Bool) async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, _) = makePaywall()

    await checkoutHandler.handle(
      .start(productId: productId, customTransactionId: serverTransactionId),
      paywallViewController: paywallVc
    )
    if afterCompletion {
      await checkoutHandler.handle(
        .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: false),
        paywallViewController: paywallVc
      )
    } else {
      // The paywall closed, then its page reported the abandon too.
      await checkoutHandler.endCheckout(of: paywallVc)
    }
    await checkoutHandler.handle(
      .abandon(productId: productId),
      paywallViewController: paywallVc
    )

    #expect(await trackedStates() == ["start", afterCompletion ? "complete" : "abandon"])
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == nil)
    #expect(dependencyContainer.makePurchasingCoordinator().purchase?.source == nil)
  }

  // MARK: - Subscription status

  private func makeRedeemer(
    in dependencyContainer: DependencyContainer,
    superwall: Superwall
  ) -> (WebEntitlementRedeemer, NetworkMock) {
    let network = NetworkMock(options: dependencyContainer.makeSuperwallOptions(), factory: dependencyContainer)
    network.getWebEntitlementsResponse = RedeemResponse(
      results: [],
      customerInfo: CustomerInfo(
        subscriptions: [],
        nonSubscriptions: [],
        entitlements: [Entitlement(id: "pro", isActive: true, store: .custom)]
      )
    )
    let redeemer = WebEntitlementRedeemer(
      network: network,
      storage: dependencyContainer.storage,
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      delegate: dependencyContainer.delegateAdapter,
      purchaseController: dependencyContainer.purchaseController,
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      superwall: superwall
    )
    return (redeemer, network)
  }

  @Test("Without a purchase controller, a completed checkout makes the subscription status active")
  func complete_withoutPurchaseController_activatesSubscription() async {
    defer {
      dependencyContainer.storage.delete(LatestRedeemResponse.self)
      dependencyContainer.storage.delete(LastWebEntitlementsFetchDate.self)
    }
    let superwall = Superwall(dependencyContainer: dependencyContainer)
    let (redeemer, _) = makeRedeemer(in: dependencyContainer, superwall: superwall)
    let (checkoutHandler, _) = await makeCheckoutHandler(postPurchaseRedeemer: redeemer)
    let (paywallVc, _) = makePaywall()

    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: false),
      paywallViewController: paywallVc
    )

    for _ in 0..<40 where !superwall.subscriptionStatus.isActive {
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
    #expect(superwall.subscriptionStatus == .active([Entitlement(id: "pro", isActive: true, store: .custom)]))
  }

  @Test("With a purchase controller, a completed checkout leaves the subscription status to the app")
  func complete_withPurchaseController_doesNotSetSubscriptionStatus() async {
    let purchaseController = RecordingPurchaseController()
    let dependencyContainer = DependencyContainer(purchaseController: purchaseController)
    defer {
      dependencyContainer.storage.delete(LatestRedeemResponse.self)
      dependencyContainer.storage.delete(LastWebEntitlementsFetchDate.self)
    }
    let superwall = Superwall(dependencyContainer: dependencyContainer)
    let (redeemer, network) = makeRedeemer(in: dependencyContainer, superwall: superwall)
    let (checkoutHandler, _) = await makeCheckoutHandler(
      in: dependencyContainer,
      postPurchaseRedeemer: redeemer
    )
    let (paywallVc, _) = makePaywall(in: dependencyContainer)
    let statusBefore = superwall.subscriptionStatus

    await checkoutHandler.handle(
      .complete(productId: productId, customTransactionId: serverTransactionId, shouldDismiss: false),
      paywallViewController: paywallVc
    )

    for _ in 0..<40 where dependencyContainer.entitlementsInfo.web.isEmpty {
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
    // The web entitlements update as they do for any purchase...
    #expect(network.redeemCallCount >= 1)
    #expect(dependencyContainer.entitlementsInfo.web.map(\.id) == ["pro"])
    // ...but the status is the app's to set, and its purchase controller isn't asked to buy.
    #expect(superwall.subscriptionStatus == statusBefore)
    #expect(purchaseController.purchaseCount == 0)
    #expect(self.purchaseController.purchaseCount == 0)
  }

  // MARK: - Unknown products

  @Test("A checkout of a product the paywall doesn't sell is ignored", arguments: [
    CustomStoreCheckout.start(productId: "unknown", customTransactionId: "txn"),
    .complete(productId: "unknown", customTransactionId: "txn", shouldDismiss: true),
    .abandon(productId: "unknown"),
    .fail(productId: "unknown", message: "Unavailable")
  ])
  func unknownProduct_isIgnored(checkout: CustomStoreCheckout) async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(checkout, paywallViewController: paywallVc)

    #expect(await tracked.waitForEvents(count: 1).isEmpty)
    #expect(await finishes.waitForResults().isEmpty)
    #expect(paywallVc.alertMessages.isEmpty)
    #expect(paywallVc.store.read { $0.customStoreCheckoutProductId } == nil)
    #expect(purchaseController.purchaseCount == 0)
  }

  @Test("A checkout of an App Store product is ignored")
  func appStoreProduct_isIgnored() async {
    let (checkoutHandler, _) = await makeCheckoutHandler()
    await dependencyContainer.storeKitManager.setProduct(
      StoreProduct(sk1Product: MockSkProduct(productIdentifier: "app_store_product"), entitlements: [.stub()]),
      forIdentifier: "app_store_product"
    )
    let (paywallVc, finishes) = makePaywall()

    await checkoutHandler.handle(
      .complete(productId: "app_store_product", customTransactionId: "txn", shouldDismiss: true),
      paywallViewController: paywallVc
    )

    #expect(await tracked.events.isEmpty)
    #expect(await finishes.waitForResults().isEmpty)
  }
}

private extension RecordingPostPurchaseRedeemer {
  /// Gives the background redeem time to start.
  func redeemCountEventually() async -> Int {
    for _ in 0..<40 where redeemCount == 0 {
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
    return redeemCount
  }
}
