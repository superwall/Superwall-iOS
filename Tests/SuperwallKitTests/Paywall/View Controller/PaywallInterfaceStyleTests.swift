//
//  PaywallInterfaceStyleTests.swift
//  SuperwallKitTests
//
// swiftlint:disable force_unwrapping

import Testing
import UIKit
@testable import SuperwallKit

@Suite("A paywall's interface style")
@MainActor
struct PaywallInterfaceStyleTests {
  // MARK: - Resolver

  @Test(
    "the override wins over the paywall's traits",
    arguments: [
      (InterfaceStyle.light, true, false),
      (InterfaceStyle.light, false, false),
      (InterfaceStyle.dark, true, true),
      (InterfaceStyle.dark, false, true)
    ]
  )
  func overrideWins(override: InterfaceStyle, traitsAreDark: Bool, expected: Bool) {
    #expect(
      PaywallInterfaceStyle.isDark(override: override, traitsAreDark: traitsAreDark) == expected
    )
  }

  @Test("without an override, the paywall's traits decide", arguments: [true, false])
  func traitsDecideWithoutOverride(traitsAreDark: Bool) {
    #expect(
      PaywallInterfaceStyle.isDark(override: nil, traitsAreDark: traitsAreDark) == traitsAreDark
    )
  }

  @Test("the dark background falls back to the light one when there's none")
  func backgroundFallsBackToLight() {
    #expect(
      PaywallInterfaceStyle.backgroundColor(light: .white, dark: .black, isDark: true) == .black
    )
    #expect(
      PaywallInterfaceStyle.backgroundColor(light: .white, dark: .black, isDark: false) == .white
    )
    #expect(
      PaywallInterfaceStyle.backgroundColor(light: .white, dark: nil, isDark: true) == .white
    )
  }

  @Test("the status bar reads over the background")
  func statusBarReadsOverBackground() {
    #expect(PaywallInterfaceStyle.statusBarStyle(over: .black) == .lightContent)
    #expect(PaywallInterfaceStyle.statusBarStyle(over: .white) == .darkContent)
    #expect(PaywallInterfaceStyle.statusBarStyle(over: nil) == .darkContent)
  }

  @Test("the override is forced on the paywall, and nothing is forced without one")
  func userInterfaceStyleForOverride() {
    #expect(PaywallInterfaceStyle.userInterfaceStyle(for: .light) == .light)
    #expect(PaywallInterfaceStyle.userInterfaceStyle(for: .dark) == .dark)
    #expect(PaywallInterfaceStyle.userInterfaceStyle(for: nil) == .unspecified)
  }

  // MARK: - Paywall view controller

  /// A paywall with a white light background and a black dark one, in a window
  /// whose style stands in for the system's.
  @MainActor
  private final class Fixture {
    let window: UIWindow
    let paywall: PresentingPaywallViewControllerMock

    init(
      windowStyle: UIUserInterfaceStyle,
      override: InterfaceStyle?,
      style: PaywallPresentationStyle = .modal,
      pageLoaded: Bool = true
    ) {
      window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.overrideUserInterfaceStyle = windowStyle
      paywall = PresentingPaywallViewControllerMock.make(
        paywall: PaywallInterfaceStyleTests.paywall(style: style),
        interfaceStyleOverride: override,
        loadView: false
      )
      window.rootViewController = paywall
      window.isHidden = false
      paywall.loadViewIfNeeded()
      if pageLoaded {
        paywall.updateLoading(.webContentLoaded)
      }
      window.layoutIfNeeded()
    }

    var background: UIColor? {
      paywall.view.backgroundColor
    }

    func setWindowStyle(_ style: UIUserInterfaceStyle) {
      window.overrideUserInterfaceStyle = style
      window.layoutIfNeeded()
    }
  }

  private static func paywall(style: PaywallPresentationStyle) -> Paywall {
    let stub = Paywall.stub(style: style)
    return Paywall(
      databaseId: stub.databaseId,
      identifier: stub.identifier,
      name: stub.name,
      cacheKey: stub.cacheKey,
      buildId: stub.buildId,
      url: stub.url,
      urlConfig: stub.urlConfig,
      htmlSubstitutions: stub.htmlSubstitutions,
      presentation: stub.presentation,
      backgroundColorHex: "#FFFFFF",
      backgroundColor: .white,
      darkBackgroundColorHex: "#000000",
      darkBackgroundColor: .black,
      productItems: [],
      productIds: [],
      appStoreProductIds: [],
      responseLoadingInfo: .init(),
      webviewLoadingInfo: .init(),
      productsLoadingInfo: .init(),
      shimmerLoadingInfo: .init(),
      paywalljsVersion: "",
      isScrollEnabled: true,
      introOfferEligibility: .automatic
    )
  }

  @Test("forced light over a dark system uses the light background and dark status bar text")
  func forcedLightOverDarkSystem() {
    let fixture = Fixture(windowStyle: .dark, override: .light)

    #expect(fixture.background == .white)
    #expect(fixture.paywall.preferredStatusBarStyle == .darkContent)
    #expect(fixture.paywall.overrideUserInterfaceStyle == .light)
    #expect(fixture.paywall.traitCollection.userInterfaceStyle == .light)
  }

  @Test("forced dark over a light system uses the dark background and light status bar text")
  func forcedDarkOverLightSystem() {
    let fixture = Fixture(windowStyle: .light, override: .dark)

    #expect(fixture.background == .black)
    #expect(fixture.paywall.preferredStatusBarStyle == .lightContent)
    #expect(fixture.paywall.overrideUserInterfaceStyle == .dark)
  }

  @Test(
    "without an override, the paywall follows its window's style",
    arguments: [
      (UIUserInterfaceStyle.dark, UIColor.black, UIStatusBarStyle.lightContent),
      (UIUserInterfaceStyle.light, UIColor.white, UIStatusBarStyle.darkContent)
    ]
  )
  func followsWindowWithoutOverride(
    windowStyle: UIUserInterfaceStyle,
    background: UIColor,
    statusBar: UIStatusBarStyle
  ) {
    let fixture = Fixture(windowStyle: windowStyle, override: nil)

    #expect(fixture.background == background)
    #expect(fixture.paywall.preferredStatusBarStyle == statusBar)
    #expect(fixture.paywall.overrideUserInterfaceStyle == .unspecified)
  }

  @Test("a style change on screen updates the background and status bar")
  func windowStyleChangeUpdates() {
    let fixture = Fixture(windowStyle: .light, override: nil)
    #expect(fixture.background == .white)

    fixture.setWindowStyle(.dark)

    #expect(fixture.background == .black)
    #expect(fixture.paywall.preferredStatusBarStyle == .lightContent)
  }

  @Test("the override, set or cleared on screen, applies at once")
  func overrideChangeOnScreenApplies() {
    let fixture = Fixture(windowStyle: .dark, override: nil)
    #expect(fixture.background == .black)

    fixture.paywall.testDeviceHelper.interfaceStyleOverride = .light
    fixture.paywall.applyInterfaceStyle()

    #expect(fixture.background == .white)
    #expect(fixture.paywall.preferredStatusBarStyle == .darkContent)
    #expect(fixture.paywall.overrideUserInterfaceStyle == .light)

    fixture.paywall.testDeviceHelper.interfaceStyleOverride = nil
    fixture.paywall.applyInterfaceStyle()

    #expect(fixture.background == .black)
    #expect(fixture.paywall.overrideUserInterfaceStyle == .unspecified)
  }

  @Test("a system change doesn't undo the override")
  func systemChangeKeepsOverride() {
    let fixture = Fixture(windowStyle: .light, override: .light)

    fixture.setWindowStyle(.dark)

    #expect(fixture.background == .white)
    #expect(fixture.paywall.preferredStatusBarStyle == .darkContent)
  }

  @Test("a popup keeps its clear background")
  func popupStaysClear() {
    let fixture = Fixture(
      windowStyle: .light,
      override: .dark,
      style: .popup(height: 60, width: 80, cornerRadius: 15)
    )
    // Presenting a popup clears its view, behind the card.
    fixture.paywall.view.backgroundColor = .clear

    fixture.paywall.applyInterfaceStyle()

    #expect(fixture.background == .clear)
  }

  @Test("applying the style before the view loads does nothing")
  func applyBeforeLoadIsSafe() {
    let paywall = PresentingPaywallViewControllerMock.make(
      interfaceStyleOverride: .dark,
      loadView: false
    )

    paywall.applyInterfaceStyle()

    #expect(!paywall.isViewLoaded)
  }

  @Test("the loading placeholder takes the new style when it changes on screen")
  func shimmerRestylesOnChange() throws {
    let fixture = Fixture(windowStyle: .light, override: nil, pageLoaded: false)
    fixture.paywall.addShimmerView(onPresent: true)
    let shimmer = try #require(fixture.paywall.shimmerView)
    #expect(shimmer.backgroundColor == .white)
    #expect(shimmer.isLightBackground)

    fixture.paywall.testDeviceHelper.interfaceStyleOverride = .dark
    fixture.paywall.applyInterfaceStyle()

    #expect(shimmer.backgroundColor == .black)
    #expect(!shimmer.isLightBackground)

    fixture.paywall.testDeviceHelper.interfaceStyleOverride = nil
    fixture.setWindowStyle(.dark)
    fixture.paywall.testDeviceHelper.interfaceStyleOverride = .light
    fixture.paywall.applyInterfaceStyle()

    #expect(shimmer.backgroundColor == .white)
    #expect(shimmer.isLightBackground)
  }

  @Test("setInterfaceStyle restyles the paywall on screen")
  func setInterfaceStyleRestylesPaywallOnScreen() async {
    let fixture = Fixture(windowStyle: .dark, override: nil)
    #expect(fixture.background == .black)
    let container = fixture.paywall.testContainer!
    let cache = container.paywallManager.cache
    cache.save(fixture.paywall, forKey: fixture.paywall.cacheKey)
    cache.markPresented(fixture.paywall, forKey: fixture.paywall.cacheKey)
    let superwall = Superwall(dependencyContainer: container)
    #expect(superwall.paywallViewController === fixture.paywall)

    superwall.setInterfaceStyle(to: .light)
    // The paywall restyles on the main actor once this test yields to it.
    for _ in 0..<100 where fixture.background != .white {
      await Task.yield()
    }

    #expect(container.deviceHelper.interfaceStyleOverride == .light)
    #expect(fixture.background == .white)
    #expect(fixture.paywall.preferredStatusBarStyle == .darkContent)
    #expect(fixture.paywall.overrideUserInterfaceStyle == .light)

    superwall.setInterfaceStyle(to: nil)
    for _ in 0..<100 where fixture.background != .black {
      await Task.yield()
    }

    #expect(fixture.background == .black)
    #expect(fixture.paywall.overrideUserInterfaceStyle == .unspecified)
    cache.markDismissed(fixture.paywall)
  }
}
