//
//  EventHandler.swift
//  Superwall
//
//  Created by Yusuf Tör on 04/03/2022.
//
// swiftlint:disable function_body_length type_body_length file_length

#if canImport(WebKit)
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import WebKit

protocol PaywallMessageHandlerDelegate: AnyObject {
  var request: PresentationRequest? { get }
  var paywall: Paywall { get }
  var info: PaywallInfo { get }
  var webView: SWWebView { get }
  var loadingState: PaywallLoadingState { get }
  var isActive: Bool { get }
  /// The paywall's own light or dark style, which its page is told in place of
  /// the device's so the two match. `nil` to leave the device's.
  var templateInterfaceStyle: String? { get }

  func eventDidOccur(_ paywallWebEvent: PaywallWebEvent)
  func openDeepLink(_ url: URL, shouldDismiss: Bool)
  func presentSafariInApp(_ url: URL)
  func presentSafariExternal(_ url: URL, drawsWaitingScreen: Bool, isTeleport: Bool)
  func startTeleportWatch(_ watch: TeleportReturnCover.Watch)
  func teleportDidOpen(_ teleport: PendingTeleportState)
  func handleStripeCheckoutStart(checkoutContextId: String)
  func endTeleportWatch()
  func requestReview(type: ReviewType)
  func openPaymentSheet(_ url: URL)
  func handleStripeCheckoutSubmit(checkoutContextId: String, productId: String)
  func handleStripeCheckoutComplete(
    checkoutContextId: String,
    productId: String,
    shouldDismiss: Bool?
  )
  func handleStripeCheckoutAbandon(checkoutContextId: String, productId: String)
  func handleCustomStoreCheckout(_ checkout: CustomStoreCheckout)
  /// The page has loaded. Shows it, behind the spinner if one is up for
  /// something else, such as a Stripe recovery.
  func webContentDidLoad()
  func paywallJSVersionReceived(_ version: String?)
  func webViewLoadEnded(at date: Date)
  func webViewLoadFailed(at date: Date)
}

@MainActor
final class PaywallMessageHandler: WebEventDelegate {
  weak var delegate: PaywallMessageHandlerDelegate?
  /// The last `stripe_checkout_start`, until the page opens that checkout, says how it went or
  /// is replaced. A teleport sends one with its id just before it opens the checkout, so a page
  /// that doesn't name the teleport on `open_url_external` still says which one it opened.
  private var lastCheckoutStart: (checkoutContextId: String, productId: String)?
  private unowned let receiptManager: ReceiptManager
  private let factory: VariablesFactory
  private let permissionHandler: PermissionHandling
  private let customCallbackRegistry: CustomCallbackRegistry
  /// Re-sends device attributes if the ATT answer changed the ad consent they report.
  private let republishIfAdConsentChanged: () async -> Void

  /// Whether the current page has had its templates and can take messages.
  private var isDocumentReady = false
  /// Whether the paywall is on screen, so a page that becomes ready should be
  /// told with `paywall_open`.
  private var isPaywallOpen = false
  /// Goes up with every page that pings and every load the SDK starts, so the
  /// setup for a page that has since been replaced doesn't mark the new one
  /// ready.
  private var documentId = 0
  /// The last of the messages that must reach the page in order: refreshed
  /// templates, `paywall_open` and `paywall_close`. Each waits for the one
  /// before, so a template refresh that's slow to build can't arrive after
  /// `paywall_open` and make the page forget it's open.
  private var lastOrderedMessage: Task<Void, Never>?
  /// The paywall's style the page's last templates were built with, so the
  /// page is only sent them again when it has changed.
  private var templatedInterfaceStyle: String?

  /// Tracks an event. Replaced in tests to observe what's tracked.
  var trackEvent: (Trackable) async -> Void = { event in
    _ = await Superwall.shared.track(event)
  }

  init(
    receiptManager: ReceiptManager,
    factory: VariablesFactory,
    permissionHandler: PermissionHandling,
    customCallbackRegistry: CustomCallbackRegistry,
    republishIfAdConsentChanged: @escaping () async -> Void = {
      await Superwall.shared.republishDeviceAttributesIfAdConsentChanged()
    }
  ) {
    self.republishIfAdConsentChanged = republishIfAdConsentChanged
    self.receiptManager = receiptManager
    self.factory = factory
    self.permissionHandler = permissionHandler
    self.customCallbackRegistry = customCallbackRegistry
  }

  func handle(_ message: PaywallMessage) {
    Logger.debug(
      logLevel: .debug,
      scope: .paywallViewController,
      message: "Handle Message",
      info: ["message": message]
    )
    guard let paywall = delegate?.paywall else {
      return
    }

    switch message {
    case .templateParamsAndUserAttributes:
      sendInOrder {
        await self.passTemplatesToWebView(from: paywall)
      }
    case .onReady(let paywalljsVersion):
      delegate?.paywallJSVersionReceived(paywalljsVersion)
      // Not ready until its templates are in, even if a page that reloaded
      // itself left this set.
      isDocumentReady = false
      documentId += 1
      let documentId = documentId
      let loadedAt = Date()
      Task {
        await self.didLoadWebView(for: paywall, at: loadedAt, documentId: documentId)
      }
    case .close:
      hapticFeedback()
      delegate?.eventDidOccur(.closed)
    case .paywallOpen:
      isPaywallOpen = true
      // A page that isn't ready yet is told once it is.
      if isDocumentReady {
        sendPaywallOpen(from: paywall, documentId: documentId)
      }
    case .paywallClose:
      isPaywallOpen = false
      // A page that isn't ready yet was never told it is open.
      if isDocumentReady {
        let paywallClose = SuperwallEventObjc.paywallClose.description
        sendInOrder {
          await self.pass(placement: paywallClose, from: paywall)
        }
      }
    case .restoreStart:
      let restoreStart = SuperwallEventObjc.restoreStart.description
      Task {
        await self.pass(placement: restoreStart, from: paywall)
      }
    case .restoreComplete:
      let restoreComplete = SuperwallEventObjc.restoreComplete.description
      Task {
        await self.pass(placement: restoreComplete, from: paywall)
      }
    case .restoreFail:
      let restoreFail = SuperwallEventObjc.restoreFail.description
      Task {
        await self.pass(placement: restoreFail, from: paywall)
      }
    case .transactionRestore:
      let transactionRestore = SuperwallEventObjc.transactionRestore.description
      Task {
        await self.pass(placement: transactionRestore, from: paywall)
      }
    case .transactionStart:
      let transactionStart = SuperwallEventObjc.transactionStart.description
      Task {
        await self.pass(placement: transactionStart, from: paywall)
      }
    case let .transactionComplete(trialEndDate, productIdentifier, didStartFreeTrial, product):
      Task {
        // Send transaction_complete to trigger post-purchase actions
        let transactionComplete = SuperwallEventObjc.transactionComplete.description
        var transactionCompletePayload: [String: Any] = ["product_identifier": productIdentifier]
        if let product {
          transactionCompletePayload["product"] = product
        }
        await self.pass(
          placement: transactionComplete,
          from: paywall,
          payload: transactionCompletePayload
        )

        // Only tell the paywall a trial started when one actually did. The paywall
        // schedules its trial reminder off this message whenever a trial_end_date is
        // present, and StoreKit exposes the intro offer even to ineligible users.
        guard didStartFreeTrial else {
          return
        }

        // Send freeTrial_start for notification scheduling
        let freeTrialStart = SuperwallEventObjc.freeTrialStart.description
        var freeTrialPayload: [String: Any] = ["product_identifier": productIdentifier]
        if let trialEndDate {
          freeTrialPayload["trial_end_date"] = Int(trialEndDate.timeIntervalSince1970 * 1000)
        }
        await self.pass(
          placement: freeTrialStart,
          from: paywall,
          payload: freeTrialPayload
        )
      }
    case .transactionFail:
      let transactionFail = SuperwallEventObjc.transactionFail.description
      Task {
        await self.pass(placement: transactionFail, from: paywall)
      }
    case .transactionAbandon:
      let transactionAbandon = SuperwallEventObjc.transactionAbandon.description
      Task {
        await self.pass(placement: transactionAbandon, from: paywall)
      }
    case .transactionTimeout:
      let transactionTimeout = SuperwallEventObjc.transactionTimeout.description
      Task {
        await self.pass(placement: transactionTimeout, from: paywall)
      }
    case .openUrl(let url):
      openUrl(url)
    case let .openUrlInSafari(url, drawsWaitingScreen, isTeleport, teleport):
      if isTeleport {
        recordTeleportOpen(teleport)
      }
      lastCheckoutStart = nil
      openUrlInSafari(
        url,
        drawsWaitingScreen: drawsWaitingScreen,
        isTeleport: isTeleport
      )
    case .teleportWatchStart(let watch):
      delegate?.startTeleportWatch(watch)
    case .teleportWatchEnd:
      delegate?.endTeleportWatch()
    case .openPaymentSheet(let url):
      lastCheckoutStart = nil
      openPaymentSheet(url)
    case .openDeepLink(let url):
      openDeepLink(url)
    case .restore:
      restorePurchases()
    case let .purchase(productId: id, shouldDismiss: shouldDismiss, product: product):
      purchaseProduct(withId: id, referenceName: product, shouldDismiss: shouldDismiss)
    case .custom(data: let name):
      handleCustomEvent(name)
    case let .customPlacement(name: name, params: params):
      handleCustomPlacement(name: name, params: params)
    case let .userAttributesUpdated(attributes: attributes):
      handleUserAttributesUpdated(attributes: attributes)
    case .initiateWebCheckout:
      // No-op: This is only here for backwards compatibility so that we don't log
      // and error when decoding the message.
      break
    case let .stripeCheckoutStart(checkoutContextId, productId):
      lastCheckoutStart = (checkoutContextId, productId)
      delegate?.handleStripeCheckoutStart(checkoutContextId: checkoutContextId)
      trackStripeCheckoutEvent(
        state: .start,
        productId: productId
      )
    case let .stripeCheckoutComplete(checkoutContextId, productId, shouldDismiss):
      lastCheckoutStart = nil
      trackStripeCheckoutEvent(
        state: .complete,
        productId: productId
      )
      delegate?.handleStripeCheckoutComplete(
        checkoutContextId: checkoutContextId,
        productId: productId,
        shouldDismiss: shouldDismiss
      )
    case let .stripeCheckoutSubmit(checkoutContextId, productId):
      trackStripeCheckoutEvent(
        state: .submit,
        productId: productId
      )
      delegate?.handleStripeCheckoutSubmit(
        checkoutContextId: checkoutContextId,
        productId: productId
      )
    case let .stripeCheckoutFail(_, productId):
      lastCheckoutStart = nil
      trackStripeCheckoutEvent(
        state: .fail,
        productId: productId
      )
    // The pending checkout is kept on failure.
    case let .stripeCheckoutAbandon(checkoutContextId, productId):
      lastCheckoutStart = nil
      delegate?.handleStripeCheckoutAbandon(
        checkoutContextId: checkoutContextId,
        productId: productId
      )
    case let .customCheckoutStart(productId, customTransactionId):
      delegate?.handleCustomStoreCheckout(
        .start(productId: productId, customTransactionId: customTransactionId)
      )
    case let .customCheckoutComplete(productId, customTransactionId, shouldDismiss):
      delegate?.handleCustomStoreCheckout(
        .complete(
          productId: productId,
          customTransactionId: customTransactionId,
          shouldDismiss: shouldDismiss
        )
      )
    case let .customCheckoutAbandon(productId, reason):
      delegate?.handleCustomStoreCheckout(.abandon(productId: productId, reason: reason))
    case let .customCheckoutFail(productId, message):
      delegate?.handleCustomStoreCheckout(.fail(productId: productId, message: message))
    case .requestStoreReview(let reviewType):
      requestReview(type: reviewType)
    case let .scheduleNotification(type, title, subtitle, body, delay):
      let notification = LocalNotification(
        type: type,
        title: title,
        subtitle: subtitle,
        body: body,
        delay: delay
      )
      delegate?.eventDidOccur(.scheduleNotification(notification: notification))
    case let .requestPermission(permissionType, requestId):
      handleRequestPermission(
        permissionType: permissionType,
        requestId: requestId,
        paywall: paywall
      )
    case let .requestUnsupportedPermission(permissionType, requestId):
      // Answer right away, so the page runs what it does when it's not granted
      // instead of waiting forever.
      Task {
        await pass(
          placement: "permission_result",
          from: paywall,
          payload: [
            "permission_type": permissionType,
            "request_id": requestId,
            "status": PermissionStatus.unsupported.rawValue
          ]
        )
      }
    case let .requestCallback(requestId, name, behavior, variables):
      handleRequestCallback(
        requestId: requestId,
        name: name,
        behavior: behavior,
        variables: variables,
        paywall: paywall
      )
    case .hapticFeedback(let hapticType):
      triggerHapticFeedback(hapticType)
    case .pageView(let data):
      guard let delegate = delegate else { return }
      let paywallInfo = delegate.info
      Task {
        let event = InternalSuperwallEvent.PaywallPageView(
          paywallInfo: paywallInfo,
          data: data
        )
        await Superwall.shared.track(event)
      }
    }
  }

  /// Called when a new page replaces the old one, and when the SDK starts
  /// loading a page over one that is still on screen. The old page isn't
  /// told about the paywall opening or closing, and the new one is told the
  /// paywall is open once it pings. A teleport the old page was watching ends
  /// with it, since the new page will never end it.
  func documentWillLoad() {
    isDocumentReady = false
    documentId += 1
    lastCheckoutStart = nil
    delegate?.endTeleportWatch()
  }

  /// The paywall's light or dark style may have changed. Sends a page that
  /// has its templates new ones if it has, so the page restyles along with
  /// the native views around it. A page still waiting on its first templates
  /// is checked once it has them.
  ///
  /// Templates sent after `paywall_open` make the page forget it's open and
  /// drop later page views, so an open paywall's page is told it's open again
  /// after them. Only the message to the page is repeated, not the analytics.
  func interfaceStyleDidChange() {
    guard let paywall = delegate?.paywall else {
      return
    }
    if !refreshTemplatesIfStyleChanged(from: paywall) {
      return
    }
    if isPaywallOpen {
      sendPaywallOpen(from: paywall, documentId: documentId)
    }
  }

  /// Sends a ready page new templates when the paywall's style differs from
  /// the one its last templates were built with. Returns whether it did.
  private func refreshTemplatesIfStyleChanged(from paywall: Paywall) -> Bool {
    if !isDocumentReady {
      return false
    }
    let interfaceStyle = delegate?.templateInterfaceStyle
    if interfaceStyle == templatedInterfaceStyle {
      return false
    }
    templatedInterfaceStyle = interfaceStyle
    sendInOrder {
      await self.passTemplatesToWebView(from: paywall)
    }
    return true
  }

  /// The paywall's style for templates that are about to be built, kept to
  /// tell when it changes afterwards.
  private func interfaceStyleForTemplates() -> String? {
    let interfaceStyle = delegate?.templateInterfaceStyle
    templatedInterfaceStyle = interfaceStyle
    return interfaceStyle
  }

  /// Runs `send` after every message sent in order before it has gone.
  private func sendInOrder(_ send: @escaping () async -> Void) {
    lastOrderedMessage = Task { [lastOrderedMessage] in
      await lastOrderedMessage?.value
      await send()
    }
  }

  /// Tells the page the paywall is open, after any template refresh sent
  /// before it. Skipped if another page has replaced this one by then, since
  /// that page is told once it's ready.
  private func sendPaywallOpen(from paywall: Paywall, documentId: Int) {
    let paywallOpen = SuperwallEventObjc.paywallOpen.description
    let payload = presentationPayload()
    sendInOrder {
      if documentId != self.documentId {
        return
      }
      await self.pass(placement: paywallOpen, from: paywall, payload: payload)
    }
  }

  /// How this presentation came about, so purchases the paywall starts are attributed to it.
  private func presentationPayload() -> [String: Any] {
    guard let info = delegate?.info else {
      return [:]
    }
    var payload: [String: Any] = ["presented_by": info.presentedBy]
    payload["presentation_id"] = info.presentationId
    payload["presentation_source_type"] = info.presentationSourceType
    payload["presented_by_event_id"] = info.presentedByPlacementWithId
    payload["presented_by_event_name"] = info.presentedByPlacementWithName
    return payload
  }

  nonisolated private func pass(
    placement: String,
    from paywall: Paywall,
    payload: [String: Any] = [:]
  ) async {
    var event: [String: Any] = [
      "event_name": placement,
      "paywall_id": paywall.databaseId,
      "paywall_identifier": paywall.identifier
    ]
    event.merge(payload) { _, new in new }

    guard let jsonData = try? JSONSerialization.data(withJSONObject: [event]) else {
      return
    }
    let base64Event = jsonData.base64EncodedString()
    await passMessageToWebView(base64Event)
  }

  /// Passes the templated variables and params to the webview.
  ///
  /// This is called every paywall open incase variables like user attributes have changed.
  nonisolated private func passTemplatesToWebView(from paywall: Paywall) async {
    let eventData = await delegate?.request?.presentationInfo.placementData
    let base64Templates = await TemplateLogic.getBase64EncodedTemplates(
      from: paywall,
      placement: eventData,
      interfaceStyle: await interfaceStyleForTemplates(),
      receiptManager: receiptManager,
      factory: factory
    )
    await passMessageToWebView(base64Templates)
  }

  func passEventTrackingBehaviorToWebView(_ behavior: EventTrackingBehavior) {
    let event: [String: Any] = [
      "event_name": "event_tracking_behavior",
      "behavior": behavior.description
    ]
    guard let jsonData = try? JSONSerialization.data(withJSONObject: [event]) else {
      return
    }
    passMessageToWebView(jsonData.base64EncodedString())
  }

  private func passMessageToWebView(_ base64String: String) {
    let messageScript = """
      window.paywall.accept64('\(base64String)');
      """

    Logger.debug(
      logLevel: .debug,
      scope: .paywallViewController,
      message: "Posting Message",
      info: ["message": messageScript]
    )

    delegate?.webView.evaluateJavaScript(messageScript) { _, error in
      if let error = error {
        Logger.debug(
          logLevel: .error,
          scope: .paywallViewController,
          message: "Error Evaluating JS",
          info: ["message": messageScript],
          error: error
        )
      }
    }
  }

  func getState() async -> [String: Any] {
    let messageScript = """
      window.app.getAllState();
      """

    Logger.debug(
      logLevel: .debug,
      scope: .paywallViewController,
      message: "Getting state",
      info: ["message": messageScript]
    )

    do {
      let result = try await delegate?.webView.evaluateJavaScript(messageScript) as? [String: Any]
      return result ?? [:]
    } catch {
      Logger.debug(
        logLevel: .debug,
        scope: .paywallViewController,
        message: "Error Evaluating JS",
        info: ["message": messageScript],
        error: error
      )
      return [:]
    }
  }

  /// Passes in the HTML substitutions, templates and other scripts to make the webview
  /// feel native.
  nonisolated private func didLoadWebView(
    for paywall: Paywall,
    at loadedAt: Date,
    documentId: Int
  ) async {
    Task(priority: .utility) {
      guard let delegate = await self.delegate else {
        return
      }

      delegate.webViewLoadEnded(at: loadedAt)

      let paywallInfo = delegate.info
      let webViewLoad = InternalSuperwallEvent.PaywallWebviewLoad(
        state: .complete,
        paywallInfo: paywallInfo
      )
      await Superwall.shared.track(webViewLoad)

      let behavior = Superwall.shared.eventTrackingBehavior
      await self.passEventTrackingBehaviorToWebView(behavior)
    }

    let htmlSubstitutions = paywall.htmlSubstitutions
    let placementData = await delegate?.request?.presentationInfo.placementData
    let templates = await TemplateLogic.getBase64EncodedTemplates(
      from: paywall,
      placement: placementData,
      interfaceStyle: await interfaceStyleForTemplates(),
      receiptManager: receiptManager,
      factory: factory
    )
    let scriptSrc = """
      window.paywall.accept64('\(templates)');
      window.paywall.accept64('\(htmlSubstitutions)');
      """

    Logger.debug(
      logLevel: .debug,
      scope: .paywallViewController,
      message: "Posting Message",
      info: ["message": scriptSrc],
      error: nil
    )

    await MainActor.run {
      delegate?.webView.evaluateJavaScript(scriptSrc) { [weak self] _, error in
        if let error = error {
          Logger.debug(
            logLevel: .error,
            scope: .paywallViewController,
            message: "Error Evaluating JS",
            info: ["message": scriptSrc],
            error: error
          )
        }

        let delay = self?.delegate?.paywall.presentation.delay ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
          self?.delegate?.webContentDidLoad()
        }
      }

      // block selection
      let selectionString =
        // swiftlint:disable:next line_length
        "var css = '*{-webkit-touch-callout:none;-webkit-user-select:none} .w-webflow-badge { display: none !important; }'; "
        + "var head = document.head || document.getElementsByTagName('head')[0]; "
        + "var style = document.createElement('style'); style.type = 'text/css'; "
        + "style.appendChild(document.createTextNode(css)); head.appendChild(style); "

      let selectionScript = WKUserScript(
        source: selectionString,
        injectionTime: .atDocumentEnd,
        forMainFrameOnly: true
      )
      self.delegate?.webView.configuration.userContentController.addUserScript(selectionScript)

      let preventSelection =
        // swiftlint:disable:next line_length
        "var css = '*{-webkit-touch-callout:none;-webkit-user-select:none}'; var head = document.head || document.getElementsByTagName('head')[0]; var style = document.createElement('style'); style.type = 'text/css'; style.appendChild(document.createTextNode(css)); head.appendChild(style);"
      self.delegate?.webView.evaluateJavaScript(preventSelection)

      let preventZoom =
        "var meta = document.createElement('meta');" + "meta.name = 'viewport';"
        + "meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no';"
        + "var head = document.getElementsByTagName('head')[0];" + "head.appendChild(meta);"
      self.delegate?.webView.evaluateJavaScript(preventZoom)

      if documentId != self.documentId {
        return
      }
      isDocumentReady = true
      // `paywall_open` below follows any refresh, so it isn't sent twice.
      _ = refreshTemplatesIfStyleChanged(from: paywall)
      if isPaywallOpen {
        sendPaywallOpen(from: paywall, documentId: documentId)
      }
    }
  }

  private func openUrl(_ url: URL) {
    #if os(visionOS)
      openUrlInSafari(url, drawsWaitingScreen: false, isTeleport: false)
    #else
      detectHiddenPaywallEvent(
        "openUrl",
        userInfo: ["url": url]
      )
      hapticFeedback()
      delegate?.eventDidOccur(.openedURL(url: url))
      delegate?.presentSafariInApp(url)
    #endif
  }

  private func recordTeleportOpen(_ opening: TeleportOpening?) {
    guard let teleportId = opening?.teleportId ?? lastCheckoutStart?.checkoutContextId else {
      return
    }
    delegate?.teleportDidOpen(
      PendingTeleportState(
        teleportId: teleportId,
        productId: opening?.productId ?? lastCheckoutStart?.productId ?? "",
        shouldDismiss: opening?.shouldDismiss
      )
    )
  }

  private func openUrlInSafari(
    _ url: URL,
    drawsWaitingScreen: Bool,
    isTeleport: Bool
  ) {
    detectHiddenPaywallEvent(
      "openUrlInSafari",
      userInfo: ["url": url]
    )
    hapticFeedback()
    delegate?.eventDidOccur(.openedUrlInSafari(url))
    if isTeleport {
      trackTeleportOpen()
    }
    delegate?.presentSafariExternal(
      url,
      drawsWaitingScreen: drawsWaitingScreen,
      isTeleport: isTeleport
    )
  }

  private func openPaymentSheet(_ url: URL) {
    detectHiddenPaywallEvent(
      "openPaymentSheet",
      userInfo: ["url": url]
    )
    hapticFeedback()
    delegate?.openPaymentSheet(url)
  }

  private func openDeepLink(_ url: URL) {
    detectHiddenPaywallEvent(
      "openDeepLink",
      userInfo: ["url": url]
    )
    hapticFeedback()
    // Don't dismiss paywall for redemption links
    let shouldDismiss = url.redeemableCode == nil
    delegate?.openDeepLink(url, shouldDismiss: shouldDismiss)
  }

  private func requestReview(type: ReviewType) {
    delegate?.requestReview(type: type)
  }

  private func restorePurchases() {
    detectHiddenPaywallEvent("restore")
    hapticFeedback()
    delegate?.eventDidOccur(.initiateRestore)
  }

  private func purchaseProduct(
    withId id: String?,
    referenceName: String?,
    shouldDismiss: Bool
  ) {
    // A page with no product loaded for the slot names it only by its
    // reference name.
    let resolvedId = id ?? delegate?.paywall.products.first { $0.name == referenceName }?.id
    guard let id = resolvedId else {
      Logger.debug(
        logLevel: .error,
        scope: .paywallViewController,
        message: "Purchase requested for product \"\(referenceName ?? "")\", "
          + "but the paywall has no product with that name."
      )
      return
    }
    detectHiddenPaywallEvent("purchase")
    hapticFeedback()
    let cacheKey = delegate?.paywall.cacheKey(forProductId: id, referenceName: referenceName) ?? id
    delegate?.eventDidOccur(
      .initiatePurchase(
        productId: cacheKey,
        shouldDismiss: shouldDismiss
      )
    )
  }

  private func handleCustomEvent(_ customEvent: String) {
    detectHiddenPaywallEvent(
      "custom",
      userInfo: ["custom_event": customEvent]
    )
    delegate?.eventDidOccur(.custom(string: customEvent))
  }

  private func handleCustomPlacement(name: String, params: JSON) {
    delegate?.eventDidOccur(.customPlacement(name: name, params: params))
  }

  private func handleUserAttributesUpdated(attributes: JSON) {
    delegate?.eventDidOccur(.userAttributesUpdated(attributes: attributes))
  }

  private func trackStripeCheckoutEvent(
    state: InternalSuperwallEvent.StripeCheckout.State,
    productId: String
  ) {
    guard let delegate = delegate else { return }
    let paywallInfo = delegate.info
    let placementData = delegate.request?.presentationInfo.placementData

    Task {
      let event = InternalSuperwallEvent.StripeCheckout(
        state: state,
        productId: productId,
        paywallInfo: paywallInfo,
        placementData: placementData
      )
      await Superwall.shared.track(event)
    }
  }

  private func trackTeleportOpen() {
    guard let delegate = delegate else { return }
    let event = InternalSuperwallEvent.TeleportOpen(paywallInfo: delegate.info)
    let trackEvent = self.trackEvent
    Task {
      await trackEvent(event)
    }
  }

  private func detectHiddenPaywallEvent(
    _ eventName: String,
    userInfo: [String: Any]? = nil
  ) {
    guard delegate?.isActive == false else {
      return
    }
    let paywallDebugDescription = Superwall.shared.paywallViewController.debugDescription
    var info: [String: Any] = [
      "self": self,
      "Superwall.shared.paywallViewController": paywallDebugDescription,
      "event": eventName
    ]
    if let userInfo = userInfo {
      info = info.merging(userInfo)
    }
    Logger.debug(
      logLevel: .error,
      scope: .paywallViewController,
      message: "Received Event on Hidden Superwall",
      info: info
    )
  }

  private func hapticFeedback() {
    guard Superwall.shared.options.paywalls.isHapticFeedbackEnabled else {
      return
    }
    if Superwall.shared.options.isGameControllerEnabled {
      return
    }
    #if os(macOS)
      NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    #elseif !os(visionOS)
      UIImpactFeedbackGenerator().impactOccurred(intensity: 0.7)
    #endif
  }

  /// Triggers haptic feedback based on the type specified from the paywall editor.
  private func triggerHapticFeedback(_ hapticType: String) {
    #if os(macOS)
      // Only Force Touch trackpads have haptics, and they have two kinds of
      // feedback that fit: a tap for selection changes, and a bump for the rest.
      let pattern: NSHapticFeedbackManager.FeedbackPattern
      switch hapticType {
      case "selection":
        pattern = .alignment
      case "light", "medium", "heavy", "success", "warning", "error":
        pattern = .generic
      default:
        return
      }
      NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    #elseif !os(visionOS)
      switch hapticType {
      case "light":
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
      case "medium":
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred()
      case "heavy":
        let generator = UIImpactFeedbackGenerator(style: .heavy)
        generator.prepare()
        generator.impactOccurred()
      case "success":
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
      case "warning":
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.warning)
      case "error":
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.error)
      case "selection":
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
      default:
        break
      }
    #endif
  }

  // MARK: - Permission Handling

  private func handleRequestPermission(
    permissionType: PermissionType,
    requestId: String,
    paywall: Paywall
  ) {
    let permissionName = permissionType.rawValue

    Task {
      // Track permission requested event
      let requestedEvent = InternalSuperwallEvent.Permission(
        state: .requested,
        permissionName: permissionName,
        paywallIdentifier: paywall.identifier
      )
      await Superwall.shared.track(requestedEvent)

      let status = await permissionHandler.requestPermission(permissionType)
      if permissionType == .tracking {
        await republishIfAdConsentChanged()
      }

      // Track permission result event
      let resultState: InternalSuperwallEvent.PermissionState =
        status == .granted ? .granted : .denied
      let resultEvent = InternalSuperwallEvent.Permission(
        state: resultState,
        permissionName: permissionName,
        paywallIdentifier: paywall.identifier
      )
      await Superwall.shared.track(resultEvent)

      await pass(
        placement: "permission_result",
        from: paywall,
        payload: [
          "permission_type": permissionType.rawValue,
          "request_id": requestId,
          "status": status.rawValue
        ]
      )
    }
  }

  // MARK: - Custom Callback Handling

  private func handleRequestCallback(
    requestId: String,
    name: String,
    behavior: CustomCallbackBehavior,
    variables: JSON?,
    paywall: Paywall
  ) {
    let paywallIdentifier = paywall.identifier

    // Emit the event for listeners
    delegate?.eventDidOccur(
      .requestCallback(
        name: name,
        behavior: behavior,
        requestId: requestId,
        variables: variables
      ))

    Task {
      let callbackHandler = customCallbackRegistry.getHandler(paywallIdentifier: paywallIdentifier)

      guard let callbackHandler else {
        // No handler registered, send failure result
        Logger.debug(
          logLevel: .debug,
          scope: .paywallViewController,
          message: "No custom callback handler registered for paywall",
          info: ["paywallIdentifier": paywallIdentifier, "callbackName": name]
        )
        await sendCallbackResult(
          requestId: requestId,
          name: name,
          status: .failure,
          data: nil,
          paywall: paywall
        )
        return
      }

      // Call the registered handler
      let callback = CustomCallback(name: name, variables: variables?.dictionaryObject)
      let result = await callbackHandler(callback)

      await sendCallbackResult(
        requestId: requestId,
        name: name,
        status: result.status,
        data: result.data,
        paywall: paywall
      )
    }
  }

  nonisolated private func sendCallbackResult(
    requestId: String,
    name: String,
    status: CustomCallbackResultStatus,
    data: [String: Any]?,
    paywall: Paywall
  ) async {
    var payload: [String: Any] = [
      "event_name": "callback_result",
      "request_id": requestId,
      "name": name,
      "status": status.rawValue
    ]
    if let data {
      payload["data"] = data
    }

    guard let jsonData = try? JSONSerialization.data(withJSONObject: [payload]) else {
      return
    }
    let base64Event = jsonData.base64EncodedString()
    await passMessageToWebView(base64Event)
  }
}
#endif
