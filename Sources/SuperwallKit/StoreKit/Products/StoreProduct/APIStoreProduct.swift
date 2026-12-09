//
//  APIStoreProduct.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 2026-01-27.
//

import Foundation
import StoreKit

/// A `StoreProductType` backed by a `SuperwallProduct` from the Superwall API.
///
/// Used for API-backed products that are not fetched from StoreKit — covers both
/// test store products in test mode and custom products purchased via an external
/// `PurchaseController`.
struct APIStoreProduct: StoreProductType {
  let superwallProduct: SuperwallProduct
  let entitlements: Set<Entitlement>

  private let priceFormatterProvider = PriceFormatterProvider()

  /// The billing period's unit, or `nil` for a non-subscription product or a `period_count`
  /// below 1, which then shows "n/a" for the computed prices instead of dividing by zero.
  private var subscriptionUnit: SubscriptionPeriod.Unit? {
    guard
      let sub = superwallProduct.subscription,
      sub.periodCount > 0
    else {
      return nil
    }
    switch sub.period {
    case .day: return .day
    case .week: return .week
    case .month: return .month
    case .year: return .year
    }
  }

  private var subscriptionValue: Int {
    superwallProduct.subscription?.periodCount ?? 0
  }

  var productIdentifier: String {
    superwallProduct.identifier
  }

  var price: Decimal {
    guard let amount = superwallProduct.price?.amount else { return 0 }
    // amount is in cents
    return Decimal(amount) / 100
  }

  var localizedPrice: String {
    return priceFormatter.string(from: NSDecimalNumber(decimal: price)) ?? "$\(price)"
  }

  var currencyCode: String? {
    superwallProduct.price?.currency.uppercased()
  }

  var currencySymbol: String? {
    priceFormatter.currencySymbol
  }

  let subscriptionGroupIdentifier: String? = nil

  var swProduct: SWProduct {
    SWProduct(product: self)
  }

  var localizedSubscriptionPeriod: String {
    subscriptionPeriod?.localizedDescription ?? ""
  }

  var period: String {
    subscriptionPeriod?.periodName ?? ""
  }

  var periodly: String {
    subscriptionPeriod?.periodlyName ?? ""
  }

  var periodWeeks: Int {
    subscriptionPeriod?.periodWeeks ?? 0
  }

  var periodWeeksString: String { "\(periodWeeks)" }

  var periodMonths: Int {
    subscriptionPeriod?.periodMonths ?? 0
  }

  var periodMonthsString: String { "\(periodMonths)" }

  var periodYears: Int {
    subscriptionPeriod?.periodYears ?? 0
  }

  var periodYearsString: String { "\(periodYears)" }

  var periodDays: Int {
    subscriptionPeriod?.periodDays ?? 0
  }

  var periodDaysString: String { "\(periodDays)" }

  // MARK: - Computed Prices

  /// A locale for the product's `storefront` country, so a price is formatted the way that
  /// country formats its own currency (`9,99 €` for EUR in `DEU`). A storefront whose
  /// currency isn't the product's, or that isn't recognized, uses `en_US`, so USD on any
  /// device reads `$3.99`, not `US$3.99`.
  private var storefrontLocale: Locale {
    if #available(iOS 16.0, macOS 13.0, watchOS 9.0, tvOS 16.0, *) {
      // The backend sends three-letter codes ("USA", "DEU").
      let storefront = CountryCode.alpha2(fromAlpha3: superwallProduct.storefront)
        ?? superwallProduct.storefront
      let region = Locale.Region(storefront)
      if Locale.Region.isoRegions.contains(region) {
        var components = Locale.Components(languageCode: .english)
        components.region = region
        let locale = Locale(components: components)
        if locale.currency?.identifier == (currencyCode ?? "USD") {
          return locale
        }
      }
    }
    return Locale(identifier: "en_US")
  }

  private var priceFormatter: NumberFormatter {
    return priceFormatterProvider.priceFormatterForSK2(
      withCurrencyCode: currencyCode ?? "USD",
      locale: storefrontLocale
    )
  }

  var dailyPrice: String {
    computedPrice { $0.pricePerDay(withTotalPrice: price) }
  }

  var weeklyPrice: String {
    computedPrice { $0.pricePerWeek(withTotalPrice: price) }
  }

  var monthlyPrice: String {
    computedPrice { $0.pricePerMonth(withTotalPrice: price) }
  }

  var yearlyPrice: String {
    computedPrice { $0.pricePerYear(withTotalPrice: price) }
  }

  /// "n/a" for a product that isn't a subscription, as for App Store products, and the
  /// formatted zero for a free one.
  private func computedPrice(_ compute: (SubscriptionPeriod) -> Decimal) -> String {
    guard let subscriptionPeriod else {
      return "n/a"
    }
    guard price != 0 else {
      return priceFormatter.string(from: 0) ?? "$0.00"
    }
    return priceFormatter.string(from: NSDecimalNumber(decimal: compute(subscriptionPeriod))) ?? "n/a"
  }

  // MARK: - Trial

  var hasFreeTrial: Bool {
    return trialPeriodDays > 0
  }

  var trialPeriodEndDate: Date? {
    guard trialPeriodDays > 0 else {
      return nil
    }
    return Calendar.current.date(byAdding: .day, value: trialPeriodDays, to: Date())
  }

  var trialPeriodEndDateString: String {
    guard let date = trialPeriodEndDate else { return "" }
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    formatter.locale = .autoupdatingCurrent
    return formatter.string(from: date)
  }

  private var rawTrialPeriodPrice: Decimal {
    guard let amount = superwallProduct.subscription?.trialPeriodPrice?.amount else { return 0 }
    return Decimal(amount) / 100
  }

  var localizedTrialPeriodPrice: String {
    priceFormatter.string(from: NSDecimalNumber(decimal: rawTrialPeriodPrice)) ?? "$0.00"
  }

  var trialPeriodPrice: Decimal { rawTrialPeriodPrice }

  func trialPeriodPricePerUnit(_ unit: SubscriptionPeriod.Unit) -> String {
    guard
      rawTrialPeriodPrice != 0,
      subscriptionUnit != nil
    else {
      return priceFormatter.string(from: NSDecimalNumber(decimal: rawTrialPeriodPrice)) ?? "$0.00"
    }
    guard trialPeriodDays > 0 else {
      return priceFormatter.string(from: NSDecimalNumber(decimal: rawTrialPeriodPrice)) ?? "$0.00"
    }
    // The trial price per day times the days in the unit (1, 7, 365/12 or 365). Multiply
    // before dividing so a 7-day trial at 0.99 is 0.99 a week, not 0.98.
    let daysInUnit: (numerator: Decimal, denominator: Decimal)
    switch unit {
    case .day: daysInUnit = (1, 1)
    case .week: daysInUnit = (7, 1)
    case .month: daysInUnit = (365, 12)
    case .year: daysInUnit = (365, 1)
    @unknown default: daysInUnit = (1, 1)
    }
    let unitPrice = (
      rawTrialPeriodPrice * daysInUnit.numerator / (daysInUnit.denominator * Decimal(trialPeriodDays))
    ).roundedPrice()
    return priceFormatter.string(from: NSDecimalNumber(decimal: unitPrice)) ?? "n/a"
  }

  /// The trial length in days, as `/v1/products` sends it. Negative values count as no trial.
  var trialPeriodDays: Int {
    max(0, superwallProduct.subscription?.trialPeriodDays ?? 0)
  }

  var trialPeriodDaysString: String { "\(trialPeriodDays)" }

  var trialPeriodWeeks: Int {
    trialPeriodDays / 7
  }

  var trialPeriodWeeksString: String { "\(trialPeriodWeeks)" }

  var trialPeriodMonths: Int {
    trialPeriodDays / 30
  }

  var trialPeriodMonthsString: String { "\(trialPeriodMonths)" }

  var trialPeriodYears: Int {
    trialPeriodDays / 365
  }

  var trialPeriodYearsString: String { "\(trialPeriodYears)" }

  var trialPeriodText: String {
    guard trialPeriodDays > 0 else { return "" }
    return "\(trialPeriodDays)-day"
  }

  // MARK: - Locale

  var locale: String {
    Locale.current.identifier
  }

  var languageCode: String? {
    Locale.current.languageCode
  }

  var regionCode: String? {
    Locale.current.regionCode
  }

  let isFamilyShareable = false

  var subscriptionPeriod: SubscriptionPeriod? {
    guard let unit = subscriptionUnit else { return nil }
    return SubscriptionPeriod(value: subscriptionValue, unit: unit).normalized()
  }

  var introductoryDiscount: StoreProductDiscount? { nil }

  let discounts: [StoreProductDiscount] = []
}

// MARK: - SWProduct Init
extension SWProduct {
  init(product: APIStoreProduct) {
    localizedDescription = ""
    localizedTitle = product.superwallProduct.identifier
    price = product.price
    priceLocale = product.locale
    productIdentifier = product.productIdentifier
    isDownloadable = false
    downloadContentLengths = []
    contentVersion = ""
    downloadContentVersion = ""
    isFamilyShareable = product.isFamilyShareable
    subscriptionGroupIdentifier = product.subscriptionGroupIdentifier

    if let period = product.subscriptionPeriod {
      self.subscriptionPeriod = SWProductSubscriptionPeriod(
        period: period,
        numberOfPeriods: 1
      )
    }
  }
}
