//
//  ProductsFetcherSK1Tests.swift
//  SuperwallKitTests
//
//  Created by Yusuf Tör on 30/11/2026.
//
// swiftlint:disable all

import Foundation
import StoreKit
import Testing
@testable import SuperwallKit

/// A store request that never reaches the store. Tests answer it by calling
/// the fetcher's delegate methods.
private final class FakeProductsRequest: SKProductsRequest {
  override func start() {}
  override func cancel() {}
}

private final class FakeProductsResponse: SKProductsResponse {
  private let fakeProducts: [SKProduct]

  init(products: [SKProduct]) {
    self.fakeProducts = products
    super.init()
  }

  override var products: [SKProduct] {
    return fakeProducts
  }
}

/// The store requests a fetcher has made, in order.
private final class MadeRequests: @unchecked Sendable {
  private let lock = NSLock()
  private var requests: [SKProductsRequest] = []

  func make(_ identifiers: Set<String>) -> SKProductsRequest {
    let request = FakeProductsRequest(productIdentifiers: identifiers)
    lock.lock()
    requests.append(request)
    lock.unlock()
    return request
  }

  var all: [SKProductsRequest] {
    lock.lock()
    defer { lock.unlock() }
    return requests
  }

  /// Waits until `count` requests have been made, for up to five seconds.
  func wait(for count: Int) async -> [SKProductsRequest] {
    for _ in 0..<500 {
      if all.count >= count {
        break
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return all
  }
}

struct ProductsFetcherSK1Tests {
  private let dependencyContainer = DependencyContainer()
  private let identifiers: Set<String> = ["abc"]

  private func makeFetcher(_ requests: MadeRequests) -> ProductsFetcherSK1 {
    return ProductsFetcherSK1(
      entitlementsInfo: dependencyContainer.entitlementsInfo,
      makeRequest: requests.make
    )
  }

  @Test("A request that doesn't retry fails on the first error")
  func errorWithoutRetries() async throws {
    let requests = MadeRequests()
    let fetcher = makeFetcher(requests)
    let identifiers = identifiers

    let fetch = Task {
      try await fetcher.products(
        identifiers: identifiers,
        forPaywall: nil,
        placement: nil,
        retriesOnError: false
      )
    }
    let made = await requests.wait(for: 1)
    try #require(made.count == 1)
    fetcher.request(made[0], didFailWithError: URLError(.notConnectedToInternet))

    await #expect(throws: URLError.self) {
      _ = try await fetch.value
    }
    #expect(requests.all.count == 1)
  }

  @Test("Requests for the same products with different retry settings don't share an outcome")
  func overlappingRequestsWithDifferentRetrySettings() async throws {
    let requests = MadeRequests()
    let fetcher = makeFetcher(requests)
    let identifiers = identifiers

    let retrying = Task {
      try await fetcher.products(
        identifiers: identifiers,
        forPaywall: nil,
        placement: nil,
        retriesOnError: true
      )
    }
    try #require(await requests.wait(for: 1).count == 1)

    let singleAttempt = Task {
      try await fetcher.products(
        identifiers: identifiers,
        forPaywall: nil,
        placement: nil,
        retriesOnError: false
      )
    }
    // Each gets a store request of its own.
    let made = await requests.wait(for: 2)
    try #require(made.count == 2)

    // The single attempt fails without ending the one that retries.
    fetcher.request(made[1], didFailWithError: URLError(.notConnectedToInternet))
    await #expect(throws: URLError.self) {
      _ = try await singleAttempt.value
    }

    let product = MockSkProduct(productIdentifier: "abc", price: 1.99)
    fetcher.productsRequest(made[0], didReceive: FakeProductsResponse(products: [product]))
    let products = try await retrying.value
    #expect(products.map(\.productIdentifier) == ["abc"])
  }

  @Test("Requests for the same products with the same retry setting share one store request")
  func overlappingRequestsWithTheSameRetrySetting() async throws {
    let requests = MadeRequests()
    let fetcher = makeFetcher(requests)
    let identifiers = identifiers

    let fetches = (0..<2).map { _ in
      Task {
        try await fetcher.products(
          identifiers: identifiers,
          forPaywall: nil,
          placement: nil,
          retriesOnError: false
        )
      }
    }
    try #require(await requests.wait(for: 1).count == 1)
    // Gives the second fetch time to join the first one's request.
    try await Task.sleep(nanoseconds: 200_000_000)
    let made = requests.all
    try #require(made.count == 1)

    let product = MockSkProduct(productIdentifier: "abc", price: 1.99)
    fetcher.productsRequest(made[0], didReceive: FakeProductsResponse(products: [product]))
    for fetch in fetches {
      #expect(try await fetch.value.map(\.productIdentifier) == ["abc"])
    }
  }
}
