//
//  PaywallRequestManagerTests.swift
//  SuperwallKitTests
//
//  Created by Yusuf Tör on 30/11/2026.
//
// swiftlint:disable all

import Foundation
import Testing
@testable import SuperwallKit

/// Answers each product request with the next result in the list, then keeps
/// giving the last one. While held, requests wait for `release()`.
private final actor ProductsFetcherSequenceMock: ProductFetchable {
  private var results: [Result<Set<StoreProduct>, Error>]
  private(set) var callCount = 0
  private(set) var retriesOnError: [Bool] = []
  private var isHolding = false
  private var heldRequests: [CheckedContinuation<Void, Never>] = []

  init(results: [Result<Set<StoreProduct>, Error>]) {
    self.results = results
  }

  func hold() {
    isHolding = true
  }

  func release() {
    isHolding = false
    heldRequests.forEach { $0.resume() }
    heldRequests = []
  }

  /// Waits until `count` product requests have been made, for up to five
  /// seconds, and says whether they were.
  func waitForCalls(_ count: Int) async -> Bool {
    for _ in 0..<500 {
      if callCount >= count {
        return true
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return callCount >= count
  }

  func products(
    identifiers: Set<String>,
    forPaywall paywall: Paywall?,
    placement: PlacementData?,
    retriesOnError: Bool
  ) async throws -> Set<StoreProduct> {
    callCount += 1
    self.retriesOnError.append(retriesOnError)
    let result = results.count > 1 ? results.removeFirst() : results[0]
    if isHolding {
      await withCheckedContinuation { continuation in
        heldRequests.append(continuation)
      }
    }
    return try result.get()
  }
}

struct PaywallRequestManagerTests {
  private static let productId = "abc"

  /// Holds what the request manager only keeps unowned references to.
  private struct Setup {
    let dependencyContainer: DependencyContainer
    let network: NetworkMock
    let storeKitManager: StoreKitManager
    let fetcher: ProductsFetcherSequenceMock
    let manager: PaywallRequestManager
  }

  private static var loadedProducts: Result<Set<StoreProduct>, Error> {
    let product = MockSkProduct(
      productIdentifier: productId,
      price: 1.99
    )
    return .success([StoreProduct(sk1Product: product, entitlements: [])])
  }

  private static var noProducts: Result<Set<StoreProduct>, Error> {
    return .failure(ProductFetchingError.noProductsFound([productId]))
  }

  private func makeSetup(
    productResults: [Result<Set<StoreProduct>, Error>]
  ) -> Setup {
    let dependencyContainer = DependencyContainer()
    let fetcher = ProductsFetcherSequenceMock(results: productResults)
    let productsManager = ProductsManager(
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      storeKitVersion: .storeKit1,
      productsFetcher: fetcher
    )
    let storeKitManager = StoreKitManager(productsManager: productsManager)
    let network = NetworkMock(
      options: dependencyContainer.makeSuperwallOptions(),
      factory: dependencyContainer
    )
    network.getPaywallResult = .success(
      Paywall.stub()
        .setting(
          \.products,
          to: [
            Product(
              name: "primary",
              type: .appStore(.init(id: Self.productId)),
              id: Self.productId,
              entitlements: []
            )
          ]
        )
    )
    let manager = PaywallRequestManager(
      storeKitManager: storeKitManager,
      network: network,
      factory: dependencyContainer
    )
    return Setup(
      dependencyContainer: dependencyContainer,
      network: network,
      storeKitManager: storeKitManager,
      fetcher: fetcher,
      manager: manager
    )
  }

  private func makeRequest() -> PaywallRequest {
    return PaywallRequest(
      placementData: nil,
      responseIdentifiers: .init(paywallId: "identifier"),
      overrides: .init(isFreeTrial: false),
      isDebuggerLaunched: false,
      presentationSourceType: nil,
      retryCount: 0
    )
  }

  @Test("A paywall whose products failed to load gets them on the next request")
  func getPaywall_productsFailedThenLoad() async throws {
    let setup = makeSetup(productResults: [Self.noProducts, Self.loadedProducts])

    let first = try await setup.manager.getPaywall(from: makeRequest())
    #expect(first.productsLoadingInfo.failAt != nil)
    #expect(first.productVariables?.isEmpty != false)

    let second = try await setup.manager.getPaywall(from: makeRequest())
    #expect(second.productsLoadingInfo.failAt == nil)
    #expect(second.productsLoadingInfo.endAt != nil)
    #expect(second.productVariables?.map(\.id) == [Self.productId])
    #expect(second.presentationId != first.presentationId)
    #expect(await setup.storeKitManager.productsById[Self.productId] != nil)

    // Only the products are fetched again, not the paywall.
    #expect(await setup.fetcher.callCount == 2)
    #expect(setup.network.getPaywallCallCount == 1)
  }

  @Test("A paywall keeps asking for its products while they fail to load")
  func getPaywall_productsKeepFailing() async throws {
    let setup = makeSetup(productResults: [Self.noProducts])

    for _ in 0..<3 {
      let paywall = try await setup.manager.getPaywall(from: makeRequest())
      #expect(paywall.productsLoadingInfo.failAt != nil)
    }

    #expect(await setup.fetcher.callCount == 3)
    #expect(setup.network.getPaywallCallCount == 1)
  }

  @Test("A paywall whose products loaded is served from the cache")
  func getPaywall_productsLoaded() async throws {
    let setup = makeSetup(productResults: [Self.loadedProducts])

    _ = try await setup.manager.getPaywall(from: makeRequest())
    let second = try await setup.manager.getPaywall(from: makeRequest())
    #expect(second.productVariables?.map(\.id) == [Self.productId])

    #expect(await setup.fetcher.callCount == 1)
    #expect(setup.network.getPaywallCallCount == 1)
  }

  @Test("Products are asked for once, without retries, when loading them again")
  func getPaywall_reloadDoesNotRetryOnError() async throws {
    let setup = makeSetup(productResults: [Self.noProducts, Self.loadedProducts])

    _ = try await setup.manager.getPaywall(from: makeRequest())
    _ = try await setup.manager.getPaywall(from: makeRequest())

    #expect(await setup.fetcher.retriesOnError == [true, false])
  }

  @Test("Requests made while the products are loading again share one fetch")
  func getPaywall_productsFailedThenConcurrentRequests() async throws {
    let setup = makeSetup(productResults: [Self.noProducts, Self.loadedProducts])
    _ = try await setup.manager.getPaywall(from: makeRequest())

    await setup.fetcher.hold()
    let manager = setup.manager
    let request = makeRequest()
    let first = Task { try await manager.getPaywall(from: request) }
    try #require(await setup.fetcher.waitForCalls(2))
    let second = Task { try await manager.getPaywall(from: request) }
    // Gives the second request time to reach the fetch that's being held.
    try await Task.sleep(nanoseconds: 200_000_000)
    await setup.fetcher.release()

    for paywall in [try await first.value, try await second.value] {
      #expect(paywall.productVariables?.map(\.id) == [Self.productId])
    }
    #expect(await setup.fetcher.callCount == 2)
  }

  @Test("A paywall removed while its products load again isn't put back in the cache")
  func getPaywall_removedWhileProductsLoadAgain() async throws {
    let setup = makeSetup(productResults: [Self.noProducts, Self.loadedProducts])
    _ = try await setup.manager.getPaywall(from: makeRequest())

    await setup.fetcher.hold()
    let manager = setup.manager
    let request = makeRequest()
    let reload = Task { try await manager.getPaywall(from: request) }
    try #require(await setup.fetcher.waitForCalls(2))

    // The config changes the paywall while its products are loading again.
    await setup.manager.removePaywalls(withIds: [Paywall.stub().identifier])
    let newCacheKey = "new"
    setup.network.getPaywallResult = setup.network.getPaywallResult?
      .map { $0.setting(\.cacheKey, to: newCacheKey) }

    // A request made after that fetches the new paywall instead of waiting on
    // the load for the old one, which is why it makes a product request too.
    let afterRemoval = Task { try await manager.getPaywall(from: request) }
    try #require(await setup.fetcher.waitForCalls(3))
    await setup.fetcher.release()

    #expect(try await reload.value.cacheKey != newCacheKey)
    #expect(try await afterRemoval.value.cacheKey == newCacheKey)

    // The old paywall's load finishing didn't replace the new one.
    let later = try await setup.manager.getPaywall(from: makeRequest())
    #expect(later.cacheKey == newCacheKey)
    #expect(later.productVariables?.map(\.id) == [Self.productId])
    #expect(setup.network.getPaywallCallCount == 2)
    #expect(await setup.fetcher.callCount == 3)
  }
}
