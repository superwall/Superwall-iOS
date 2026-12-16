//
//  ObserverModeTracker.swift
//  SuperwallKit
//
//  Created by Superwall on 05/11/2026.
//

import Foundation

/// Tracks the purchases the app makes itself when `shouldObservePurchases`
/// is on.
///
/// What it remembers lives in an ``ObserverModeStore``, changed only by
/// ``ObserverModeAction``s, with this class as their context. Async work
/// (reading StoreKit 2, looking up products and tracking) runs one step at a
/// time on a ``SerialTaskCoordinator``, like Android's `SequentialActor`.
final class ObserverModeTracker: ObserverModeContext, @unchecked Sendable {
  typealias Factory = OptionsFactory
    & PurchasedTransactionsFactory
    & TransactionManagerFactory

  /// Every change to what observer mode remembers goes through this store.
  /// The first use waits for what earlier launches saved, which loads in the
  /// background from when this object is created.
  var store: ObserverModeStore {
    savedState.wait()
    return loadedStore
  }
  /// The store itself. Only ``store`` and the load of the saved state use it
  /// directly.
  private let loadedStore: ObserverModeStore
  private let savedState = BackgroundLoad(label: "com.superwall.observermode.load")
  /// Runs the async steps one at a time, in order.
  let operations = SerialTaskCoordinator()
  let allTransactionsProvider: AllTransactionsProviderType
  // Weak, since the factory owns this tracker through the purchase manager.
  // Queued work can outlive the factory, and then does nothing.
  private weak var factory: Factory?
  private let storage: Storage

  init(
    storage: Storage,
    allTransactionsProvider: AllTransactionsProviderType = SK2AllTransactionsProvider(),
    factory: Factory
  ) {
    self.storage = storage
    self.allTransactionsProvider = allTransactionsProvider
    self.factory = factory
    let loadedStore = ObserverModeStore(initial: ObserverModeState())
    self.loadedStore = loadedStore

    // Read off this thread, which is usually the main thread at launch.
    savedState.start {
      let didRecordLegacy = storage.get(DidCacheLegacyTransactions.self) ?? false
      loadedStore.update(
        ObserverModeUpdate.savedStateLoaded(
          ObserverModeState(
            purchasingProductIds: storage.get(PurchasingProductIds.self) ?? [],
            handledTransactionIds: storage.get(SK2TransactionIds.self) ?? [],
            legacyRecording: didRecordLegacy ? .recorded : .notRecorded
          )
        )
      )
    }
  }

  var state: ObserverModeState {
    store.state
  }

  // MARK: - Calls from the purchase flow

  /// Starts observing a StoreKit 1 purchase the app started, unless it's
  /// already being observed, such as a purchase put back on the queue.
  /// Returns once the purchase is being followed, also when another call
  /// started observing it and is still loading its product: the caller's
  /// next transaction may be this purchase's result.
  func observeSK1Purchase(ofProductId productId: String) async {
    store.dispatch(ObserverModeAction.sk1PurchaseStarted(productId: productId), in: self)
    await operations.flush()
  }

  /// Forgets the StoreKit 1 purchases of products whose transactions left
  /// the payment queue.
  func removeFromQueue(productIds: Set<String>) {
    store.dispatch(ObserverModeAction.sk1TransactionsLeftQueue(productIds: productIds), in: self)
  }

  /// Marks the transactions of a purchase made through Superwall as handled,
  /// so detection doesn't track them again.
  func markSynced(transactionIds: Set<UInt64>) {
    store.dispatch(ObserverModeAction.sdkPurchaseCompleted(transactionIds: transactionIds), in: self)
  }

  /// Records the transactions made before observer mode was turned on, the
  /// first time it's on, so detection doesn't track them.
  func cacheLegacyTransactions() {
    operations.enqueue { [weak self] in
      await self?.recordLegacyTransactions()
    }
  }

  /// Tracks the latest StoreKit 2 purchase if the app made it itself and it
  /// hasn't been handled yet. Returns once it's been tracked. Detections run
  /// one at a time, after the legacy transactions have been recorded.
  func detectUnobservedTransactions() async {
    await operations.run { [weak self] in
      await self?.detectUnobservedPurchase()
    }
    // Waits for the tracking the detection queued.
    await operations.flush()
  }

  // MARK: - ObserverModeContext

  var observesPurchases: Bool {
    factory?.makeSuperwallOptions().shouldObservePurchases ?? false
  }

  var isPurchaseInProgress: Bool {
    factory?.makePurchasingCoordinator().hasPurchaseInProgress ?? false
  }

  func save(_ state: ObserverModeState) {
    storage.save(state.purchasingProductIds, forType: PurchasingProductIds.self)
    storage.save(state.handledTransactionIds, forType: SK2TransactionIds.self)
    storage.save(state.legacyRecording == .recorded, forType: DidCacheLegacyTransactions.self)
  }

  func startObserving(productId: String) {
    operations.enqueue { [weak self] in
      await self?.factory?.makeTransactionManager().observeSK1Transaction(for: productId)
    }
  }

  func trackObservedPurchase(_ transaction: ObservedTransaction) {
    operations.enqueue { [weak self] in
      await self?.factory?.makeTransactionManager().logObservedPurchase(
        ofProductId: transaction.productId,
        startedOffer: transaction.startedOffer
      )
    }
  }
}
