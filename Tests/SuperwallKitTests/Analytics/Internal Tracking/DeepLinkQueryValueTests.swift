//
//  DeepLinkQueryValueTests.swift
//  SuperwallKitTests
//

import Foundation
import Testing
@testable import SuperwallKit

@Suite("A deep link's query values")
struct DeepLinkQueryValueTests {
  private typealias DeepLink = InternalSuperwallEvent.DeepLink

  @Test(
    "decimal numbers become doubles",
    arguments: [("1.5", 1.5), ("-2.", -2.0), (".5", 0.5), ("1e3", 1000.0), ("+1.25E-2", 0.0125)]
  )
  func decimals(value: String, expected: Double) {
    #expect(DeepLink.typedQueryValue(value) as? Double == expected)
  }

  @Test("values that only start like a number stay strings", arguments: ["1.2.3", "12x", "1e", "."])
  func notNumbers(value: String) {
    #expect(DeepLink.typedQueryValue(value) as? String == value)
  }

  @Test("a very long run of digits that isn't a number is turned away quickly")
  func longInvalidValue() {
    let value = String(repeating: "1", count: 200_000) + "x"
    let start = Date()

    let typed = DeepLink.typedQueryValue(value)

    #expect(typed as? String == value)
    #expect(Date().timeIntervalSince(start) < 2)
  }
}
