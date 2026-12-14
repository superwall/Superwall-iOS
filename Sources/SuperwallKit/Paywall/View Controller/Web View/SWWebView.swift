//
//  SWWebView.swift
//  Superwall
//
//  Created by Yusuf Tör on 03/03/2022.
//
// swiftlint:disable implicitly_unwrapped_optional function_body_length

#if canImport(WebKit)
import Foundation
import WebKit

protocol SWWebViewDelegate: AnyObject {
  var info: PaywallInfo { get }
  var isActive: Bool { get }
  func webViewDidFail()
  /// The page was replaced by a new one, or its process ended, so whatever the page was
  /// keeping track of is gone.
  func webViewPageDidRestart()
}

enum WebViewError: LocalizedError {
  case network(Int)
  case exceededAttempts
  case noEndpoints

  var errorDescription: String? {
    switch self {
    case .network(let errorCode):
      return "The network failed with error code \(errorCode)."
    case .exceededAttempts:
      return "The webview has attempted to load too many times."
    case .noEndpoints:
      return "There were no paywall URLs provided."
    }
  }
}

class SWWebView: WKWebView {
  let messageHandler: PaywallMessageHandler
  let loadingHandler: SWWebViewLoadingHandler
  weak var delegate: (SWWebViewDelegate & PaywallMessageHandlerDelegate)? {
    didSet {
      self.loadingHandler.webViewDelegate = delegate
    }
  }
  private let wkConfig: WKWebViewConfiguration
  private let isiOSAppOnMac: Bool
  private let isOnDeviceCacheEnabled: Bool
  private var completion: ((Error?) -> Void)?
  private let enableIframeNavigation: Bool
  private var activeProcessTerminationRetryCount = 0
  private let maxActiveProcessTerminationRetries = 3

  #if os(macOS)
  /// Whether the page scrolls, set from the paywall's setting.
  ///
  /// AppKit's WKWebView has no scroll view to switch off, so this hides the
  /// page's overflow instead, and applies it again after each load.
  var isScrollEnabled = true {
    didSet {
      applyScrollEnabled()
    }
  }

  private func applyScrollEnabled() {
    let overflow = isScrollEnabled ? "" : "hidden"
    evaluateJavaScript(
      "document.documentElement.style.overflow = '\(overflow)';"
        + "if (document.body) { document.body.style.overflow = '\(overflow)'; }"
    )
  }
  #endif

  init(
    isiOSAppOnMac: Bool,
    messageHandler: PaywallMessageHandler,
    isOnDeviceCacheEnabled: Bool,
    factory: FeatureFlagsFactory & DeviceHelperFactory & OptionsFactory
  ) {
    self.isiOSAppOnMac = isiOSAppOnMac
    self.messageHandler = messageHandler
    self.isOnDeviceCacheEnabled = isOnDeviceCacheEnabled
    let featureFlags = factory.makeFeatureFlags()
    self.enableIframeNavigation = featureFlags?.enableIframeNavigation ?? false

    self.loadingHandler = SWWebViewLoadingHandler(
      enableMultiplePaywallUrls: featureFlags?.enableMultiplePaywallUrls == true
    )

    let config = WKWebViewConfiguration()
    #if !os(macOS)
    config.allowsInlineMediaPlayback = true
    config.allowsPictureInPictureMediaPlayback = true
    #endif
    config.allowsAirPlayForMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []

    // Register custom URL scheme handler for local files (videos, images, etc.)
    config.setURLSchemeHandler(LocalFileSchemeHandler(), forURLScheme: LocalFileSchemeHandler.scheme)

    if featureFlags?.enableSuppressesIncrementalRendering == true {
      config.suppressesIncrementalRendering = true
    }

    let preferences = WKPreferences()

    if !isiOSAppOnMac {
      preferences.isTextInteractionEnabled = featureFlags?.enableTextInteraction == true
    }
    preferences.javaScriptCanOpenWindowsAutomatically = true

    if #available(iOS 17.0, macOS 14.0, *) {
      if featureFlags?.enableThrottleSchedulingPolicy == true {
        preferences.inactiveSchedulingPolicy = .throttle
      } else if featureFlags?.enableNoneSchedulingPolicy == true {
        preferences.inactiveSchedulingPolicy = .none
      }
    }

    config.preferences = preferences
    wkConfig = config

    let size: CGSize

    #if os(visionOS)
    size = .zero
    #elseif os(macOS)
    // Lay the page out at the size it's most often shown at, as iOS uses the
    // screen size, so a preloaded paywall doesn't reflow when it appears.
    size = PaywallSheetSize.preferred
    #else
    size = CGSize(width: UIScreen.main.bounds.width, height: UIScreen.main.bounds.height)
    #endif

    super.init(
      frame: CGRect(origin: .zero, size: size),
      configuration: wkConfig
    )
    self.loadingHandler.loadingDelegate = self

    wkConfig.userContentController.add(
      RawWebMessageHandler(delegate: messageHandler),
      name: "paywallMessageHandler"
    )

    PaywallPriceHandler { [weak self] in self?.delegate?.paywall }
      .install(on: wkConfig.userContentController)

    // Inject the device locale before any page JavaScript runs so paywall.js
    // can render localized strings on first paint, rather than after the
    // (receipt/product-gated) template_variables message arrives.
    #if os(iOS)
    let layoutModel = isiOSAppOnMac ? nil : (PlatformDevice.simulatorModelName ?? PlatformDevice.modelName)
    #else
    let layoutModel: String? = nil
    #endif
    if let preloadSource = DevicePreloadScript.source(
      deviceLocale: factory.makeDeviceInfo().locale,
      layoutModel: layoutModel
    ) {
      wkConfig.userContentController.addUserScript(
        WKUserScript(
          source: preloadSource,
          injectionTime: .atDocumentStart,
          forMainFrameOnly: true
        )
      )
    }
    if let environmentSource = SubscriptionsApiEnvironmentScript.source(
      for: factory.makeSuperwallOptions().networkEnvironment
    ) {
      wkConfig.userContentController.addUserScript(
        WKUserScript(
          source: environmentSource,
          injectionTime: .atDocumentStart,
          forMainFrameOnly: true
        )
      )
    }
    self.navigationDelegate = self

    translatesAutoresizingMaskIntoConstraints = false
    allowsBackForwardNavigationGestures = true
    allowsLinkPreview = false
    #if os(macOS)
    // AppKit's WKWebView has no background color or opacity to clear. This is
    // the key it reads instead, so the paywall's own background shows through,
    // as popups rely on.
    setValue(false, forKey: "drawsBackground")
    allowsMagnification = false
    if #available(macOS 13.3, *) {
      isInspectable = true
    }
    #else
    backgroundColor = .clear
    scrollView.maximumZoomScale = 1.0
    scrollView.minimumZoomScale = 1.0
    isOpaque = false
    #if os(iOS)
    if #available(iOS 16.4, *) {
      isInspectable = true
    }
    #endif

    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.bounces = true
    scrollView.contentInset = .zero
    scrollView.scrollIndicatorInsets = .zero
    scrollView.showsVerticalScrollIndicator = false
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.maximumZoomScale = 1.0
    scrollView.minimumZoomScale = 1.0
    scrollView.backgroundColor = .clear
    scrollView.isOpaque = false
    #endif
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func loadURL(from paywall: Paywall) async {
    activeProcessTerminationRetryCount = 0
    let didLoad = await loadingHandler.loadURL(
      paywallUrlConfig: paywall.urlConfig,
      paywallUrl: paywall.url
    )
    if !didLoad {
      delegate?.webViewDidFail()
    }
  }
}

extension SWWebView: SWWebViewLoadingDelegate {
  func loadWebView(
    with url: URL,
    timeout: TimeInterval?
  ) async throws {
    var request: URLRequest

    if isOnDeviceCacheEnabled {
      request = URLRequest(
        url: url,
        cachePolicy: .returnCacheDataElseLoad
      )
    } else {
      request = URLRequest(url: url)
    }

    if let timeout = timeout {
      request.timeoutInterval = timeout
    }
    load(request)

    return try await withCheckedThrowingContinuation { [weak self] continuation in
      self?.completion = { [weak self] error in
        if let error = error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: ())
        }
        self?.completion = nil
      }
    }
  }
}

// MARK: - WKNavigationDelegate
extension SWWebView: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
  ) {
    guard let statusCode = (navigationResponse.response as? HTTPURLResponse)?.statusCode else {
      // if there's no http status code to act on, exit and allow navigation
      decisionHandler(.allow)
      return
    }

    // Track paywall errors
    if statusCode >= 400 {
      completion?(WebViewError.network(statusCode))
      decisionHandler(.cancel)
      return
    }

    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if webView.isLoading {
      decisionHandler(.allow)
      return
    }
    if navigationAction.navigationType == .reload {
      decisionHandler(.allow)
      return
    }
    if enableIframeNavigation,
      navigationAction.targetFrame?.isMainFrame == false {
      decisionHandler(.allow)
      return
    }
    decisionHandler(.cancel)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    // A new page has replaced the old one. A load that fails before this
    // point leaves the old page, and whether it was ready, as it was.
    messageHandler.documentWillLoad()
    delegate?.webViewPageDidRestart()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    activeProcessTerminationRetryCount = 0
    #if os(macOS)
    if !isScrollEnabled {
      applyScrollEnabled()
    }
    #endif
    completion?(nil)
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    completion?(error)
  }

  func webView(
    _ webView: WKWebView,
    didFail navigation: WKNavigation!,
    withError error: Error
  ) {
    completion?(error)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    delegate?.webViewPageDidRestart()
    if delegate?.isActive == true,
      activeProcessTerminationRetryCount < maxActiveProcessTerminationRetries {
      activeProcessTerminationRetryCount += 1
      webView.reload()
    } else if delegate?.isActive == true {
      loadingHandler.didFailToLoad = true
      delegate?.webViewDidFail()
    } else {
      loadingHandler.didFailToLoad = true
    }

    Task {
      guard let paywallInfo = delegate?.info else {
        return
      }

      let processTerminated = InternalSuperwallEvent.PaywallWebviewLoad(
        state: .processTerminated,
        paywallInfo: paywallInfo
      )
      await Superwall.shared.track(processTerminated)
    }
  }
}
#endif
