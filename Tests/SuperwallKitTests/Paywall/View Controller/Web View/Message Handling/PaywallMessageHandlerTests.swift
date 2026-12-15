//
//  PaywallMessageHandlerTests.swift
//
//
//  Created by Yusuf Tör on 19/01/2023.
// swiftlint:disable all

import Testing
import Foundation
@testable import SuperwallKit

@Suite
@MainActor
struct PaywallMessageHandlerTests {
  private func waitForJsHandling(
    in webView: FakeWebView,
    timeoutNanoseconds: UInt64 = 5_000_000_000,
    pollIntervalNanoseconds: UInt64 = 20_000_000
  ) async -> Bool {
    let maxPolls = Int(timeoutNanoseconds / pollIntervalNanoseconds)
    for _ in 0..<maxPolls {
      if webView.willHandleJs {
        return true
      }
      try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
    }
    return webView.willHandleJs
  }

  /// Decodes the `event_name`s of every `accept64` message passed to the webview.
  private func passedEvents(in webView: FakeWebView) -> [[String: Any]] {
    return webView.evaluatedScripts.flatMap { script -> [[String: Any]] in
      guard
        let start = script.range(of: "accept64('"),
        let end = script.range(of: "')", range: start.upperBound..<script.endIndex),
        let data = Data(base64Encoded: String(script[start.upperBound..<end.lowerBound])),
        let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
      else {
        return []
      }
      return events
    }
  }

  private func waitForEvent(
    named name: String,
    in webView: FakeWebView,
    polls: Int = 250
  ) async -> [String: Any]? {
    for _ in 0..<polls {
      if let event = passedEvents(in: webView).first(where: { $0["event_name"] as? String == name }) {
        return event
      }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return nil
  }

  /// Builds variables through the container, but holds them back while `isHeld`
  /// is on, like a refresh waiting on subscription and device information.
  private final class HeldVariablesFactory: VariablesFactory {
    private let base: VariablesFactory
    private let lock = NSLock()
    private var _isHeld = false
    var isHeld: Bool {
      get { lock.withLock { _isHeld } }
      set { lock.withLock { _isHeld = newValue } }
    }

    init(base: VariablesFactory) {
      self.base = base
    }

    func makeJsonVariables(
      products: [ProductVariable]?,
      computedPropertyRequests: [ComputedPropertyRequest],
      placement: PlacementData?,
      interfaceStyle: String?
    ) async -> JSON {
      while isHeld {
        try? await Task.sleep(nanoseconds: 10_000_000)
      }
      return await base.makeJsonVariables(
        products: products,
        computedPropertyRequests: computedPropertyRequests,
        placement: placement,
        interfaceStyle: interfaceStyle
      )
    }
  }

  private func makeHandler(
    variablesFactory: VariablesFactory? = nil
  ) -> (PaywallMessageHandler, FakeWebView, PaywallMessageHandlerDelegateMock) {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: variablesFactory ?? dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    return (messageHandler, webView, delegate)
  }

  // The paywall attributes purchases it starts (web checkouts, teleports) to how it was presented.
  // Covers both the page being ready already and `paywall_open` waiting for it.
  @Test(arguments: [true, false])
  func paywallOpen_sendsThePresentation(pageReadyFirst: Bool) async {
    let (messageHandler, webView, delegate) = makeHandler()

    if pageReadyFirst {
      messageHandler.handle(.onReady(paywallJsVersion: "2"))
      await waitForSetup(of: webView)
      messageHandler.handle(.paywallOpen)
    } else {
      messageHandler.handle(.paywallOpen)
      messageHandler.handle(.onReady(paywallJsVersion: "2"))
    }

    let open = await waitForEvent(named: "paywall_open", in: webView)
    #expect(open?["presented_by"] as? String == "programmatically")
    #expect(open?["presentation_source_type"] as? String == "register")
    #expect(open?["presentation_id"] == nil)
    #expect(open?["presented_by_event_id"] == nil)
    withExtendedLifetime(delegate) {}
  }

  // Regression: the paywall schedules its trial reminder off `freeTrial_start`, so a purchase
  // that didn't start a trial (e.g. the user already used it) must not send that message.
  @Test
  func transactionComplete_withoutTrial_doesNotSendFreeTrialStart() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.handle(
      .transactionComplete(
        trialEndDate: nil,
        productIdentifier: "product1",
        didStartFreeTrial: false
      )
    )

    let complete = await waitForEvent(named: "transaction_complete", in: webView)
    #expect(complete?["product_identifier"] as? String == "product1")

    // transaction_complete is sent first in the same task, so give freeTrial_start a
    // chance to arrive before asserting it never did.
    try? await Task.sleep(nanoseconds: 300_000_000)
    let names = passedEvents(in: webView).compactMap { $0["event_name"] as? String }
    #expect(!names.contains("freeTrial_start"))

    // The handler's delegate is weak and the webview is reached through it, so the
    // mock has to outlive the waits above.
    withExtendedLifetime(delegate) {}
  }

  @Test
  func transactionComplete_withTrial_sendsFreeTrialStartWithEndDate() async {
    let (messageHandler, webView, delegate) = makeHandler()
    let trialEndDate = Date(timeIntervalSince1970: 1_800_000_000)

    messageHandler.handle(
      .transactionComplete(
        trialEndDate: trialEndDate,
        productIdentifier: "product1",
        didStartFreeTrial: true
      )
    )

    let complete = await waitForEvent(named: "transaction_complete", in: webView)
    #expect(complete != nil)

    let freeTrialStart = await waitForEvent(named: "freeTrial_start", in: webView)
    #expect(freeTrialStart?["product_identifier"] as? String == "product1")
    #expect(freeTrialStart?["trial_end_date"] as? Int == 1_800_000_000_000)

    withExtendedLifetime(delegate) {}
  }

  @Test
  func transactionComplete_withProduct_namesTheSlot() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.handle(
      .transactionComplete(
        trialEndDate: nil,
        productIdentifier: "product1",
        didStartFreeTrial: false,
        product: "productLeft"
      )
    )

    let complete = await waitForEvent(named: "transaction_complete", in: webView)
    #expect(complete?["product_identifier"] as? String == "product1")
    #expect(complete?["product"] as? String == "productLeft")

    withExtendedLifetime(delegate) {}
  }

  @Test
  func purchase_resolvesTheSlotNamedByTheMessage() {
    let (messageHandler, _, delegate) = makeHandler()
    delegate.paywall.products = [
      Product(
        name: "productLeft",
        type: .appStore(AppStoreProduct(id: "annual", billingPlanType: .upFront)),
        id: "annual",
        entitlements: []
      ),
      Product(
        name: "productLeftInstalments",
        type: .appStore(AppStoreProduct(id: "annual", billingPlanType: .monthly)),
        id: "annual",
        entitlements: []
      )
    ]

    messageHandler.handle(
      .purchase(productId: "annual", shouldDismiss: true, product: "productLeftInstalments")
    )
    #expect(delegate.eventDidOccur == .initiatePurchase(
      productId: "annual:MONTHLY",
      shouldDismiss: true
    ))

    messageHandler.handle(.purchase(productId: "annual", shouldDismiss: true, product: "productLeft"))
    #expect(delegate.eventDidOccur == .initiatePurchase(
      productId: "annual:UP_FRONT",
      shouldDismiss: true
    ))
  }

  @Test
  func handleTemplateParams() async {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    messageHandler.handle(.templateParamsAndUserAttributes)

    let didHandleJs = await waitForJsHandling(in: webView)
    #expect(didHandleJs == true)
  }

  @Test
  func onReady() async {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    let didHandleJs = await waitForJsHandling(in: webView)
    #expect(delegate.paywall.paywalljsVersion == "2")
    #expect(didHandleJs == true)
  }

  private func paywallOpenCount(
    in webView: FakeWebView,
    reaching expected: Int,
    keeping delegate: PaywallMessageHandlerDelegateMock
  ) async -> Int {
    let count = {
      self.passedEvents(in: webView).filter { $0["event_name"] as? String == "paywall_open" }.count
    }
    for _ in 0..<250 {
      if count() >= expected {
        break
      }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    try? await Task.sleep(nanoseconds: 200_000_000)
    withExtendedLifetime(delegate) {}
    return count()
  }

  /// Waits until the page's setup has run, which is when it becomes ready.
  private func waitForSetup(of webView: FakeWebView) async {
    for _ in 0..<250 {
      if webView.evaluatedScripts.contains(where: { $0.contains("user-scalable=no") }) {
        return
      }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  /// The `device.interfaceStyle` of every set of templates sent to the page.
  private func templatedInterfaceStyles(in webView: FakeWebView) -> [String] {
    return passedEvents(in: webView).compactMap { event in
      guard
        event["event_name"] as? String == "template_variables",
        let variables = event["variables"] as? [String: Any],
        let device = variables["device"] as? [String: Any]
      else {
        return nil
      }
      return device["interfaceStyle"] as? String
    }
  }

  private func templatedInterfaceStyles(
    in webView: FakeWebView,
    reaching expected: Int,
    keeping delegate: PaywallMessageHandlerDelegateMock
  ) async -> [String] {
    for _ in 0..<250 {
      if templatedInterfaceStyles(in: webView).count >= expected {
        break
      }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    try? await Task.sleep(nanoseconds: 200_000_000)
    withExtendedLifetime(delegate) {}
    return templatedInterfaceStyles(in: webView)
  }

  /// The page is told the paywall's own style, so it matches the native views
  /// around it, and the device's when the paywall has none to give.
  @Test
  func templatesCarryThePaywallsInterfaceStyle() async {
    let (messageHandler, webView, delegate) = makeHandler()

    delegate.templateInterfaceStyle = "PaywallStyle"
    messageHandler.handle(.templateParamsAndUserAttributes)
    #expect(
      await templatedInterfaceStyles(in: webView, reaching: 1, keeping: delegate) == ["PaywallStyle"]
    )

    delegate.templateInterfaceStyle = nil
    messageHandler.handle(.templateParamsAndUserAttributes)
    let styles = await templatedInterfaceStyles(in: webView, reaching: 2, keeping: delegate)
    #expect(styles.count == 2)
    #expect(styles.last != "PaywallStyle")
  }

  /// A paywall whose style changes before it opens sends its page new
  /// templates, so the page opens in the style of the background and status
  /// bar. Only when the style really changed.
  @Test
  func aStyleChangeSendsAReadyPageNewTemplates() async {
    let (messageHandler, webView, delegate) = makeHandler()
    delegate.templateInterfaceStyle = "Light"

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    await waitForSetup(of: webView)
    #expect(templatedInterfaceStyles(in: webView) == ["Light"])

    messageHandler.interfaceStyleDidChange()
    try? await Task.sleep(nanoseconds: 200_000_000)
    #expect(templatedInterfaceStyles(in: webView) == ["Light"])

    delegate.templateInterfaceStyle = "Dark"
    messageHandler.interfaceStyleDidChange()
    messageHandler.interfaceStyleDidChange()
    #expect(
      await templatedInterfaceStyles(in: webView, reaching: 3, keeping: delegate) == ["Light", "Dark"]
    )
  }

  /// An open page takes new templates as the paywall opening again: it goes
  /// back to its first screen and stops reporting page views. So it isn't
  /// sent any until the paywall has closed.
  @Test
  func aStyleChangeIsNotSentToAnOpenPage() async {
    let (messageHandler, webView, delegate) = makeHandler()
    delegate.templateInterfaceStyle = "Light"

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    await waitForSetup(of: webView)
    messageHandler.handle(.paywallOpen)
    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)

    delegate.templateInterfaceStyle = "Dark"
    messageHandler.interfaceStyleDidChange()
    try? await Task.sleep(nanoseconds: 200_000_000)
    #expect(templatedInterfaceStyles(in: webView) == ["Light"])

    messageHandler.handle(.paywallClose)
    messageHandler.interfaceStyleDidChange()
    #expect(
      await templatedInterfaceStyles(in: webView, reaching: 2, keeping: delegate) == ["Light", "Dark"]
    )
  }

  /// A page that loads while the paywall is on screen hasn't been told it's
  /// open yet, so a style that changed while it loaded is sent first.
  @Test
  func aStyleChangeWhileAnOnScreenPageLoadsIsSentBeforeItOpens() async {
    let dependencyContainer = DependencyContainer()
    let variablesFactory = HeldVariablesFactory(base: dependencyContainer)
    let (messageHandler, webView, delegate) = makeHandler(variablesFactory: variablesFactory)
    delegate.templateInterfaceStyle = "Light"

    variablesFactory.isHeld = true
    messageHandler.documentWillLoad()
    messageHandler.handle(.paywallOpen)
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    try? await Task.sleep(nanoseconds: 200_000_000)
    delegate.templateInterfaceStyle = "Dark"
    variablesFactory.isHeld = false

    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)
    #expect(templatedInterfaceStyles(in: webView) == ["Light", "Dark"])
    let names = passedEvents(in: webView).compactMap { $0["event_name"] as? String }
    let lastTemplates = names.lastIndex(of: "template_variables")
    let paywallOpen = names.firstIndex(of: "paywall_open")
    #expect(lastTemplates != nil && paywallOpen != nil)
    if let lastTemplates, let paywallOpen {
      #expect(lastTemplates < paywallOpen)
    }
  }

  /// A page that hasn't loaded has nothing to restyle. It gets the style with
  /// its first templates.
  @Test
  func aStyleChangeIsNotSentToAPageThatHasNotLoaded() async {
    let (messageHandler, webView, delegate) = makeHandler()
    delegate.templateInterfaceStyle = "Dark"

    messageHandler.interfaceStyleDidChange()

    try? await Task.sleep(nanoseconds: 200_000_000)
    withExtendedLifetime(delegate) {}
    #expect(webView.evaluatedScripts.isEmpty)
  }

  /// The style can change while a page's first templates are being built
  /// with the old one. The page is sent new ones as soon as it's ready.
  @Test
  func aStyleChangeWhileThePageLoadsIsSentOnceItIsReady() async {
    let dependencyContainer = DependencyContainer()
    let variablesFactory = HeldVariablesFactory(base: dependencyContainer)
    let (messageHandler, webView, delegate) = makeHandler(variablesFactory: variablesFactory)
    delegate.templateInterfaceStyle = "Light"

    variablesFactory.isHeld = true
    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    try? await Task.sleep(nanoseconds: 200_000_000)
    delegate.templateInterfaceStyle = "Dark"
    messageHandler.interfaceStyleDidChange()
    #expect(templatedInterfaceStyles(in: webView).isEmpty)

    variablesFactory.isHeld = false
    #expect(
      await templatedInterfaceStyles(in: webView, reaching: 2, keeping: delegate) == ["Light", "Dark"]
    )
  }

  @Test
  func paywallOpenIsPassedStraightThroughOnceThePageIsReady() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    await waitForSetup(of: webView)
    #expect(!passedEvents(in: webView).contains { $0["event_name"] as? String == "paywall_open" })
    messageHandler.handle(.paywallOpen)

    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)
  }

  /// A preloaded page is already ready when the paywall appears, so the
  /// template refresh started on appearing could arrive after `paywall_open`
  /// and make the page forget it's open, dropping later page views.
  @Test
  func paywallOpenWaitsForATemplateRefreshThatIsStillBeingBuilt() async {
    let dependencyContainer = DependencyContainer()
    let variablesFactory = HeldVariablesFactory(base: dependencyContainer)
    let (messageHandler, webView, delegate) = makeHandler(variablesFactory: variablesFactory)
    let eventNames = {
      self.passedEvents(in: webView).compactMap { $0["event_name"] as? String }
    }

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    await waitForSetup(of: webView)

    variablesFactory.isHeld = true
    messageHandler.handle(.templateParamsAndUserAttributes)
    messageHandler.handle(.paywallOpen)
    try? await Task.sleep(nanoseconds: 200_000_000)
    #expect(!eventNames().contains("paywall_open"))

    variablesFactory.isHeld = false
    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)
    let names = eventNames()
    let refreshedTemplates = names.indices.filter { names[$0] == "experiment" }.last
    let paywallOpen = names.firstIndex(of: "paywall_open")
    #expect(refreshedTemplates != nil && paywallOpen != nil)
    if let refreshedTemplates, let paywallOpen {
      #expect(names.filter { $0 == "experiment" }.count == 2)
      #expect(refreshedTemplates < paywallOpen)
    }
  }

  /// `paywall_close` waits in the same queue, so it can't overtake an open
  /// that's still waiting for a template refresh.
  @Test
  func paywallCloseIsSentAfterAWaitingOpen() async {
    let dependencyContainer = DependencyContainer()
    let variablesFactory = HeldVariablesFactory(base: dependencyContainer)
    let (messageHandler, webView, delegate) = makeHandler(variablesFactory: variablesFactory)

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    await waitForSetup(of: webView)

    variablesFactory.isHeld = true
    messageHandler.handle(.templateParamsAndUserAttributes)
    messageHandler.handle(.paywallOpen)
    messageHandler.handle(.paywallClose)
    try? await Task.sleep(nanoseconds: 200_000_000)
    #expect(await waitForEvent(named: "paywall_close", in: webView, polls: 1) == nil)

    variablesFactory.isHeld = false
    #expect(await waitForEvent(named: "paywall_close", in: webView) != nil)
    withExtendedLifetime(delegate) {}
    let names = passedEvents(in: webView).compactMap { $0["event_name"] as? String }
    let paywallOpen = names.firstIndex(of: "paywall_open")
    let paywallClose = names.firstIndex(of: "paywall_close")
    #expect(paywallOpen != nil && paywallClose != nil)
    if let paywallOpen, let paywallClose {
      #expect(paywallOpen < paywallClose)
    }
  }

  /// An open waiting for a template refresh is dropped if a new page replaces
  /// the old one meanwhile. The new page is told once it's ready, and only once.
  @Test
  func paywallOpenWaitingForARefreshIsNotSentToAReplacedPage() async {
    let dependencyContainer = DependencyContainer()
    let variablesFactory = HeldVariablesFactory(base: dependencyContainer)
    let (messageHandler, webView, delegate) = makeHandler(variablesFactory: variablesFactory)

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    await waitForSetup(of: webView)

    variablesFactory.isHeld = true
    messageHandler.handle(.templateParamsAndUserAttributes)
    messageHandler.handle(.paywallOpen)
    messageHandler.documentWillLoad()
    variablesFactory.isHeld = false
    try? await Task.sleep(nanoseconds: 300_000_000)
    #expect(await waitForEvent(named: "paywall_open", in: webView, polls: 1) == nil)

    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)
  }

  /// A page reports that it loaded a moment after its templates are in. If
  /// another page has replaced it by then, the report is dropped, or it would
  /// uncover the new page before that one has loaded.
  @Test(arguments: [true, false])
  func webContentLoadIsNotReportedForAReplacedPage(isReplaced: Bool) async {
    let (messageHandler, webView, delegate) = makeHandler()
    var didSendTemplates = false
    webView.afterScriptCompletes = { script in
      // The templates and HTML substitutions go to the page in one script.
      let isTemplates = script.components(separatedBy: "window.paywall.accept64(").count == 3
      if !isTemplates || didSendTemplates {
        return
      }
      didSendTemplates = true
      if isReplaced {
        messageHandler.documentWillLoad()
      }
    }

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    await waitForSetup(of: webView)
    try? await Task.sleep(nanoseconds: 300_000_000)

    #expect(didSendTemplates)
    #expect(delegate.loadingState == (isReplaced ? .loadingURL : .ready))
  }

  @Test
  func paywallOpenWaitsForTheReadyMessage() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.documentWillLoad()
    messageHandler.handle(.paywallOpen)
    #expect(passedEvents(in: webView).isEmpty)

    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)
  }

  @Test
  func paywallOpenIsResentToADocumentReloadedWhileOpen() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    messageHandler.handle(.paywallOpen)
    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)

    messageHandler.documentWillLoad()
    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)

    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    #expect(await paywallOpenCount(in: webView, reaching: 2, keeping: delegate) == 2)
  }

  @Test
  func paywallOpenIsNotSentToADocumentReloadedWhileHidden() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 0)
  }

  @Test
  func paywallOpenIsNotResentAfterThePaywallCloses() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    messageHandler.handle(.paywallOpen)
    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)
    messageHandler.handle(.paywallClose)
    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    #expect(await paywallOpenCount(in: webView, reaching: 2, keeping: delegate) == 1)
  }

  // A page reloaded after iOS killed its web process never ends the old page's checkout watch.
  @Test
  func aNewDocumentEndsTheOldDocumentsTeleportWatch() {
    let (messageHandler, _, delegate) = makeHandler()
    messageHandler.handle(
      .teleportWatchStart(
        TeleportReturnCover.Watch(
          teleportId: "v1:teleport",
          teleportStatusUrl: URL(string: "https://subs.example.com/teleport/status")!,
          checkoutStatusUrl: URL(string: "https://subs.example.com/checkout/status")!,
          publicApiKey: "pk_test"
        )
      )
    )
    #expect(delegate.teleportWatch != nil)

    messageHandler.documentWillLoad()

    #expect(delegate.teleportWatch == nil)
  }

  @Test
  func paywallOpenIsSentOnceWhenTheDocumentDiesBeforeItIsReady() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.documentWillLoad()
    messageHandler.handle(.paywallOpen)
    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    #expect(await paywallOpenCount(in: webView, reaching: 2, keeping: delegate) == 1)
  }

  @Test
  func paywallOpenIsResentToAPageThatReloadedItself() async {
    // As with `location.reload()` or the dev server's live reload, where the
    // SDK doesn't start the load.
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    messageHandler.handle(.paywallOpen)
    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)

    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    #expect(await paywallOpenCount(in: webView, reaching: 2, keeping: delegate) == 2)
  }

  @Test
  func paywallOpenIsSentOnceWhenAPageIsReplacedDuringItsSetup() async {
    let (messageHandler, webView, delegate) = makeHandler()

    // The first page pings, then is replaced before its setup finishes.
    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    messageHandler.documentWillLoad()
    messageHandler.handle(.paywallOpen)
    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    #expect(await paywallOpenCount(in: webView, reaching: 2, keeping: delegate) == 1)
  }

  @Test
  func paywallOpenWaitsForAPageThatReplacedTheOldOne() async {
    // As with a reload after the web content process dies, or the refresh
    // button.
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.documentWillLoad()
    messageHandler.handle(.onReady(paywallJsVersion: "2"))
    await waitForSetup(of: webView)

    webView.webView(webView, didCommit: nil)
    messageHandler.handle(.paywallOpen)
    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 0)

    messageHandler.handle(.onReady(paywallJsVersion: "2"))

    #expect(await paywallOpenCount(in: webView, reaching: 1, keeping: delegate) == 1)
  }

  @Test
  func aReplacingPageTellsTheWebViewDelegateThePageRestarted() {
    let (_, webView, delegate) = makeHandler()
    webView.delegate = delegate

    webView.webView(webView, didCommit: nil)

    #expect(delegate.pageRestartCount == 1)
  }

  @Test
  func close() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    messageHandler.handle(.close)

    #expect(delegate.eventDidOccur == .closed)
  }

  @Test
  func openUrl() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    let url = URL(string: "https://www.google.com")!
    messageHandler.handle(.openUrl(url))

    #expect(delegate.eventDidOccur == .openedURL(url: url))
    #expect(delegate.didPresentSafariInApp == true)
  }

  @Test
  func openUrlInSafari() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    let url = URL(string: "https://www.google.com")!
    messageHandler.handle(.openUrlInSafari(url))

    #expect(delegate.eventDidOccur == .openedUrlInSafari(url))
    #expect(delegate.didPresentSafariExternal == true)
  }

  @Test
  func openUrlInSafari_forcesSafariWhenAsked() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    let url = URL(string: "https://example.com/sw-teleport/abc")!
    messageHandler.handle(.openUrlInSafari(url, drawsWaitingScreen: true))

    #expect(delegate.didPresentSafariExternal == true)
    #expect(delegate.didDrawWaitingScreen == true)
  }

  @Test(arguments: [true, false])
  func openUrlInSafari_tracksTeleportOpenOnlyForTeleports(isTeleport: Bool) async {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    var tracked: [Trackable] = []
    messageHandler.trackEvent = { tracked.append($0) }

    let url = URL(string: "https://example.com/sw-teleport/abc?token=secret#ref=primary")!
    messageHandler.handle(.openUrlInSafari(url, isTeleport: isTeleport))

    for _ in 0..<15 where tracked.isEmpty {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }

    #expect(delegate.didPresentSafariExternal == true)
    #expect(delegate.didOpenAsTeleport == isTeleport)
    guard isTeleport else {
      #expect(tracked.isEmpty)
      return
    }
    #expect(tracked.count == 1)
    let event = tracked.first as? InternalSuperwallEvent.TeleportOpen
    #expect(event?.superwallEvent.description == "teleport_open")
    #expect(event?.paywallInfo.databaseId == delegate.info.databaseId)
    let params = await event?.getSuperwallParameters()
    #expect(params?["url"] == nil)
    #expect(params?["paywall_id"] as? String == delegate.info.databaseId)
  }

  @Test
  func openDeepLink_regularDeepLink_shouldDismiss() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    let url = URL(string: "exampleapp://foo")!
    messageHandler.handle(.openDeepLink(url: url))

    #expect(delegate.didOpenDeepLink == true)
    #expect(delegate.deepLinkShouldDismiss == true)
  }

  @Test
  func openDeepLink_superwallDeepLink_withoutRedemption_shouldDismiss() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    let url = URL(string: "https://example.superwall.app/app-link/myapp/home")!
    messageHandler.handle(.openDeepLink(url: url))

    #expect(delegate.didOpenDeepLink == true)
    #expect(delegate.deepLinkShouldDismiss == true)
  }

  @Test
  func openDeepLink_redemptionLink_shouldNotDismiss() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    let url = URL(string: "exampleapp://superwall/redeem?code=redemption_12345")!
    messageHandler.handle(.openDeepLink(url: url))

    #expect(delegate.didOpenDeepLink == true)
    #expect(delegate.deepLinkShouldDismiss == false)
  }

  @Test
  func restore() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    messageHandler.handle(.restore)

    #expect(delegate.eventDidOccur == .initiateRestore)
  }

  @Test
  func purchaseProduct() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    let productId = "abc"
    messageHandler.handle(.purchase(productId: productId, shouldDismiss: true))

    #expect(delegate.eventDidOccur == .initiatePurchase(
      productId: productId,
      shouldDismiss: true
    ))
  }

  @Test
  func custom() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    let string = "abc"
    messageHandler.handle(.custom(data: string))

    #expect(delegate.eventDidOccur == .custom(string: string))
  }

  @Test
  func userAttributesUpdated() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    let attributes = JSON(["name": "John", "age": 30])
    messageHandler.handle(.userAttributesUpdated(attributes: attributes))

    #expect(delegate.eventDidOccur == .userAttributesUpdated(attributes: attributes))
  }

  @Test
  func requestPermission() async {
    let dependencyContainer = DependencyContainer()
    let fakePermissions = FakePermissionHandler()
    fakePermissions.permissionToReturn = .granted

    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: fakePermissions,
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate
    let permissionType = PermissionType.notification
    let requestId = "test-request-123"

    messageHandler.handle(.requestPermission(permissionType: permissionType, requestId: requestId))

    let didHandleJs = await waitForJsHandling(in: webView)

    #expect(fakePermissions.requestedPermissions == [.notification])
    #expect(didHandleJs == true) // Should have sent permission_result back
  }

  @Test
  func requestPermission_denied() async {
    let dependencyContainer = DependencyContainer()
    let fakePermissions = FakePermissionHandler()
    fakePermissions.permissionToReturn = .denied

    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: fakePermissions,
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    messageHandler.handle(.requestPermission(permissionType: .notification, requestId: "test-456"))

    let didHandleJs = await waitForJsHandling(in: webView)

    #expect(fakePermissions.requestedPermissions == [.notification])
    #expect(didHandleJs == true) // Should have sent permission_result back
  }

  // MARK: - Purchase Message Decoding Tests

  @Test
  func decodePurchase_noShouldDismiss_defaultsToTrue() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "eventName": "purchase",
            "productIdentifier": "com.test.product"
          }
        ]
      }
    }
    """
    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .purchase(
      productId: "com.test.product",
      shouldDismiss: true
    ))
  }

  @Test
  func decodePurchase_shouldDismissFalse() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "eventName": "purchase",
            "productIdentifier": "com.test.product",
            "should_dismiss": false
          }
        ]
      }
    }
    """
    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .purchase(
      productId: "com.test.product",
      shouldDismiss: false
    ))
  }

  @Test
  func decodePurchase_shouldDismissTrue() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "eventName": "purchase",
            "productIdentifier": "com.test.product",
            "should_dismiss": true
          }
        ]
      }
    }
    """
    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .purchase(
      productId: "com.test.product",
      shouldDismiss: true
    ))
  }

  // MARK: - Open URL External Decoding Tests

  @Test(arguments: [
    (nil, false),
    (false, false),
    (true, true),
  ] as [(Bool?, Bool)])
  func decodeOpenUrlExternal_waitingScreen(waitingScreen: Bool?, draws: Bool) throws {
    let field = waitingScreen.map { ", \"waiting_screen\": \($0)" } ?? ""
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "eventName": "open_url_external",
            "url": "https://example.com/sw-teleport/abc"\(field)
          }
        ]
      }
    }
    """
    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)

    #expect(wrapped.payload.messages.first == .openUrlInSafari(
      URL(string: "https://example.com/sw-teleport/abc")!,
      drawsWaitingScreen: draws
    ))
  }

  @Test(arguments: [
    (nil, false),
    (false, false),
    (true, true),
  ] as [(Bool?, Bool)])
  func decodeOpenUrlExternal_teleport(teleport: Bool?, isTeleport: Bool) throws {
    let field = teleport.map { ", \"teleport\": \($0)" } ?? ""
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "eventName": "open_url_external",
            "url": "https://example.com/sw-teleport/abc",
            "waiting_screen": true\(field)
          }
        ]
      }
    }
    """
    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)

    #expect(wrapped.payload.messages.first == .openUrlInSafari(
      URL(string: "https://example.com/sw-teleport/abc")!,
      drawsWaitingScreen: true,
      isTeleport: isTeleport
    ))
  }

  @Test
  func decodeTeleportWatch() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "eventName": "teleport_watch_start",
            "teleport_id": "v1:teleport",
            "teleport_status_url": "https://subs.example.com/teleport/status",
            "checkout_status_url": "https://subs.example.com/checkout/status",
            "public_api_key": "pk_test"
          },
          { "eventName": "teleport_watch_end" }
        ]
      }
    }
    """
    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)

    #expect(wrapped.payload.messages == [
      .teleportWatchStart(
        TeleportReturnCover.Watch(
          teleportId: "v1:teleport",
          teleportStatusUrl: URL(string: "https://subs.example.com/teleport/status")!,
          checkoutStatusUrl: URL(string: "https://subs.example.com/checkout/status")!,
          publicApiKey: "pk_test"
        )
      ),
      .teleportWatchEnd,
    ])
  }

  @Test
  func decodeTeleportWatch_withoutACheckout() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "eventName": "teleport_watch_start",
            "teleport_id": "v1:teleport",
            "teleport_status_url": "https://subs.example.com/teleport/status",
            "public_api_key": "pk_test"
          }
        ]
      }
    }
    """
    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)

    #expect(wrapped.payload.messages == [
      .teleportWatchStart(
        TeleportReturnCover.Watch(
          teleportId: "v1:teleport",
          teleportStatusUrl: URL(string: "https://subs.example.com/teleport/status")!,
          checkoutStatusUrl: nil,
          publicApiKey: "pk_test"
        )
      ),
    ])
  }

  // MARK: - Haptic Feedback Message Decoding Tests

  @Test
  func decodeHapticFeedback_medium() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "event_name": "haptic_feedback",
            "haptic_type": "medium"
          }
        ]
      }
    }
    """
    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .hapticFeedback(hapticType: "medium"))
  }

  @Test
  func decodeHapticFeedback_allTypes() throws {
    let hapticTypes = ["light", "medium", "heavy", "success", "warning", "error", "selection"]

    for hapticType in hapticTypes {
      let json = """
      {
        "version": 1,
        "payload": {
          "events": [
            {
              "event_name": "haptic_feedback",
              "haptic_type": "\(hapticType)"
            }
          ]
        }
      }
      """
      let data = json.data(using: .utf8)!
      let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
      let message = wrapped.payload.messages.first

      #expect(message == .hapticFeedback(hapticType: hapticType))
    }
  }

  @Test
  func handleHapticFeedback() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    // This should not crash and should not trigger any delegate events
    messageHandler.handle(.hapticFeedback(hapticType: "medium"))

    // Haptic feedback doesn't trigger delegate events, so we just verify it doesn't crash
    #expect(delegate.eventDidOccur == nil)
  }

  @Test
  func decodeStripeCheckoutStart() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "event_name": "stripe_checkout_start",
            "checkout_context_id": "ctx_123",
            "product_identifier": "prod_123"
          }
        ]
      }
    }
    """

    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .stripeCheckoutStart(checkoutContextId: "ctx_123", productId: "prod_123"))
  }

  @Test
  func decodeStripeCheckoutComplete() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "event_name": "stripe_checkout_complete",
            "sw_checkout_id": "sw_123",
            "checkout_context_id": "ctx_123",
            "product_identifier": "prod_123"
          }
        ]
      }
    }
    """

    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .stripeCheckoutComplete(
      checkoutContextId: "ctx_123",
      productId: "prod_123",
      shouldDismiss: nil
    ))
  }

  @Test(arguments: [true, false])
  func decodeStripeCheckoutComplete_withShouldDismiss(shouldDismiss: Bool) throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "event_name": "stripe_checkout_complete",
            "checkout_context_id": "ctx_123",
            "product_identifier": "prod_123",
            "should_dismiss": \(shouldDismiss)
          }
        ]
      }
    }
    """

    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)

    #expect(wrapped.payload.messages.first == .stripeCheckoutComplete(
      checkoutContextId: "ctx_123",
      productId: "prod_123",
      shouldDismiss: shouldDismiss
    ))
  }

  @Test
  func decodeStripeCheckoutFail() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "event_name": "stripe_checkout_fail",
            "checkout_context_id": "ctx_123",
            "product_identifier": "prod_123"
          }
        ]
      }
    }
    """

    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .stripeCheckoutFail(checkoutContextId: "ctx_123", productId: "prod_123"))
  }

  @Test
  func decodeStripeCheckoutSubmit() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "event_name": "stripe_checkout_submit",
            "checkout_context_id": "ctx_123",
            "product_identifier": "prod_123"
          }
        ]
      }
    }
    """

    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .stripeCheckoutSubmit(checkoutContextId: "ctx_123", productId: "prod_123"))
  }

  @Test
  func decodeStripeCheckoutAbandon() throws {
    let json = """
    {
      "version": 1,
      "payload": {
        "events": [
          {
            "event_name": "stripe_checkout_abandon",
            "checkout_context_id": "ctx_123",
            "product_identifier": "prod_123"
          }
        ]
      }
    }
    """

    let data = json.data(using: .utf8)!
    let wrapped = try JSONDecoder.fromSnakeCase.decode(WrappedPaywallMessages.self, from: data)
    let message = wrapped.payload.messages.first

    #expect(message == .stripeCheckoutAbandon(checkoutContextId: "ctx_123", productId: "prod_123"))
  }

  @Test
  func handleStripeCheckoutComplete_forwardsToDelegate() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    messageHandler.handle(
      .stripeCheckoutComplete(
        checkoutContextId: "ctx_123",
        productId: "prod_123",
        shouldDismiss: false
      )
    )

    #expect(delegate.stripeCheckoutComplete?.checkoutContextId == "ctx_123")
    #expect(delegate.stripeCheckoutComplete?.productId == "prod_123")
    #expect(delegate.stripeCheckoutCompleteShouldDismiss == false)
  }

  @Test
  func handleStripeCheckoutAbandon_forwardsToDelegate() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    messageHandler.handle(.stripeCheckoutAbandon(checkoutContextId: "ctx_123", productId: "prod_123"))

    #expect(delegate.stripeCheckoutAbandon?.checkoutContextId == "ctx_123")
    #expect(delegate.stripeCheckoutAbandon?.productId == "prod_123")
  }

  @Test
  func handleStripeCheckoutFail_isNoOp() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    messageHandler.handle(.stripeCheckoutFail(checkoutContextId: "ctx_123", productId: "prod_123"))

    #expect(delegate.stripeCheckoutSubmit == nil)
    #expect(delegate.stripeCheckoutComplete == nil)
    #expect(delegate.stripeCheckoutAbandon == nil)
    #expect(delegate.eventDidOccur == nil)
  }

  @Test
  func handleStripeCheckoutStart_forwardsToDelegate() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    messageHandler.handle(.stripeCheckoutStart(checkoutContextId: "ctx_123", productId: "prod_123"))

    #expect(delegate.startedCheckouts == ["ctx_123"])
  }

  @Test
  func handleStripeCheckoutSubmit_forwardsToDelegate() {
    let dependencyContainer = DependencyContainer()
    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = FakeWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let delegate = PaywallMessageHandlerDelegateMock(
      paywallInfo: .stub(),
      webView: webView
    )
    messageHandler.delegate = delegate

    messageHandler.handle(.stripeCheckoutSubmit(checkoutContextId: "ctx_123", productId: "prod_123"))

    #expect(delegate.stripeCheckoutSubmit?.checkoutContextId == "ctx_123")
    #expect(delegate.stripeCheckoutSubmit?.productId == "prod_123")
  }

  // MARK: - Lenient decoding

  private func decode(_ body: String) throws -> [PaywallMessage] {
    let wrapped = try JSONDecoder.fromSnakeCase.decode(
      WrappedPaywallMessages.self,
      from: Data(body.utf8)
    )
    return wrapped.payload.messages
  }

  @Test
  func decodeBatch_skipsMessagesThatCantBeDecoded() throws {
    let messages = try decode("""
      {"version":1,"payload":{"events":[
        {"event_name":"restore"},
        {"event_name":"unknown_x"},
        "junk",
        {"event_name":"open_url"},
        {"event_name":"close"}
      ]}}
      """)

    #expect(messages == [.restore, .close])
  }

  @Test
  func decodeBatch_withoutVersion_isVersionOne() throws {
    let wrapped = try JSONDecoder.fromSnakeCase.decode(
      WrappedPaywallMessages.self,
      from: Data(#"{"payload":{"events":[{"event_name":"close"}]}}"#.utf8)
    )

    #expect(wrapped.version == 1)
    #expect(wrapped.payload.messages == [.close])
  }

  @Test
  func decodePurchase_withOnlyTheReferenceName() throws {
    let messages = try decode("""
      {"version":1,"payload":{"events":[
        {"event_name":"purchase","product":"primary","should_dismiss":false},
        {"event_name":"purchase","should_dismiss":true}
      ]}}
      """)

    #expect(messages == [.purchase(productId: nil, shouldDismiss: false, product: "primary")])
  }

  @Test
  func decodePurchase_withAnEmptyProductId_usesTheReferenceName() throws {
    let messages = try decode("""
      {"version":1,"payload":{"events":[
        {"event_name":"purchase","product_identifier":"","product":"primary"},
        {"event_name":"purchase","product_identifier":"  ","product":"secondary"}
      ]}}
      """)

    #expect(messages == [
      .purchase(productId: nil, shouldDismiss: true, product: "primary"),
      .purchase(productId: nil, shouldDismiss: true, product: "secondary")
    ])
  }

  @Test
  func purchase_withoutProductId_resolvesItFromTheReferenceName() {
    let (messageHandler, _, delegate) = makeHandler()
    delegate.paywall.products = [
      Product(
        name: "primary",
        type: .appStore(AppStoreProduct(id: "com.app.annual")),
        id: "com.app.annual",
        entitlements: []
      )
    ]

    messageHandler.handle(.purchase(productId: nil, shouldDismiss: true, product: "secondary"))
    #expect(delegate.eventDidOccur == nil)

    messageHandler.handle(.purchase(productId: nil, shouldDismiss: true, product: "primary"))
    #expect(delegate.eventDidOccur == .initiatePurchase(
      productId: "com.app.annual",
      shouldDismiss: true
    ))
  }

  @Test
  func decodeRequestPermission_unknownTypeIsKept() throws {
    let messages = try decode("""
      {"version":1,"payload":{"events":[
        {"event_name":"request_permission","permission_type":"teleportation","request_id":"r1"},
        {"event_name":"request_permission","permission_type":"read_video","request_id":"r2"}
      ]}}
      """)

    #expect(messages == [
      .requestUnsupportedPermission(permissionType: "teleportation", requestId: "r1"),
      .requestPermission(permissionType: .readVideo, requestId: "r2")
    ])
  }

  @Test
  func requestUnsupportedPermission_repliesUnsupported() async {
    let (messageHandler, webView, delegate) = makeHandler()

    messageHandler.handle(
      .requestUnsupportedPermission(permissionType: "teleportation", requestId: "r1")
    )

    let result = await waitForEvent(named: "permission_result", in: webView)
    #expect(result?["permission_type"] as? String == "teleportation")
    #expect(result?["request_id"] as? String == "r1")
    #expect(result?["status"] as? String == "unsupported")
    withExtendedLifetime(delegate) {}
  }
}
