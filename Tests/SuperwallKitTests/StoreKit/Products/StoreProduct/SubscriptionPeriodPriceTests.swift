//
//  SubscriptionPeriodPriceTests.swift
//  SuperwallKitTests
//
//  Created by Claude on 2026-01-16.
//
// swiftlint:disable all

import Foundation
import StoreKit
import Testing
@testable import SuperwallKit

/// Tests for SubscriptionPeriod price calculation methods.
/// These methods calculate daily, weekly, monthly, and yearly prices
/// from a total subscription price based on the subscription period.
@Suite("Subscription Period Price Calculations")
struct SubscriptionPeriodPriceTests {

  // MARK: - Daily Price Tests

  @Test("Daily price for yearly subscription")
  func testDailyPriceForYearlySubscription() {
    // $99.99/year should be ~$0.27/day (99.99 / 365)
    let period = SubscriptionPeriod(value: 1, unit: .year)
    let dailyPrice = period.pricePerDay(withTotalPrice: Decimal(99.99))

    // 99.99 / 365 = 0.273... rounds down to 0.27
    #expect(dailyPrice == Decimal(string: "0.27"))
  }

  @Test("Daily price for monthly subscription")
  func testDailyPriceForMonthlySubscription() {
    // $9.99/month should be ~$0.32/day ((9.99 * 12) / 365)
    let period = SubscriptionPeriod(value: 1, unit: .month)
    let dailyPrice = period.pricePerDay(withTotalPrice: Decimal(9.99))

    // (9.99 * 12) / 365 = 0.328... rounds down to 0.32
    #expect(dailyPrice == Decimal(string: "0.32"))
  }

  @Test("Daily price for weekly subscription")
  func testDailyPriceForWeeklySubscription() {
    // $4.99/week should be ~$0.71/day (4.99 / 7)
    let period = SubscriptionPeriod(value: 1, unit: .week)
    let dailyPrice = period.pricePerDay(withTotalPrice: Decimal(4.99))

    // 4.99 / (365/52) = 0.710... rounds down to 0.71
    #expect(dailyPrice == Decimal(string: "0.71"))
  }

  @Test("Daily price for daily subscription")
  func testDailyPriceForDailySubscription() {
    // $0.99/day should be $0.99/day
    let period = SubscriptionPeriod(value: 1, unit: .day)
    let dailyPrice = period.pricePerDay(withTotalPrice: Decimal(0.99))

    #expect(dailyPrice == Decimal(string: "0.99"))
  }

  @Test("Daily price for a 1-week subscription divides by exactly 7")
  func testDailyPriceForWeeklySubscriptionDividesBySeven() {
    // A week is exactly 7 days. Before the day↔week fix this divided by
    // 365/52 ≈ 7.019, giving 7.00 / 7.019 ≈ 0.9973 → "0.99" — a penny too low.
    let period = SubscriptionPeriod(value: 1, unit: .week)
    let dailyPrice = period.pricePerDay(withTotalPrice: Decimal(string: "7.00")!)

    #expect(dailyPrice == Decimal(string: "1.00"))
  }

  @Test("7-day and 1-week subscriptions produce the same daily price")
  func testSevenDayAndOneWeekDailyPriceAreConsistent() {
    // The two are the same duration — their derived daily price must match.
    let price = Decimal(string: "7.00")!
    let sevenDay = SubscriptionPeriod(value: 7, unit: .day)
    let oneWeek = SubscriptionPeriod(value: 1, unit: .week)

    #expect(
      sevenDay.pricePerDay(withTotalPrice: price)
        == oneWeek.pricePerDay(withTotalPrice: price)
    )
  }

  @Test("Daily price for multi-month subscription")
  func testDailyPriceForThreeMonthSubscription() {
    // $24.99/3 months should be ~$0.27/day (24.99 / 90)
    let period = SubscriptionPeriod(value: 3, unit: .month)
    let dailyPrice = period.pricePerDay(withTotalPrice: Decimal(24.99))

    // 24.99 / 91.25 = 0.2738... rounds down to 0.27
    #expect(dailyPrice == Decimal(string: "0.27"))
  }

  // MARK: - Weekly Price Tests

  @Test("Weekly price for yearly subscription")
  func testWeeklyPriceForYearlySubscription() {
    // $99.99/year should be ~$1.92/week (99.99 / 52)
    let period = SubscriptionPeriod(value: 1, unit: .year)
    let weeklyPrice = period.pricePerWeek(withTotalPrice: Decimal(99.99))

    // 99.99 / 52 = 1.923... rounds down to 1.92
    #expect(weeklyPrice == Decimal(string: "1.92"))
  }

  @Test("Yearly plan weekly and monthly prices use annualized conversion")
  func testYearlyPlanAnnualizedConversion() {
    let period = SubscriptionPeriod(value: 1, unit: .year)

    let weeklyPrice = period.pricePerWeek(withTotalPrice: Decimal(89.99))
    let monthlyPrice = period.pricePerMonth(withTotalPrice: Decimal(89.99))

    #expect(weeklyPrice == Decimal(string: "1.73"))
    #expect(monthlyPrice == Decimal(string: "7.49"))
  }

  @Test("Weekly price for monthly subscription")
  func testWeeklyPriceForMonthlySubscription() {
    // $9.99/month should be ~$2.30/week ((9.99 * 12) / 52)
    let period = SubscriptionPeriod(value: 1, unit: .month)
    let weeklyPrice = period.pricePerWeek(withTotalPrice: Decimal(9.99))

    // (9.99 * 12) / 52 = 2.305... rounds down to 2.30
    #expect(weeklyPrice == Decimal(string: "2.30"))
  }

  @Test("Weekly price annualizes monthly products before dividing by 52")
  func testWeeklyPriceAnnualizedFromMonthlySubscription() {
    // $29.99/month should be ~$6.92/week ((29.99 * 12) / 52)
    let period = SubscriptionPeriod(value: 1, unit: .month)
    let weeklyPrice = period.pricePerWeek(withTotalPrice: Decimal(29.99))

    // (29.99 * 12) / 52 = 6.920... rounds down to 6.92
    #expect(weeklyPrice == Decimal(string: "6.92"))
  }

  @Test("Weekly price for weekly subscription")
  func testWeeklyPriceForWeeklySubscription() {
    // $4.99/week should be $4.99/week
    let period = SubscriptionPeriod(value: 1, unit: .week)
    let weeklyPrice = period.pricePerWeek(withTotalPrice: Decimal(4.99))

    #expect(weeklyPrice == Decimal(string: "4.99"))
  }

  @Test("Weekly price for a 7-day subscription equals the price")
  func testWeeklyPriceForSevenDaySubscription() {
    // A 7-day period IS one week, so the weekly price must equal the price.
    // Before the day↔week conversion fix this divided by (7 × 52/365) ≈ 0.9973,
    // giving 6.99 / 0.9973 ≈ 7.009, which truncated to "7.00" — a penny too high.
    let period = SubscriptionPeriod(value: 7, unit: .day)
    let weeklyPrice = period.pricePerWeek(withTotalPrice: Decimal(string: "6.99")!)

    #expect(weeklyPrice == Decimal(string: "6.99"))
  }

  @Test("7-day and 1-week subscriptions produce the same weekly price")
  func testSevenDayAndOneWeekWeeklyPriceAreConsistent() {
    // The two are the same duration — their derived weekly price must match.
    let price = Decimal(string: "6.99")!
    let sevenDay = SubscriptionPeriod(value: 7, unit: .day)
    let oneWeek = SubscriptionPeriod(value: 1, unit: .week)

    #expect(
      sevenDay.pricePerWeek(withTotalPrice: price)
        == oneWeek.pricePerWeek(withTotalPrice: price)
    )
  }

  // MARK: - Monthly Price Tests

  @Test("Monthly price for yearly subscription")
  func testMonthlyPriceForYearlySubscription() {
    // $99.99/year should be ~$8.33/month (99.99 / 12)
    let period = SubscriptionPeriod(value: 1, unit: .year)
    let monthlyPrice = period.pricePerMonth(withTotalPrice: Decimal(99.99))

    // 99.99 / 12 = 8.3325 rounds down to 8.33
    #expect(monthlyPrice == Decimal(string: "8.33"))
  }

  @Test("Monthly price for monthly subscription")
  func testMonthlyPriceForMonthlySubscription() {
    // $9.99/month should be $9.99/month
    let period = SubscriptionPeriod(value: 1, unit: .month)
    let monthlyPrice = period.pricePerMonth(withTotalPrice: Decimal(9.99))

    #expect(monthlyPrice == Decimal(string: "9.99"))
  }

  @Test("Monthly price for 6-month subscription")
  func testMonthlyPriceForSixMonthSubscription() {
    // $49.99/6 months should be ~$8.33/month (49.99 / 6)
    let period = SubscriptionPeriod(value: 6, unit: .month)
    let monthlyPrice = period.pricePerMonth(withTotalPrice: Decimal(49.99))

    // 49.99 / 6 = 8.331... rounds down to 8.33
    #expect(monthlyPrice == Decimal(string: "8.33"))
  }

  // MARK: - Yearly Price Tests

  @Test("Yearly price for yearly subscription")
  func testYearlyPriceForYearlySubscription() {
    // $99.99/year should be $99.99/year
    let period = SubscriptionPeriod(value: 1, unit: .year)
    let yearlyPrice = period.pricePerYear(withTotalPrice: Decimal(99.99))

    #expect(yearlyPrice == Decimal(string: "99.99"))
  }

  @Test("Yearly price for monthly subscription")
  func testYearlyPriceForMonthlySubscription() {
    // $9.99/month should be ~$119.88/year (9.99 * 12)
    let period = SubscriptionPeriod(value: 1, unit: .month)
    let yearlyPrice = period.pricePerYear(withTotalPrice: Decimal(9.99))

    // 9.99 / (1/12) = 9.99 * 12 = 119.88
    #expect(yearlyPrice == Decimal(string: "119.88"))
  }

  @Test("Yearly price for weekly subscription")
  func testYearlyPriceForWeeklySubscription() {
    // $4.99/week should be ~$259.48/year (4.99 * 52)
    let period = SubscriptionPeriod(value: 1, unit: .week)
    let yearlyPrice = period.pricePerYear(withTotalPrice: Decimal(4.99))

    // 4.99 / (1/52) = 4.99 * 52 = 259.48
    #expect(yearlyPrice == Decimal(string: "259.48"))
  }

  // MARK: - Edge Cases

  @Test("Zero price returns zero")
  func testZeroPriceReturnsZero() {
    let period = SubscriptionPeriod(value: 1, unit: .year)

    #expect(period.pricePerDay(withTotalPrice: Decimal(0)) == Decimal(0))
    #expect(period.pricePerWeek(withTotalPrice: Decimal(0)) == Decimal(0))
    #expect(period.pricePerMonth(withTotalPrice: Decimal(0)) == Decimal(0))
    #expect(period.pricePerYear(withTotalPrice: Decimal(0)) == Decimal(0))
  }

  @Test("Multi-year subscription calculates correctly")
  func testMultiYearSubscription() {
    // $199.99/2 years should be ~$8.33/month (199.99 / 24)
    let period = SubscriptionPeriod(value: 2, unit: .year)
    let monthlyPrice = period.pricePerMonth(withTotalPrice: Decimal(199.99))

    // 199.99 / 24 = 8.332... rounds down to 8.33
    #expect(monthlyPrice == Decimal(string: "8.33"))
  }

  @Test("Large price handles correctly")
  func testLargePriceHandlesCorrectly() {
    // $999.99/year
    let period = SubscriptionPeriod(value: 1, unit: .year)
    let dailyPrice = period.pricePerDay(withTotalPrice: Decimal(999.99))

    // 999.99 / 365 = 2.739... rounds down to 2.73
    #expect(dailyPrice == Decimal(string: "2.73"))
  }

  @Test("Small price rounds down correctly")
  func testSmallPriceRoundsDownCorrectly() {
    // $0.99/year should be ~$0.00/day (rounds down)
    let period = SubscriptionPeriod(value: 1, unit: .year)
    let dailyPrice = period.pricePerDay(withTotalPrice: Decimal(0.99))

    // 0.99 / 365 = 0.00271... rounds down to 0.00
    #expect(dailyPrice == Decimal(string: "0.00"))
  }

  // MARK: - Normalization

  // StoreKit sometimes reports a weekly subscription as `.day × 7` rather than
  // `.week × 1`. `normalized()` collapses day/month multiples so the computed
  // price logic (and `SK2StoreProduct`, which routes through it) treats a
  // 7-day product as exactly one week — otherwise its weekly price came out a
  // penny high (e.g. £6.99 → £7.00).

  @Test("A 7-day period normalizes to 1 week")
  func testSevenDayPeriodNormalizesToOneWeek() {
    let normalized = SubscriptionPeriod(value: 7, unit: .day).normalized()

    #expect(normalized.value == 1)
    #expect(normalized.unit == .week)
  }

  @Test("A 14-day period normalizes to 2 weeks")
  func testFourteenDayPeriodNormalizesToTwoWeeks() {
    let normalized = SubscriptionPeriod(value: 14, unit: .day).normalized()

    #expect(normalized.value == 2)
    #expect(normalized.unit == .week)
  }

  @Test("A non-7-multiple day period stays in days")
  func testThreeDayPeriodStaysInDays() {
    let normalized = SubscriptionPeriod(value: 3, unit: .day).normalized()

    #expect(normalized.value == 3)
    #expect(normalized.unit == .day)
  }

  @Test("Normalized 7-day period yields a weekly price equal to the price")
  func testNormalizedSevenDayWeeklyPriceEqualsPrice() {
    // The full chain: a 7-day period normalizes to 1 week, and the weekly
    // price of a 1-week product is the price itself.
    let normalized = SubscriptionPeriod(value: 7, unit: .day).normalized()
    let weeklyPrice = normalized.pricePerWeek(withTotalPrice: Decimal(string: "6.99")!)

    #expect(weeklyPrice == Decimal(string: "6.99"))
  }
}

// MARK: - iOS ⇄ Android parity

private final class ParityPeriod: SKProductSubscriptionPeriod {
  let units: Int
  let periodUnit: SKProduct.PeriodUnit
  init(units: Int, unit: SKProduct.PeriodUnit) {
    self.units = units
    self.periodUnit = unit
  }
  override var numberOfUnits: Int { units }
  override var unit: SKProduct.PeriodUnit { periodUnit }
}

private final class ParityDiscount: SKProductDiscount {
  let discountPrice: NSDecimalNumber
  let period: ParityPeriod
  let periods: Int
  init(price: String, period: ParityPeriod, periods: Int) {
    self.discountPrice = NSDecimalNumber(string: price)
    self.period = period
    self.periods = periods
  }
  override var price: NSDecimalNumber { discountPrice }
  override var priceLocale: Locale { Locale(identifier: "en_US@currency=USD") }
  override var subscriptionPeriod: SKProductSubscriptionPeriod { period }
  override var numberOfPeriods: Int { periods }
  override var paymentMode: SKProductDiscount.PaymentMode { .payAsYouGo }
  override var type: SKProductDiscount.`Type` { .introductory }
  override var identifier: String? { nil }
}

/// Golden vectors shared with the Android SDK's `ProductVariablesParityTest`.
@Suite("Product variables parity")
struct ProductVariablesParityPeriodTests {
  // products-5: the yearly price of a weekly product is exactly price × 52.
  @Test("Derived prices match exact arithmetic")
  func derivedPricesAreExact() {
    let weekly = SubscriptionPeriod(value: 1, unit: .week)
    #expect(weekly.pricePerYear(withTotalPrice: Decimal(string: "199.99")!) == Decimal(string: "10399.48"))
    #expect(weekly.pricePerYear(withTotalPrice: Decimal(string: "59.99")!) == Decimal(string: "3119.48"))
  }

  // products-6: a week is exactly 7 days in the intro maths too.
  @Test("Intro per-unit prices count a week as 7 days")
  func introWeekIsSevenDays() throws {
    let discount = try #require(
      StoreProductDiscount(
        sk1Discount: ParityDiscount(price: "19.99", period: ParityPeriod(units: 1, unit: .week), periods: 2)
      )
    )
    // 39.98 / 14 = 2.855, rounded down.
    #expect(discount.pricePerUnit(.day) == Decimal(string: "2.85"))
    #expect(discount.pricePerUnit(.week) == Decimal(string: "19.99"))
    #expect(discount.pricePerUnit(.month) == Decimal(string: "39.98"))

    let twoWeeks = try #require(
      StoreProductDiscount(
        sk1Discount: ParityDiscount(price: "6.99", period: ParityPeriod(units: 14, unit: .day), periods: 1)
      )
    )
    // 14 days normalize to 2 weeks: 6.99 / 2.
    #expect(twoWeeks.pricePerUnit(.week) == Decimal(string: "3.49"))
  }

  // products-7 and products-11: the template values describe the normalized period.
  @Test("Template values describe the normalized period")
  func templateValuesUseTheNormalizedPeriod() {
    let twelveMonths = SubscriptionPeriod(value: 12, unit: .month).normalized()
    #expect(twelveMonths.periodName == "year")
    #expect(twelveMonths.periodlyName == "yearly")
    #expect(twelveMonths.periodDays == 365)
    #expect(twelveMonths.periodWeeks == 52)

    let thirtyDays = SubscriptionPeriod(value: 30, unit: .day).normalized()
    #expect(thirtyDays.periodName == "day")
    #expect(thirtyDays.periodlyName == "daily")
    #expect(thirtyDays.pricePerMonth(withTotalPrice: 7) == Decimal(string: "7.09"))

    #expect(SubscriptionPeriod(value: 2, unit: .month).periodlyName == "every 2 months")
    #expect(SubscriptionPeriod(value: 3, unit: .month).periodlyName == "quarterly")
    #expect(SubscriptionPeriod(value: 1, unit: .week).periodlyName == "weekly")
  }
}
