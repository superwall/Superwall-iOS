//
//  SuperwallProductsResponse.swift
//  Superwall
//
//  Created by Claude on 2026-01-26.
//

import Foundation

/// Response from the /v1/products endpoint containing a list of products.
struct SuperwallProductsResponse: Decodable {
  /// The list of products.
  let data: [SuperwallProduct]

  enum CodingKeys: String, CodingKey {
    case data
  }

  init(data: [SuperwallProduct]) {
    self.data = data
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    // Decode product by product, so one malformed product doesn't lose all the others.
    let products = try container.decode([Throwable<SuperwallProduct>].self, forKey: .data)
    var decoded: [SuperwallProduct] = []
    for product in products {
      switch product.result {
      case .success(let product):
        decoded.append(product)
      case .failure(let error):
        Logger.debug(
          logLevel: .warn,
          scope: .network,
          message: "Skipped a product from the products endpoint that couldn't be read.",
          error: error
        )
      }
    }
    data = decoded
  }
}

/// A product from the Superwall catalog.
public struct SuperwallProduct: Decodable, Sendable {
  /// The type of object (always "product").
  public let object: String

  /// The product identifier (e.g., App Store product ID).
  public let identifier: String

  /// The product's display name.
  ///
  /// `nil` today: `/v1/products` doesn't return a name yet, so anything showing a web product
  /// falls back to its identifier. Populated automatically once the payload carries `name`.
  /// A `var` rather than a `let` purely so the memberwise initializer defaults it to `nil`,
  /// leaving existing construction sites untouched.
  public var name: String?

  /// The platform this product is for.
  public let platform: SuperwallProductPlatform

  /// The price of the product.
  public let price: SuperwallProductPrice?

  /// Subscription details if this is a subscription product.
  public let subscription: SuperwallProductSubscription?

  /// The entitlements associated with this product.
  public let entitlements: [SuperwallEntitlementRef]

  /// The storefront country code for pricing (e.g., "USA").
  public let storefront: String
}

extension SuperwallProduct {
  enum CodingKeys: String, CodingKey {
    case object
    case identifier
    case name
    case platform
    case price
    case subscription
    case entitlements
    case storefront
  }

  /// Decodes leniently, as Android does: `object`, `entitlements` and `storefront` fall back to
  /// defaults when they're missing, instead of failing the product.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    object = try container.decodeIfPresent(String.self, forKey: .object) ?? "product"
    identifier = try container.decode(String.self, forKey: .identifier)
    name = try container.decodeIfPresent(String.self, forKey: .name)
    platform = try container.decode(SuperwallProductPlatform.self, forKey: .platform)
    price = try container.decodeIfPresent(SuperwallProductPrice.self, forKey: .price)
    subscription = try container.decodeIfPresent(SuperwallProductSubscription.self, forKey: .subscription)
    entitlements = try container.decodeIfPresent([SuperwallEntitlementRef].self, forKey: .entitlements) ?? []
    storefront = try container.decodeIfPresent(String.self, forKey: .storefront) ?? ""
  }
}

/// Reference to an entitlement.
public struct SuperwallEntitlementRef: Decodable, Sendable {
  /// The entitlement identifier.
  public let identifier: String

  /// The type of entitlement. Empty when the response doesn't include it.
  public let type: String
}

extension SuperwallEntitlementRef {
  enum CodingKeys: String, CodingKey {
    case identifier
    case type
  }

  /// A missing `type` decodes as empty, as on Android, instead of failing the product.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    identifier = try container.decode(String.self, forKey: .identifier)
    type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
  }
}

/// The platform a product is available on.
public enum SuperwallProductPlatform: String, Decodable, Sendable {
  case ios
  case android
  case stripe
  case paddle
  case superwall
  case custom
}

/// Price information for a product.
public struct SuperwallProductPrice: Decodable, Sendable {
  /// The price amount in cents.
  public let amount: Int

  /// The currency code (e.g., "USD").
  public let currency: String
}

/// Subscription details for a product.
public struct SuperwallProductSubscription: Decodable, Sendable {
  /// The subscription period unit.
  public let period: SuperwallSubscriptionPeriod

  /// The number of periods in each billing cycle.
  public let periodCount: Int

  /// The number of trial days, if any.
  public let trialPeriodDays: Int?

  /// The trial period price, if any.
  public let trialPeriodPrice: SuperwallProductPrice?

  enum CodingKeys: String, CodingKey {
    case period
    case periodCount = "period_count"
    case trialPeriodDays = "trial_period_days"
    case trialPeriodPrice = "trial_period_price"
  }
}

extension SuperwallProductSubscription {
  /// A missing `period_count` means one period, as on Android.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    period = try container.decode(SuperwallSubscriptionPeriod.self, forKey: .period)
    periodCount = try container.decodeIfPresent(Int.self, forKey: .periodCount) ?? 1
    trialPeriodDays = try container.decodeIfPresent(Int.self, forKey: .trialPeriodDays)
    trialPeriodPrice = try container.decodeIfPresent(SuperwallProductPrice.self, forKey: .trialPeriodPrice)
  }
}

/// The unit of a subscription period.
public enum SuperwallSubscriptionPeriod: String, Decodable, Sendable {
  case day
  case week
  case month
  case year
}
