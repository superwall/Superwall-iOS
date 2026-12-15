//
//  File.swift
//  
//
//  Created by Jake Mor on 10/19/21.
//

import Foundation
import Combine

/// Actor responsible for handling all paywall requests.
actor PaywallRequestManager {
  unowned let storeKitManager: StoreKitManager
  unowned let network: Network
  unowned let factory: Factory

  /// A fetch in progress. The id lets it tell, once it finishes, whether
  /// it's still the one requests are waiting on.
  private struct ActiveTask {
    let id: UUID
    let task: Task<Paywall, Error>
  }

  private var activeTasks: [String: ActiveTask] = [:]
  private var paywallsByHash: [String: Paywall] = [:]
  typealias Factory = DeviceHelperFactory
    & ConfigManagerFactory
    & ReceiptFactory
    & OptionsFactory

  init(
    storeKitManager: StoreKitManager,
    network: Network,
    factory: Factory
  ) {
    self.storeKitManager = storeKitManager
    self.network = network
    self.factory = factory
  }

  /// Removes cached `Paywall` objects by paywall ID.
  func removePaywalls(withIds ids: Set<String>) {
    for (hash, paywall) in paywallsByHash where ids.contains(paywall.identifier) {
      paywallsByHash.removeValue(forKey: hash)
      // A fetch still running for it is loading products onto the removed
      // paywall. Later requests don't wait on it, and fetch the new one.
      activeTasks.removeValue(forKey: hash)
    }
  }

  ///  Gets a paywall from a given request.
  ///
  ///  If a request for the same paywall is already in progress, it suspends until the request returns.
  ///
  ///  - Parameters:
  ///     - request: A request to get a paywall.
  ///  - Returns A paywall.
  func getPaywall(from request: PaywallRequest) async throws -> Paywall {
    let requestHash = self.requestHash(for: request)

    let cachedPaywall = request.isDebuggerLaunched ? nil : paywallsByHash[requestHash]

    // A paywall whose products didn't load stays cached, but isn't served as
    // it is: it would have no prices and couldn't be bought from for as long
    // as the app runs. Its products are fetched again below instead.
    if let cachedPaywall = cachedPaywall,
      cachedPaywall.productsLoadingInfo.failAt == nil {
      return await updatePaywall(cachedPaywall, for: request)
    }

    if let existingTask = activeTasks[requestHash] {
      var paywall = try await existingTask.task.value
      paywall = await updatePaywall(paywall, for: request)
      return paywall
    }

    let taskId = UUID()
    let task = Task<Paywall, Error> {
      try await loadPaywall(
        for: request,
        requestHash: requestHash,
        cachedPaywall: cachedPaywall,
        taskId: taskId
      )
    }

    activeTasks[requestHash] = ActiveTask(id: taskId, task: task)

    var paywall = try await task.value
    // The request that fetched the paywall keeps the id its response events were tracked with.
    paywall = await updatePaywall(paywall, for: request, isNewPresentation: false)

    return paywall
  }

  /// Fetches a paywall and its products, or only the products when
  /// `cachedPaywall` is one whose products failed to load before.
  private func loadPaywall(
    for request: PaywallRequest,
    requestHash: String,
    cachedPaywall: Paywall?,
    taskId: UUID
  ) async throws -> Paywall {
    do {
      let rawPaywall: Paywall
      if let cachedPaywall = cachedPaywall {
        rawPaywall = resetForProductsReload(cachedPaywall, request: request)
      } else {
        rawPaywall = try await getRawPaywall(from: request)
      }
      let paywallWithProducts = try await addProducts(
        to: rawPaywall,
        request: request,
        isReload: cachedPaywall != nil
      )
      if activeTasks[requestHash]?.id != taskId {
        // The paywall was removed while its products loaded, because the
        // config changed it. Saving this copy would bring the old one back.
        return paywallWithProducts
      }
      saveRequestHash(
        requestHash,
        paywall: paywallWithProducts,
        isDebuggerLaunched: request.isDebuggerLaunched
      )

      return paywallWithProducts
    } catch {
      if activeTasks[requestHash]?.id == taskId {
        activeTasks[requestHash] = nil
      }
      throw error
    }
  }

  /// The key a request's paywall is cached under.
  private func requestHash(for request: PaywallRequest) -> String {
    let deviceInfo = factory.makeDeviceInfo()
    let joinedSubstituteProductIds = request.overrides.products?.values
      .map { product in
        let id: String
        switch product {
        case .byId(let identifier):
          id = identifier
        case .byProduct(let product):
          id = product.productIdentifier
        }

        return id
      }
      .sorted { $0 < $1 }
      .joined()

    return PaywallLogic.requestHash(
      identifier: request.responseIdentifiers.paywallId,
      placement: request.placementData,
      locale: deviceInfo.locale,
      joinedSubstituteProductIds: joinedSubstituteProductIds
    )
  }

  /// Puts a cached paywall whose products didn't load back to how it was when
  /// its response arrived, as the request now fetching its products would
  /// have received it.
  private func resetForProductsReload(
    _ paywall: Paywall,
    request: PaywallRequest
  ) -> Paywall {
    var paywall = paywall
    paywall.presentationId = UUID().uuidString
    paywall.experiment = request.responseIdentifiers.experiment
    paywall.productsLoadingInfo = LoadingInfo()
    return paywall
  }

  private func updatePaywall(
    _ paywall: Paywall,
    for request: PaywallRequest,
    isNewPresentation: Bool = true
  ) async -> Paywall {
    var paywall = paywall
    if isNewPresentation {
      paywall.presentationId = UUID().uuidString
    }
    paywall.experiment = request.responseIdentifiers.experiment
    paywall.presentationSourceType = request.presentationSourceType
    if let featureGating = request.overrides.featureGatingBehavior {
      paywall.featureGating = featureGating
    }
    paywall = await refreshFreeTrialAvailability(for: paywall, request: request)
    return paywall
  }

  private func saveRequestHash(
    _ requestHash: String,
    paywall: Paywall,
    isDebuggerLaunched: Bool
  ) {
    activeTasks[requestHash] = nil
    if isDebuggerLaunched {
      return
    }
    // The request hash carries no dev-server component, so memoising in dev
    // mode would freeze whatever the dev server's state was at first fetch —
    // a transient miss would pin the published paywall for the whole process.
    // Preloading is off in dev mode, so this caching buys nothing there.
    if DevMode.isActive(factory.makeSuperwallOptions()) {
      return
    }
    paywallsByHash[requestHash] = paywall
  }
}
