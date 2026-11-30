//
// Copyright RevenueCat Inc. All Rights Reserved.
//
// Licensed under the MIT License (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// opensource.org/licenses/MIT
//
// StoreProduct.swift
//
// Created by Andrés Boedo on 7/16/21.
// Updated by Yusuf Tör from Superwall on 11/8/22.
// swiftlint:disable file_length type_body_length

import Foundation
import StoreKit

/// TypeAlias to StoreKit 1's Product type, called `StoreKit/SKProduct`
public typealias SK1Product = SKProduct

/// TypeAlias to StoreKit 2's Product type, called `StoreKit.Product`
public typealias SK2Product = StoreKit.Product

/// A convenience wrapper around a StoreKit 1 or StoreKit 2 product.
@objc(SWKStoreProduct)
@objcMembers
public final class StoreProduct: NSObject, StoreProductType, Sendable {
  let product: StoreProductType

  /// The intro offer eligibility token for this product, if available.
  ///
  /// Use this token with StoreKit 2's `.introductoryOfferEligibility(compactJWS:)`
  /// purchase option to override Apple's automatic eligibility determination.
  ///
  /// This property is only populated when purchasing from a Superwall paywall and
  /// is only applicable on iOS 18.2+.
  ///
  /// Example usage in a custom `PurchaseController`:
  /// ```swift
  /// if let token = product.introOfferToken {
  ///   options.insert(.introductoryOfferEligibility(compactJWS: token.token))
  /// }
  /// ```
  public nonisolated(unsafe) var introOfferToken: IntroOfferToken?

  /// The Apple billing plan **that will actually be applied at purchase**
  /// on this device. Returns `nil` when no plan is configured on the
  /// Superwall Product OR when the configured plan isn't honored by Apple
  /// here (older OS, US/Singapore for MONTHLY, etc.) — in those cases the
  /// purchase falls back to Apple's default plan and so does the value
  /// surfaced here.
  ///
  /// Paywalls / `PurchaseController` implementations can key off this
  /// directly without separately gating on `isBillingPlanAvailable` — the
  /// value matches what the price/period accessors are already reporting,
  /// so copy like "Subscribe with monthly commitment" won't render over
  /// an upfront-billed purchase.
  ///
  /// The dashboard's *intent* (e.g. "this slot was configured MONTHLY")
  /// is preserved via the slot's `swCompositeProductId` if it's ever
  /// needed for analytics; use `isBillingPlanAvailable` to distinguish
  /// "no plan configured" from "configured but unavailable on this
  /// device."
  public var billingPlanType: AppStoreProduct.BillingPlanType? {
    if product.isBillingPlanAvailable {
      return product.billingPlanType
    }
    return nil
  }

  /// Whether there's an Apple billing plan to use for this product on
  /// the current runtime — i.e. a non-null `billingPlanType` is
  /// configured on the Superwall Product AND the matching pricing term
  /// is exposed in `Product.SubscriptionInfo.pricingTerms` (iOS 26.4+
  /// in a supported region).
  ///
  /// Returns `false` for legacy products with no billing plan
  /// configured, so paywall templates can gate billing-plan-specific
  /// copy on this value alone without separately checking
  /// `billingPlanType`.
  public var isBillingPlanAvailable: Bool {
    product.isBillingPlanAvailable
  }

  /// Whether this product is a custom product backed by the Superwall API.
  nonisolated(unsafe) var isCustomProduct = false

  /// The transaction ID the SDK generates for a purchase of a custom product, or `nil`
  /// for other products.
  ///
  /// It's set before ``PurchaseController/purchase(product:)`` is called and reported as
  /// the original transaction ID of the purchase's `transaction_complete` event. Pass it to
  /// your checkout, for example as checkout metadata, and have your server send it back as
  /// `custom_transaction_id` when it reports the purchase to Superwall. Superwall then
  /// attributes the purchase's revenue, renewals included, to the paywall that sold it.
  public internal(set) var customTransactionId: String? {
    get {
      customTransactionIdLock.lock()
      defer { customTransactionIdLock.unlock() }
      return storedCustomTransactionId
    }
    set {
      customTransactionIdLock.lock()
      defer { customTransactionIdLock.unlock() }
      storedCustomTransactionId = newValue
    }
  }
  private let customTransactionIdLock = NSLock()
  nonisolated(unsafe) private var storedCustomTransactionId: String?

  /// A `Set` of ``Entitlements`` associated with the product.
  public var entitlements: Set<Entitlement> {
    product.entitlements
  }

  /// Returns the `SKProduct` if this `StoreProduct` represents a `StoreKit.SKProduct`.
  public var sk1Product: SK1Product? {
    return (product as? SK1StoreProduct)?.underlyingSK1Product
  }

  /// Returns the `Product` if this `StoreProduct` represents a `StoreKit.Product`.
  public var sk2Product: SK2Product? {
    return (product as? SK2StoreProduct)?.underlyingSK2Product
  }

  /// The product identifier
  public var productIdentifier: String {
    product.productIdentifier
  }

  /// The product's subscription group id
  public var subscriptionGroupIdentifier: String? {
    return product.subscriptionGroupIdentifier
  }

  /// All the attributes that can be referenced in audience filters.
  ///
  /// Note that `isSubscribed` is added to the attributes right before a paywall is displayed.
  public var attributes: [String: String] {
    return [
      "rawPrice": "\(price)",
      "price": localizedPrice,
      "periodAlt": localizedSubscriptionPeriod,
      "localizedPeriod": localizedSubscriptionPeriod,
      "period": period,
      "periodly": periodly,
      "weeklyPrice": weeklyPrice,
      "dailyPrice": dailyPrice,
      "monthlyPrice": monthlyPrice,
      "yearlyPrice": yearlyPrice,
      "rawTrialPeriodPrice": "\(trialPeriodPrice)",
      "trialPeriodPrice": "\(localizedTrialPeriodPrice)",
      "trialPeriodDailyPrice": trialPeriodPricePerUnit(.day),
      "trialPeriodWeeklyPrice": trialPeriodPricePerUnit(.week),
      "trialPeriodMonthlyPrice": trialPeriodPricePerUnit(.month),
      "trialPeriodYearlyPrice": trialPeriodPricePerUnit(.year),
      "trialPeriodDays": trialPeriodDaysString,
      "trialPeriodWeeks": trialPeriodWeeksString,
      "trialPeriodMonths": trialPeriodMonthsString,
      "trialPeriodYears": trialPeriodYearsString,
      "trialPeriodText": trialPeriodText,
      "trialPeriodEndDate": trialPeriodEndDateString,
      "periodDays": periodDaysString,
      "periodWeeks": periodWeeksString,
      "periodMonths": periodMonthsString,
      "periodYears": periodYearsString,
      "locale": locale,
      "languageCode": languageCode ?? "n/a",
      "currencyCode": currencyCode ?? "n/a",
      "currencySymbol": currencySymbol ?? "n/a",
      "identifier": productIdentifier,
      // Android's key for the bare product ID, so a paywall shared with Android reads it here too.
      "productIdentifier": productIdentifier,
      "billingPlanType": billingPlanTypeAttribute,
      "isBillingPlanAvailable": "\(isBillingPlanAvailable)"
    ]
  }

  private var billingPlanTypeAttribute: String {
    switch billingPlanType {
    case .upFront: return "UP_FRONT"
    case .monthly: return "MONTHLY"
    case .none: return ""
    }
  }

  /// The JSON representation of ``attributes``
  var attributesJson: JSON {
    return JSON(attributes)
  }

  /// An internally used Superwall representation of the product.
  var swProduct: SWProduct {
    product.swProduct
  }

  /// The localized price.
  public var localizedPrice: String {
    product.localizedPrice
  }

  /// The localized subscription period.
  public var localizedSubscriptionPeriod: String {
    product.localizedSubscriptionPeriod
  }

  /// The subscription period unit, e.g. week.
  ///
  /// This returns week, day, month, 2 months, quarter, 6 months and year
  /// depending on the number of units.
  public var period: String {
    product.period
  }

  public var periodly: String {
    product.periodly
  }

  /// The number of weeks in the product's subscription period.
  public var periodWeeks: Int {
    product.periodWeeks
  }

  /// The string value of the number of weeks in the product's subscription period.
  public var periodWeeksString: String {
    product.periodWeeksString
  }

  /// The number of months in the product's subscription period.
  public var periodMonths: Int {
    product.periodMonths
  }

  /// The string value of the number of months in the product's subscription period.
  public var periodMonthsString: String {
    product.periodMonthsString
  }

  /// The number of years in the product's subscription period.
  public var periodYears: Int {
    product.periodYears
  }

  /// The string value of the number of years in the product's subscription period.
  public var periodYearsString: String {
    product.periodYearsString
  }

  /// The number of days in the product's subscription period.
  public var periodDays: Int {
    product.periodDays
  }

  /// The string value of the number of days in the product's subscription period.
  public var periodDaysString: String {
    product.periodDaysString
  }

  /// The product's localized daily price.
  public var dailyPrice: String {
    product.dailyPrice
  }

  /// The product's localized weekly price.
  public var weeklyPrice: String {
    product.weeklyPrice
  }

  /// The product's localized monthly price.
  public var monthlyPrice: String {
    product.monthlyPrice
  }

  /// The product's localized yearly price.
  public var yearlyPrice: String {
    product.yearlyPrice
  }

  /// A boolean indicating whether the product has an introductory price.
  public var hasFreeTrial: Bool {
    product.hasFreeTrial
  }

  /// The product's trial period end date.
  public var trialPeriodEndDate: Date? {
    product.trialPeriodEndDate
  }

  /// The product's trial period end date formatted using `DateFormatter.Style.medium`
  public var trialPeriodEndDateString: String {
    product.trialPeriodEndDateString
  }

  /// The product's introductory price duration in days.
  public var localizedTrialPeriodPrice: String {
    product.localizedTrialPeriodPrice
  }

  /// The product's introductory price duration in days.
  public var trialPeriodPrice: Decimal {
    product.trialPeriodPrice
  }

  /// The product's localized introductory price for a given unit.
  func trialPeriodPricePerUnit(_ unit: SubscriptionPeriod.Unit) -> String {
    return product.trialPeriodPricePerUnit(unit)
  }

  /// The product's introductory price duration in days.
  public var trialPeriodDays: Int {
    product.trialPeriodDays
  }

  /// The product's string value of the introductory price duration in days.
  public var trialPeriodDaysString: String {
    product.trialPeriodDaysString
  }

  /// The product's introductory price duration in weeks.
  public var trialPeriodWeeks: Int {
    product.trialPeriodWeeks
  }

  /// The product's string value of the introductory price duration in weeks.
  public var trialPeriodWeeksString: String {
    product.trialPeriodWeeksString
  }

  /// The product's introductory price duration in months.
  public var trialPeriodMonths: Int {
    product.trialPeriodMonths
  }

  /// The product's string value of the introductory price duration in months.
  public var trialPeriodMonthsString: String {
    product.trialPeriodMonthsString
  }

  /// The product's introductory price duration in years.
  public var trialPeriodYears: Int {
    product.trialPeriodYears
  }

  /// The product's string value of the introductory price duration in years.
  public var trialPeriodYearsString: String {
    product.trialPeriodYearsString
  }

  /// The product's introductory price duration in days, e.g. 7-day.
  public var trialPeriodText: String {
    product.trialPeriodText
  }

  /// The product's locale.
  public var locale: String {
    product.locale
  }

  /// The language code of the product's locale.
  public var languageCode: String? {
    product.languageCode
  }

  /// The currency code of the product's locale.
  public var currencyCode: String? {
    product.currencyCode
  }

  /// The currency symbol of the product's locale.
  public var currencySymbol: String? {
    product.currencySymbol
  }

  /// A boolean that indicates whether the product is family shareable.
  public var isFamilyShareable: Bool {
    product.isFamilyShareable
  }

  /// The region code of the product's price locale.
  public var regionCode: String? {
    product.regionCode
  }

  /// The price of the product in the local currency.
  @objc(price)
  @available(swift, obsoleted: 1.0)
  public var objcPrice: NSDecimalNumber {
    return product.price as NSDecimalNumber
  }

  /// The price of the product in the local currency.
  @nonobjc public var price: Decimal {
    product.price
  }

  /// The product's subscription period.
  public var subscriptionPeriod: SubscriptionPeriod? {
    product.subscriptionPeriod
  }

  /// The product's introductory discount.
  public var introductoryDiscount: StoreProductDiscount? {
    product.introductoryDiscount
  }

  /// The discounts associated with the product.
  public var discounts: [StoreProductDiscount] {
    product.discounts
  }

  public override func isEqual(_ object: Any?) -> Bool {
    return productIdentifier == (object as? StoreProductType)?.productIdentifier
  }

  /// Designated initializer.
  private init(_ product: StoreProductType) {
    self.product = product
  }

  public override var hash: Int {
    var hasher = Hasher()
    hasher.combine(productIdentifier)
    return hasher.finalize()
  }

  /// Creates an instance from any `StoreProductType`.
  /// If `product` is already a wrapped `StoreProduct` then this returns it instead.
  static func from(product: StoreProductType) -> StoreProduct {
    return product as? StoreProduct ?? StoreProduct(product)
  }

  /// Returns a copy of this `StoreProduct` with the given `billingPlanType`
  /// attached. Used when the same underlying SK2 product is exposed by two
  /// Superwall Products that differ only in their billing plan: each Product
  /// gets its own `StoreProduct` clone so pricing and purchasing route
  /// independently.
  func copyForCompositeProduct(
    billingPlanType: AppStoreProduct.BillingPlanType?
  ) -> StoreProduct {
    let copy = StoreProduct(product.withBillingPlanType(billingPlanType))
    copy.introOfferToken = self.introOfferToken
    copy.isCustomProduct = self.isCustomProduct
    copy.customTransactionId = self.customTransactionId
    return copy
  }

  public convenience init(
    sk1Product: SK1Product
  ) {
    self.init(sk1Product: sk1Product, entitlements: [])
  }

  convenience init(
    sk1Product: SK1Product,
    entitlements: Set<Entitlement>
  ) {
    self.init(SK1StoreProduct(sk1Product: sk1Product, entitlements: entitlements))
  }

  public convenience init(
    sk2Product: SK2Product
  ) {
    self.init(sk2Product: sk2Product, entitlements: [])
  }

  convenience init(
    sk2Product: SK2Product,
    entitlements: Set<Entitlement>
  ) {
    self.init(SK2StoreProduct(sk2Product: sk2Product, entitlements: entitlements))
  }

  convenience init(testProduct: APIStoreProduct) {
    self.init(testProduct)
  }

  /// A product from the Superwall catalogue rather than a store. Used where StoreKit can't supply
  /// one — a web (Stripe/Paddle) purchase, say, whose price only exists in the catalogue.
  convenience init(catalogProduct: APIStoreProduct) {
    self.init(catalogProduct)
  }

  convenience init(customProduct: APIStoreProduct) {
    self.init(customProduct)
    self.isCustomProduct = true
  }

  /// Creates a blank StoreProduct with empty/default values.
  static func blank() -> StoreProduct {
    return StoreProduct(BlankStoreProduct())
  }

  /// Creates a blank StoreProduct with a specific product identifier.
  static func blank(productIdentifier: String) -> StoreProduct {
    return StoreProduct(BlankStoreProduct(productIdentifier: productIdentifier))
  }
}

// MARK: - Blank StoreProduct Implementation
private struct BlankStoreProduct: StoreProductType {
  let productIdentifier: String
  var entitlements: Set<Entitlement> { [] }
  var price: Decimal { 0 }
  var subscriptionGroupIdentifier: String? { nil }
  var swProduct: SWProduct {
    SWProduct.blank()
  }
  var localizedPrice: String { "" }
  var localizedSubscriptionPeriod: String { "" }
  var period: String { "" }
  var periodly: String { "" }
  var periodWeeks: Int { 0 }
  var periodWeeksString: String { "0" }
  var periodMonths: Int { 0 }
  var periodMonthsString: String { "0" }
  var periodYears: Int { 0 }
  var periodYearsString: String { "0" }
  var periodDays: Int { 0 }
  var periodDaysString: String { "0" }
  var dailyPrice: String { "" }
  var weeklyPrice: String { "" }
  var monthlyPrice: String { "" }
  var yearlyPrice: String { "" }
  var hasFreeTrial: Bool { false }
  var trialPeriodEndDate: Date? { nil }
  var trialPeriodEndDateString: String { "" }
  var localizedTrialPeriodPrice: String { "" }
  var trialPeriodPrice: Decimal { 0 }
  var trialPeriodDays: Int { 0 }
  var trialPeriodDaysString: String { "0" }
  var trialPeriodWeeks: Int { 0 }
  var trialPeriodWeeksString: String { "0" }
  var trialPeriodMonths: Int { 0 }
  var trialPeriodMonthsString: String { "0" }
  var trialPeriodYears: Int { 0 }
  var trialPeriodYearsString: String { "0" }
  var trialPeriodText: String { "" }
  var locale: String { "" }
  var languageCode: String? { nil }
  var currencyCode: String? { nil }
  var currencySymbol: String? { nil }
  var regionCode: String? { nil }
  var subscriptionPeriod: SubscriptionPeriod? { nil }
  var introductoryDiscount: StoreProductDiscount? { nil }
  var discounts: [StoreProductDiscount] { [] }

  var isFamilyShareable: Bool { false }

  func trialPeriodPricePerUnit(_ unit: SubscriptionPeriod.Unit) -> String { "" }

  init(productIdentifier: String = "") {
    self.productIdentifier = productIdentifier
  }
}
