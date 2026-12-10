//
//  TestModeStatusSinkTests.swift
//  SuperwallKit
//
//  Created by Superwall on 10/12/2026.
//
// swiftlint:disable all

@testable import SuperwallKit
import Foundation
import Testing

/// What test mode sends through the sink the SDK uses, to a `Superwall` of
/// the test's own.
@Suite(.serialized)
struct TestModeStatusSinkTests {
  private let pro = Entitlement(id: "pro", type: .serviceLevel, isActive: true, store: .appStore)
  private let plus = Entitlement(id: "plus", type: .serviceLevel, isActive: true, store: .appStore)

  private var alwaysOn: SuperwallOptions {
    let options = SuperwallOptions()
    options.testModeBehavior = .always
    return options
  }

  private func activeIds(_ info: CustomerInfo) -> [String] {
    return info.entitlements.filter(\.isActive).map(\.id).sorted()
  }

  /// A `Superwall` whose test mode manager sends to it, not to
  /// `Superwall.shared`.
  private func makeSuperwall(
    purchaseController: PurchaseController? = nil,
    defaults: UserDefaults
  ) -> (Superwall, TestModeManager) {
    let container = DependencyContainer(purchaseController: purchaseController, cache: CacheMock())
    let superwall = Superwall(dependencyContainer: container)
    let manager = TestModeManager(
      identityManager: container.identityManager,
      deviceHelper: container.deviceHelper,
      storage: container.storage,
      defaults: defaults,
      statusSink: SuperwallTestModeStatusSink(
        superwall: { [unowned superwall] in superwall },
        hasExternalPurchaseController: { [unowned container] in
          container.makeHasExternalPurchaseController()
        },
        grantedEntitlements: { [unowned container] in
          container.entitlementsInfo.granted
        }
      )
    )
    container.testModeManager = manager
    container.deviceHelper.testModeManager = manager
    return (superwall, manager)
  }

  @Test("With a purchase controller, the status goes back to what the controller assigned")
  func purchaseController_getsItsStatusBack() async {
    let isolated = IsolatedDefaults()
    defer { isolated.remove() }
    let (superwall, manager) = makeSuperwall(
      purchaseController: MockPurchaseController(),
      defaults: isolated.defaults
    )
    // The controller assigns once, before test mode turns on, and not again.
    superwall.subscriptionStatus = .active([plus])

    manager.evaluateTestMode(config: .stub(), options: alwaysOn)
    manager.dispatch(.modalClosed(entitlements: [pro], freeTrialOverride: .useDefault))
    await manager.finishPublishing()

    #expect(superwall.subscriptionStatus == .active([pro]))
    #expect(activeIds(superwall.customerInfo) == ["pro"])
    #expect(superwall.assignedSubscriptionStatus == .active([plus]))

    manager.evaluateTestMode(config: .stub(), options: SuperwallOptions())
    await manager.finishPublishing()

    #expect(superwall.subscriptionStatus == .active([plus]))
    #expect(activeIds(superwall.customerInfo) == ["plus"])
  }

  @Test("With a purchase controller, a status it assigns in test mode is published once test mode ends")
  func purchaseController_assignsDuringTestMode() async {
    let isolated = IsolatedDefaults()
    defer { isolated.remove() }
    let (superwall, manager) = makeSuperwall(
      purchaseController: MockPurchaseController(),
      defaults: isolated.defaults
    )
    superwall.subscriptionStatus = .active([plus])
    manager.evaluateTestMode(config: .stub(), options: alwaysOn)
    manager.dispatch(.modalClosed(entitlements: [pro], freeTrialOverride: .useDefault))
    await manager.finishPublishing()

    superwall.subscriptionStatus = .inactive
    #expect(superwall.subscriptionStatus == .active([pro]))

    manager.dispatch(.purchased(entitlementIds: ["plus"]))
    await manager.finishPublishing()
    #expect(superwall.assignedSubscriptionStatus == .inactive)

    manager.evaluateTestMode(config: .stub(), options: SuperwallOptions())
    await manager.finishPublishing()

    #expect(superwall.subscriptionStatus == .inactive)
    #expect(activeIds(superwall.customerInfo).isEmpty)
  }

  @Test("Without a purchase controller, the status is inactive once test mode ends")
  func noPurchaseController_endsInactive() async {
    let isolated = IsolatedDefaults()
    defer { isolated.remove() }
    let (superwall, manager) = makeSuperwall(defaults: isolated.defaults)

    manager.evaluateTestMode(config: .stub(), options: alwaysOn)
    manager.dispatch(.modalClosed(entitlements: [pro], freeTrialOverride: .useDefault))
    await manager.finishPublishing()

    #expect(superwall.subscriptionStatus == .active([pro]))
    #expect(superwall.assignedSubscriptionStatus == .active([pro]))

    manager.evaluateTestMode(config: .stub(), options: SuperwallOptions())
    await manager.finishPublishing()

    #expect(superwall.subscriptionStatus == .inactive)
    #expect(superwall.customerInfo.entitlements.isEmpty)
  }
}
