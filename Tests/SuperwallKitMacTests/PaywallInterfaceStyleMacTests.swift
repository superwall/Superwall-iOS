// swiftlint:disable all
#if os(macOS)
import AppKit
import Testing
@testable import SuperwallKit

@Suite("A paywall's interface style on macOS", .serialized)
@MainActor
struct PaywallInterfaceStyleMacTests {
  private static let light = NSAppearance(named: .aqua)
  private static let dark = NSAppearance(named: .darkAqua)

  /// A paywall with a white light background and a black dark one, as the
  /// content of a window whose appearance stands in for the app's.
  @MainActor
  private final class Fixture {
    let window: NSWindow
    let container = DependencyContainer()
    let paywall: PaywallViewController

    init(windowAppearance: NSAppearance?, override: InterfaceStyle?) {
      _ = NSApplication.shared
      container.deviceHelper.interfaceStyleOverride = override
      paywall = PaywallViewController(
        paywall: PaywallInterfaceStyleMacTests.paywall(),
        deviceHelper: container.deviceHelper,
        factory: container,
        storage: container.storage,
        network: container.network,
        webView: SWWebView(
          isiOSAppOnMac: false,
          messageHandler: .init(
            receiptManager: container.receiptManager,
            factory: container,
            permissionHandler: container.permissionHandler,
            customCallbackRegistry: container.customCallbackRegistry
          ),
          isOnDeviceCacheEnabled: false,
          factory: container
        ),
        webEntitlementRedeemer: container.webEntitlementRedeemer,
        cache: container.makeCache(),
        paywallArchiveManager: container.paywallArchiveManager,
        customCallbackRegistry: container.customCallbackRegistry
      )
      window = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 480, height: 640),
        styleMask: [.titled], backing: .buffered, defer: false
      )
      window.isReleasedWhenClosed = false
      window.appearance = windowAppearance
      window.contentViewController = paywall
    }

    var background: NSColor? {
      paywall.view.backgroundColor
    }

    var forcedAppearance: NSAppearance.Name? {
      paywall.view.appearance?.name
    }

    func setOverride(_ override: InterfaceStyle?) {
      container.deviceHelper.interfaceStyleOverride = override
      paywall.applyInterfaceStyle()
    }
  }

  private static func paywall() -> Paywall {
    let stub = Paywall.stub()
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

  @Test
  func overrideMapsToAnAppearance() {
    #expect(PaywallInterfaceStyle.appearance(for: .light)?.name == .aqua)
    #expect(PaywallInterfaceStyle.appearance(for: .dark)?.name == .darkAqua)
    #expect(PaywallInterfaceStyle.appearance(for: nil) == nil)
  }

  @Test
  func tellsADarkAppearanceFromALightOne() {
    #expect(PaywallInterfaceStyle.isDark(Self.dark))
    #expect(!PaywallInterfaceStyle.isDark(Self.light))
    #expect(!PaywallInterfaceStyle.isDark(nil))
  }

  @Test
  func overrideWinsOverTheWindowsAppearance() {
    let fixture = Fixture(windowAppearance: Self.dark, override: .light)
    defer { fixture.window.close() }

    #expect(fixture.forcedAppearance == .aqua)
    #expect(fixture.background == .white)
    #expect(fixture.paywall.templateInterfaceStyle == "Light")
  }

  @Test
  func followsTheWindowWithoutAnOverride() {
    let fixture = Fixture(windowAppearance: Self.dark, override: nil)
    defer { fixture.window.close() }

    #expect(fixture.forcedAppearance == nil)
    #expect(fixture.background == .black)
    #expect(fixture.paywall.templateInterfaceStyle == "Dark")
  }

  @Test
  func anAppearanceChangeOnScreenRestylesThePaywall() {
    let fixture = Fixture(windowAppearance: Self.light, override: nil)
    defer { fixture.window.close() }
    #expect(fixture.background == .white)

    fixture.window.appearance = Self.dark

    #expect(fixture.background == .black)
    #expect(fixture.paywall.templateInterfaceStyle == "Dark")
  }

  @Test
  func overrideSetAndClearedOnScreenApplies() {
    let fixture = Fixture(windowAppearance: Self.dark, override: nil)
    defer { fixture.window.close() }

    fixture.setOverride(.light)
    #expect(fixture.forcedAppearance == .aqua)
    #expect(fixture.background == .white)

    // Forcing the appearance it already has mustn't call back in forever.
    fixture.setOverride(.light)
    #expect(fixture.forcedAppearance == .aqua)

    fixture.setOverride(nil)
    #expect(fixture.forcedAppearance == nil)
    #expect(fixture.background == .black)
  }

  @Test
  func anAppearanceTheAppSetsOnThePaywallIsKept() {
    let fixture = Fixture(windowAppearance: Self.light, override: nil)
    defer { fixture.window.close() }

    fixture.paywall.view.appearance = Self.dark
    fixture.paywall.applyInterfaceStyle()
    #expect(fixture.forcedAppearance == .darkAqua)
    #expect(fixture.background == .black)

    fixture.setOverride(.light)
    #expect(fixture.forcedAppearance == .aqua)
    #expect(fixture.background == .white)

    fixture.setOverride(nil)
    #expect(fixture.forcedAppearance == .darkAqua)
    #expect(fixture.background == .black)
  }

  @Test
  func overlayWindowFollowsItsParentsAppearance() {
    _ = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 600, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false
    )
    parent.isReleasedWhenClosed = false
    parent.appearance = Self.dark
    parent.orderFront(nil)
    let overlay = PaywallOverlayWindow(over: parent)
    defer { overlay.close(); parent.close() }

    #expect(PaywallInterfaceStyle.isDark(overlay.effectiveAppearance))

    parent.appearance = Self.light
    #expect(!PaywallInterfaceStyle.isDark(overlay.effectiveAppearance))
  }
}
#endif
