//
//  File.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 19/09/2024.
//

import Foundation

enum ProductOverride {
  case byId(String)
  case byProduct(StoreProduct)
}

enum ProductFetchingError: LocalizedError {
  case noProductsFound(Set<String>)

  var errorDescription: String? {
    switch self {
    case .noProductsFound(let identifiers):
      return "Could not load products with identifiers: \(identifiers)"
    }
  }
}

protocol ProductFetchable: AnyObject {
  /// - Parameter retriesOnError: Whether a request that fails with an error
  ///   is made again, several seconds apart, before giving up.
  func products(
    identifiers: Set<String>,
    forPaywall paywall: Paywall?,
    placement: PlacementData?,
    retriesOnError: Bool
  ) async throws -> Set<StoreProduct>
}

final class ProductsManager {
  private let storeKitVersion: SuperwallOptions.StoreKitVersion
  private let productsFetcher: ProductFetchable

  init(
    entitlementsInfo: EntitlementsInfo,
    storeKitVersion: SuperwallOptions.StoreKitVersion,
    productsFetcher: ProductFetchable? = nil // For testing
  ) {
    self.storeKitVersion = storeKitVersion

    if let productsFetcher = productsFetcher {
      self.productsFetcher = productsFetcher
      return
    }
    if storeKitVersion == .storeKit2 {
      self.productsFetcher = ProductsFetcherSK2(entitlementsInfo: entitlementsInfo)
    } else {
      self.productsFetcher = ProductsFetcherSK1(entitlementsInfo: entitlementsInfo)
    }
  }

  func products(
    identifiers: Set<String>,
    forPaywall paywall: Paywall? = nil,
    placement: PlacementData? = nil,
    retriesOnError: Bool = true
  ) async throws -> Set<StoreProduct> {
    return try await productsFetcher.products(
      identifiers: identifiers,
      forPaywall: paywall,
      placement: placement,
      retriesOnError: retriesOnError
    )
  }
}
