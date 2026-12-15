//
//  File.swift
//
//
//  Created by Yusuf Tör on 19/01/2023.
//

import Foundation
@testable import SuperwallKit

final class FakePermissionHandler: PermissionHandling {
  var permissionToReturn: PermissionStatus = .granted
  var requestedPermissions: [PermissionType] = []
  /// Runs while the request is in flight, e.g. to change what the user answered.
  var onRequest: ((PermissionType) -> Void)?

  func hasPermission(_ permission: PermissionType) async -> PermissionStatus {
    return permissionToReturn
  }

  func requestPermission(_ permission: PermissionType) async -> PermissionStatus {
    requestedPermissions.append(permission)
    onRequest?(permission)
    return permissionToReturn
  }
}

final class FakeWebView: SWWebView {
  var willHandleJs = false
  var evaluatedScripts: [String] = []
  /// Set to have scripts finish as they would on a page. Called with each
  /// script once its completion handler has run.
  var afterScriptCompletes: ((String) -> Void)?

  override func evaluateJavaScript(_ javaScriptString: String, completionHandler: (@MainActor (Any?, (any Error)?) -> Void)? = nil) {
    willHandleJs = true
    evaluatedScripts.append(javaScriptString)
    guard let afterScriptCompletes, let completionHandler else {
      return
    }
    completionHandler(nil, nil)
    afterScriptCompletes(javaScriptString)
  }
}

final class PaywallMessageHandlerDelegateMock: PaywallMessageHandlerDelegate {
  var eventDidOccur: PaywallWebEvent?
  var didPresentSafariInApp = false
  var didOpenDeepLink = false
  var deepLinkShouldDismiss: Bool?
  var teleportWatch: TeleportReturnCover.Watch?
  var didDrawWaitingScreen = false
  var didOpenAsTeleport = false
  var didPresentSafariExternal = false
  var didRequestReview = false
  var didOpenPaymentSheet = false
  var stripeCheckoutSubmit: (checkoutContextId: String, productId: String)?
  var stripeCheckoutComplete: (checkoutContextId: String, productId: String)?
  var stripeCheckoutCompleteShouldDismiss: Bool?
  var stripeCheckoutAbandon: (checkoutContextId: String, productId: String)?
  var customStoreCheckouts: [CustomStoreCheckout] = []
  var openedTeleports: [PendingTeleportState] = []

  var request: PresentationRequest?

  var paywall: SuperwallKit.Paywall = .stub()

  var info: SuperwallKit.PaywallInfo

  var webView: SuperwallKit.SWWebView

  var loadingState: SuperwallKit.PaywallLoadingState = .loadingURL

  var isActive = false

  var templateInterfaceStyle: String?

  var pageRestartCount = 0

  init(
    paywallInfo: SuperwallKit.PaywallInfo,
    webView: FakeWebView
  ) {
    self.info = paywallInfo
    self.webView = webView
  }

  func eventDidOccur(_ paywallWebEvent: SuperwallKit.PaywallWebEvent) {
    eventDidOccur = paywallWebEvent
  }

  func openDeepLink(_ url: URL, shouldDismiss: Bool) {
    didOpenDeepLink = true
    deepLinkShouldDismiss = shouldDismiss
  }

  func presentSafariInApp(_ url: URL) {
    didPresentSafariInApp = true
  }

  func startTeleportWatch(_ watch: TeleportReturnCover.Watch) {
    teleportWatch = watch
  }

  func endTeleportWatch() {
    teleportWatch = nil
  }

  func teleportDidOpen(_ teleport: PendingTeleportState) {
    openedTeleports.append(teleport)
  }

  var startedCheckouts: [String] = []
  func handleStripeCheckoutStart(checkoutContextId: String) {
    startedCheckouts.append(checkoutContextId)
  }

  func presentSafariExternal(_ url: URL, drawsWaitingScreen: Bool, isTeleport: Bool) {
    didPresentSafariExternal = true
    didDrawWaitingScreen = drawsWaitingScreen
    didOpenAsTeleport = isTeleport
  }

  func requestReview(type: ReviewType) {
    didRequestReview = true
  }

  func openPaymentSheet(_ url: URL) {
    didOpenPaymentSheet = true
  }

  func handleStripeCheckoutSubmit(checkoutContextId: String, productId: String) {
    stripeCheckoutSubmit = (checkoutContextId, productId)
  }

  func handleStripeCheckoutComplete(
    checkoutContextId: String,
    productId: String,
    shouldDismiss: Bool?
  ) {
    stripeCheckoutComplete = (checkoutContextId, productId)
    stripeCheckoutCompleteShouldDismiss = shouldDismiss
  }

  func handleStripeCheckoutAbandon(checkoutContextId: String, productId: String) {
    stripeCheckoutAbandon = (checkoutContextId, productId)
  }

  func handleCustomStoreCheckout(_ checkout: CustomStoreCheckout) {
    customStoreCheckouts.append(checkout)
  }

  var didRevealWebViewBehindSpinner = false

  func webContentDidLoad() {
    if loadingState == .manualLoading {
      didRevealWebViewBehindSpinner = true
    } else {
      loadingState = .ready
    }
  }

  func paywallJSVersionReceived(_ version: String?) {
    paywall.paywalljsVersion = version
  }

  func webViewLoadEnded(at date: Date) {
    paywall.webviewLoadingInfo.endAt = date
  }

  func webViewLoadFailed(at date: Date) {
    paywall.webviewLoadingInfo.failAt = date
  }
}

extension PaywallMessageHandlerDelegateMock: SWWebViewDelegate {
  func webViewDidFail() {}

  func webViewPageDidRestart() {
    pageRestartCount += 1
  }
}
