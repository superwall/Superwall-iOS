//
//  File.swift
//
//
//  Created by brian on 7/21/21.
//
// swiftlint:disable file_length type_body_length function_body_length

#if canImport(WebKit)
import Combine
#if !os(macOS)
import SafariServices
#endif
import StoreKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import WebKit

@objc(SWKPaywallViewController)
public class PaywallViewController: PlatformViewController, LoadingDelegate {
  // MARK: - Public Properties
  /// A publisher that emits ``PaywallState`` objects, which tell you the state of the presented paywall.
  public var statePublisher: AnyPublisher<PaywallState, Never>? {
    guard let claimId = store.read({ $0.currentClaim?.id }) else {
      return nil
    }
    return statePublishers[claimId]?.eraseToAnyPublisher()
  }

  /// Defines whether the presentation should animate based on the presentation style.
  @objc public var presentationIsAnimated: Bool {
    return presentationStyle != .fullscreenNoAnimation
  }

  // MARK: - Internal Properties
  #if !os(macOS)
  override public var preferredStatusBarStyle: UIStatusBarStyle {
    return PaywallInterfaceStyle.statusBarStyle(over: view.backgroundColor)
  }

  #if !os(visionOS)
  /// A paywall hides the status bar when the screen it covers does, so it doesn't bring it
  /// back in an app that hides it, such as a game. When it's presented from a sheet that
  /// leaves the status bar alone, that's the screen under the sheet.
  ///
  /// That screen may ask the paywall in turn, as a view controller that goes by whatever it
  /// presents does. The paywall then answers for itself, so the two don't ask each other forever.
  override public var prefersStatusBarHidden: Bool {
    guard
      !isAskingAboutStatusBar,
      let presentingViewController = presentingViewController
    else {
      return super.prefersStatusBarHidden
    }
    isAskingAboutStatusBar = true
    defer { isAskingAboutStatusBar = false }
    return presentingViewController.statusBarDecidingAncestor.hidesStatusBar
  }

  /// Whether the paywall is asking the screen it covers if the status bar is hidden.
  private var isAskingAboutStatusBar = false
  #endif

  /// A paywall allows the orientations of the screen it covers, so it can't rotate the app
  /// into one the app doesn't allow. When it's presented from a sheet, that's the screen
  /// under the sheet.
  ///
  /// That screen may ask the paywall in turn, as a view controller that goes by whatever it
  /// presents does. The paywall then answers for itself, so the two don't ask each other forever.
  override public var supportedInterfaceOrientations: UIInterfaceOrientationMask {
    guard
      !isAskingAboutOrientations,
      let presentingViewController = presentingViewController
    else {
      return super.supportedInterfaceOrientations
    }
    isAskingAboutOrientations = true
    defer { isAskingAboutOrientations = false }
    return presentingViewController.orientationDecidingAncestor.supportedInterfaceOrientations
  }

  /// Whether the paywall is asking the screen it covers which orientations it allows.
  private var isAskingAboutOrientations = false
  #endif
  /// Holds the view controller's state. Change it only by dispatching a
  /// ``PaywallViewAction``: the view controller is its context.
  let store: PaywallViewStore

  /// The paywall to feed into the view controller.
  var paywall: Paywall {
    store.read { $0.paywall }
  }

  /// The request associated with the presentation of the paywall.
  var request: PresentationRequest? {
    store.read { $0.request }
  }

  /// The publishers of the claims in use, by claim. They're handed to
  /// callers, so they live here rather than in the state.
  var statePublishers: [UUID: PassthroughSubject<PaywallState, Never>] = [:]

  /// What runs once each presentation's dismissal has finished.
  var dismissCompletions: [UUID: () -> Void] = [:]

  /// Publishes loading state writes on the main thread, in order.
  private var loadingStateDelivery: OrderedDelivery<(old: PaywallLoadingState, new: PaywallLoadingState)>?

  /// Runs the dismissals' async steps one at a time, so a dismissal's page
  /// state is saved and reported before the next one's.
  private let dismissalCoordinator = SerialTaskCoordinator()

  /// The cache key for the view controller.
  var cacheKey: String

  #if os(macOS)
  /// Whether the paywall is closing: the SDK is dismissing it, or it's animating out of an
  /// overlay. A sheet closed any other way goes in one step, before `dismiss` returns, so
  /// it's never seen closing.
  var isClosing: Bool {
    store.read { $0.isClosing }
  }

  /// An overlay started animating out.
  func overlayCloseDidStart() {
    dispatch(.event(.macCloseStarted))
  }
  #else
  /// Whether the paywall is closing: it, or a view controller it's in such as a navigation
  /// controller or SwiftUI's sheet, is being dismissed or removed from its parent. UIKit
  /// clears this when the buyer lets go of a sheet they started swiping away.
  var isClosing: Bool {
    var viewController: UIViewController? = self
    while let current = viewController {
      if current.isBeingDismissed || current.isMovingFromParent {
        return true
      }
      viewController = current.parent
    }
    return false
  }
  #endif

  /// Determines whether the paywall is presented or not.
  var isActive: Bool {
    return isPresented || isBeingPresented
  }

  /// The webview that the paywall is displayed in.
  let webView: SWWebView

  /// The paywall info
  @objc public var info: PaywallInfo {
    let state = store.state
    return state.paywall.getInfo(
      fromPlacement: state.request?.presentationInfo.placementData
    )
  }

  /// A published property that indicates the loading state of the paywall.
  ///
  /// This is a published value
  ///
  /// It mirrors the store, and is set on the main thread once the store is
  /// unlocked, in the order the changes were made. While a change is being
  /// published it can lag the store, so the SDK reads
  /// the store's loading state to make decisions, and changes it with
  /// ``updateLoading(_:)``.
  @Published public private(set) var loadingState: PaywallLoadingState = .unknown

  var delegate: PaywallViewControllerDelegateAdapter? {
    didSet {
      syncCustomCallbackRegistration()
    }
  }

  typealias Factory = TriggerFactory
    & RestoreAccessFactory
    & AppIdFactory

  // MARK: - Private Properties
  private weak var eventDelegate: PaywallViewControllerEventDelegate?

  /// Defines whether the view controller is being presented or not.
  var isPresented: Bool {
    store.read { $0.isPresented }
  }

  /// Whether the paywall is on screen, on its way there or on its way off.
  var isInPresentation: Bool {
    store.read { $0.isInPresentation }
  }

  /// A timer that shows the refresh buttons/modal when it fires.
  private var showRefreshTimer: Timer?

  /// Whether Safari or the checkout sheet is open in app.
  var isBrowserOpen: Bool {
    store.read { $0.isBrowserOpen }
  }

  var isBrowserOnScreen: Bool {
    #if os(macOS)
      return presentedViewControllers?.contains { $0 is CheckoutWebViewController } == true
    #elseif os(visionOS)
      return presentedViewController is SFSafariViewController
    #else
      return presentedViewController is SFSafariViewController
        || presentedViewController is CheckoutWebViewController
    #endif
  }

  var isLeavingScreen: Bool {
    #if os(macOS)
      return false
    #else
      // An embedded paywall isn't itself the one being dismissed.
      return sequence(first: self as UIViewController) { $0.parent }
        .contains { $0.isBeingDismissed }
    #endif
  }

  /// Work item for tracking transaction abandon, can be cancelled if redeem succeeds.
  private var transactionAbandonWorkItem: DispatchWorkItem?

  /// A custom store checkout this paywall runs moved on a step. One that
  /// leaves the checkout sheet open has ended, so the buyer closing the
  /// sheet later abandons nothing.
  func customStoreCheckoutAdvanced(productId: String?, closesBrowser: Bool) {
    dispatch(.event(.customStoreCheckoutAdvanced(productId: productId, closesBrowser: closesBrowser)))
  }

  /// The custom store checkout ended, and the page already knows.
  func customStoreCheckoutFinished() {
    dispatch(.event(.customStoreCheckoutFinished))
  }

  /// What the user sees of a teleport's waiting screen while leaving and coming back.
  private var existingTeleportReturnCover: TeleportReturnCover?

  /// Ensures Stripe checkout callbacks are forwarded to WebEntitlementRedeemer in order.
  private let stripeCheckoutCoordinator = SerialTaskCoordinator()

  /// Runs the steps of a custom store checkout one at a time, in the order the
  /// paywall sent them.
  private let customStoreCheckoutCoordinator = SerialTaskCoordinator()

  /// Manages intro offer eligibility tokens for SK2 purchases on iOS 18.2+
  let introOfferTokenManager: IntroOfferTokenManager

  #if !os(visionOS)
    /// Reference to the current checkout webview controller
    private weak var currentCheckoutVC: CheckoutWebViewController?
  #endif

  /// The presentation style for the paywall.
  private var presentationStyle: PaywallPresentationStyle {
    store.read { $0.presentationStyle }
  }

  /// Constraints for popup content sizing
  private var popupWidthConstraint: NSLayoutConstraint?
  private var popupHeightConstraint: NSLayoutConstraint?
  var popupContainerView: PlatformView?

  /// Whether a popup is animating out after a tap on its background.
  var isCustomBackgroundDismissal: Bool {
    store.read { $0.isPopupBackgroundDismissing }
  }

  /// Whether the paywall's native views use the dark style: the one set with
  /// ``Superwall/setInterfaceStyle(to:)``, otherwise the paywall's own.
  var usesDarkInterfaceStyle: Bool {
    #if os(macOS)
      let appearance = isViewLoaded
        ? view.effectiveAppearance
        : PlatformApplication.sharedApplication?.effectiveAppearance
      let traitsAreDark = PaywallInterfaceStyle.isDark(appearance)
    #else
      let traitsAreDark = traitCollection.userInterfaceStyle == .dark
    #endif
    return PaywallInterfaceStyle.isDark(
      override: deviceHelper.interfaceStyleOverride,
      traitsAreDark: traitsAreDark
    )
  }

  /// What the app had set on the paywall before the SDK forced a style on it.
  /// `nil` while the SDK isn't forcing one.
  private var appInterfaceStyle: PaywallInterfaceStyle.AppStyle?

  /// The background color of the paywall for its interface style.
  var backgroundColor: PlatformColor {
    #if os(visionOS)
      return paywall.backgroundColor
    #else
      return PaywallInterfaceStyle.backgroundColor(
        light: paywall.backgroundColor,
        dark: paywall.darkBackgroundColor,
        isDark: usesDarkInterfaceStyle
      )
    #endif
  }

  /// A loading spinner that appears when making a purchase.
  private var loadingViewController: LoadingViewController?

  /// A shimmer view that appears when loading the webpage.
  private(set) var shimmerView: ShimmerView?

  /// A button that refreshes the paywall presentation.
  private lazy var refreshPaywallButton: PlatformButton = {
    ButtonFactory.make(
      imageNamed: "SuperwallKit_reload_paywall",
      target: self,
      action: #selector(reloadButtonTapped)
    )
  }()

  /// A button that exits the paywall.
  private lazy var exitButton: PlatformButton = {
    ButtonFactory.make(
      imageNamed: "SuperwallKit_exit_paywall",
      target: self,
      action: #selector(forceClose)
    )
  }()

  #if !os(macOS)
  /// The push presentation animation transition delegate.
  private let transitionDelegate = PushTransitionDelegate()
  /// The popup presentation animation transition delegate.
  private let popupTransitionDelegate = PopupTransitionDelegate()
  #endif

  /// Defines whether the refresh alert view controller has been created.
  private var hasRefreshAlertController = false

  /// Cancellable observer.
  private var resignActiveObserver: AnyCancellable?

  #if !os(macOS)
  private var drawerDeviceCornerRadius: CGFloat?
  private var drawerCornerMaskLayer: CAShapeLayer?
  #endif

  #if os(macOS)
  /// Whether the paywall went off screen with its window, which was minimised
  /// or hidden with the app, and hasn't come back yet.
  var isHiddenWithWindow: Bool {
    store.read { $0.isHiddenWithWindow }
  }

  /// The window the paywall was in when it was hidden.
  private weak var windowHiddenWith: NSWindow?

  /// Watch for the hidden window coming back, while the paywall is hidden.
  private var unhideObservers: [NSObjectProtocol] = []

  /// Callers waiting in ``dismiss(animated:)`` for AppKit to finish.
  private var dismissalContinuations: [CheckedContinuation<Void, Never>] = []

  /// The dimmed backdrop behind a popup, which closes it when clicked.
  private var popupBackgroundView: NSView?
  #endif

  private struct PopupDimensions {
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
  }

  private unowned let factory: Factory
  private unowned let storage: Storage
  private unowned let deviceHelper: DeviceHelper
  private unowned let webEntitlementRedeemer: WebEntitlementRedeemer
  private unowned let customCallbackRegistry: CustomCallbackRegistry
  private weak var cache: PaywallViewControllerCache?
  private weak var paywallArchiveManager: PaywallArchiveManager?

  // MARK: - View Lifecycle

  init(
    paywall: Paywall,
    eventDelegate: PaywallViewControllerEventDelegate? = nil,
    delegate: PaywallViewControllerDelegateAdapter? = nil,
    deviceHelper: DeviceHelper,
    factory: Factory,
    storage: Storage,
    network: Network,
    webView: SWWebView,
    webEntitlementRedeemer: WebEntitlementRedeemer,
    cache: PaywallViewControllerCache?,
    paywallArchiveManager: PaywallArchiveManager?,
    customCallbackRegistry: CustomCallbackRegistry
  ) {
    self.cache = cache
    self.paywallArchiveManager = paywallArchiveManager
    self.cacheKey = PaywallCacheLogic.key(
      identifier: paywall.identifier,
      locale: deviceHelper.localeIdentifier
    )
    self.deviceHelper = deviceHelper
    self.eventDelegate = eventDelegate
    self.delegate = delegate
    self.factory = factory
    self.storage = storage
    self.store = PaywallViewStore(initial: PaywallViewState(paywall: paywall))
    self.webView = webView
    self.introOfferTokenManager = IntroOfferTokenManager(network: network)
    self.webEntitlementRedeemer = webEntitlementRedeemer
    self.customCallbackRegistry = customCallbackRegistry

    super.init(nibName: nil, bundle: nil)
    // Nested, so an app that changes the loading state from its
    // `loadingStateDidChange` reads the new value once its call returns.
    loadingStateDelivery = OrderedDelivery(deliversNestedValues: true) { [weak self] change in
      self?.loadingStateWasWritten(change.new, from: change.old)
    }
    publishLoadingStateWrites()
    syncCustomCallbackRegistration()
  }

  @discardableResult
  func dispatch(_ action: PaywallViewAction) -> PaywallViewAction.Outcome {
    store.dispatch(action, in: self)
  }

  private func loadingStateWasWritten(
    _ loadingState: PaywallLoadingState,
    from oldValue: PaywallLoadingState
  ) {
    self.loadingState = loadingState
    if loadingState == oldValue {
      return
    }
    loadingStateDidChange(to: loadingState, from: oldValue)
    // The value now, which a write nested in the call above has changed.
    delegate?.loadingStateDidChange(
      paywall: self,
      loadingState: self.loadingState
    )
  }

  /// Changes the loading state.
  func updateLoading(_ change: PaywallLoadingChange) {
    dispatch(.event(.loading(change)))
  }

  /// The SDK fetched a new version of the paywall for this view controller.
  func replacePaywall(with paywall: Paywall) {
    dispatch(.event(.paywallReplaced(paywall)))
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Registers or unregisters the delegate's custom callback handler with
  /// ``CustomCallbackRegistry`` so the paywall webview can invoke it.
  ///
  /// `register()` manages registration around its own present/dismiss lifecycle, so this
  /// path is the one that wires up handlers supplied via
  /// ``Superwall/getPaywall(forPlacement:params:paywallOverrides:delegate:onCustomCallback:)``.
  private var hasRegisteredCallback = false

  private func syncCustomCallbackRegistration() {
    if let handler = delegate?.onCustomCallback {
      customCallbackRegistry.register(
        paywallIdentifier: paywall.identifier,
        handler: handler
      )
      hasRegisteredCallback = true
    } else if hasRegisteredCallback {
      customCallbackRegistry.unregister(paywallIdentifier: paywall.identifier)
      hasRegisteredCallback = false
    }
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    forceInterfaceStyleOverride()
    configureUI()
    loadWebView()
    introOfferTokenManager.startObservingAppLifecycle()
  }

  deinit {
    introOfferTokenManager.stopObservingAppLifecycle()
    if hasRegisteredCallback {
      customCallbackRegistry.unregister(paywallIdentifier: paywall.identifier)
    }
    #if os(macOS)
    // An app can release a paywall while it's hidden with its window.
    unhideObservers.forEach(NotificationCenter.default.removeObserver)
    #endif
  }

  // MARK: - Interface Style

  /// Forces the style set with ``Superwall/setInterfaceStyle(to:)`` on the
  /// paywall, so the page's `prefers-color-scheme` and the native buttons agree
  /// with it. Without one, the paywall keeps the style the app gave it, or
  /// inherits the app's.
  private func forceInterfaceStyleOverride() {
    guard let override = deviceHelper.interfaceStyleOverride else {
      restoreAppInterfaceStyle()
      return
    }
    #if os(macOS)
      if appInterfaceStyle == nil {
        appInterfaceStyle = PaywallInterfaceStyle.AppStyle(appearance: view.appearance)
      }
      let appearance = PaywallInterfaceStyle.appearance(for: override)
      // Setting an equal appearance still reports a change, which would call
      // back in here.
      if view.appearance?.name != appearance?.name {
        view.appearance = appearance
      }
    #else
      if appInterfaceStyle == nil {
        appInterfaceStyle = PaywallInterfaceStyle.AppStyle(style: overrideUserInterfaceStyle)
      }
      let style = PaywallInterfaceStyle.userInterfaceStyle(for: override)
      if overrideUserInterfaceStyle != style {
        overrideUserInterfaceStyle = style
      }
    #endif
  }

  /// Puts back the style the app had on the paywall before the SDK forced one.
  /// A style the app sets while nothing is forced is left alone.
  private func restoreAppInterfaceStyle() {
    guard let appInterfaceStyle = appInterfaceStyle else {
      return
    }
    self.appInterfaceStyle = nil
    #if os(macOS)
      if view.appearance?.name != appInterfaceStyle.appearance?.name {
        view.appearance = appInterfaceStyle.appearance
      }
    #else
      if overrideUserInterfaceStyle != appInterfaceStyle.style {
        overrideUserInterfaceStyle = appInterfaceStyle.style
      }
    #endif
  }

  /// Applies the paywall's interface style to its native views: the
  /// background, the buttons' tint, the loading placeholder and the status bar. Runs when the style
  /// changes, whether the app set it, the system changed or the paywall moved
  /// to a window with another style.
  func applyInterfaceStyle() {
    guard isViewLoaded else {
      return
    }
    forceInterfaceStyleOverride()
    switch presentationStyle {
    case .popup:
      // A popup's view stays clear behind its card.
      break
    default:
      view.backgroundColor = backgroundColor
    }
    tintButtons()
    shimmerView?.restyle(
      backgroundColor: backgroundColor,
      tintColor: backgroundColor.readableOverlayColor,
      isLightBackground: !backgroundColor.isDarkColor
    )
    #if !os(visionOS) && !os(macOS)
      setNeedsStatusBarAppearanceUpdate()
    #endif
    webView.messageHandler.interfaceStyleDidChange()
  }

  private func tintButtons() {
    let tintColor = backgroundColor.readableOverlayColor.withAlphaComponent(0.5)
    #if os(macOS)
      refreshPaywallButton.contentTintColor = tintColor
      exitButton.contentTintColor = tintColor
    #else
      refreshPaywallButton.imageView?.tintColor = tintColor
      exitButton.imageView?.tintColor = tintColor
    #endif
  }

  #if !os(macOS)
  override public func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    guard previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else {
      return
    }
    applyInterfaceStyle()
  }
  #endif

  private func configureUI() {
    #if !os(macOS)
    modalPresentationCapturesStatusBarAppearance = true
    #endif
    #if !os(visionOS) && !os(macOS)
      setNeedsStatusBarAppearanceUpdate()
    #endif
    // Don't set background color for popup - it will be transparent
    switch presentationStyle {
    case .popup:
      break
    default:
      view.backgroundColor = backgroundColor
      view.addSubview(webView)
      webView.alpha = 0.0
      NSLayoutConstraint.activate([
        webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        webView.topAnchor.constraint(equalTo: view.topAnchor),
        webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
      ])
    }

    view.addSubview(refreshPaywallButton)
    view.addSubview(exitButton)
    tintButtons()
    #if os(macOS)
    // An NSView has no layout margins. The safe area keeps the buttons clear of
    // a window's title bar.
    let marginsGuide = view.safeAreaLayoutGuide
    #else
    let marginsGuide = view.layoutMarginsGuide
    #endif

    NSLayoutConstraint.activate([
      refreshPaywallButton.topAnchor.constraint(
        equalTo: marginsGuide.topAnchor, constant: 17),
      refreshPaywallButton.trailingAnchor.constraint(
        equalTo: marginsGuide.trailingAnchor, constant: 0),
      refreshPaywallButton.widthAnchor.constraint(equalToConstant: 55),
      refreshPaywallButton.heightAnchor.constraint(equalToConstant: 55),

      exitButton.topAnchor.constraint(equalTo: marginsGuide.topAnchor, constant: 17),
      exitButton.leadingAnchor.constraint(
        equalTo: marginsGuide.leadingAnchor, constant: 0),
      exitButton.widthAnchor.constraint(equalToConstant: 55),
      exitButton.heightAnchor.constraint(equalToConstant: 55)
    ])
  }

  nonisolated private func trackPaywallOpen() async {
    await MainActor.run {
      _ = dispatch(.event(.opened(Date())))
    }
    await storage.trackPaywallOpen()
    await webView.messageHandler.handle(.paywallOpen)
    await settleWebCheckoutOnPaywallOpen()

    let demandScore = await deviceHelper.enrichment?.device["demandScore"].int
    let demandTier = await deviceHelper.enrichment?.device["demandTier"].string

    let paywallOpen = await InternalSuperwallEvent.PaywallOpen(
      paywallInfo: info,
      demandScore: demandScore,
      demandTier: demandTier
    )
    await Superwall.shared.track(paywallOpen)
  }

  /// Runs as the paywall opens: recovers a pending web checkout, then closes the paywall if web
  /// entitlements covered it while it loaded. A checkout recovered here has already finished the
  /// paywall the way the purchase asked, so the covered check is skipped: it would close a paywall
  /// the purchase was set to keep open.
  nonisolated func settleWebCheckoutOnPaywallOpen() async {
    let redeemed = await maybeRecoverPendingStripeCheckoutOnPaywallOpen()
    if redeemed {
      return
    }
    await webEntitlementRedeemer.dismissPaywallCoveredWhileLoading(self)
  }

  /// - Returns: Whether a pending checkout was redeemed.
  nonisolated private func maybeRecoverPendingStripeCheckoutOnPaywallOpen() async -> Bool {
    let shouldShowLoading =
      await webEntitlementRedeemer.shouldShowStripeRecoveryLoadingOnPaywallOpen()
    guard shouldShowLoading else {
      return false
    }

    await MainActor.run {
      self.updateLoading(.manualLoadingStarted)
    }

    // If another poll is already in-flight (e.g. cold-launch init task),
    // wait for it to finish rather than returning early. This ensures
    // WE always clean up the spinner we set above.
    let redeemed = await webEntitlementRedeemer.pollOrWaitForActiveStripePoll()

    if !redeemed {
      await MainActor.run {
        self.updateLoading(.manualLoadingEnded)
      }
    }
    return redeemed
  }

  nonisolated private func trackPaywallClose(
    of presentation: PaywallViewState.Presentation,
    paywall: Paywall
  ) async {
    let (info, surveyPresentationResult) = await MainActor.run {
      dispatch(.event(.closed))
      return store.read { state in
        let info = state.closeInfo(for: presentation, paywallAtClose: paywall)
        return (info, state.surveyPresentationResult)
      }
    }
    let paywallClose = InternalSuperwallEvent.PaywallClose(
      paywallInfo: info,
      surveyPresentationResult: surveyPresentationResult
    )
    await webView.messageHandler.handle(.paywallClose)
    await Superwall.shared.track(paywallClose)
  }

  /// Triggered by user closing the paywall when the webview hasn't loaded.
  @objc private func forceClose() {
    dismiss(
      result: .declined,
      closeReason: .systemLogic
    ) { [weak self] in
      guard let self = self else {
        return
      }
      self.cache?.removePaywallViewController(forKey: self.cacheKey)
    }
  }

  func loadWebView() {
    Task(priority: .utility) {
      let webviewLoad = InternalSuperwallEvent.PaywallWebviewLoad(
        state: .start,
        paywallInfo: self.info
      )
      await Superwall.shared.track(webviewLoad)
    }

    dispatch(.event(.webViewLoadStarted(Date())))
    webViewPageDidRestart()
    webView.messageHandler.documentWillLoad()

    if let paywallArchiveManager = self.paywallArchiveManager,
      paywallArchiveManager.shouldAlwaysUseWebArchive(manifest: paywall.manifest) {
      Task {
        if let url = await paywallArchiveManager.getArchiveURL(forManifest: paywall.manifest) {
          loadWebViewFromArchive(url: url)
        } else {
          // Fallback to old way if couldn't get archive
          await webView.loadURL(from: paywall)
        }
      }
      return
    }

    if let webArchiveURL = paywallArchiveManager?.getCachedArchiveURL(manifest: paywall.manifest) {
      loadWebViewFromArchive(url: webArchiveURL)
    } else {
      Task {
        await webView.loadURL(from: paywall)
      }
    }

    #if os(macOS)
    webView.isScrollEnabled = paywall.isScrollEnabled
    #else
    webView.scrollView.isScrollEnabled = paywall.isScrollEnabled
    #endif
  }

  /// Closes the in-app browser, if one is open, and returns once it's gone.
  ///
  /// UIKit never calls back a dismissal it ignores, as one during another transition, so
  /// this returns after `timeoutNs` regardless. Its callers hold the purchase in progress.
  func closeSafari(timeoutNs: UInt64 = 2_000_000_000) async {
    let timeout = Task {
      try? await Task.sleep(nanoseconds: timeoutNs)
    }
    closeSafari {
      timeout.cancel()
    }
    await timeout.value
  }

  func closeSafari(completion: (() -> Void)? = nil) {
    guard isBrowserOpen else {
      completion?()
      return
    }
    // Set before the sheet goes: closing a checkout sheet tells the paywall
    // it's gone, and the SDK closing it isn't an abandon. Safari doesn't
    // report it was closed programmatically.
    dispatch(.event(.browserClosedBySDK))

    // Check if it's a Safari VC or Checkout Web VC
    #if os(macOS)
      // Links open in the user's browser, so checkout is all there is to close.
      if let checkoutVC = presentedViewControllers?.lazy
        .compactMap({ $0 as? CheckoutWebViewController })
        .first {
        checkoutVC.dismissFromPaywall()
      }
      completion?()
    #elseif !os(visionOS)
      if let safariVC = presentedViewController as? SFSafariViewController {
        safariVC.dismiss(
          animated: true,
          completion: completion
        )
      } else if let checkoutVC = presentedViewController as? CheckoutWebViewController {
        checkoutVC.dismiss(
          animated: true,
          completion: completion
        )
      } else {
        completion?()
      }
    #else
      if let safariVC = presentedViewController as? SFSafariViewController {
        safariVC.dismiss(
          animated: true,
          completion: completion
        )
      } else {
        completion?()
      }
    #endif
  }

  private func loadWebViewFromArchive(url: URL) {
    webView.loadFileURL(url, allowingReadAccessTo: url)
  }

  @objc private func reloadButtonTapped() {
    webView.reload()
  }

  // MARK: - State Handling

  private var pendingReveal: UUID?

  // Only for stalled WebKit frames. A busy visible page needs time to paint,
  // but a suspended page must not leave the shimmer up indefinitely.
  var scheduleRevealFallback: (@escaping @MainActor () -> Void) -> Void = { fire in
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { fire() }
  }

  func webContentDidLoad() {
    // Offscreen preloads have no visible frame to protect and WebKit may
    // suspend animation callbacks until the web view enters a window.
    guard webView.window != nil else {
      pendingReveal = nil
      finishWebContentLoad()
      return
    }

    // accept64 can finish while WebKit is still displaying the unpriced page.
    // The first callback runs before paint. Wait through that rendering cycle
    // before fading from the shimmer to the updated content.
    let id = UUID()
    pendingReveal = id
    webView.swCallAsyncJavaScript(
      """
      return new Promise(resolve => {
        requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)));
      });
      """,
      in: nil,
      in: .defaultClient
    ) { [weak self] result in
      guard case .success = result else { return }
      self?.finishPendingReveal(id)
    }
    scheduleRevealFallback { [weak self] in
      self?.finishPendingReveal(id)
    }
  }

  private func finishPendingReveal(_ id: UUID) {
    guard pendingReveal == id else { return }
    pendingReveal = nil
    finishWebContentLoad()
  }

  private func finishWebContentLoad() {
    // A spinner showing for something else, such as a Stripe recovery poll,
    // stays up until that finishes, with the page shown behind it.
    if dispatch(.event(.loading(.webContentLoaded))) == .loadingState(.manualLoading) {
      revealWebViewBehindSpinner()
    }
  }

  func paywallJSVersionReceived(_ version: String?) {
    dispatch(.event(.paywallJSVersionReceived(version)))
  }

  func webViewLoadEnded(at date: Date) {
    dispatch(.event(.webViewLoadEnded(date)))
  }

  func webViewLoadFailed(at date: Date) {
    pendingReveal = nil
    dispatch(.event(.webViewLoadFailed(date)))
  }

  private static let paywallRevealDuration: TimeInterval = 0.1

  private func revealWebViewBehindSpinner() {
    guard shimmerView != nil else { return }
    showRefreshButtonAfterTimeout(false)
    PlatformView.animate(
      withDuration: Self.paywallRevealDuration,
      animations: {
        self.shimmerView?.alpha = 0.0
        self.webView.alpha = 1.0
      },
      completion: { [weak self] _ in
        self?.shimmerView?.removeFromSuperview()
        self?.shimmerView = nil
      }
    )
  }

  /// Hides or displays the paywall spinner.
  ///
  /// - Parameter isHidden: A `Bool` indicating whether to show or hide the spinner.
  public func togglePaywallSpinner(isHidden: Bool) {
    updateLoading(isHidden ? .spinnerDismissed : .spinnerRequested)
  }

  private func loadingStateDidChange(
    to loadingState: PaywallLoadingState,
    from oldValue: PaywallLoadingState
  ) {
    switch loadingState {
    case .unknown:
      break
    case .loadingPurchase,
      .manualLoading:
      addLoadingView()
    case .loadingURL:
      addShimmerView()
      showRefreshButtonAfterTimeout(true)
      PlatformView.springAnimate {
        self.webView.alpha = 0.0
      }
    case .ready:
      let spinnerDidShow = oldValue == .loadingPurchase || oldValue == .manualLoading
      let shimmerStillVisible = shimmerView != nil
      showRefreshButtonAfterTimeout(false)
      hideLoadingView()

      if !spinnerDidShow || shimmerStillVisible {
        PlatformView.animate(
          withDuration: Self.paywallRevealDuration,
          animations: {
            self.shimmerView?.alpha = 0.0
            self.webView.alpha = 1.0
          },
          completion: { [weak self] _ in
            guard let self = self else {
              return
            }
            self.shimmerView?.removeFromSuperview()
            self.shimmerView = nil

            Task.detached { [weak self] in
              guard let self = self else {
                return
              }
              let shimmerEndDate = Date()
              await MainActor.run {
                self.dispatch(.event(.shimmerEnded(shimmerEndDate)))
              }

              let visibleDuration: Double = await MainActor.run {
                if let lastOpen = self.store.read({ $0.lastOpen }) {
                  return max(
                    0, shimmerEndDate.timeIntervalSince1970 - lastOpen.timeIntervalSince1970)
                } else {
                  return 0.0
                }
              }
              let shimmerComplete = await InternalSuperwallEvent.ShimmerLoad(
                state: .complete,
                paywallId: self.paywall.identifier,
                visibleDuration: visibleDuration
              )
              await Superwall.shared.track(shimmerComplete)
            }
          }
        )
      }
    }
  }

  func addShimmerView(onPresent: Bool = false) {
    guard shimmerView == nil else {
      return
    }
    let loadingState = store.read { $0.loadingState }
    guard loadingState == .loadingURL || loadingState == .unknown else {
      return
    }
    guard isActive || onPresent else {
      return
    }
    let shimmerView = ShimmerView(
      backgroundColor: backgroundColor,
      tintColor: backgroundColor.readableOverlayColor,
      isLightBackground: !backgroundColor.isDarkColor
    )

    let shimmerSuperview: PlatformView
    switch presentationStyle {
    case .popup:
      // For popup style, use the popup container
      shimmerSuperview = popupContainerView ?? view

      // Apply the same corner radius as the popup to the shimmer view
      if let dimensions = getPopupDimensions() {
        #if os(macOS)
        shimmerView.layer?.cornerRadius = dimensions.cornerRadius
        #else
        shimmerView.layer.cornerRadius = dimensions.cornerRadius
        shimmerView.layer.masksToBounds = true
        #endif
      }
    default:
      shimmerSuperview = view
    }

    shimmerSuperview.insertSubview(shimmerView, belowSubview: webView)

    NSLayoutConstraint.activate([
      shimmerView.leadingAnchor.constraint(equalTo: shimmerSuperview.leadingAnchor),
      shimmerView.trailingAnchor.constraint(equalTo: shimmerSuperview.trailingAnchor),
      shimmerView.topAnchor.constraint(equalTo: shimmerSuperview.topAnchor),
      shimmerView.bottomAnchor.constraint(equalTo: shimmerSuperview.bottomAnchor)
    ])
    self.shimmerView = shimmerView
    Task {
      dispatch(.event(.shimmerStarted(Date())))

      let shimmerStart = InternalSuperwallEvent.ShimmerLoad(
        state: .start,
        paywallId: paywall.identifier
      )
      await Superwall.shared.track(shimmerStart)
    }
  }

  private func addLoadingView() {
    guard Superwall.shared.options.paywalls.transactionBackgroundView == .spinner else {
      return
    }

    if loadingViewController == nil {
      let loadingViewController = LoadingViewController(delegate: self)
      view.addSubview(loadingViewController.view)

      NSLayoutConstraint.activate([
        loadingViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        loadingViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        loadingViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
        loadingViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
      ])
      self.loadingViewController = loadingViewController
    } else {
      loadingViewController?.show()
    }
  }

  private func hideLoadingView() {
    guard let loadingViewController = loadingViewController else {
      return
    }
    loadingViewController.hide()
  }

  // MARK: - Timeout

  private func showRefreshButtonAfterTimeout(_ isVisible: Bool) {
    showRefreshTimer?.invalidate()
    showRefreshTimer = nil

    if isVisible {
      showRefreshTimer = Timer.scheduledTimer(
        withTimeInterval: 5.0,
        repeats: false
      ) { [weak self] _ in
        guard let self = self else {
          return
        }

        #if !os(macOS)
        // On macOS they're already in front: the web view and the popup card
        // go in below them, and the shimmer below the web view.
        self.view.bringSubviewToFront(self.refreshPaywallButton)
        self.view.bringSubviewToFront(self.exitButton)
        #endif

        self.refreshPaywallButton.isHidden = false
        self.refreshPaywallButton.alpha = 0.0
        self.exitButton.isHidden = false
        self.exitButton.alpha = 0.0

        PlatformView.springAnimate(withDuration: 2) {
          self.refreshPaywallButton.alpha = 1.0
          self.exitButton.alpha = 1.0
        }
      }
    } else {
      hideRefreshButton()
    }
  }

  private func hideRefreshButton() {
    showRefreshTimer?.invalidate()
    showRefreshTimer = nil
    PlatformView.springAnimate(
      animations: {
        self.refreshPaywallButton.alpha = 0.0
        self.exitButton.alpha = 0.0
      },
      completion: { _ in
        self.refreshPaywallButton.isHidden = true
        self.exitButton.isHidden = true
      }
    )
  }

  // MARK: - Presentation Logic

  /// Claims the view controller for a request: binds the request and applies
  /// the paywall resolved for it, so the placement, experiment and products
  /// reported for this presentation all come from the same request.
  ///
  /// A view controller that's on screen stays with the request that put it
  /// there, so a claim made while it's active is ignored.
  func set(
    request: PresentationRequest,
    paywall: Paywall,
    paywallStatePublisher: PassthroughSubject<PaywallState, Never>,
    unsavedOccurrence: TriggerAudienceOccurrence?
  ) {
    let claim = PaywallViewState.Claim(
      request: request,
      paywall: paywall,
      unsavedOccurrence: unsavedOccurrence
    )
    let isHandedOut: Bool
    if case .getPaywall = request.flags.type {
      isHandedOut = true
    } else {
      isHandedOut = false
    }
    stopBeingRootOfOffScreenWindow()
    // A view controller that's on screen stays with the request that put it
    // there. The app still gets this view controller back from `getPaywall`,
    // so its claim is kept for when the app shows it after the current
    // presentation ends.
    dispatch(
      .claim(
        claim,
        publisher: paywallStatePublisher,
        isHandedOut: isHandedOut,
        isActive: isActive
      )
    )
  }

  /// Stops a window that's off screen (closed or hidden) from keeping the
  /// paywall as its root view controller.
  ///
  /// An app can show a `getPaywall` view controller as a window's root and
  /// then close the window without clearing it. UIKit can keep that window
  /// around without telling the paywall its view went away, and when the
  /// window is let go of it takes its root's view out of whichever window the
  /// view is in by then. Leaving the window here ends that presentation first.
  func stopBeingRootOfOffScreenWindow() {
    #if !os(macOS)
    guard
      isViewLoaded,
      let window = view.window
    else {
      return
    }
    if window.rootViewController !== self {
      return
    }
    let isOnScreen = window.windowScene != nil && !window.isHidden
    if isOnScreen {
      return
    }
    window.rootViewController = nil
    // UIKit doesn't say a view went away when it's taken out of a window
    // that's off screen.
    handleViewWillDisappear()
    handleViewDidDisappear()
    #endif
  }

  #if !os(macOS)
  func present(
    on presenter: UIViewController,
    request: PresentationRequest,
    paywall: Paywall,
    unsavedOccurrence: TriggerAudienceOccurrence?,
    presentationStyleOverride: PaywallPresentationStyle?,
    paywallStatePublisher: PassthroughSubject<PaywallState, Never>,
    completion: @escaping (Bool) -> Void
  ) {
    if Superwall.shared.isPaywallPresented
      || presenter is PaywallViewController
      || isBeingPresented {
      return completion(false)
    }
    Superwall.shared.presentationItems.window?.makeKeyAndVisible()

    set(
      request: request,
      paywall: paywall,
      paywallStatePublisher: paywallStatePublisher,
      unsavedOccurrence: unsavedOccurrence
    )

    setPresentationStyle(withOverride: presentationStyleOverride)
    dispatch(.event(.sdkPresentationRequested))

    presenter.present(
      self,
      animated: presentationIsAnimated
    ) {
      completion(true)
    }
  }

  private func setPresentationStyle(withOverride override: PaywallPresentationStyle?) {
    dispatch(.event(.presentationStyleChosen(override: override)))

    switch presentationStyle {
    case .modal:
      modalPresentationStyle = .pageSheet
    case .fullscreen:
      modalPresentationStyle = .overFullScreen
    case .push:
      modalPresentationStyle = .custom
      transitioningDelegate = transitionDelegate
    case .fullscreenNoAnimation:
      modalPresentationStyle = .overFullScreen
    case .drawer(let height, _):
      modalPresentationStyle = .pageSheet
      #if !os(visionOS)
        if #available(iOS 16.0, *),
          UIDevice.current.userInterfaceIdiom == .phone {
          let heightRatio = height / 100
          sheetPresentationController?.detents = [
            .custom { context in
              return heightRatio * context.maximumDetentValue
            }
          ]
        }
      #endif
    case .popup:
      modalPresentationStyle = .custom
      transitioningDelegate = popupTransitionDelegate
      setupPopupBackground()
    case .none:
      break
    }
  }

  #if !os(visionOS)
    @available(iOS 16.0, *)
    private func updateDrawerCornerMaskIfNeeded() {
      guard
        UIDevice.current.userInterfaceIdiom == .phone,
        case .drawer(_, let cornerRadius) = presentationStyle,
        let sheet = sheetPresentationController,
        let presentedView = sheet.presentedView ?? view.superview
      else {
        return
      }

      let targetView: UIView
      if presentedView.layer.cornerRadius > 0 {
        targetView = presentedView
      } else if let superview = presentedView.superview,
        superview.layer.cornerRadius > 0 {
        targetView = superview
      } else {
        targetView = presentedView
      }

      let systemRadius = targetView.layer.cornerRadius
      if drawerDeviceCornerRadius == nil || drawerDeviceCornerRadius == 0,
        systemRadius > 0 {
        drawerDeviceCornerRadius = systemRadius
      }
      let bottomRadius = drawerDeviceCornerRadius ?? systemRadius
      applyDrawerCornerMask(
        to: targetView,
        topRadius: CGFloat(cornerRadius),
        bottomRadius: bottomRadius
      )
    }

    private func applyDrawerCornerMask(
      to targetView: UIView,
      topRadius: CGFloat,
      bottomRadius: CGFloat
    ) {
      let bounds = targetView.bounds
      guard
        bounds.width > 0,
        bounds.height > 0
      else {
        return
      }

      let maxRadius = min(bounds.width, bounds.height) / 2
      let clampedTop = min(max(0, topRadius), maxRadius)
      let clampedBottom = min(max(0, bottomRadius), maxRadius)

      // Build a path with independent top and bottom corner radii.
      let path = UIBezierPath()
      path.move(to: CGPoint(x: bounds.minX + clampedTop, y: bounds.minY))
      path.addLine(to: CGPoint(x: bounds.maxX - clampedTop, y: bounds.minY))
      path.addArc(
        withCenter: CGPoint(x: bounds.maxX - clampedTop, y: bounds.minY + clampedTop),
        radius: clampedTop,
        startAngle: -.pi / 2,
        endAngle: 0,
        clockwise: true
      )
      path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY - clampedBottom))
      path.addArc(
        withCenter: CGPoint(x: bounds.maxX - clampedBottom, y: bounds.maxY - clampedBottom),
        radius: clampedBottom,
        startAngle: 0,
        endAngle: .pi / 2,
        clockwise: true
      )
      path.addLine(to: CGPoint(x: bounds.minX + clampedBottom, y: bounds.maxY))
      path.addArc(
        withCenter: CGPoint(x: bounds.minX + clampedBottom, y: bounds.maxY - clampedBottom),
        radius: clampedBottom,
        startAngle: .pi / 2,
        endAngle: .pi,
        clockwise: true
      )
      path.addLine(to: CGPoint(x: bounds.minX, y: bounds.minY + clampedTop))
      path.addArc(
        withCenter: CGPoint(x: bounds.minX + clampedTop, y: bounds.minY + clampedTop),
        radius: clampedTop,
        startAngle: .pi,
        endAngle: 3 * .pi / 2,
        clockwise: true
      )
      path.close()

      let maskLayer = drawerCornerMaskLayer ?? CAShapeLayer()
      maskLayer.frame = bounds
      maskLayer.path = path.cgPath
      targetView.layer.mask = maskLayer
      drawerCornerMaskLayer = maskLayer
      if targetView.layer.cornerRadius != 0 {
        targetView.layer.cornerRadius = 0
      }
    }
  #endif
  #endif

  private func getPopupDimensions() -> PopupDimensions? {
    guard case .popup(let height, let width, let cornerRadius) = presentationStyle else {
      return nil
    }

    // Width and height are percentages, cornerRadius is in pixels
    let screenWidth = view.bounds.width
    let screenHeight = view.bounds.height

    let calculatedWidth = screenWidth * CGFloat(width / 100.0)
    let calculatedHeight = screenHeight * CGFloat(height / 100.0)

    return PopupDimensions(
      width: calculatedWidth,
      height: calculatedHeight,
      cornerRadius: CGFloat(cornerRadius)
    )
  }

  #if !os(macOS)
  private func setupPopupBackground() {
    // Set transparent background for the main view
    view.backgroundColor = .clear

    // Create a semi-transparent background view matching iOS alert style
    let backgroundView = UIView()
    backgroundView.backgroundColor = UIColor.black.withAlphaComponent(0.4)
    backgroundView.translatesAutoresizingMaskIntoConstraints = false
    backgroundView.alpha = 0.0  // Start transparent for animation
    view.insertSubview(backgroundView, at: 0)

    NSLayoutConstraint.activate([
      backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
      backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])

    // Add tap gesture to dismiss on background tap
    let tapGesture = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped))
    backgroundView.addGestureRecognizer(tapGesture)

    // Animate background to visible
    PlatformView.animate(withDuration: 0.3) {
      backgroundView.alpha = 1.0
    }

    // Extract popup dimensions and corner radius from presentation style
    guard let dimensions = getPopupDimensions() else {
      return
    }

    // Create container view for the webview to handle centering
    let containerView = UIView()
    containerView.translatesAutoresizingMaskIntoConstraints = false
    containerView.backgroundColor = .clear
    view.addSubview(containerView)
    popupContainerView = containerView

    // Style container view with corner radius and shadow
    containerView.layer.cornerRadius = dimensions.cornerRadius
    containerView.layer.shadowColor = UIColor.black.cgColor
    containerView.layer.shadowOffset = CGSize(width: 0, height: 2)
    containerView.layer.shadowRadius = 10
    containerView.layer.shadowOpacity = 0.3
    containerView.layer.masksToBounds = false

    // Style webview - ensure no background conflicts and clip to container bounds
    webView.backgroundColor = .clear
    webView.isOpaque = false
    webView.layer.cornerRadius = dimensions.cornerRadius
    webView.layer.masksToBounds = true

    // Move webview to container
    containerView.addSubview(webView)

    // Set up size constraints for popup using presentation style dimensions
    let popupWidthConstraint = containerView.widthAnchor.constraint(
      equalToConstant: dimensions.width)
    self.popupWidthConstraint = popupWidthConstraint
    let popupHeightConstraint = containerView.heightAnchor.constraint(
      equalToConstant: dimensions.height)
    self.popupHeightConstraint = popupHeightConstraint
    popupWidthConstraint.priority = UILayoutPriority(999)
    popupHeightConstraint.priority = UILayoutPriority(999)

    // Center container in view
    NSLayoutConstraint.activate([
      containerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      containerView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      popupWidthConstraint,
      popupHeightConstraint
    ])

    // Set webview constraints within container - fill the container exactly
    webView.translatesAutoresizingMaskIntoConstraints = false

    // Enable content size calculation for webview
    webView.scrollView.isScrollEnabled = true
    webView.scrollView.bounces = false
    webView.scrollView.showsVerticalScrollIndicator = false
    webView.scrollView.showsHorizontalScrollIndicator = false

    NSLayoutConstraint.activate([
      webView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
      webView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
      webView.topAnchor.constraint(equalTo: containerView.topAnchor),
      webView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
    ])
  }

  @objc private func backgroundTapped() {
    // Custom animation for popup dismissal on background tap
    dispatch(.event(.popupBackgroundTapped))
    animatePopupDismissal {
      self.dismiss(result: .declined, closeReason: .manualClose)
    }
  }

  private func animatePopupDismissal(completion: @escaping () -> Void) {
    guard let containerView = popupContainerView else {
      completion()
      return
    }

    // Find the background view
    let backgroundView = view.subviews.first { subview in
      subview.backgroundColor == UIColor.black.withAlphaComponent(0.4)
    }

    // Animate popup scale down and background fade out simultaneously
    PlatformView.animate(
      withDuration: 0.25,
      delay: 0,
      options: [.curveEaseInOut, .beginFromCurrentState],
      animations: {
        // Scale down the popup container (foreground)
        containerView.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        containerView.alpha = 0.0

        // Fade out the background
        backgroundView?.alpha = 0.0
      },
      completion: { [weak self] _ in
        // Reset the flag after custom animation completes
        self?.dispatch(.event(.popupBackgroundAnimationEnded))
        completion()
      }
    )
  }

  @MainActor
  func presentAlert(
    title: String? = nil,
    message: String? = nil,
    actionTitle: String? = nil,
    closeActionTitle: String = "Done",
    action: (() -> Void)? = nil,
    onClose: (() -> Void)? = nil
  ) {
    // Callers can be waiting on `onClose`, so report the alert done when it
    // can't show. A shown alert ends the spinner, so this does too.
    guard presentedViewController == nil else {
      updateLoading(.spinnerDismissed)
      onClose?()
      return
    }

    var model: [Action] = []
    if let actionTitle = actionTitle,
      let action = action {
      model = [Action(title: actionTitle, call: action)]
    }

    let alertController = AlertControllerFactory.make(
      title: title,
      message: message,
      closeActionTitle: closeActionTitle,
      actions: model,
      onClose: onClose,
      sourceView: self.view
    )

    present(alertController, animated: true) { [weak self] in
      self?.updateLoading(.finished)
    }
  }
  #endif
}

// MARK: - SWWebViewDelegate
extension PaywallViewController: SWWebViewDelegate {
  func webViewDidFail() {
    handleWebViewFailure()
  }

  private func handleWebViewFailure() {
    guard isActive else {
      return
    }
    dismiss(
      result: .declined,
      closeReason: .webViewFailedToLoad
    )
  }

  func webViewPageDidRestart() {
    pendingReveal = nil
    dispatch(.pageRestarted)
  }
}

// MARK: - UIAdaptivePresentationControllerDelegate
#if !os(macOS)
extension PaywallViewController: UIAdaptivePresentationControllerDelegate {
  public func presentationControllerDidAttemptToDismiss(
    _ presentationController: UIPresentationController
  ) {
    dismiss(
      result: .declined,
      closeReason: .manualClose
    )
  }

  public func presentationControllerDidDismiss(
    _ presentationController: UIPresentationController
  ) {
    // Guard against double-dismiss: if didAttemptToDismiss already
    // triggered our dismiss(), closeReason will already be set.
    guard paywall.closeReason == .none else {
      return
    }
    dismiss(
      result: .declined,
      closeReason: .manualClose
    )
  }
}
#endif

extension PaywallViewController {
  /// Marks that a redeem succeeded while the checkout web view is open.
  /// Cancels any pending transaction abandon tracking.
  func markRedeemInitiated() {
    dispatch(.redeemSucceeded)
    #if !os(visionOS)
      // Mark checkout as having handled redemption to prevent duplicate navigations
      currentCheckoutVC?.hasHandledRedemption = true
    #endif
  }
}

// MARK: - PaywallMessageHandlerDelegate
extension PaywallViewController: PaywallMessageHandlerDelegate {
  var templateInterfaceStyle: String? {
    #if os(visionOS)
      return nil
    #else
      return PaywallInterfaceStyle.templateToken(isDark: usesDarkInterfaceStyle)
    #endif
  }

  func openPaymentSheet(_ url: URL) {
    #if !os(visionOS)
      let checkoutId = UUID()
      // A second sheet can't show while one is open or closing, as on a
      // double tap, and the sheet that's showing keeps its state.
      if dispatch(.openCheckout(checkoutId)) == .browserOpened(false) {
        return
      }

      let checkoutVC = CheckoutWebViewController(url: url)
      // Store reference to communicate redemption state
      self.currentCheckoutVC = checkoutVC
      checkoutVC.onDismiss = { [weak self] in
        // Sets the loading state to ready unless the SDK closed the sheet, as
        // it does when a redemption starts, which shows the spinner. Tracks
        // an abandoned checkout unless something settled it.
        self?.dispatch(.closeCheckout(checkoutId))
      }

      #if os(macOS)
      updateLoading(.purchaseStarted)
      presentAsSheet(checkoutVC)
      #else
      checkoutVC.modalPresentationStyle = .pageSheet
      if let sheet = checkoutVC.sheetPresentationController {
        sheet.detents = [.medium(), .large()]
        sheet.prefersGrabberVisible = true
        // sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        sheet.prefersEdgeAttachedInCompactHeight = true
        sheet.preferredCornerRadius = 62
      }
      updateLoading(.purchaseStarted)
      present(checkoutVC, animated: true)
      #endif
    #endif
  }

  func handleStripeCheckoutSubmit(checkoutContextId: String, productId: String) {
    enqueueStripeCheckoutTask { paywall in
      await paywall.webEntitlementRedeemer.registerStripeCheckoutSubmit(
        contextId: checkoutContextId,
        productId: productId
      )
    }
  }

  func handleStripeCheckoutComplete(
    checkoutContextId: String,
    productId: String,
    shouldDismiss: Bool?
  ) {
    let settled = dispatch(.stripeCheckoutCompleted)
    closeSafari()

    // A paywall that says whether to dismiss wants the purchase finished
    // like an App Store purchase; one that doesn't gets the legacy restore.
    let completion: StripeCheckoutCompletion = shouldDismiss.map {
      .purchase(productId: productId, shouldDismiss: $0)
    } ?? .restore
    let settlingTeleportId = Self.settledTeleportId(settled)

    enqueueStripeCheckoutTask { paywall in
      await paywall.webEntitlementRedeemer.handleStripeCheckoutComplete(
        contextId: checkoutContextId,
        productId: productId,
        completion: completion,
        settlingTeleportId: settlingTeleportId
      )
    }
  }

  func handleStripeCheckoutAbandon(checkoutContextId: String, productId: String) {
    let settlingTeleportId = Self.settledTeleportId(dispatch(.stripeCheckoutAbandoned))

    enqueueStripeCheckoutTask { paywall in
      await paywall.webEntitlementRedeemer.handleStripeCheckoutAbandon(
        contextId: checkoutContextId,
        productId: productId,
        settlingTeleportId: settlingTeleportId
      )
    }
  }

  func handleCustomStoreCheckout(_ checkout: CustomStoreCheckout) {
    customStoreCheckoutCoordinator.enqueue { @MainActor [weak self] in
      guard let self else {
        return
      }
      await self.eventDelegate?.eventDidOccur(.customStoreCheckout(checkout), on: self)
    }
  }

  /// Ends a custom store checkout this paywall started, once the steps already
  /// handed over have run. Its page can't report the outcome after the paywall
  /// is dismissed or presented again.
  func endCustomStoreCheckout() {
    dispatch(.endCustomStoreCheckout)
  }

  func notifyCustomStoreCheckoutEnded() {
    customStoreCheckoutCoordinator.enqueue { @MainActor [weak self] in
      guard let self else {
        return
      }
      await self.eventDelegate?.eventDidOccur(.endCustomStoreCheckout, on: self)
    }
  }

  private func enqueueStripeCheckoutTask(
    _ operation: @escaping (PaywallViewController) async -> Void
  ) {
    // Queue the callback behind any already in flight and return. The closure
    // stays on the main actor so the callbacks run where they always have.
    stripeCheckoutCoordinator.enqueue { @MainActor [weak self] in
      guard let self else {
        return
      }
      await operation(self)
    }
  }

  func eventDidOccur(_ paywallEvent: PaywallWebEvent) {
    Task {
      await eventDelegate?.eventDidOccur(
        paywallEvent,
        on: self
      )
    }
  }

  func presentSafariInApp(_ url: URL) {
    #if os(macOS)
    // There's no in-app browser on macOS, so the link opens in the user's.
    presentSafariExternal(url, drawsWaitingScreen: false, isTeleport: false)
    #else
    guard let sharedApplication = PlatformApplication.sharedApplication else {
      return
    }
    guard sharedApplication.canOpenURL(url) else {
      Logger.debug(
        logLevel: .warn,
        scope: .paywallViewController,
        message: "Invalid URL provided for \"Open URL\" click behavior."
      )
      return
    }
    let safariVC = SFSafariViewController(url: url)
    #if !os(visionOS)
      safariVC.delegate = self
    #endif
    if dispatch(.openSafari) == .browserOpened(false) {
      return
    }
    present(safariVC, animated: true)
    #endif
  }

  func presentSafariExternal(_ url: URL, drawsWaitingScreen: Bool, isTeleport: Bool) {
    // Only a teleport needs the cover. It's there even when no waiting screen is drawn, so the
    // page still hears the return link.
    guard isTeleport else {
      openExternally(url)
      return
    }
    teleportReturnCover.leave(drawingWaitingScreen: drawsWaitingScreen) { [weak self] in
      self?.openExternally(url)
    }
  }

  func startTeleportWatch(_ watch: TeleportReturnCover.Watch) {
    teleportReturnCover.startWatching(watch)
  }

  func endTeleportWatch() {
    existingTeleportReturnCover?.stopWatching()
  }

  func teleportDidOpen(_ teleport: PendingTeleportState) {
    dispatch(.teleportOpened(teleport))
  }

  func handleStripeCheckoutStart(checkoutContextId: String) {
    dispatch(.stripeCheckoutStarted)
    enqueueStripeCheckoutTask { paywall in
      await paywall.webEntitlementRedeemer.registerStripeCheckoutStart(contextId: checkoutContextId)
    }
  }

  private static func settledTeleportId(_ outcome: PaywallViewAction.Outcome) -> String? {
    if case .teleportSettled(let teleportId) = outcome {
      return teleportId
    }
    return nil
  }

  private var teleportReturnCover: TeleportReturnCover {
    if let existingTeleportReturnCover {
      return existingTeleportReturnCover
    }
    let cover = TeleportReturnCover(view: view, webView: webView)
    existingTeleportReturnCover = cover
    return cover
  }

  private func openExternally(_ url: URL) {
    guard let sharedApplication = PlatformApplication.sharedApplication else {
      return
    }
    sharedApplication.open(url)
  }

  func openDeepLink(_ url: URL, shouldDismiss: Bool) {
    let openUrl = { [weak self] in
      self?.eventDidOccur(.openedDeepLink(url: url))
      guard let sharedApplication = PlatformApplication.sharedApplication else {
        return
      }
      sharedApplication.open(url)
    }

    if shouldDismiss {
      dismiss(
        result: .declined,
        closeReason: .systemLogic,
        completion: openUrl
      )
    } else {
      openUrl()
    }
  }

  func requestReview(type: ReviewType) {
    switch type {
    case .inApp:
      #if os(macOS)
      if #available(macOS 13.0, *) {
        AppStore.requestReview(in: self)
      } else {
        SKStoreReviewController.requestReview()
      }
      #else
      if let scene = view.window?.windowScene ?? PlatformApplication.sharedApplication?.activeWindowScene {
        #if os(visionOS)
          AppStore.requestReview(in: scene)
        #else
          if #available(iOS 16.0, *) {
            AppStore.requestReview(in: scene)
          } else {
            SKStoreReviewController.requestReview(in: scene)
          }
        #endif
      }
      #endif
      trackReviewRequest(type: .inApp)
    case .external:
      let appId: String
      if let iosAppId = factory.makeAppId() {
        appId = iosAppId
      } else if let iosAppId = ReceiptManager.appId {
        appId = "\(iosAppId)"
      } else {
        Logger.debug(
          logLevel: .warn,
          scope: .superwallCore,
          message:
            "Unable to open external review URL. Please enter your Apple App ID on the Superwall dashboard."
        )
        return
      }

      if let url = URL(string: "https://apps.apple.com/app/id\(appId)?action=write-review") {
        PlatformApplication.sharedApplication?.open(url)
        trackReviewRequest(type: .external)
      }
    }
  }

  private func trackReviewRequest(type: ReviewType) {
    Task {
      let count = await deviceHelper.reviewRequestsTotal() + 1
      let reviewRequestEvent = InternalSuperwallEvent.ReviewRequested(
        count: count,
        type: type
      )
      await Superwall.shared.track(reviewRequestEvent)
    }
  }
}

// MARK: - View Lifecycle
extension PaywallViewController {
  #if !os(macOS)
  override public func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    #if !os(visionOS)
      if #available(iOS 16.0, *) {
        updateDrawerCornerMaskIfNeeded()
      }
    #endif
  }

  override public func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    handleViewWillAppear()
  }
  #endif

  private func handleViewWillAppear() {
    // The override may have changed since the paywall was last on screen.
    applyInterfaceStyle()
    // The app is showing a view controller it got from `getPaywall`, and
    // another request has claimed it since. Report the app's placement. Only
    // on an appearance that starts a presentation: `viewWillAppear` also fires
    // when the paywall is already on screen, such as after Safari closes.
    let didStartLoadForClaim = dispatch(.restoreHandedOutClaim).didStartLoad
    cache?.markPresented(self, forKey: cacheKey)

    if isBrowserOpen {
      return
    }

    if !deviceHelper.isiOSAppOnMac {
      webView.setAllMediaPlaybackSuspended(false)
    }

    if webView.loadingHandler.didFailToLoad,
      !didStartLoadForClaim {
      loadWebView()
    }

    presentationWillBegin()
  }

  #if !os(macOS)
  /// Determines whether a survey will show.
  private var willShowSurvey: Bool {
    if paywall.surveys.isEmpty {
      return false
    }
    guard
      modalPresentationStyle == .formSheet || modalPresentationStyle == .pageSheet
        || modalPresentationStyle == .popover
    else {
      return false
    }
    guard presentationController?.delegate == nil else {
      return false
    }

    for survey in paywall.surveys where survey.hasSeenSurvey(storage: storage) {
      return false
    }
    return true
  }
  #endif

  /// Prepares the view controller for presentation. Only once per presentation.
  private func presentationWillBegin() {
    if dispatch(.beginPresentation) != .presentationBegan(true) {
      return
    }

    #if !os(macOS)
    // A Mac sheet has no swipe to block: Escape closes it through `dismiss`,
    // which shows the survey.
    switch presentationStyle {
    case .modal, .drawer:
      let shouldShowSurvey = willShowSurvey
      presentationController?.delegate = self
      if shouldShowSurvey {
        dispatch(.event(.surveySwipeBlocked))
        isModalInPresentation = true
      }
    default:
      if willShowSurvey {
        dispatch(.event(.surveySwipeBlocked))
        presentationController?.delegate = self
        isModalInPresentation = true
      }
    }
    #endif
    addShimmerView(onPresent: true)

    view.alpha = 1.0
    #if !os(macOS)
    view.transform = .identity
    #endif

    #if os(macOS)
    webView.evaluateJavaScript("window.scrollTo(0, 0)")
    #else
    webView.scrollView.contentOffset = CGPoint.zero
    #endif
  }

  #if !os(macOS)
  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    presentationDidFinish()
  }
  #endif

  /// Lets the view controller know that presentation has finished. Only once per presentation.
  private func presentationDidFinish() {
    dispatch(.finishAppearing)
  }

  #if !os(macOS)
  override public func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    handleViewWillDisappear()
  }

  override public func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    handleViewDidDisappear()
  }
  #endif

  private func handleViewWillDisappear() {
    dispatch(.willDisappear)
  }

  private func handleViewDidDisappear() {
    existingTeleportReturnCover?.reset()
    guard case .dismissalStarted(let presentationId?) = dispatch(.didDisappear) else {
      return
    }

    if !deviceHelper.isiOSAppOnMac {
      webView.setAllMediaPlaybackSuspended(true)
    }

    // Dismissals finish one at a time, in order, each for its own
    // presentation, even if the paywall is shown again meanwhile.
    Task { [self] in
      await dismissalCoordinator.run { @MainActor [weak self] in
        await self?.didDismiss(presentationId)
      }
    }
  }

  /// Records a completed purchase before the paywall hears `transaction_complete`.
  func markPurchaseCompleted(_ product: StoreProduct) {
    dispatch(.event(.purchaseCompleted(product)))
  }

  func dismiss(
    result: PaywallResult,
    closeReason: PaywallCloseReason,
    completion: (() -> Void)? = nil
  ) {
    guard case .dismissal(let dismissal) = dispatch(
      .requestDismissal(result: result, closeReason: closeReason, completion: completion)
    ) else {
      return
    }
    carryOutDismissal(dismissal)
  }

  /// Dismisses the presentation with this id, only while it's still on screen, so a newer
  /// presentation of this view controller is left alone.
  ///
  /// - Returns: Whether the dismissal was asked for.
  @discardableResult
  func dismiss(
    presentation presentationId: UUID,
    result: PaywallResult,
    closeReason: PaywallCloseReason
  ) -> Bool {
    guard case .dismissal(let dismissal) = dispatch(
      .requestDismissalOfPresentation(presentationId, result: result, closeReason: closeReason)
    ) else {
      return false
    }
    carryOutDismissal(dismissal)
    return true
  }

  private func carryOutDismissal(_ dismissal: PaywallViewState.Dismissal) {
    let result = dismissal.result
    let closeReason = dismissal.closeReason

    let isDeclined = result == .declined
    let isManualClose = closeReason == .manualClose

    func dismissView() async {
      if isDeclined, isManualClose {
        let paywallDecline = InternalSuperwallEvent.PaywallDecline(paywallInfo: info)

        let presentationResult = await Superwall.shared.internallyGetPresentationResult(
          forPlacement: paywallDecline,
          requestType: .paywallDeclineCheck
        )
        let presentingPlacement = info.presentedByPlacementWithName
        let presentedByPaywallDecline =
          presentingPlacement == SuperwallEventObjc.paywallDecline.description
        let presentedByTransactionAbandon =
          presentingPlacement == SuperwallEventObjc.transactionAbandon.description
        let presentedByTransactionFail =
          presentingPlacement == SuperwallEventObjc.transactionFail.description

        await Superwall.shared.track(paywallDecline)

        if case .paywall = presentationResult,
          !presentedByPaywallDecline,
          !presentedByTransactionAbandon,
          !presentedByTransactionFail {
          // If a paywall_decline trigger is active and the current paywall wasn't presented
          // by paywall_decline, transaction_abandon, or transaction_fail, it lands here so
          // as not to dismiss the paywall. track() will do that before presenting the next paywall.
          return
        }
      }
      if dispatch(.reportFinished(dismissal)) == .finishReported(toDelegate: true) {
        return
      }
      await dismiss(animated: presentationIsAnimated)
    }

    SurveyManager.presentSurveyIfAvailable(
      paywall.surveys,
      paywallResult: result,
      paywallCloseReason: closeReason,
      using: self,
      loadingState: store.read { $0.loadingState },
      isDebuggerLaunched: request?.flags.isDebuggerLaunched == true,
      paywallInfo: info,
      storage: storage,
      factory: factory
    ) { [weak self] result in
      self?.dispatch(.event(.surveyFinished(result)))
      Task {
        await dismissView()
      }
    }
  }

  /// Saves the page's state, then reports the end of the presentation.
  private func didDismiss(_ presentationId: UUID) async {
    let pageState = await webView.messageHandler.getState()
    dispatch(.event(.pageStateSaved(pageState)))
    dispatch(.finishDismissal(presentationId))
  }
}

// MARK: - PaywallViewContext
extension PaywallViewController: PaywallViewContext {
  func publishLoadingState(
    _ loadingState: PaywallLoadingState,
    from oldValue: PaywallLoadingState
  ) {
    guard let delivery = loadingStateDelivery else {
      return
    }
    delivery.add((oldValue, loadingState))
    store.deferUntilUnlocked {
      if Thread.isMainThread {
        delivery.deliver()
      } else {
        DispatchQueue.main.async {
          delivery.deliver()
        }
      }
    }
  }

  func registerStatePublisher(
    _ publisher: PassthroughSubject<PaywallState, Never>,
    forClaim id: UUID
  ) {
    statePublishers[id] = publisher
  }

  func reopenStatePublisherIfFinished(forClaim id: UUID) {
    if statePublishers[id] == nil {
      statePublishers[id] = PassthroughSubject()
    }
  }

  func keepStatePublishers(forClaims ids: Set<UUID>) {
    statePublishers = statePublishers.filter { ids.contains($0.key) }
  }

  func saveDismissCompletion(_ completion: @escaping () -> Void, forPresentation id: UUID) {
    dismissCompletions[id] = completion
  }

  func sendState(_ event: PaywallViewStateEvent, toClaim id: UUID, info: PaywallInfo) {
    guard let publisher = statePublishers[id] else {
      return
    }
    switch event {
    case .willDismiss(let result):
      publisher.send(.willDismiss(info, result))
    case .dismissed(let result):
      publisher.send(.dismissed(info, result))
    }
  }

  func finishStatePublisher(forClaim id: UUID) {
    statePublishers[id]?.send(completion: .finished)
    statePublishers[id] = nil
  }

  func runDismissCompletion(forPresentation id: UUID) {
    let completion = dismissCompletions.removeValue(forKey: id)
    completion?()
  }

  func storePresentationObjects(forClaim id: UUID?) {
    guard
      let id = id,
      let publisher = statePublishers[id]
    else {
      return
    }
    Superwall.shared.storePresentationObjects(
      request: request,
      paywallStatePublisher: publisher,
      featureGatingBehavior: paywall.featureGating
    )
  }

  func installDelegate(for request: PresentationRequest) {
    delegate = request.flags.type.getPaywallVcDelegateAdapter()
  }

  func callDidFinish(_ result: PaywallResult, shouldDismiss: Bool) {
    delegate?.didFinish(
      paywall: self,
      result: result,
      shouldDismiss: shouldDismiss
    )
  }

  func callDidFinish(_ result: PaywallResult, to delegate: PaywallViewControllerDelegateAdapter?) {
    delegate?.didFinish(
      paywall: self,
      result: result,
      shouldDismiss: false
    )
  }

  func notifyWillPresent() {
    Superwall.shared.dependencyContainer.delegateAdapter.willPresentPaywall(withInfo: info)
  }

  func notifyDidPresent() {
    Superwall.shared.dependencyContainer.delegateAdapter.didPresentPaywall(withInfo: info)
  }

  func notifyWillDismiss() {
    Superwall.shared.presentationItems.paywallInfo = info
    Superwall.shared.dependencyContainer.delegateAdapter.willDismissPaywall(withInfo: info)
  }

  func notifyDidDismiss(info: PaywallInfo) {
    Superwall.shared.dependencyContainer.delegateAdapter.didDismissPaywall(withInfo: info)
  }

  func reloadWebView() {
    loadWebView()
  }

  func sendTemplateParams() {
    webView.messageHandler.handle(.templateParamsAndUserAttributes)
  }

  /// Fetches intro offer eligibility tokens for SK2 purchases on iOS 18.2+,
  /// if the paywall asks for them.
  func fetchIntroOfferTokens() {
    let paywall = self.paywall
    Task {
      await introOfferTokenManager.fetchTokens(
        introOfferEligibility: paywall.introOfferEligibility,
        paywallId: paywall.identifier,
        productIds: paywall.productIdsWithIntroOffers,
        appTransactionId: ReceiptManager.appTransactionId
      )
    }
  }

  func saveOccurrence(_ occurrence: TriggerAudienceOccurrence) {
    storage.coreDataManager.save(triggerAudienceOccurrence: occurrence)
  }

  func trackOpen() {
    Task {
      await trackPaywallOpen()
    }
  }

  func trackClose(of presentation: PaywallViewState.Presentation, paywall: Paywall) {
    Task {
      await trackPaywallClose(of: presentation, paywall: paywall)
    }
  }

  func markActive(_ isActive: Bool) {
    if isActive {
      cache?.markPresented(self, forKey: cacheKey)
    } else {
      cache?.markDismissed(self)
    }
  }

  func destroyPresentingWindow() {
    Superwall.shared.destroyPresentingWindow()
  }

  func listenToGameController(_ isListening: Bool) {
    if isListening {
      GameControllerManager.shared.setDelegate(self)
    } else {
      GameControllerManager.shared.clearDelegate(self)
    }
  }

  func restoreSwipeAfterSurvey() {
    #if !os(macOS)
    presentationController?.delegate = nil
    isModalInPresentation = false
    #endif
  }

  func scheduleCheckoutAbandonTracking() {
    let workItem = DispatchWorkItem { [weak self] in
      guard let self = self else {
        return
      }
      Task {
        let event = InternalSuperwallEvent.Transaction(
          state: .abandon(StoreProduct.blank()),
          paywallInfo: self.info,
          product: nil,
          transaction: nil,
          source: .internal,
          isObserved: false,
          storeKitVersion: nil,
          store: .stripe
        )
        await Superwall.shared.track(event)
      }
    }
    transactionAbandonWorkItem = workItem
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0, execute: workItem)
  }

  func registerTeleportOpen(_ teleport: PendingTeleportState) {
    enqueueStripeCheckoutTask { paywall in
      await paywall.webEntitlementRedeemer.registerTeleportOpen(teleport)
    }
  }

  func teleportPageWentAway(_ teleportId: String) {
    enqueueStripeCheckoutTask { paywall in
      await paywall.webEntitlementRedeemer.teleportPageWentAway(teleportId)
    }
  }

  func cancelCheckoutAbandonTracking() {
    transactionAbandonWorkItem?.cancel()
    transactionAbandonWorkItem = nil
  }
}

#if !os(visionOS) && !os(macOS)
  // MARK: - SFSafariViewControllerDelegate
  extension PaywallViewController: SFSafariViewControllerDelegate {
    public func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
      dispatch(.event(.safariClosed))
    }
  }
#endif

// MARK: - GameControllerDelegate
extension PaywallViewController: GameControllerDelegate {
  func gameControllerEventDidOccur(event: GameControllerEvent) {
    guard let payload = event.jsonString else {
      return
    }
    let script = "window.paywall.accept([\(payload)])"
    webView.evaluateJavaScript(script)
    Logger.debug(
      logLevel: .debug,
      scope: .gameControllerManager,
      message: "Received Event",
      info: ["payload": payload],
      error: nil
    )
  }
}

#if os(macOS)
// MARK: - AppKit
extension PaywallViewController {
  /// How a paywall is put on screen on macOS.
  private enum MacPresentation {
    /// A sheet on the presenter's window, for the modal and drawer styles.
    case sheet(CGSize)
    /// Over the whole of the presenter's view.
    case overlay(PaywallOverlayAnimator.Transition)
  }

  override public func loadView() {
    SystemWindowHiding.start()
    let rootView = PaywallRootView(frame: NSRect(origin: .zero, size: PaywallSheetSize.preferred))
    rootView.effectiveAppearanceDidChange = { [weak self] in
      self?.applyInterfaceStyle()
    }
    view = rootView
  }

  // A minimised window or a hidden app takes the paywall off screen without
  // closing it, and brings it back later. Neither is a dismissal or a new
  // presentation.

  override public func viewWillAppear() {
    super.viewWillAppear()
    if isHiddenWithWindow {
      if view.window === windowHiddenWith {
        webView.setAllMediaPlaybackSuspended(false)
        return
      }
      // It's in a different window, so it was taken down while hidden and
      // this is a new presentation. The old one's dismissal finishes for that
      // presentation only, leaving this one alone.
      finishDismissalWhileHidden()
    }
    dispatch(.event(.macCloseEnded))
    handleViewWillAppear()
  }

  override public func viewDidAppear() {
    super.viewDidAppear()
    if isHiddenWithWindow {
      endHiding()
      return
    }
    presentationDidFinish()
  }

  override public func viewWillDisappear() {
    super.viewWillDisappear()
    if let window = view.window,
      window.isHiddenBySystem {
      beginHiding(with: window)
      return
    }
    handleViewWillDisappear()
  }

  override public func viewDidDisappear() {
    super.viewDidDisappear()
    if isHiddenWithWindow {
      return
    }
    dispatch(.event(.macCloseEnded))
    handleViewDidDisappear()
    resumeDismissalContinuations()
  }

  /// Whether the SDK has started presenting the paywall and it hasn't appeared yet.
  var isBeingPresented: Bool {
    return store.read { $0.isBeingPresented }
  }

  /// Escape closes a paywall shown as a sheet, as swiping one down does on iOS.
  ///
  /// Like the swipe, it's a manual close, so a survey can show first. Other
  /// styles close only from the paywall's own button, as on iOS.
  override public func cancelOperation(_ sender: Any?) {
    guard
      isPresented,
      view.window?.sheetParent != nil
    else {
      super.cancelOperation(sender)
      return
    }
    dismiss(
      result: .declined,
      closeReason: .manualClose
    )
  }

  func present(
    on presenter: NSViewController,
    request: PresentationRequest,
    paywall: Paywall,
    unsavedOccurrence: TriggerAudienceOccurrence?,
    presentationStyleOverride: PaywallPresentationStyle?,
    paywallStatePublisher: PassthroughSubject<PaywallState, Never>,
    completion: @escaping (Bool) -> Void
  ) {
    if Superwall.shared.isPaywallPresented
      || presenter is PaywallViewController
      || isBeingPresented
      || presentingViewController != nil {
      return completion(false)
    }

    set(
      request: request,
      paywall: paywall,
      paywallStatePublisher: paywallStatePublisher,
      unsavedOccurrence: unsavedOccurrence
    )

    setPresentationStyle(withOverride: presentationStyleOverride)
    dispatch(.event(.sdkPresentationRequested))

    switch macPresentation(on: presenter) {
    case .sheet(let size):
      preferredContentSize = size
      presenter.presentAsSheet(self)
    case .overlay(let transition):
      overlayHost(over: presenter).present(
        self,
        animator: PaywallOverlayAnimator(transition: transition)
      )
    }
    completion(true)
  }

  /// The view controller an overlay is presented on: the root of a window the
  /// SDK owns, never one of the app's own.
  ///
  /// That's the window the SDK made because the app had none, or a new
  /// ``PaywallOverlayWindow`` over the presenter's window. Either way it's kept
  /// as the presenting window, which is closed once the paywall is dismissed.
  private func overlayHost(over presenter: NSViewController) -> NSViewController {
    let presentationItems = Superwall.shared.presentationItems
    if let window = presenter.view.window as? PaywallHostWindow {
      if !(window is PaywallOverlayWindow) {
        // The window the SDK made because the app had none, kept hidden until now.
        window.makeKeyAndOrderFront(nil)
        PlatformApplication.sharedApplication?.activate(ignoringOtherApps: true)
      }
      return window.host
    }
    guard let parentWindow = presenter.view.window else {
      return presenter
    }
    let overlayWindow = PaywallOverlayWindow(over: parentWindow)
    presentationItems.window = overlayWindow
    return overlayWindow.host
  }

  private func macPresentation(on presenter: NSViewController) -> MacPresentation {
    let window = presenter.view.window
    // The SDK made a window just for this paywall, so the paywall fills it.
    if window is PaywallHostWindow {
      return .overlay(.none)
    }

    switch presentationStyle {
    case .modal,
      .none:
      return .sheet(PaywallSheetSize.fitting(window))
    case .drawer(let height, _):
      var size = PaywallSheetSize.fitting(window)
      size.height = max(320, size.height * CGFloat(height / 100))
      return .sheet(size)
    case .fullscreen:
      return .overlay(presentationIsAnimated ? .slideUp : .none)
    case .fullscreenNoAnimation:
      return .overlay(.none)
    case .push:
      return .overlay(.slideFromTrailingEdge)
    case .popup:
      return .overlay(.fade)
    }
  }

  func setPresentationStyle(withOverride override: PaywallPresentationStyle?) {
    dispatch(.event(.presentationStyleChosen(override: override)))
    layOutWebView()
  }

  /// Lays the paywall out to fill the view an app embeds it in, as
  /// `PaywallView` does. A popup's card and backdrop come from the SDK
  /// presenting it, so embedded it fills the view like any other style.
  func prepareForEmbedding() {
    dispatch(.event(.embedded))
    layOutWebView()
  }

  private func layOutWebView() {
    // A cached controller can move between popup and full-window presentations.
    // Remove it before reparenting so constraints to its old ancestor are removed.
    _ = view
    webView.removeFromSuperview()
    shimmerView?.removeFromSuperview()
    shimmerView = nil
    popupContainerView?.removeFromSuperview()
    popupBackgroundView?.removeFromSuperview()
    popupContainerView = nil
    popupBackgroundView = nil
    webView.layer?.cornerRadius = 0
    if case .popup = presentationStyle {
      setupPopupBackground()
    } else {
      view.backgroundColor = backgroundColor
      view.addSubview(webView, positioned: .below, relativeTo: refreshPaywallButton)
      NSLayoutConstraint.activate([
        webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        webView.topAnchor.constraint(equalTo: view.topAnchor),
        webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
      ])
    }
  }

  /// Lays the paywall out as a card over a dimmed backdrop, sized as a share
  /// of the view so it follows the window as it resizes.
  private func setupPopupBackground() {
    guard case let .popup(height, width, cornerRadius) = presentationStyle else {
      return
    }
    view.backgroundColor = .clear

    let backgroundView = NSView()
    backgroundView.backgroundColor = NSColor.black.withAlphaComponent(0.4)
    backgroundView.translatesAutoresizingMaskIntoConstraints = false
    backgroundView.addGestureRecognizer(
      NSClickGestureRecognizer(target: self, action: #selector(backgroundClicked))
    )
    view.addSubview(backgroundView, positioned: .below, relativeTo: nil)
    popupBackgroundView = backgroundView

    let containerView = NSView()
    containerView.translatesAutoresizingMaskIntoConstraints = false
    containerView.wantsLayer = true
    containerView.layer?.cornerRadius = CGFloat(cornerRadius)
    containerView.layer?.masksToBounds = false
    containerView.shadow = {
      let shadow = NSShadow()
      shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
      shadow.shadowOffset = NSSize(width: 0, height: -2)
      shadow.shadowBlurRadius = 10
      return shadow
    }()
    // Below the refresh and exit buttons, so they stay usable if loading stalls.
    view.addSubview(containerView, positioned: .below, relativeTo: refreshPaywallButton)
    popupContainerView = containerView

    webView.wantsLayer = true
    webView.layer?.cornerRadius = CGFloat(cornerRadius)
    webView.layer?.masksToBounds = true
    webView.translatesAutoresizingMaskIntoConstraints = false
    containerView.addSubview(webView)

    NSLayoutConstraint.activate([
      backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
      backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      containerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      containerView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      containerView.widthAnchor.constraint(
        equalTo: view.widthAnchor,
        multiplier: CGFloat(width / 100)
      ),
      containerView.heightAnchor.constraint(
        equalTo: view.heightAnchor,
        multiplier: CGFloat(height / 100)
      ),

      webView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
      webView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
      webView.topAnchor.constraint(equalTo: containerView.topAnchor),
      webView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
    ])
  }

  @objc private func backgroundClicked() {
    dispatch(.event(.popupBackgroundTapped))
    PlatformView.animate(
      withDuration: 0.25,
      animations: {
        self.popupContainerView?.alpha = 0
        self.popupBackgroundView?.alpha = 0
      },
      completion: { [weak self] _ in
        self?.dispatch(.event(.popupBackgroundAnimationEnded))
        self?.dismiss(result: .declined, closeReason: .manualClose)
      }
    )
  }

  @MainActor
  func presentAlert(
    title: String? = nil,
    message: String? = nil,
    actionTitle: String? = nil,
    closeActionTitle: String = "Done",
    action: (() -> Void)? = nil,
    onClose: (() -> Void)? = nil
  ) {
    // A window shows one sheet at a time. Callers can be waiting on
    // `onClose`, so report the alert done when it can't show. A shown alert
    // ends the spinner, so this does too.
    guard
      presentedViewControllers?.isEmpty != false,
      view.window?.attachedSheet == nil
    else {
      updateLoading(.spinnerDismissed)
      onClose?()
      return
    }

    var model: [Action] = []
    if let actionTitle = actionTitle,
      let action = action {
      model = [Action(title: actionTitle, call: action)]
    }

    AlertControllerFactory.present(
      title: title,
      message: message,
      closeActionTitle: closeActionTitle,
      actions: model,
      onClose: onClose,
      on: self
    )
    updateLoading(.finished)
  }

  /// Dismisses the paywall and waits for it to leave the screen.
  ///
  /// AppKit has no completion handler for this, so it waits for
  /// `viewDidDisappear`, with a fallback in case the view never was on screen.
  @MainActor
  func dismiss(animated: Bool) async {
    guard let presenter = presentingViewController else {
      return
    }
    await withCheckedContinuation { continuation in
      dismissalContinuations.append(continuation)
      if !isHiddenWithWindow {
        dispatch(.event(.macCloseStarted))
      }
      presenter.dismiss(self)
      if isHiddenWithWindow {
        finishDismissalWhileHidden()
        return
      }
      DispatchQueue.main.asyncAfter(
        deadline: .now() + PaywallOverlayAnimator.duration + 1
      ) { [weak self] in
        self?.resumeDismissalContinuations()
      }
    }
  }

  private func resumeDismissalContinuations() {
    let continuations = dismissalContinuations
    dismissalContinuations = []
    continuations.forEach { $0.resume() }
  }

  private func beginHiding(with window: NSWindow) {
    dispatch(.event(.hidWithWindow))
    windowHiddenWith = window
    webView.setAllMediaPlaybackSuspended(true)

    // An app can take the paywall down while it's hidden, as a `getPaywall`
    // delegate does. Check it's still there once its window is back.
    let checkStillShown = { [weak self] (_: Notification) in
      DispatchQueue.main.async {
        self?.finishDismissalIfGoneWhileHidden()
      }
    }
    let center = NotificationCenter.default
    unhideObservers = [
      center.addObserver(
        forName: NSApplication.didUnhideNotification,
        object: nil,
        queue: .main,
        using: checkStillShown
      ),
      center.addObserver(
        forName: NSWindow.didDeminiaturizeNotification,
        object: nil,
        queue: .main,
        using: checkStillShown
      )
    ]
  }

  private func endHiding() {
    dispatch(.event(.cameBackWithWindow))
    windowHiddenWith = nil
    unhideObservers.forEach(NotificationCenter.default.removeObserver)
    unhideObservers = []
  }

  /// Finishes the dismissal of a paywall that's still hidden, but whose
  /// window has come back without it.
  private func finishDismissalIfGoneWhileHidden() {
    guard isHiddenWithWindow else {
      return
    }
    // Still attached where it was hidden: in that window, and the window
    // still on screen, hidden, or attached to the app's window.
    if let window = view.window,
      window === windowHiddenWith,
      view.superview != nil || window.contentView === view,
      window.isVisible
        || window.isHiddenBySystem
        || window.sheetParent != nil
        || window.parent != nil {
      return
    }
    finishDismissalWhileHidden()
  }

  /// AppKit sends no appearance calls to a paywall taken down while it's off
  /// screen with its window, so this runs the dismissal they'd have started.
  /// If the paywall is shown again before that dismissal finishes, the
  /// dismissal reports to its own presentation only.
  private func finishDismissalWhileHidden() {
    endHiding()
    dispatch(.event(.macCloseEnded))
    handleViewWillDisappear()
    handleViewDidDisappear()
    resumeDismissalContinuations()
  }
}
#endif
#endif
