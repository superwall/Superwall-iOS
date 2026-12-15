//
//  DevicePreloadScriptTests.swift
//  SuperwallKitTests
//
//  Created by Superwall on 10/08/2026.
//

import Foundation
import Testing
import WebKit
@testable import SuperwallKit

struct DevicePreloadScriptTests {
  @Test("Wraps the device locale in the preload global")
  func wrapsLocaleInPreloadGlobal() {
    let source = DevicePreloadScript.source(deviceLocale: "en_US")
    #expect(source == #"window.__SW_DEVICE_PRELOAD__ = {"deviceLocale":"en_US"};"#)
  }

  @Test("Escapes characters that would otherwise break out of the script")
  func escapesUnsafeCharacters() throws {
    let source = try #require(DevicePreloadScript.source(deviceLocale: #"en"};alert(1);//"#))
    #expect(source.hasPrefix("window.__SW_DEVICE_PRELOAD__ = {"))
    #expect(source.hasSuffix("};"))
    #expect(source.contains(#"\""#))
    #expect(!source.contains(#""en"};"#))
  }

  @Test("Emits non-ASCII locale identifiers as raw UTF-8")
  func handlesNonAsciiLocales() throws {
    let source = try #require(DevicePreloadScript.source(deviceLocale: "中文_CN"))
    #expect(source == #"window.__SW_DEVICE_PRELOAD__ = {"deviceLocale":"中文_CN"};"#)
  }

  @MainActor
  @Test("The first CLI script sees the model only on published paywall origins", .serialized, arguments: [
    ("https://user-content.superwalleditor.com", "headless/document/headless/42", true),
    ("https://bunny-editor-backup.sw-22.com", "headless/document/headless/42", true),
    ("https://user-content.superwalleditor.com", "store/document/42", false),
    ("https://user-content.superwalleditor.com", "headless/document/headless/42/teleport", false),
    ("https://example.test", "headless/document/headless/42", false)
  ])
  func layoutModelScope(origin: String, path: String, allowed: Bool) async throws {
    let snapshot = String(repeating: "a", count: 64)
    let address = "\(origin)/runtime/sha/0123456789ab/\(path)/\(snapshot).html?sw_cache_key=123"
    let source = try #require(DevicePreloadScript.source(deviceLocale: "en_US", layoutModel: "iPhone14,2"))
    let config = WKWebViewConfiguration()
    config.userContentController.addUserScript(
      WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    )
    let view = WKWebView(frame: .zero, configuration: config)
    let url = try #require(URL(string: address))
    view.loadHTMLString("<script>window.first = {...window.__SW_DEVICE_PRELOAD__}</script>", baseURL: url)
    for _ in 0..<1000 {
      if !view.isLoading && view.url == url { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    let first = try await view.evaluateJavaScript("window.first") as? [String: String]
    #expect(first?["deviceLocale"] == "en_US")
    #expect(first?["deviceModel"] == (allowed ? "iPhone14,2" : nil))
  }

  @MainActor
  @Test("Only configured main-frame documents receive current display prices")
  func scopedPrices() throws {
    var paywall = Paywall.stub()
    let fallback = try #require(URL(string: "https://example.test/alternate"))
    paywall.urlConfig = .init(endpoints: [.init(url: fallback, timeout: 1, percentage: 100)], maxAttempts: 1)
    let handler = PaywallPriceHandler { paywall }
    #expect(handler.prices(for: paywall.url, mainFrame: true).isEmpty)
    paywall.productVariables = [
      ProductVariable(
        name: "primary",
        attributes: ["price": "12,99 €", "monthlyPrice": "1,08 €", "rawPrice": "12.99", "isSubscribed": true],
        id: "sku",
        hasIntroOffer: true
      )
    ]
    let expected = ["primary.price": "12,99 €", "primary.monthlyPrice": "1,08 €"]
    #expect(handler.prices(for: paywall.url, mainFrame: true) == expected)
    #expect(handler.prices(for: fallback, mainFrame: true) == expected)
    #expect(handler.prices(for: paywall.url, mainFrame: false).isEmpty)
    #expect(handler.prices(for: fallback.appendingPathComponent("other"), mainFrame: true).isEmpty)
    #expect(handler.prices(for: nil, mainFrame: true).isEmpty)
    paywall.productVariables = []
    #expect(handler.prices(for: paywall.url, mainFrame: true).isEmpty)
  }

  @MainActor
  @Test("The first page script can read a price without sending the ready message")
  func documentStartPrice() async throws {
    var paywall = Paywall.stub()
    paywall.url = try #require(URL(string: "https://example.test/fixture"))
    paywall.productVariables = [
      ProductVariable(
        name: "primary", attributes: ["price": "12,99 €"], id: "sku", hasIntroOffer: false
      )
    ]
    let config = WKWebViewConfiguration()
    let handler = PaywallPriceHandler { paywall }
    #expect(handler.prices(for: paywall.url, mainFrame: true)["primary.price"] == "12,99 €")
    handler.install(on: config.userContentController)
    let view = WKWebView(frame: .zero, configuration: config)
    view.loadHTMLString("<script>window.first = window.__swPriceRequest</script>", baseURL: paywall.url)
    for _ in 0..<1000 {
      if !view.isLoading && view.url == paywall.url { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    let price = try await view.callAsyncJavaScript(
      "return (await window.first)['primary.price']",
      contentWorld: .page
    )
    #expect(price as? String == "12,99 €")
  }

  /// Tells the test how WebKit spells a URL it's asked to load, then stops the
  /// load before anything is fetched.
  @MainActor
  private final class SpellingReader: NSObject, WKNavigationDelegate {
    var onURL: ((URL?) -> Void)?

    func report(_ url: URL?) {
      onURL?(url)
      onURL = nil
    }

    func webView(
      _ webView: WKWebView,
      decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
      report(navigationAction.request.url)
      return .cancel
    }
  }

  @MainActor
  private func webKitSpelling(of url: URL) async -> URL? {
    let view = WKWebView(frame: .zero)
    let reader = SpellingReader()
    view.navigationDelegate = reader
    let reported: URL? = await withCheckedContinuation { continuation in
      reader.onURL = { continuation.resume(returning: $0) }
      view.load(URLRequest(url: url))
      Task { @MainActor in
        // Give up, so a web view that never asks fails the test instead of hanging it.
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        reader.report(nil)
      }
    }
    withExtendedLifetime(view) {}
    return reported
  }

  private func pricedPaywall(at url: String) throws -> Paywall {
    var paywall = Paywall.stub()
    paywall.url = try #require(URL(string: url))
    paywall.productVariables = [
      ProductVariable(
        name: "primary", attributes: ["price": "12,99 €"], id: "sku", hasIntroOffer: false
      )
    ]
    return paywall
  }

  @MainActor
  @Test("A configured page gets prices when WebKit spells its URL differently", .serialized, arguments: [
    ("https://EXAMPLE.test/paywall?plan=a", "https://example.test/paywall?plan=a"),
    ("https://example.test:443/paywall?plan=a", "https://example.test/paywall?plan=a"),
    ("https://example.test", "https://example.test/"),
    ("https://example.test/paywall?plan=a#top", "https://example.test/paywall?plan=a#top")
  ])
  func pricesMatchWebKitsSpelling(configured: String, webKits: String) async throws {
    let paywall = try pricedPaywall(at: configured)
    let handler = PaywallPriceHandler { paywall }
    let reported = try #require(await webKitSpelling(of: paywall.url))
    #expect(reported.absoluteString == webKits)
    #expect(handler.prices(for: reported, mainFrame: true)["primary.price"] == "12,99 €")
  }

  @MainActor
  @Test("A fragment on the page's URL doesn't make it a different page")
  func pricesIgnoreTheFragment() throws {
    let paywall = try pricedPaywall(at: "https://example.test/paywall?plan=a")
    let handler = PaywallPriceHandler { paywall }
    let page = URL(string: "https://example.test/paywall?plan=a#top")
    #expect(handler.prices(for: page, mainFrame: true)["primary.price"] == "12,99 €")
  }

  @MainActor
  @Test("A different page on the configured host gets no prices", arguments: [
    "https://example.test/other?plan=a",
    "https://example.test/paywall?plan=b",
    "https://example.test/paywall",
    "https://example.test/PAYWALL?plan=a",
    "https://example.test:8443/paywall?plan=a",
    "https://other.test/paywall?plan=a",
    "http://example.test/paywall?plan=a"
  ])
  func pricesStayWithTheConfiguredPage(other: String) throws {
    let paywall = try pricedPaywall(at: "https://example.test/paywall?plan=a")
    let handler = PaywallPriceHandler { paywall }
    #expect(handler.prices(for: URL(string: other), mainFrame: true).isEmpty)
  }
}
