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
        id: "sku", hasIntroOffer: true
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
    for _ in 0..<200 {
      if !view.isLoading && view.url == paywall.url { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    let price = try await view.callAsyncJavaScript(
      "return (await window.first)['primary.price']",
      contentWorld: .page
    )
    #expect(price as? String == "12,99 €")
  }
}
