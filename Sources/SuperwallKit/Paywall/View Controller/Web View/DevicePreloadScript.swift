//
//  DevicePreloadScript.swift
//  SuperwallKit
//
//  Created by Superwall on 10/08/2026.
//

#if canImport(WebKit)
import Foundation
import WebKit

/// Builds the JavaScript injected into the paywall webview at document start.
///
/// The script sets `window.__SW_DEVICE_PRELOAD__` before any of the page's own
/// JavaScript runs, so paywall.js can resolve localized strings on its first
/// render instead of waiting for the full `template_variables` message, which
/// is delayed by receipt and product loading. The `template_variables` message
/// remains the source of truth and is sent unchanged.
enum DevicePreloadScript {
  /// Returns the script source, or `nil` if the payload can't be encoded.
  static func source(deviceLocale: String, layoutModel: String? = nil) -> String? {
    let payload = ["deviceLocale": deviceLocale]
    guard
      let data = try? JSONSerialization.data(withJSONObject: payload),
      let json = String(data: data, encoding: .utf8)
    else {
      return nil
    }
    let localeScript = "window.__SW_DEVICE_PRELOAD__ = \(json);"
    // The WebView can also navigate to other sites. Only published CLI
    // documents need the model to resolve their cutout before first paint.
    guard let layoutModel, layoutModel.hasPrefix("iPhone") || layoutModel.hasPrefix("iPad"),
      let encoded = try? JSONEncoder().encode(layoutModel),
      let model = String(data: encoded, encoding: .utf8)
    else { return localeScript }
    return """
      \(localeScript)
      if (
        (location.origin === "https://user-content.superwalleditor.com" ||
          location.origin === "https://bunny-editor-backup.sw-22.com") &&
        /^[/]runtime[/]sha[/][0-9a-f]{12}[/]headless[/]document[/]headless[/][0-9]+[/][0-9a-f]{64}[.]html$/
          .test(location.pathname)
      ) {
        window.__SW_DEVICE_PRELOAD__.deviceModel = \(model);
      }
      """
  }
}

/// A read-only shortcut for the same display strings sent by TemplateLogic.
/// Re-read the current paywall for each navigation, including cached web views.
/// A price request never marks the paywall ready or starts another StoreKit load.
@MainActor
final class PaywallPriceHandler: NSObject, WKScriptMessageHandlerWithReply {
  private static let name = "paywallPrices"
  private static let script = """
    window.__swPriceRequest = window.webkit.messageHandlers.paywallPrices
      .postMessage(null).catch(() => null);
    """

  private let currentPaywall: () -> Paywall?

  init(currentPaywall: @escaping () -> Paywall?) {
    self.currentPaywall = currentPaywall
  }

  func install(on controller: WKUserContentController) {
    controller.addScriptMessageHandler(
      self,
      contentWorld: .page,
      name: Self.name
    )
    controller.addUserScript(
      WKUserScript(
        source: Self.script,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
      )
    )
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage,
    replyHandler: @escaping (Any?, String?) -> Void
  ) {
    let values = prices(for: message.frameInfo.request.url, mainFrame: message.frameInfo.isMainFrame)
    replyHandler(values, nil)
  }

  func prices(for url: URL?, mainFrame: Bool) -> [String: String] {
    guard
      mainFrame, let url, url.scheme == "https",
      let page = Self.page(of: url),
      let paywall = currentPaywall(),
      Self.page(of: paywall.url) == page
        || paywall.urlConfig.endpoints.contains(where: { Self.page(of: $0.url) == page })
    else { return [:] }

    var prices: [String: String] = [:]
    for product in paywall.productVariables ?? [] where product.name != "selected" {
      for field in ["price", "dailyPrice", "weeklyPrice", "monthlyPrice", "yearlyPrice"] {
        prices[product.name + "." + field] = product.attributes[field].string
      }
    }
    return prices
  }

  /// The page a URL points at, so a configured URL still matches when WebKit
  /// reports it written differently: WebKit lowercases the scheme and host,
  /// drops the default port and gives an empty path a `/`. The fragment is
  /// dropped too, since it doesn't change which page it is. The path and query
  /// are kept as they are, since they can name a different page.
  private static func page(of url: URL) -> String? {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
      return nil
    }
    parts.scheme = parts.scheme?.lowercased()
    parts.host = parts.host?.lowercased()
    if parts.port == 443 {
      parts.port = nil
    }
    if parts.path.isEmpty {
      parts.path = "/"
    }
    parts.fragment = nil
    return parts.string
  }
}
#endif
