//
//  PaywallDeepLinkTests.swift
//  SuperwallKitTests
//

import Foundation
import Testing
@testable import SuperwallKit

@Suite
@MainActor
struct PaywallDeepLinkTests {
  private let url = URL(string: "exampleapp://foo")!

  /// Opens `url` with an opener that answers `opened`, recording what happened in order.
  private func open(opened: Bool, shouldDismiss: Bool) -> [String] {
    var steps: [String] = []
    PaywallDeepLink.open(
      url,
      shouldDismiss: shouldDismiss,
      using: { url, completion in
        steps.append("open \(url.absoluteString)")
        completion(opened)
      },
      didOpen: { steps.append("reported") },
      dismiss: { steps.append("dismissed") }
    )
    return steps
  }

  @Test
  func aLinkThatOpens_isOpenedFirst_thenReportedAndThePaywallCloses() {
    #expect(open(opened: true, shouldDismiss: true) == ["open exampleapp://foo", "reported", "dismissed"])
  }

  @Test
  func aLinkNothingCanOpen_leavesThePaywallOpenAndIsNotReported() {
    #expect(open(opened: false, shouldDismiss: true) == ["open exampleapp://foo"])
  }

  @Test
  func aRedemptionLinkThatOpens_isReportedButLeavesThePaywallOpen() {
    #expect(open(opened: true, shouldDismiss: false) == ["open exampleapp://foo", "reported"])
  }
}
