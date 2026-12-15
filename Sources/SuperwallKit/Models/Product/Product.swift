//
//  File.swift
//
//
//  Created by Yusuf Tör on 29/03/2024.
//

import Foundation

/// The product in the paywall.
@objc(SWKProduct)
@objcMembers
public final class Product: NSObject, Codable, Sendable {
  /// The type of store and its associated product.
  public enum StoreProductType: Codable, Sendable, Hashable {
    case appStore(AppStoreProduct)
    case stripe(StripeProduct)
    case paddle(PaddleProduct)
    case custom(CustomStoreProduct)
  }

  private enum CodingKeys: String, CodingKey {
    case name = "referenceName"
    case storeProduct
    case swCompositeProductId
    case entitlements
  }

  /// The name of the product in the editor.
  ///
  /// This is optional because products can also be decoded from outside
  /// of a paywall.
  public let name: String?

  /// The type of product
  public let type: StoreProductType

  /// The product's identifier.
  public let id: String

  /// The entitlement associated with the product.
  public let entitlements: Set<Entitlement>

  /// The key the SDK caches this slot's `StoreProduct` under.
  ///
  /// Two slots can sell the same Apple product on different billing plans, and
  /// both have the same `id`, so the plan has to be part of the key. This is
  /// internal only: `id` stays the bare identifier on every public surface.
  var cacheKey: String {
    guard
      case .appStore(let product) = type,
      let plan = product.billingPlanType
    else {
      return id
    }
    switch plan {
    case .upFront:
      return "\(product.id):\(AppStoreProduct.BillingPlanType.StringValue.upFront.rawValue)"
    case .monthly:
      return "\(product.id):\(AppStoreProduct.BillingPlanType.StringValue.monthly.rawValue)"
    }
  }

  /// The objc-only type of product.
  @objc(adapter)
  public let objcAdapter: StoreProductAdapterObjc

  init(
    name: String?,
    type: StoreProductType,
    id: String,
    entitlements: Set<Entitlement>
  ) {
    self.name = name
    self.type = type
    self.id = id
    self.entitlements = entitlements

    switch type {
    case .appStore(let product):
      objcAdapter = .init(
        store: .appStore,
        appStoreProduct: product,
        stripeProduct: nil,
        paddleProduct: nil,
        customProduct: nil
      )
    case .stripe(let product):
      objcAdapter = .init(
        store: .stripe,
        appStoreProduct: nil,
        stripeProduct: product,
        paddleProduct: nil,
        customProduct: nil
      )
    case .paddle(let product):
      objcAdapter = .init(
        store: .paddle,
        appStoreProduct: nil,
        stripeProduct: nil,
        paddleProduct: product,
        customProduct: nil
      )
    case .custom(let product):
      objcAdapter = .init(
        store: .custom,
        appStoreProduct: nil,
        stripeProduct: nil,
        paddleProduct: nil,
        customProduct: product
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encodeIfPresent(name, forKey: .name)

    try container.encode(entitlements, forKey: .entitlements)
    try container.encode(id, forKey: .swCompositeProductId)

    switch type {
    case .appStore(let product):
      try container.encode(product, forKey: .storeProduct)
    case .stripe(let product):
      try container.encode(product, forKey: .storeProduct)
    case .paddle(let product):
      try container.encode(product, forKey: .storeProduct)
    case .custom(let product):
      try container.encode(product, forKey: .storeProduct)
    }
  }

  // swiftlint:disable:next function_body_length
  public required init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    name = try container.decodeIfPresent(String.self, forKey: .name)

    // These will throw an error if the StoreProduct is not an AppStoreProduct/StripeProduct/PaddleProduct
    // or if the entitlement type is not `SERVICE_LEVEL`, which must be caught in a
    // `Throwable` and ignored in the paywall object. Missing entitlements also throw: kept with
    // none, the product could be bought without unlocking anything.
    entitlements = try container.decode(Set<Entitlement>.self, forKey: .entitlements)

    do {
      let appStoreProduct = try container.decode(AppStoreProduct.self, forKey: .storeProduct)
      type = .appStore(appStoreProduct)
      objcAdapter = .init(
        store: .appStore,
        appStoreProduct: appStoreProduct,
        stripeProduct: nil,
        paddleProduct: nil,
        customProduct: nil
      )
      // Try to decode from swCompositeProductId, fallback to computing from type
      if let decodedId = try? container.decode(String.self, forKey: .swCompositeProductId) {
        id = decodedId
      } else {
        id = appStoreProduct.id
      }
    } catch {
      do {
        let stripeProduct = try container.decode(StripeProduct.self, forKey: .storeProduct)
        type = .stripe(stripeProduct)
        objcAdapter = .init(
          store: .stripe,
          appStoreProduct: nil,
          stripeProduct: stripeProduct,
          paddleProduct: nil,
          customProduct: nil
        )
        // Try to decode from swCompositeProductId, fallback to computing from type
        if let decodedId = try? container.decode(String.self, forKey: .swCompositeProductId) {
          id = decodedId
        } else {
          id = stripeProduct.id
        }
      } catch {
        do {
          let paddleProduct = try container.decode(PaddleProduct.self, forKey: .storeProduct)
          type = .paddle(paddleProduct)
          objcAdapter = .init(
            store: .paddle,
            appStoreProduct: nil,
            stripeProduct: nil,
            paddleProduct: paddleProduct,
            customProduct: nil
          )
          // Try to decode from swCompositeProductId, fallback to computing from type
          if let decodedId = try? container.decode(String.self, forKey: .swCompositeProductId) {
            id = decodedId
          } else {
            id = paddleProduct.id
          }
        } catch {
          let customProduct = try container.decode(
            CustomStoreProduct.self,
            forKey: .storeProduct
          )
          type = .custom(customProduct)
          objcAdapter = .init(
            store: .custom,
            appStoreProduct: nil,
            stripeProduct: nil,
            paddleProduct: nil,
            customProduct: customProduct
          )
          if let decodedId = try? container.decode(String.self, forKey: .swCompositeProductId) {
            id = decodedId
          } else {
            id = customProduct.id
          }
        }
      }
    }
  }

  public override func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? Product else {
      return false
    }
    return name == other.name
    && type == other.type
    && entitlements == other.entitlements
  }

  public override var hash: Int {
    var hasher = Hasher()
    hasher.combine(name)
    hasher.combine(type)
    hasher.combine(entitlements)
    return hasher.finalize()
  }
}

struct TemplatingProductItem: Encodable {
  let name: String
  let productId: String

  private enum CodingKeys: String, CodingKey {
    case product
    case productId
  }

  static func create(from productItems: [Product]) -> [TemplatingProductItem] {
    return productItems.compactMap {
      guard let name = $0.name else {
        return nil
      }
      return TemplatingProductItem(
        name: name,
        productId: $0.id
      )
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    // Encode name as "product" for templating
    try container.encode(name, forKey: .product)

    // Encode product ID as "productId" for templating
    try container.encode(productId, forKey: .productId)
  }
}
