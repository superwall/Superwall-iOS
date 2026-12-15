//
//  TestModeTransactionHandlerTests.swift
//  SuperwallKitTests
//
//  Created by Superwall on 10/12/2026.
//

import Foundation
import Testing
@testable import SuperwallKit

@Suite("TestModeTransactionHandler")
struct TestModeTransactionHandlerTests {
  private let product = StoreProduct(sk1Product: MockSkProduct(productIdentifier: "product"))

  private var alwaysOn: SuperwallOptions {
    let options = SuperwallOptions()
    options.testModeBehavior = .always
    return options
  }

  /// The container owns what the manager holds unowned references to, so
  /// tests keep it alive until they finish.
  private func makeHandler(
    defaults: UserDefaults
  ) -> (TestModeTransactionHandler, TestModeManager, DependencyContainer) {
    let dependencyContainer = DependencyContainer()
    let manager = dependencyContainer.silentTestModeManager(defaults: defaults)
    return (TestModeTransactionHandler(testModeManager: manager), manager, dependencyContainer)
  }

  @Test("A purchase chosen in the drawer is bought while test mode is on")
  @MainActor
  func purchaseWhileTestModeIsOn() async {
    let isolated = IsolatedDefaults()
    defer { isolated.remove() }
    let (handler, manager, container) = makeHandler(defaults: isolated.defaults)
    manager.evaluateTestMode(config: .stub(), options: alwaysOn)

    let result = await handler.finishPurchase(
      .purchased,
      of: product,
      entitlementIds: ["pro"],
      showFreeTrial: false
    )

    #expect(result == .purchased)
    #expect(manager.testEntitlementIds == ["pro"])
    withExtendedLifetime(container) {}
  }

  @Test("A purchase chosen after test mode turned off isn't reported as bought")
  @MainActor
  func purchaseAfterTestModeTurnedOff() async {
    let isolated = IsolatedDefaults()
    defer { isolated.remove() }
    let (handler, manager, container) = makeHandler(defaults: isolated.defaults)
    manager.evaluateTestMode(config: .stub(), options: alwaysOn)
    // A config refresh takes the user out of test mode with the drawer open.
    manager.evaluateTestMode(config: .stub(), options: SuperwallOptions())

    let result = await handler.finishPurchase(
      .purchased,
      of: product,
      entitlementIds: ["pro"],
      showFreeTrial: true
    )

    #expect(result == .cancelled)
    #expect(manager.testEntitlementIds.isEmpty)
    #expect(manager.overriddenSubscriptionStatus == nil)
    withExtendedLifetime(container) {}
  }

  @Test("A restore chosen in the drawer is restored while test mode is on")
  @MainActor
  func restoreWhileTestModeIsOn() async {
    let isolated = IsolatedDefaults()
    defer { isolated.remove() }
    let (handler, manager, container) = makeHandler(defaults: isolated.defaults)
    manager.evaluateTestMode(config: .stub(), options: alwaysOn)

    let result = await handler.finishRestore(.restored([Entitlement(id: "pro")]))

    #expect(result == .restored)
    #expect(manager.testEntitlementIds == ["pro"])
    withExtendedLifetime(container) {}
  }

  @Test("A restore chosen after test mode turned off isn't reported as restored")
  @MainActor
  func restoreAfterTestModeTurnedOff() async {
    let isolated = IsolatedDefaults()
    defer { isolated.remove() }
    let (handler, manager, container) = makeHandler(defaults: isolated.defaults)
    manager.evaluateTestMode(config: .stub(), options: alwaysOn)
    // A config refresh takes the user out of test mode with the drawer open.
    manager.evaluateTestMode(config: .stub(), options: SuperwallOptions())

    let result = await handler.finishRestore(.restored([Entitlement(id: "pro")]))

    #expect(result == .failed(nil))
    #expect(manager.testEntitlementIds.isEmpty)
    #expect(manager.overriddenSubscriptionStatus == nil)
    withExtendedLifetime(container) {}
  }
}
