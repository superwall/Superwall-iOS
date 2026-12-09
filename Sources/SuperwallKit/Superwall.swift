// swiftlint:disable file_length type_body_length

import Combine
import Foundation
import StoreKit

/// The primary class for integrating Superwall into your application. After configuring via
/// ``configure(apiKey:purchaseController:options:completion:)-52tke``, it provides access to
/// all its features via instance functions and variables.
@objcMembers
public final class Superwall: NSObject, ObservableObject {
  // MARK: - Public Properties

  /// The delegate that handles Superwall lifecycle events.
  public var delegate: SuperwallDelegate? {
    get {
      return dependencyContainer.delegateAdapter.swiftDelegate
    }
    set {
      dependencyContainer.delegateAdapter.swiftDelegate = newValue

      let configAttributes = dependencyContainer.makeConfigAttributes()
      Task {
        await track(configAttributes)
      }
    }
  }

  /// A `Task` that is associated with purchasing. This is used to prevent multiple purchases
  /// from occurring.
  private var purchaseTask: Task<Void, Never>?

  /// The Objective-C delegate that handles Superwall lifecycle events.
  @available(swift, obsoleted: 1.0)
  @objc(delegate)
  public var objcDelegate: SuperwallDelegateObjc? {
    get {
      return dependencyContainer.delegateAdapter.objcDelegate
    }
    set {
      dependencyContainer.delegateAdapter.objcDelegate = newValue

      let configAttributes = dependencyContainer.makeConfigAttributes()
      Task {
        await track(configAttributes)
      }
    }
  }

  /// Specifies the detail of the logs returned from the SDK to the console.
  public var logLevel: LogLevel {
    get {
      return options.logging.level
    }
    set {
      options.logging.level = newValue

      let configAttributes = dependencyContainer.makeConfigAttributes()
      Task {
        await track(configAttributes)
      }
    }
  }

  /// Controls which events are sent to the Superwall servers at runtime.
  ///
  /// Defaults to ``EventTrackingBehavior/all``. Update this at any point after
  /// ``configure(apiKey:purchaseController:options:completion:)-52tke`` to change event
  /// collection dynamically — for example, toggling to ``EventTrackingBehavior/none``
  /// after the user declines data collection in a GDPR consent flow.
  ///
  /// You can also set the initial value via ``SuperwallOptions/eventTrackingBehavior``
  /// before calling `configure`.
  public var eventTrackingBehavior: EventTrackingBehavior {
    get {
      return options.eventTrackingBehavior
    }
    set {
      let oldValue = options.eventTrackingBehavior
      options.eventTrackingBehavior = newValue

      if newValue != .none {
        dependencyContainer.mmpAttributionManager.startMatchIfEnabled()
      }

      // Enrichment is skipped while opted out, so fetch it now rather than at the
      // next config refresh.
      if oldValue == .none && newValue != .none {
        let deviceHelper = dependencyContainer.deviceHelper
        Task {
          try? await deviceHelper?.getEnrichment()
        }
      }

      Task {
        await dependencyContainer.placementsQueue.setTrackingBehavior(newValue)
        if oldValue == .none && newValue != .none {
          dependencyContainer.appSessionManager.eventTrackingWasTurnedOn()
        }
        // Re-send the device attributes once the queue has the new behavior. Leaving
        // `.none`, nothing was sent while opted out, such as an ad consent assignment
        // or an ATT answer. Any behavior other than `.all` also discards the queued
        // events (`PlacementsQueue.setTrackingBehavior`), which may include device
        // attributes already recorded as sent.
        if newValue != .none && (newValue != oldValue || newValue != .all) {
          await republishDeviceAttributes(onlyIfAdConsentChanged: false)
        }
      }

      #if canImport(WebKit)
      let behavior = newValue
      Task { @MainActor [weak self] in
        self?.paywallViewController?.webView.messageHandler
          .passEventTrackingBehaviorToWebView(behavior)
      }
      #endif

      // When opting out entirely, don't emit the config-attributes event. It
      // races the `setTrackingBehavior(.none)` Task above, so a flush could
      // transmit it before the queue's opt-out takes effect.
      if newValue == .none {
        return
      }

      let configAttributes = dependencyContainer.makeConfigAttributes()
      Task {
        await track(configAttributes)
      }
    }
  }

  /// The user's consent for how their data is used for advertising, which Superwall
  /// passes on with the conversions it uploads to Google Ads and Meta.
  ///
  /// If `adConsent` is never set, the SDK uses the consent stored by an IAB TCF consent
  /// banner when GDPR applies, and otherwise defaults to granted; apps with users in
  /// the EEA, UK or Switzerland that don't use a TCF banner should set it from their
  /// consent flow. Where the values came from is reported in the `adConsentSource`
  /// device attribute (`developer`, `tcf` or `default`).
  ///
  /// Both are reported as denied when the user has denied App Tracking Transparency
  /// or it's restricted, whatever `adConsent` is set to.
  ///
  /// You can also set the initial value via ``SuperwallOptions/adConsent``
  /// before calling `configure`.
  public var adConsent: AdConsent {
    get {
      return options.adConsent
    }
    set {
      options.adConsent = newValue

      let generation = adConsentUpdates.nextGeneration()
      let configAttributes = dependencyContainer.makeConfigAttributes()
      adConsentUpdates.enqueue { [weak self] in
        guard let self, self.adConsentUpdates.isCurrent(generation) else {
          return
        }
        await self.track(configAttributes)
        let deviceAttributes = await self.dependencyContainer.makeSessionDeviceAttributes()
        // A newer assignment, queued behind this one, sends its own snapshot.
        guard self.adConsentUpdates.isCurrent(generation) else {
          return
        }
        await self.track(InternalSuperwallEvent.DeviceAttributes(deviceAttributes: deviceAttributes))
      }
    }
  }

  /// Defines the products to override on any paywall by product name.
  ///
  /// You can override one or more products of your choosing. For example, this is how you would override the first and third product on a paywall:
  ///
  /// ```
  ///  overrideProductsByName: [
  ///    "primary": "firstProductId",
  ///    "tertiary": thirdProductId
  ///  ]
  /// ```
  ///
  /// This assumes that your products have the names "primary" and "tertiary" in the Paywall Editor.
  public var overrideProductsByName: [String: String]? {
    get {
      return options.paywalls.overrideProductsByName
    }
    set {
      options.paywalls.overrideProductsByName = newValue

      Task {
        let overrides = newValue?
          .map { ProductOverride.byId($0.value) }
        if let overrides = overrides {
          await dependencyContainer.storeKitManager.preloadOverrides(overrides)
        }
      }
    }
  }

  /// Sets the device locale identifier to use when evaluating audience filters and getting localized paywalls.
  ///
  /// This defaults to the `autoupdatingCurrent` locale identifier. However, you can set
  /// this to any locale identifier to override it. E.g. `en_GB`. This is typically used for testing
  /// purposes.
  ///
  /// You can also preview your paywall in different locales using
  /// [In-App Previews](https://docs.superwall.com/docs/in-app-paywall-previews).
  public var localeIdentifier: String? {
    get {
      return options.localeIdentifier
    }
    set {
      options.localeIdentifier = newValue

      let configAttributes = dependencyContainer.makeConfigAttributes()
      Task {
        await track(configAttributes)
      }
    }
  }

  /// Properties stored about the user, set using ``setUserAttributes(_:)``.
  public var userAttributes: [String: Any] {
    return dependencyContainer.identityManager.userAttributes
  }

  /// Attribution properties set using ``setIntegrationAttributes(_:)``.
  public var integrationAttributes: [String: String] {
    return dependencyContainer.attributionFetcher.integrationAttributes
  }

  /// The current user's id.
  ///
  /// If you haven't called ``identify(userId:options:)``,
  /// this value will return an anonymous user id which is cached to disk
  public var userId: String {
    return dependencyContainer.identityManager.userId
  }

  /// Indicates whether the user is logged in to Superwall.
  ///
  /// If you have previously called ``identify(userId:options:)``, this will
  /// return `true`.
  ///
  /// - Returns: A boolean indicating whether the user is logged in or not.
  public var isLoggedIn: Bool {
    return dependencyContainer.identityManager.isLoggedIn
  }

  #if canImport(WebKit)
  /// The presented paywall view controller.
  public var presentedViewController: PlatformViewController? {
    return dependencyContainer.paywallManager.presentedViewController
  }
  #endif

  /// The ``PaywallInfo`` object of the most recently presented view controller.
  ///
  /// Always `nil` on watchOS and tvOS, which can't show paywalls.
  public var latestPaywallInfo: PaywallInfo? {
    #if canImport(WebKit)
    let presentedPaywallInfo = dependencyContainer.paywallManager.presentedViewController?.info
    return presentedPaywallInfo ?? presentationItems.paywallInfo
    #else
    return nil
    #endif
  }

  /// A published property that indicates the configuration status of the SDK.
  ///
  /// This is ``ConfigurationStatus/pending`` when the SDK is yet to finish
  /// configuring. Upon successful configuration, it will change to ``ConfigurationStatus/configured``.
  /// On failure it will change to ``ConfigurationStatus/failed``.
  ///
  /// If you're using Combine or SwiftUI, you can subscribe or bind to this to get notified when the status changes.
  @Published
  public var configurationStatus: ConfigurationStatus = .pending

  /// A published property that indicates the subscription status of the user. If you're using a
  /// `PurchaseController`, you must set this.
  ///
  /// If you're using Combine or SwiftUI, you can subscribe or bind to it to get
  /// notified whenever it changes. The publisher only ever emits the merged
  /// status – never a value you assigned before granted entitlements were
  /// applied. Changes are delivered in the order they were made. Subscribers
  /// are usually called on the thread that changed the status, which is often
  /// a background one; when several threads change it at once, one of them
  /// delivers the others' changes too, and a slow subscriber holds those up.
  /// Use `receive(on:)` before updating UI, and don't block in a subscriber.
  ///
  /// Otherwise, you can check the delegate function
  /// ``SuperwallDelegate/subscriptionStatusDidChange(from:to:)``
  /// to receive a callback whenever the logical status changes.
  ///
  /// - Warning: If you've set ``grantedEntitlements``, they are merged into
  /// every value you assign here. Assigning `.inactive` does **not** remove
  /// them — the status stays active for as long as ``grantedEntitlements``
  /// contains an active entitlement. To revoke them, set
  /// ``grantedEntitlements`` to an empty set.
  @PublishedSubscriptionStatus
  public var subscriptionStatus: SubscriptionStatus = .unknown

  // MARK: - Subscription status state

  /// The status last handed to the SDK — device + web entitlements on the
  /// automatic path, or the developer's value with a purchase controller —
  /// before granted entitlements and test-mode overrides are merged in.
  /// ``subscriptionStatus`` is always derived from this, never the reverse,
  /// so clearing granted entitlements can recompute it.
  ///
  /// Read and written under `subscriptionStatusLock`, like ``subscriptionStatus``.
  var assignedSubscriptionStatus: SubscriptionStatus {
    get {
      subscriptionStatusLock.lock()
      defer {
        subscriptionStatusLock.unlock()
      }
      return lockedAssignedSubscriptionStatus
    }
    set {
      subscriptionStatusLock.lock()
      lockedAssignedSubscriptionStatus = newValue
      subscriptionStatusLock.unlock()
    }
  }
  private var lockedAssignedSubscriptionStatus: SubscriptionStatus = .unknown

  /// Serializes every read and write of the status across threads. Recursive so
  /// a subscriber that assigns the status from within an emission re-enters
  /// the pipeline instead of deadlocking.
  let subscriptionStatusLock = NSRecursiveLock()

  /// Merged statuses that have been stored but not yet emitted, oldest first.
  /// Guarded by `subscriptionStatusLock`.
  private var pendingSubscriptionStatusEmissions: [SubscriptionStatus] = []

  /// Whether a thread is currently emitting the pending statuses. Guarded by
  /// `subscriptionStatusLock`.
  private var isEmittingSubscriptionStatus = false

  /// Whether the one-time warning about granted entitlements overriding an
  /// `.inactive` assignment has been logged.
  var hasLoggedGrantedEntitlementsWarning = false

  /// Stores the merged status and queues it for emission. Only
  /// `publishSubscriptionStatus` calls this, with `subscriptionStatusLock`
  /// held; `emitSubscriptionStatus()` sends it once the lock is released.
  func storeMergedSubscriptionStatus(_ merged: SubscriptionStatus) {
    _subscriptionStatus.store(merged)
    pendingSubscriptionStatusEmissions.append(merged)
  }

  /// Emits every stored status to `$subscriptionStatus` subscribers in the
  /// order it was stored, with the lock released while subscribers run.
  ///
  /// One thread drains the queue at a time. A writer that stores while a
  /// drain is in progress returns straight away and the draining thread
  /// sends its value next, so each value is emitted once, none is emitted
  /// behind a newer one, and no writer ever waits on a subscriber. That last
  /// point is what stops a subscriber that blocks on another thread from
  /// deadlocking a writer on that thread.
  func emitSubscriptionStatus() {
    subscriptionStatusLock.lock()
    if isEmittingSubscriptionStatus {
      subscriptionStatusLock.unlock()
      return
    }
    isEmittingSubscriptionStatus = true
    subscriptionStatusLock.unlock()

    while true {
      subscriptionStatusLock.lock()
      if pendingSubscriptionStatusEmissions.isEmpty {
        isEmittingSubscriptionStatus = false
        subscriptionStatusLock.unlock()
        return
      }
      let next = pendingSubscriptionStatusEmissions.removeFirst()
      subscriptionStatusLock.unlock()

      objectWillChange.send()
      _subscriptionStatus.emit(next)
    }
  }

  /// Contains the latest information about all of the customer's purchase and subscription data.
  ///
  /// This is a published property, so you can subscribe to it to receive updates when it changes. Alternatively,
  /// you can use the delegate method ``SuperwallDelegate/customerInfoDidChange(from:to:)``
  /// or await an `AsyncStream` of changes via ``Superwall/customerInfoStream``.
  @Published
  public var customerInfo: CustomerInfo = .blank() {
    didSet {
      let resolved = resolvedCustomerInfo(customerInfo)
      if resolved != customerInfo {
        customerInfo = resolved
      }
    }
  }

  /// An `AsyncStream` of ``customerInfo`` changes, starting from the last known value.
  ///
  /// Alternatively, you can subscribe to the published variable ``customerInfo`` or use the delegate
  /// method ``SuperwallDelegate/customerInfoDidChange(from:to:)``.
  public var customerInfoStream: AsyncStream<CustomerInfo> {
    AsyncStream<CustomerInfo>(bufferingPolicy: .bufferingNewest(1)) { continuation in
      if !customerInfo.isPlaceholder {
        continuation.yield(customerInfo)
      }

      // Subscribe to all future non-nil updates
      let cancellable = $customerInfo
        .removeDuplicates()
        .sink { newInfo in
          continuation.yield(newInfo)
        }

      // Clean up when the stream finishes/cancels
      continuation.onTermination = { @Sendable _ in
        cancellable.cancel()
      }
    }
  }

  /// Gets properties stored about the device that are used in audience filters.
  public func getDeviceAttributes() async -> [String: Any] {
    return await dependencyContainer.deviceHelper.getTemplateDevice()
  }

  /// Returns the subscription status of the user.
  ///
  /// Check the delegate function
  /// ``SuperwallDelegateObjc/subscriptionStatusDidChange(from:to:)``
  /// to receive a callback every time it changes.
  @available(swift, obsoleted: 1.0)
  @objc(subscriptionStatus)
  public var subscriptionStatusObjc: SubscriptionStatusObjc {
    return subscriptionStatus.toObjc()
  }

  /// The ``Entitlement``s tied to the device.
  public var entitlements: EntitlementsInfo {
    return dependencyContainer.entitlementsInfo
  }

  /// The configured shared instance of ``Superwall``.
  ///
  /// - Warning: You must call ``configure(apiKey:purchaseController:options:completion:)-52tke``
  /// to initialize ``Superwall`` before using this.
  @objc(sharedInstance)
  public static var shared: Superwall {
    guard let superwall = superwall else {
      #if DEBUG
        // Code only executes when tests are running in a debug environment.
        // This avoids lots of irrelevent error messages printed to console about Superwall not
        // being configured, which slows down the tests.
        if ProcessInfo.processInfo.arguments.contains("SUPERWALL_UNIT_TESTS") {
          let superwall = Superwall()
          self.superwall = superwall
          return superwall
        }
      #endif
      Logger.debug(
        logLevel: .error,
        scope: .superwallCore,
        message: "Superwall has not been configured. Please call Superwall.configure()"
      )
      assertionFailure("Superwall has not been configured. Please call Superwall.configure()")
      return Superwall()
    }
    return superwall
  }

  /// A variable that is only `true` if ``shared`` is available for use.
  /// Gets set to `true` immediately after
  /// ``configure(apiKey:purchaseController:options:completion:)-52tke`` is
  /// called.
  @DispatchQueueBacked
  public private(set) static var isInitialized = false

  // MARK: - Non-public Properties
  private static var superwall: Superwall?

  #if canImport(WebKit)
  /// The presented paywall view controller.
  var paywallViewController: PaywallViewController? {
    return dependencyContainer.paywallManager.presentedViewController
  }
  #endif

  /// A convenience variable to access and change the paywall options that you passed
  /// to ``configure(apiKey:purchaseController:options:completion:)-52tke``.
  var options: SuperwallOptions {
    return dependencyContainer.configManager.options
  }

  /// Items involved in the presentation of paywalls.
  let presentationItems = PresentationItems()

  /// Serializes the device attribute updates that report ad consent.
  let adConsentUpdates = AdConsentUpdateQueue()

  /// Determines whether a paywall is being presented.
  public var isPaywallPresented: Bool {
    #if canImport(WebKit)
    return paywallViewController != nil
    #else
    return false
    #endif
  }

  /// Handles all dependencies.
  let dependencyContainer: DependencyContainer

  /// Runs register calls one at a time, in the order they came in.
  ///
  /// `register(placement:)` can be called from any thread, so the queue of
  /// register tasks has to be safe to add to from any thread.
  let registerTaskCoordinator = SerialTaskCoordinator()

  /// The integration attributes to send to the server when `appTransactionId`
  /// is available. Protected by a queue for thread safety.
  private var _enqueuedIntegrationAttributes: [IntegrationAttribute: String?]?
  private let enqueuedAttributesQueue = DispatchQueue(label: "com.superwall.enqueuedIntegrationAttributes")

  var enqueuedIntegrationAttributes: [IntegrationAttribute: String?]? {
    get {
      enqueuedAttributesQueue.sync { _enqueuedIntegrationAttributes }
    }
    set {
      enqueuedAttributesQueue.async { [weak self] in
        self?._enqueuedIntegrationAttributes = newValue
      }
    }
  }

  /// Atomically merges new attributes with existing enqueued attributes.
  private func mergeEnqueuedAttributes(_ newAttributes: [IntegrationAttribute: String?]) {
    enqueuedAttributesQueue.async { [weak self] in
      if self?._enqueuedIntegrationAttributes == nil {
        self?._enqueuedIntegrationAttributes = newAttributes
      } else {
        self?._enqueuedIntegrationAttributes?.merge(newAttributes) { _, new in new }
      }
    }
  }

  /// Drops the attributes waiting on the app transaction id that identify the
  /// person rather than the device.
  ///
  /// They were set for the user that `reset()` just replaced, so replaying them
  /// when the id arrives would hand someone else's identity to the new user —
  /// the same reason `AttributionFetcher.resetIntegrationAttributes()` drops
  /// them from the attributes it already holds.
  func resetEnqueuedIntegrationAttributes() {
    enqueuedAttributesQueue.sync {
      guard let enqueued = _enqueuedIntegrationAttributes else {
        return
      }
      let kept = enqueued.filter { $0.key.isInstallScoped }
      _enqueuedIntegrationAttributes = kept.isEmpty ? nil : kept
    }
  }

  // MARK: - Value Resolution

  private func resolvedCustomerInfo(
    _ info: CustomerInfo
  ) -> CustomerInfo {
    if let testModeManager = dependencyContainer.testModeManager,
      testModeManager.isTestMode,
      let override = testModeManager.overriddenCustomerInfo {
      return override
    }
    return info
  }

  // MARK: - Private Functions
  init(dependencyContainer: DependencyContainer = DependencyContainer()) {
    self.dependencyContainer = dependencyContainer
    super.init()
    dependencyContainer.identityManager.resetHandler = self
  }

  private convenience init(
    apiKey: String,
    purchaseController: PurchaseController? = nil,
    options: SuperwallOptions? = nil,
    completion: (() -> Void)?
  ) {
    let dependencyContainer = DependencyContainer(
      apiKey: apiKey,
      purchaseController: purchaseController,
      options: options
    )
    self.init(dependencyContainer: dependencyContainer)

    customerInfo = dependencyContainer.storage.get(LatestCustomerInfo.self) ?? .blank()

    setSubscriptionStatus(assigned: dependencyContainer.storage.get(SubscriptionStatusKey.self) ?? .unknown)
    dependencyContainer.entitlementsInfo.subscriptionStatusDidSet(subscriptionStatus)

    addListeners()

    // Recover any Stripe checkout that was pending when the app was killed.
    // Kicked off here rather than inside an initializer so the redeemer's
    // background poll can only ever see a fully-built dependency container.
    dependencyContainer.webEntitlementRedeemer.pollPendingStripeCheckoutOnColdLaunch()

    // This task runs on a background thread, even if called from a main thread.
    // This is because the function isn't marked to run on the main thread,
    // therefore, we don't need to make this detached.
    //
    // Note: we don't kick off Apple Search Ads attribution here — it requires
    // config to be loaded to know whether it's enabled. `AttributionPoster`
    // subscribes to `configState` and fires automatically once config arrives.
    Task {
      let hadTrackedAppInstallBeforeConfigure = dependencyContainer.storage.hasTrackedAppInstall()
      dependencyContainer.storage.recordAppInstall(trackPlacement: track)

      // The eligibility check has to run at launch whatever the config or
      // tracking setting says: it records that this install may be matched,
      // which a later launch relies on if this one ends before the match
      // completes. It runs before config is fetched so a paywall can't get
      // ahead of the match being marked as pending. Only the request itself
      // waits for config to enable the MMP.
      let shouldMatchInstall = dependencyContainer.storage.shouldAttemptInitialMMPInstallAttributionMatch(
        hadTrackedAppInstallBeforeConfigure: hadTrackedAppInstallBeforeConfigure,
        appInstalledAtString: dependencyContainer.deviceHelper.appInstalledAtString
      )
      if shouldMatchInstall {
        dependencyContainer.mmpAttributionManager.markMatchPending()
      }

      // Before the config fetch, so its enrichment request carries the link.
      dependencyContainer.deepLinkRouter.captureFirstSessionDeepLinkReceivedBeforeConfigure()

      async let fetchConfig: () = await dependencyContainer.configManager.fetchConfiguration()
      async let configureIdentity: () = await dependencyContainer.identityManager.configure()

      _ = await configureIdentity

      if shouldMatchInstall {
        dependencyContainer.mmpAttributionManager.matchInstallOnceEnabled { [weak dependencyContainer] in
          guard let dependencyContainer = dependencyContainer else {
            return nil
          }
          // Skip matching when the app has opted out of all event collection.
          // The `/api/match` call and the `acquisition_*` attribute writes
          // happen outside the event queue, so queue-level suppression
          // wouldn't catch them. It's tried again if the app opts back in.
          if dependencyContainer.configManager.options.eventTrackingBehavior == .none {
            return nil
          }
          #if canImport(WebKit)
          let advertiserTrackingEnabled =
            dependencyContainer.permissionHandler.checkTrackingPermission() == .granted
          #else
          // Install matching doesn't run on watchOS or tvOS.
          let advertiserTrackingEnabled = false
          #endif

          // We deliberately fire the match once and don't retry after ATT is
          // granted: the backend matches on IP + device fingerprint + time decay,
          // not IDFA, so a post-consent re-match wouldn't change the result. And
          // because matches are time-decayed and reads are latest-wins, a later
          // retry could only tie or worsen the earlier, better-timed match.
          // (`idfa`/`advertiserTrackingEnabled` are sent for downstream use, not
          // matching.)
          return dependencyContainer.storage.recordMMPInstallAttributionMatch {
            await dependencyContainer.mmpAttributionManager.matchInstall(
              idfa: dependencyContainer.attributionFetcher.identifierForAdvertisers,
              advertiserTrackingEnabled: advertiserTrackingEnabled,
              applicationTrackingEnabled: true
            )
          }
        }
      }

      _ = await fetchConfig

      await track(
        InternalSuperwallEvent.ConfigAttributes(
          options: dependencyContainer.configManager.options,
          hasExternalPurchaseController: purchaseController != nil,
          hasDelegate: delegate != nil
        )
      )

      await MainActor.run {
        completion?()
      }
    }
  }

  /// Listens to config.
  private func addListeners() {
    listenToConfig()
    listenToSubscriptionStatus()
    listenToCustomerInfo()
  }

  func listenToConfig() {
    dependencyContainer.configManager.configState
      .receive(on: DispatchQueue.main)
      .subscribe(
        Subscribers.Sink(
          receiveCompletion: { _ in },
          receiveValue: { [weak self] state in
            switch state {
            case .retrieving:
              self?.configurationStatus = .pending
            case .failed:
              self?.configurationStatus = .failed
            case .retrieved:
              self?.configurationStatus = .configured
            case .retrying:
              break
            }
          }
        ))
  }

  private func listenToCustomerInfo() {
    $customerInfo
      .removeDuplicates()
      .dropFirst()
      .scan((previous: customerInfo, current: customerInfo)) { previousPair, newStatus in
        // Shift the current value to previous, and set the new status as the current value
        (previous: previousPair.current, current: newStatus)
      }
      .receive(on: DispatchQueue.main)
      .subscribe(
        Subscribers.Sink(
          receiveCompletion: { _ in },
          receiveValue: { [weak self] statusPair in
            guard let self = self else {
              return
            }
            let oldValue = statusPair.previous
            let newValue = statusPair.current

            self.dependencyContainer.storage.save(newValue, forType: LatestCustomerInfo.self)

            Task {
              await self.dependencyContainer.delegateAdapter.customerInfoDidChange(
                from: oldValue,
                to: newValue
              )

              let event = InternalSuperwallEvent.CustomerInfoDidChange(
                fromCustomerInfo: oldValue,
                toCustomerInfo: newValue
              )
              await self.track(event)
            }
          }
        )
      )
  }

  /// Sets ``subscriptionStatus`` to an`unknown` state.
  @available(swift, obsoleted: 1.0)
  public func setUnknownSubscriptionStatus() {
    subscriptionStatus = .unknown
  }

  /// Sets ``subscriptionStatus`` to an`inactive` state.
  @available(swift, obsoleted: 1.0)
  public func setInactiveSubscriptionStatus() {
    subscriptionStatus = .inactive
  }

  /// Sets ``subscriptionStatus`` to an`active` state with the
  /// specified entitlements.
  @available(swift, obsoleted: 1.0)
  public func setActiveSubscriptionStatus(with entitlements: Set<Entitlement>) {
    subscriptionStatus = .active(entitlements)
  }

  // MARK: - Configuration
  /// Configures a shared instance of ``Superwall`` for use throughout your app.
  ///
  /// Call this as soon as your app finishes launching in `application(_:didFinishLaunchingWithOptions:)`.
  /// Check out [Configuring the SDK](https://docs.superwall.com/docs/configuring-the-sdk) for information about
  /// how to configure the SDK.
  ///
  /// - Parameters:
  ///   - apiKey: Your Public API Key that you can get from the Superwall dashboard settings. If you don't have
  ///   an account, you can [sign up for free](https://superwall.com/sign-up).
  ///   - purchaseController: An optional object that conforms to ``PurchaseController``. Implement this if you'd
  ///   like to handle all subscription-related logic yourself. You'll need to also set the ``subscriptionStatus`` every time the user's
  ///   entitlements change. You can read more about that in [Purchases and Subscription Status](https://docs.superwall.com/docs/advanced-configuration).
  ///   If `nil`, Superwall will handle all subscription-related logic itself.  Defaults to `nil`.
  ///   - options: An optional ``SuperwallOptions`` object which allows you to customise the appearance and behavior
  ///   of the paywall.
  ///   - completion: An optional completion handler that lets you know when Superwall has finished configuring.
  ///   Alternatively, you can subscribe to the published variable ``configurationStatus`` for a more explicit representation of the SDK's configuration status.
  /// - Returns: The configured ``Superwall`` instance.
  @discardableResult
  public static func configure(
    apiKey: String,
    purchaseController: PurchaseController? = nil,
    options: SuperwallOptions? = nil,
    completion: (() -> Void)? = nil
  ) -> Superwall {
    guard superwall == nil else {
      Logger.debug(
        logLevel: .warn,
        scope: .superwallCore,
        message:
          "Superwall.configure called multiple times. Please make sure you only call this once on app launch."
      )
      completion?()
      return shared
    }
    superwall = Superwall(
      apiKey: apiKey,
      purchaseController: purchaseController,
      options: options,
      completion: completion
    )

    Logger.debug(
      logLevel: .debug,
      scope: .superwallCore,
      message: "SDK Version - \(sdkVersion)"
    )

    isInitialized = true

    return shared
  }

  /// Objective-C-only function that configures a shared instance of ``Superwall`` for use throughout your app.
  ///
  /// Call this as soon as your app finishes launching in `application(_:didFinishLaunchingWithOptions:)`. Check out
  /// [Configuring the SDK](https://docs.superwall.com/docs/configuring-the-sdk) for information about how to configure the SDK.
  /// - Parameters:
  ///   - apiKey: Your Public API Key that you can get from the Superwall dashboard settings. If you don't have an account, you
  ///   can [sign up for free](https://superwall.com/sign-up).
  ///   - purchaseController: An optional object that conforms to ``PurchaseControllerObjc``. Implement this if you'd
  ///   like to handle all subscription-related logic yourself. You'll need to also set the ``subscriptionStatus`` every time the user's
  ///   entitlements change. You can read more about that in [Purchases and Subscription Status](https://docs.superwall.com/docs/advanced-configuration).
  ///   If `nil`, Superwall will handle all subscription-related logic itself.  Defaults to `nil`.
  ///   - options: A ``SuperwallOptions`` object which allows you to customise the appearance and behavior of the paywall.
  ///   - completion: An optional completion handler that lets you know when Superwall has finished configuring.
  /// - Returns: The configured ``Superwall`` instance.
  @discardableResult
  @available(swift, obsoleted: 1.0)
  public static func configure(
    apiKey: String,
    purchaseController: PurchaseControllerObjc? = nil,
    options: SuperwallOptions? = nil,
    completion: (() -> Void)? = nil
  ) -> Superwall {
    return objcConfigure(
      apiKey: apiKey,
      purchaseController: purchaseController,
      options: options,
      completion: completion
    )
  }

  /// Gets an array of all confirmed experiment assignments.
  ///
  /// - Returns: An array of ``Assignment`` objects.
  public func getAssignments() -> [Assignment] {
    let assignments = dependencyContainer.storage.getAssignments()
    return Array(assignments)
  }

  /// Confirms all experiment assignments and returns them in an array.
  ///
  /// This tracks ``SuperwallEvent/confirmAllAssignments`` in the delegate.
  ///
  /// Note that the assignments may be different when a placement is registered due to changes
  /// in user, placement, or device parameters used in audience filters.
  ///
  /// - Returns: An array of ``Assignment`` objects.
  public func confirmAllAssignments() async -> [Assignment] {
    _ = try? await dependencyContainer.configManager.configOrThrow()

    let confirmAllAssignments = InternalSuperwallEvent.ConfirmAllAssignments()
    await track(confirmAllAssignments)

    guard let triggers = dependencyContainer.configManager.config?.triggers else {
      return []
    }

    var assignments = dependencyContainer.storage.getAssignments()

    for trigger in triggers {
      let eventData = PlacementData(
        name: trigger.placementName,
        parameters: [:],
        createdAt: Date()
      )

      let presentationRequest = dependencyContainer.makePresentationRequest(
        .explicitTrigger(eventData),
        paywallOverrides: nil,
        isPaywallPresented: false,
        type: .confirmAllAssignments
      )

      if let assignment = await confirmAssignments(presentationRequest) {
        assignments.update(with: assignment)
      }
    }
    return Array(assignments)
  }

  /// Confirms all experiment assignments and returns them in an array.
  ///
  /// This tracks ``SuperwallEvent/confirmAllAssignments`` in the delegate.
  ///
  /// Note that the assignments may be different when a placement is registered due to changes
  /// in user, placement, or device parameters used in audience filters.
  ///
  /// - Parameter completion: A completion block that accepts an array of ``Assignment`` objects.
  public func confirmAllAssignments(completion: (([Assignment]) -> Void)? = nil) {
    Task {
      let result = await confirmAllAssignments()
      completion?(result)
    }
  }

  /// Objective-C-only function that configures a shared instance of ``Superwall`` for use throughout your app.
  ///
  /// Call this as soon as your app finishes launching in `application(_:didFinishLaunchingWithOptions:)`. Check out
  /// [Configuring the SDK](https://docs.superwall.com/docs/configuring-the-sdk) for information about how to
  /// configure the SDK.
  ///
  /// - Parameters:
  ///   - apiKey: Your Public API Key that you can get from the Superwall dashboard settings. If you don't have an account, you
  ///   can [sign up for free](https://superwall.com/sign-up).
  /// - Returns: The configured ``Superwall`` instance.
  @discardableResult
  @available(swift, obsoleted: 1.0)
  public static func configure(apiKey: String) -> Superwall {
    // Convenience method for objc
    return objcConfigure(apiKey: apiKey)
  }

  private static func objcConfigure(
    apiKey: String,
    purchaseController: PurchaseControllerObjc? = nil,
    options: SuperwallOptions? = nil,
    completion: (() -> Void)? = nil
  ) -> Superwall {
    guard superwall == nil else {
      Logger.debug(
        logLevel: .warn,
        scope: .superwallCore,
        message:
          "Superwall.configure called multiple times. Please make sure you only call this once on app launch."
      )
      completion?()
      return shared
    }

    // Force StoreKit 1 for Objective-C if they're using a purchase controller
    // or observing transactions.
    let options = options ?? SuperwallOptions()
    if purchaseController != nil || options.shouldObservePurchases {
      options.storeKitVersion = .storeKit1
    }

    superwall = Superwall(
      apiKey: apiKey,
      purchaseController: purchaseController.flatMap {
        PurchaseControllerObjcAdapter(objcController: $0)
      },
      options: options,
      completion: completion
    )
    return shared
  }

  /// Gets the ``StoreProduct``s for given product identifiers.
  ///
  /// - Parameter identifiers: A set of product identifiers.
  /// - Returns: A `Set` of ``StoreProduct``s.
  public func products(for identifiers: Set<String>) async -> Set<StoreProduct> {
    // Await config because we must have entitlements before fetching products.
    _ = try? await dependencyContainer.configManager.configOrThrow()

    let products = try? await dependencyContainer.productsManager.products(identifiers: identifiers)
    return products ?? []
  }

  /// Gets the ``StoreProduct``s for given product identifiers.
  ///
  /// - Parameters:
  ///   - identifiers: A set of product identifiers.
  ///   - completion: A completion block that accepts a `Set` of ``StoreProduct`` objects.
  public func products(
    for identifiers: Set<String>,
    completion: @escaping (Set<StoreProduct>) -> Void
  ) async {
    Task {
      let products = await products(for: identifiers)
      completion(products)
    }
  }

  // MARK: - Preloading

  /// Preloads all paywalls that the user may see based on campaigns and placements in your Superwall dashboard.
  ///
  /// To use this, first set ``PaywallOptions/shouldPreload``  to `false` when configuring the SDK. Then call this
  /// function when you would like preloading to begin.
  ///
  /// Note: This will not reload any paywalls you've already preloaded via ``preloadPaywalls(forPlacements:)``.
  public func preloadAllPaywalls() {
    dependencyContainer.configManager.preloadAllPaywalls()
  }

  /// Preloads paywalls for specific placements.
  ///
  /// To use this, first set ``PaywallOptions/shouldPreload``  to `false` when configuring the SDK. Then call this
  /// function when you would like preloading to begin.
  ///
  /// Note: This will not reload any paywalls you've already preloaded.
  /// - Parameter placements: A set of placement names whose paywalls you want to preload.
  public func preloadPaywalls(forPlacements placements: Set<String>) {
    dependencyContainer.configManager.preloadPaywalls(for: placements)
  }

  /// Unloads the paywalls for specific placements, freeing the memory they use.
  ///
  /// Use this when you've preloaded paywalls with ``preloadPaywalls(forPlacements:)`` that the user no longer
  /// needs, for example after they switch to a part of your app that shows different paywalls. An unloaded
  /// paywall loads again the next time it's preloaded or presented.
  ///
  /// Preloading and unloading happen in the order you call them, so an unload waits for any preloading you
  /// started before it. A paywall is unloaded even if another placement also shows it, so to swap one set of
  /// paywalls for another, unload the old placements and then preload the new ones.
  ///
  /// A paywall that's on screen stays loaded, as does one you got from
  /// ``getPaywall(forPlacement:params:paywallOverrides:delegate:)`` for as long as you hold on to it.
  ///
  /// Note: While ``PaywallOptions/shouldPreload`` is `true`, the SDK loads them again the next time it preloads
  /// by itself, such as when the config refreshes or after ``reset()``.
  /// - Parameter placements: A set of placement names whose paywalls you want to unload.
  public func unloadPaywalls(forPlacements placements: Set<String>) {
    dependencyContainer.configManager.unloadPaywalls(for: placements)
  }

  /// Unloads all paywalls, freeing the memory they use.
  ///
  /// An unloaded paywall loads again the next time it's preloaded or presented. Preloading and unloading happen
  /// in the order you call them, so an unload waits for any preloading that started before it.
  ///
  /// A paywall that's on screen stays loaded, as does one you got from
  /// ``getPaywall(forPlacement:params:paywallOverrides:delegate:)`` for as long as you hold on to it.
  ///
  /// Note: While ``PaywallOptions/shouldPreload`` is `true`, the SDK loads them again the next time it preloads
  /// by itself, such as when the config refreshes or after ``reset()``.
  public func unloadAllPaywalls() {
    dependencyContainer.configManager.unloadAllPaywalls()
  }

  /// Refreshes the configuration from the Superwall dashboard.
  ///
  /// This fetches the latest configuration from the server and updates any paywalls that have changed.
  /// Paywalls that have been removed or modified will be reloaded on next presentation.
  ///
  /// - Note: This is intended for development use only.
  public func refreshConfiguration() async {
    await dependencyContainer.configManager.refreshConfiguration(isUserInitiated: true)
  }

  /// Refreshes the configuration from the Superwall dashboard.
  ///
  /// This fetches the latest configuration from the server and updates any paywalls that have changed.
  /// Paywalls that have been removed or modified will be reloaded on next presentation.
  ///
  /// - Parameter completion: An optional completion block called when the refresh completes.
  /// - Note: This is intended for development use only.
  public func refreshConfiguration(completion: (() -> Void)? = nil) {
    Task {
      await refreshConfiguration()
      completion?()
    }
  }

  /// **For internal use only. Do not use this.**
  public func setPlatformWrapper(
    _ platformWrapper: String,
    version: String
  ) {
    dependencyContainer.deviceHelper.platformWrapper = platformWrapper
    dependencyContainer.deviceHelper.platformWrapperVersion = version

    Task {
      let deviceAttributes = await dependencyContainer.makeSessionDeviceAttributes()
      let deviceAttributesPlacement = InternalSuperwallEvent.DeviceAttributes(
        deviceAttributes: deviceAttributes)
      await track(deviceAttributesPlacement)
    }
  }

  /// Re-sends device attributes if the ad consent they report, its source or the ATT
  /// status has changed since they were last sent, such as after the user answers the
  /// ATT prompt or a consent banner mid-session. Never prompts. Returns whether it sent them.
  ///
  /// Goes through the same queue as ``adConsent`` assignments, so it can't overtake
  /// one. If an assignment is made while it waits, it defers to that.
  @discardableResult
  func republishDeviceAttributesIfAdConsentChanged() async -> Bool {
    return await republishDeviceAttributes(onlyIfAdConsentChanged: true)
  }

  /// Re-sends device attributes through the same queue as ``adConsent`` assignments.
  /// With `onlyIfAdConsentChanged`, it does so only when the reported ad consent, its
  /// source or the ATT status differs from what was last sent. Returns whether it sent them.
  @discardableResult
  func republishDeviceAttributes(onlyIfAdConsentChanged: Bool) async -> Bool {
    return await withCheckedContinuation { continuation in
      enqueueDeviceAttributesRepublish(onlyIfAdConsentChanged: onlyIfAdConsentChanged) {
        continuation.resume(returning: $0)
      }
    }
  }

  /// Queues a republish-if-changed without waiting for it. Called after every
  /// device attributes send, so consent that changed while that send was being
  /// built is sent too. Does nothing when the consent and the ATT status are unchanged.
  func reconcileAdConsentAfterPublish() {
    enqueueDeviceAttributesRepublish(onlyIfAdConsentChanged: true) { _ in }
  }

  private func enqueueDeviceAttributesRepublish(
    onlyIfAdConsentChanged: Bool,
    completion: @escaping @Sendable (Bool) -> Void
  ) {
    let generation = adConsentUpdates.currentGeneration
    adConsentUpdates.enqueue { [weak self] in
      guard
        let self,
        self.adConsentUpdates.isCurrent(generation),
        !onlyIfAdConsentChanged
          || self.dependencyContainer.deviceHelper.adConsentNeedsRepublish()
      else {
        completion(false)
        return
      }
      let deviceAttributes = await self.dependencyContainer.makeSessionDeviceAttributes()
      await self.track(InternalSuperwallEvent.DeviceAttributes(deviceAttributes: deviceAttributes))
      completion(true)
    }
  }

  /// Waits for every ad consent update queued so far to finish. For tests, so the
  /// work a test starts can't outlive it.
  func waitForPendingAdConsentUpdates() async {
    await withCheckedContinuation { continuation in
      adConsentUpdates.enqueue {
        continuation.resume()
      }
    }
  }

  /// Sets the user interface style, which overrides the system setting. Set to `nil` to revert
  /// back to using the system setting.
  public func setInterfaceStyle(to interfaceStyle: InterfaceStyle?) {
    updateInterfaceStyle(to: interfaceStyle)
  }

  /// Does the work of ``setInterfaceStyle(to:)``. Returns the device attributes
  /// send it starts, which tests wait on so it can't outlive them.
  @discardableResult
  func updateInterfaceStyle(to interfaceStyle: InterfaceStyle?) -> Task<Void, Never> {
    dependencyContainer.deviceHelper.interfaceStyleOverride = interfaceStyle
    #if canImport(WebKit)
    // A paywall on screen switches its background and status bar now, not the
    // next time it appears.
    Task { @MainActor [weak self] in
      self?.paywallViewController?.applyInterfaceStyle()
    }
    #endif
    return Task {
      let deviceAttributes = await dependencyContainer.makeSessionDeviceAttributes()
      await track(InternalSuperwallEvent.DeviceAttributes(deviceAttributes: deviceAttributes))
    }
  }

  /// Sets attributes for third-party integrations.
  ///
  /// - Parameter props: A dictionary keyed by ``IntegrationAttribute`` specifying
  /// properties to associate with the user or events for the given provider.
  public func setIntegrationAttributes(_ props: [IntegrationAttribute: String?]) {
    // The fetcher doesn't take the app transaction id, but it still has to wait
    // for one: setting attributes debounces a redeem, and the redeemer reads the
    // id for itself.
    guard ReceiptManager.appTransactionId != nil else {
      // Atomically merge with existing enqueued attributes
      mergeEnqueuedAttributes(props)
      return
    }
    enqueuedIntegrationAttributes = nil

    let props = props.reduce(into: [String: String?]()) { result, pair in
      result[pair.key.description] = pair.value
    }

    dependencyContainer.attributionFetcher.mergeIntegrationAttributes(attributes: props)
    setUserAttributes(props)
  }

  /// Sets a single attribute for third-party integrations.
  ///
  /// - Parameters:
  ///   - attribute: The ``IntegrationAttribute`` key specifying the integration provider.
  ///   - value: The value to associate with the attribute. Pass `nil` to remove the attribute.
  public func setIntegrationAttribute(_ attribute: IntegrationAttribute, _ value: String?) {
    // Waits for the app transaction id for the same reason as
    // `setIntegrationAttributes(_:)` above.
    guard ReceiptManager.appTransactionId != nil else {
      // Atomically merge with existing enqueued attributes
      mergeEnqueuedAttributes([attribute: value])
      return
    }
    enqueuedIntegrationAttributes = nil

    dependencyContainer.attributionFetcher.setIntegrationAttribute(
      attribute: attribute,
      value: value
    )
    setUserAttributes([attribute.description: value])
  }

  func dequeueIntegrationAttributes() {
    // Atomically get and clear the enqueued attributes
    let attributesToProcess = enqueuedAttributesQueue.sync {
      let attrs = _enqueuedIntegrationAttributes
      _enqueuedIntegrationAttributes = nil
      return attrs
    }

    if let attributesToProcess = attributesToProcess {
      setIntegrationAttributes(attributesToProcess)
    }
  }

  // MARK: - Deep Links
  /// Handles a deep link sent to your app to open a preview of your paywall.
  ///
  /// You can preview your paywall on-device before going live by utilizing paywall previews. This uses a deep link to render a
  /// preview of a paywall you've configured on the Superwall dashboard on your device. See
  /// [In-App Previews](https://docs.superwall.com/docs/in-app-paywall-previews) for
  /// more.
  ///
  /// The first deep link received during the first app session after install is
  /// also saved as the `firstDeepLinkUrl` user attribute. If you assign deep links
  /// to your App Store custom product pages, you can use this attribute to break
  /// down results and filter audiences by the product page that drove the install.
  /// If you've connected App Store Connect, the page's ID and name are saved as the
  /// `customProductPageId` and `customProductPageName` user attributes too.
  ///
  /// - Parameters:
  ///   - url: The URL of the deep link.
  /// - Returns: A `Bool` that is `true` if the deep link was handled.
  @available(*, deprecated, message: "Use the static method Superwall.handleDeepLink(_:) instead.")
  @discardableResult
  public func handleDeepLink(_ url: URL) -> Bool {
    return dependencyContainer.deepLinkRouter.route(url: url)
  }

  /// Handles a deep link sent to your app.
  ///
  /// This method handles several types of deep links:
  /// - **Paywall previews**: Preview paywalls on-device before going live. See
  ///   [In-App Previews](https://docs.superwall.com/docs/in-app-paywall-previews).
  /// - **Redemption codes**: Redeem web checkout codes via deep link.
  /// - **Superwall universal links**: Links in the format `*.superwall.app/app-link/*`.
  /// - **`deepLink_open` trigger**: Any deep link can trigger a paywall if you've configured
  ///   a `deepLink_open` trigger in your Superwall dashboard.
  ///
  /// The first deep link received during the first app session after install is
  /// also saved as the `firstDeepLinkUrl` user attribute. If you assign deep links
  /// to your App Store custom product pages, you can use this attribute to break
  /// down results and filter audiences by the product page that drove the install.
  /// If you've connected App Store Connect, the page's ID and name are saved as the
  /// `customProductPageId` and `customProductPageName` user attributes too.
  ///
  /// This method is designed to work in a handler chain pattern where multiple handlers
  /// process deep links. It returns `true` only for URLs that Superwall will handle,
  /// allowing other handlers to process non-Superwall URLs.
  ///
  /// - Parameter url: The URL of the deep link.
  /// - Returns: `true` if Superwall will handle this deep link, `false` otherwise.
  ///   When called before ``Superwall/configure(apiKey:purchaseController:options:completion:)``
  ///   completes, returns `true` only for recognized Superwall URL formats or if cached
  ///   config contains a `deepLink_open` trigger.
  @discardableResult
  public static func handleDeepLink(_ url: URL) -> Bool {
    if Superwall.isInitialized {
      let dependencyContainer = Superwall.shared.dependencyContainer
      if Superwall.shared.configurationStatus == .configured {
        return dependencyContainer.deepLinkRouter.route(url: url)
      }
      dependencyContainer.deepLinkRouter.captureFirstSessionDeepLink(
        beforeRouting: url,
        after: DeepLinkRouter.earliestDeepLink
      )
    }
    return DeepLinkRouter.storeDeepLink(url)
  }

  // MARK: - Paywall Spinner
  /// Toggles the paywall loading spinner on and off.
  ///
  /// Useful for when you want to do display a spinner when doing asynchronous work inside
  /// ``SuperwallDelegate/handleCustomPaywallAction(withName:)-b8fk``.
  /// - Parameters:
  ///   - isHidden: Toggles the paywall loading spinner on and off.
  public func togglePaywallSpinner(isHidden: Bool) {
    #if canImport(WebKit)
    Task { @MainActor in
      guard let paywallViewController = dependencyContainer.paywallManager.presentedViewController
      else {
        return
      }
      paywallViewController.togglePaywallSpinner(isHidden: isHidden)
    }
    #endif
  }

  // MARK: - Reset
  /// Resets the `userId`, on-device paywall assignments, and data stored
  /// by Superwall.
  ///
  /// - Note: ``grantedEntitlements`` are not reset — you own that bucket and
  /// its lifecycle. Set it again immediately after calling this if the next
  /// user shouldn't inherit the previous user's granted entitlements.
  public func reset() {
    dependencyContainer.identityManager.reset()
  }

  // MARK: - External Purchasing

  /// Initiates a purchase of a ``StoreProduct``.
  ///
  /// Use this function to purchase a ``StoreProduct``, regardless of whether you
  /// have a paywall or not. Superwall will handle the purchase with `StoreKit`
  /// and return the ``PurchaseResult``. You'll see the data associated with the
  /// purchase on the Superwall dashboard.
  ///
  /// - Parameter product: The ``StoreProduct`` you wish to purchase.
  /// - Returns: A ``PurchaseResult``.
  /// - Note: You only need to finish the transaction after this if you're providing a ``PurchaseController``
  /// when configuring the SDK. Otherwise ``Superwall`` will handle this for you.
  /// - Warning: You cannot use this function while also setting ``SuperwallOptions/shouldObservePurchases``
  /// to `true`.
  public func purchase(_ product: StoreProduct) async -> PurchaseResult {
    if options.shouldObservePurchases {
      Logger.debug(
        logLevel: .error,
        scope: .superwallCore,
        message: "You cannot make purchases using Superwall.shared.purchase(_:) while the "
          + "SuperwallOption shouldObservePurchases is set to true."
      )
      return .cancelled
    }
    return await dependencyContainer.transactionManager.purchase(.purchaseFunc(product))
  }

  /// Initiates a purchase of a `SKProduct`.
  ///
  /// Use this function to purchase any `SKProduct`, regardless of whether you
  /// have a paywall or not. Superwall will handle the purchase with `StoreKit`
  /// and return the ``PurchaseResult``. You'll see the data associated with the
  /// purchase on the Superwall dashboard.
  ///
  /// - Parameter product: The `SKProduct` you wish to purchase.
  /// - Returns: A ``PurchaseResult``.
  /// - Note: You only need to finish the transaction after this if you're providing a ``PurchaseController``
  /// when configuring the SDK. Otherwise ``Superwall`` will handle this for you.
  /// - Warning: You cannot use this function while also setting ``SuperwallOptions/shouldObservePurchases``
  /// to `true`.
  public func purchase(_ product: SKProduct) async -> PurchaseResult {
    if options.shouldObservePurchases {
      Logger.debug(
        logLevel: .error,
        scope: .superwallCore,
        message: "You cannot make purchases using Superwall.shared.purchase(_:) while the "
          + "SuperwallOption shouldObservePurchases is set to true."
      )
      return .cancelled
    }
    let storeProduct = StoreProduct(sk1Product: product)
    return await dependencyContainer.transactionManager.purchase(.purchaseFunc(storeProduct))
  }

  /// Initiates a purchase of a StoreKit 2 `Product`.
  ///
  /// Use this function to purchase any StoreKit 2 `Product`, regardless of whether you
  /// have a paywall or not. Superwall will handle the purchase with `StoreKit`
  /// and return the ``PurchaseResult``. You'll see the data associated with the
  /// purchase on the Superwall dashboard.
  ///
  /// - Parameter product: The StoreKit 2 `Product` you wish to purchase.
  /// - Returns: A ``PurchaseResult``.
  /// - Note: You only need to finish the transaction after this if you're providing a ``PurchaseController``
  /// when configuring the SDK. Otherwise ``Superwall`` will handle this for you.
  public func purchase(_ product: StoreKit.Product) async -> PurchaseResult {
    if options.shouldObservePurchases {
      Logger.debug(
        logLevel: .error,
        scope: .superwallCore,
        message: "You cannot make purchases using Superwall.shared.purchase(_:) while the "
          + "SuperwallOption shouldObservePurchases is set to true."
      )
      return .cancelled
    }
    let storeProduct = StoreProduct(sk2Product: product)
    return await dependencyContainer.transactionManager.purchase(.purchaseFunc(storeProduct))
  }

  /// Initiates a purchase of a ``StoreProduct``.
  ///
  /// Use this function to purchase any ``StoreProduct``, regardless of whether you
  /// have a paywall or not. Superwall will handle the purchase with `StoreKit`
  /// and return the ``PurchaseResult``. You'll see the data associated with the
  /// purchase on the Superwall dashboard.
  ///
  /// - Parameters:
  ///   - product: The ``StoreProduct`` you wish to purchase.
  ///   - completion: A completion block that is called when the purchase completes.
  ///   This accepts a ``PurchaseResult``.
  /// - Note: You only need to finish the transaction after this if you're providing a ``PurchaseController``
  /// when configuring the SDK. Otherwise ``Superwall`` will handle this for you.
  /// - Warning: You cannot use this function while also setting ``SuperwallOptions/shouldObservePurchases``
  ///  to `true`.
  public func purchase(
    _ product: StoreProduct,
    completion: @escaping (PurchaseResult) -> Void
  ) {
    Task {
      let result = await purchase(product)
      await MainActor.run {
        completion(result)
      }
    }
  }

  /// Initiates a purchase of a StoreKit 2 `Product`.
  ///
  /// Use this function to purchase any `Product`, regardless of whether you
  /// have a paywall or not. Superwall will handle the purchase with `StoreKit`
  /// and return the ``PurchaseResult``. You'll see the data associated with the
  /// purchase on the Superwall dashboard.
  ///
  /// - Parameters:
  ///   - product: The `SKProduct` you wish to purchase.
  ///   - completion: A completion block that is called when the purchase completes.
  ///   This accepts a ``PurchaseResult``.
  /// - Note: You only need to finish the transaction after this if you're providing a ``PurchaseController``
  /// when configuring the SDK. Otherwise ``Superwall`` will handle this for you.
  /// - Warning: You cannot use this function while also setting ``SuperwallOptions/shouldObservePurchases``
  /// to `true`.
  public func purchase(
    _ product: StoreKit.Product,
    completion: @escaping (PurchaseResult) -> Void
  ) {
    Task {
      let result = await purchase(product)
      await MainActor.run {
        completion(result)
      }
    }
  }

  /// Initiates a purchase of a `SKProduct`.
  ///
  /// Use this function to purchase any `SKProduct`, regardless of whether you
  /// have a paywall or not. Superwall will handle the purchase with `StoreKit`
  /// and return the ``PurchaseResult``. You'll see the data associated with the
  /// purchase on the Superwall dashboard.
  ///
  /// - Parameters:
  ///   - product: The `SKProduct` you wish to purchase.
  ///   - completion: A completion block that is called when the purchase completes.
  ///   This accepts a ``PurchaseResult``.
  /// - Note: You only need to finish the transaction after this if you're providing a ``PurchaseController``
  /// when configuring the SDK. Otherwise ``Superwall`` will handle this for you.
  /// - Warning: You cannot use this function while also setting ``SuperwallOptions/shouldObservePurchases``
  /// to `true`.
  public func purchase(
    _ product: SKProduct,
    completion: @escaping (PurchaseResult) -> Void
  ) {
    Task {
      let result = await purchase(product)
      await MainActor.run {
        completion(result)
      }
    }
  }

  /// Objective-C-only method. Initiates a purchase of a `SKProduct`.
  ///
  /// Use this function to purchase any `SKProduct`, regardless of whether you
  /// have a paywall or not. Superwall will handle the purchase with `StoreKit`
  /// and return the ``PurchaseResult``. You'll see the data associated with the
  /// purchase on the Superwall dashboard.
  ///
  /// - Parameters:
  ///   - product: The `SKProduct` you wish to purchase.
  ///   - completion: A completion block that is called when the purchase completes.
  ///   This accepts a ``PurchaseResult``.
  /// - Note: You only need to finish the transaction after this if you're providing a ``PurchaseController``
  /// when configuring the SDK. Otherwise ``Superwall`` will handle this for you.
  /// - Warning: You cannot use this function while also setting ``SuperwallOptions/shouldObservePurchases``
  /// to `true`.
  @available(swift, obsoleted: 1.0)
  public func purchase(
    _ product: SKProduct,
    completion: @escaping (PurchaseResultObjc) -> Void
  ) {
    purchase(product) { result in
      let objcResult = result.toObjc()
      completion(objcResult)
    }
  }

  /// Restores purchases.
  ///
  /// - Note: This could prompt the user to log in to their App Store account, so should only be performed
  /// on request of the user. Typically with a button in settings or near your purchase UI.
  /// - Returns: A ``RestorationResult`` object that defines if the restoration was successful or not.
  /// - Warning: A successful restoration does not mean that the user is subscribed, only that
  /// the restore  did not fail due to some error. If you aren't using a ``PurchaseController``, the user will
  /// see an alert if ``Superwall/subscriptionStatus`` is not ``SubscriptionStatus/active``
  /// after returning this value.
  public func restorePurchases() async -> RestorationResult {
    return await restorePurchases(presentsFailureAlert: true)
  }

  /// Restores purchases, optionally suppressing the SDK's own restore-failure alert.
  ///
  /// Used internally by callers — such as the Customer Center — that present their own
  /// restore-outcome UI and don't want the SDK's alert doubling up with theirs.
  ///
  /// - Parameter presentsFailureAlert: When `false`, suppresses the SDK's built-in
  ///   restore-failure alert on failure. Defaults to `true` for the public API.
  /// - Returns: A ``RestorationResult`` object that defines if the restoration was successful or not.
  func restorePurchases(presentsFailureAlert: Bool) async -> RestorationResult {
    // Await config because we must have entitlements before restoring.
    _ = try? await dependencyContainer.configManager.configOrThrow()
    let result = await dependencyContainer.transactionManager.tryToRestore(
      .external,
      presentsFailureAlert: presentsFailureAlert
    )
    return result
  }

  /// Restores purchases.
  ///
  /// - Note: This could prompt the user to log in to their App Store account, so should only be performed
  /// on request of the user. Typically with a button in settings or near your purchase UI.
  /// - Parameter completion: A completion block that is called when the restoration completes.
  ///   This accepts a ``RestorationResult``.
  /// - Warning: A successful restoration does not mean that the user is subscribed, only that
  /// the restore  did not fail due to some error. If you aren't using a ``PurchaseController``, the user will
  /// see an alert if ``Superwall/subscriptionStatus`` is not ``SubscriptionStatus/active``
  /// after returning this value.
  public func restorePurchases(completion: @escaping (RestorationResult) -> Void) {
    Task {
      let result = await restorePurchases()
      await MainActor.run {
        completion(result)
      }
    }
  }

  /// Objective-C-only method. Restores purchases.
  ///
  /// - Note: This could prompt the user to log in to their App Store account, so should only be performed
  /// on request of the user. Typically with a button in settings or near your purchase UI.
  /// - Parameter completion: A completion block that is called when the restoration completes.
  ///   This accepts a ``RestorationResultObjc``.
  /// - Warning: A successful restoration does not mean that the user is subscribed, only that
  /// the restore  did not fail due to some error. If you aren't using a ``PurchaseController``, the user will
  /// see an alert if ``Superwall/subscriptionStatus`` is not ``SubscriptionStatus/active``
  /// after returning this value.
  @available(swift, obsoleted: 1.0)
  public func restorePurchases(completion: @escaping (RestorationResultObjc) -> Void) {
    restorePurchases { result in
      completion(result.toObjc())
    }
  }

  // MARK: - CustomerInfo

  /// Gets the latest ``CustomerInfo``.
  ///
  /// If the customer info hasn't loaded yet, this waits for it. If the SDK can't
  /// load it, because configuration failed, or the calling task is cancelled,
  /// this returns the current, empty ``customerInfo``.
  ///
  /// - Returns: A ``CustomerInfo`` object.
  public func getCustomerInfo() async -> CustomerInfo {
    // If we already have a non-placeholder customerInfo, return it immediately
    if !customerInfo.isPlaceholder {
      return customerInfo
    }

    // The device's customer info loads once config is retrieved, so it never
    // arrives if config fails.
    let configManager: ConfigManager = dependencyContainer.configManager
    let configFailed = configManager.configState
      .first { configManager.isCurrentFailure($0) }
      .map { _ -> CustomerInfo? in nil }
      .catch { _ in Just(nil) }
    let loaded = $customerInfo
      .filter { !$0.isPlaceholder }
      .map { Optional($0) }

    // The stream ends early if the waiting task is cancelled.
    do {
      for try await newInfo in loaded.merge(with: configFailed).values {
        return newInfo ?? customerInfo
      }
    } catch {}
    return customerInfo
  }

  /// Gets the latest ``CustomerInfo``.
  ///
  /// - Parameter completion: A ``CustomerInfo`` object.
  public func getCustomerInfo(completion: @escaping (CustomerInfo) -> Void) {
    Task {
      let customerInfo = await getCustomerInfo()
      completion(customerInfo)
    }
  }

  /// Fetches the user's entitlements from Superwall and returns the updated ``CustomerInfo``.
  ///
  /// Unlike ``getCustomerInfo()``, which returns the cached value, this asks the server
  /// for the latest entitlements, even if they were fetched recently. Use it when your
  /// server has just reported a purchase to Superwall, for example one of a custom
  /// product sold through your own checkout, and you want the device to reflect it now.
  ///
  /// The fetched entitlements update ``customerInfo`` and ``entitlements``. If the fetch
  /// fails, this returns the same as ``getCustomerInfo()``. In test mode, nothing is
  /// fetched and the test mode customer info is returned.
  ///
  /// - Note: The SDK already refreshes entitlements after a custom product purchase that
  /// your ``PurchaseController`` reports as `.purchased`.
  ///
  /// - Returns: The updated ``CustomerInfo``.
  @discardableResult
  public func refreshCustomerInfo() async -> CustomerInfo {
    // Await config because it decides whether test mode is on.
    _ = try? await dependencyContainer.configManager.configOrThrow()
    if dependencyContainer.testModeManager?.isTestMode != true {
      await dependencyContainer.webEntitlementRedeemer.refreshWebEntitlements()
    }
    return await getCustomerInfo()
  }

  /// Fetches the user's entitlements from Superwall and returns the updated ``CustomerInfo``.
  ///
  /// Unlike ``getCustomerInfo(completion:)``, which returns the cached value, this asks the
  /// server for the latest entitlements, even if they were fetched recently. See
  /// ``refreshCustomerInfo()`` for details.
  ///
  /// - Parameter completion: Called with the updated ``CustomerInfo``.
  public func refreshCustomerInfo(completion: @escaping (CustomerInfo) -> Void) {
    Task {
      let customerInfo = await refreshCustomerInfo()
      completion(customerInfo)
    }
  }
}

// MARK: - PaywallViewControllerDelegate
#if canImport(WebKit)
extension Superwall: PaywallViewControllerEventDelegate {
  @MainActor
  // swiftlint:disable:next function_body_length
  func eventDidOccur(
    _ paywallEvent: PaywallWebEvent,
    on paywallViewController: PaywallViewController
  ) async {
    Logger.debug(
      logLevel: .debug,
      scope: .paywallViewController,
      message: "Event Did Occur",
      info: ["event": paywallEvent]
    )

    switch paywallEvent {
    case .closed:
      dismiss(
        paywallViewController,
        result: .declined,
        closeReason: .manualClose
      )
    case let .initiatePurchase(productId, shouldDismiss):
      if purchaseTask != nil {
        return
      }
      purchaseTask = Task {
        await dependencyContainer.transactionManager.purchase(
          .internal(productId, paywallViewController, shouldDismiss)
        )
        purchaseTask = nil
      }
      await purchaseTask?.value
    case .customStoreCheckout(let checkout):
      await runCustomStoreCheckoutStep {
        await self.dependencyContainer.customStoreCheckoutHandler.handle(
          checkout,
          paywallViewController: paywallViewController
        )
      }
    case .endCustomStoreCheckout:
      // Most paywalls have no checkout to end, so leave the purchase slot to
      // purchases unless this one does.
      guard await dependencyContainer.customStoreCheckoutHandler.isRunningCheckout(
        of: paywallViewController
      ) else {
        return
      }
      await runCustomStoreCheckoutStep {
        await self.dependencyContainer.customStoreCheckoutHandler.endCheckout(
          of: paywallViewController
        )
      }
    case .initiateRestore:
      await dependencyContainer.transactionManager.tryToRestore(.internal(paywallViewController))
    case .openedURL(let url):
      dependencyContainer.delegateAdapter.paywallWillOpenURL(url: url)
    case .openedUrlInSafari(let url):
      dependencyContainer.delegateAdapter.paywallWillOpenURL(url: url)
    case .openedDeepLink(let url):
      dependencyContainer.delegateAdapter.paywallWillOpenDeepLink(url: url)
    case .custom(let string):
      dependencyContainer.delegateAdapter.handleCustomPaywallAction(withName: string)
    case let .customPlacement(name: name, params: params):
      Task {
        let paramsDict = params.dictionaryValue
        let customPlacement = InternalSuperwallEvent.CustomPlacement(
          paywallInfo: paywallViewController.info,
          name: name,
          params: paramsDict
        )
        await Superwall.shared.track(customPlacement)
      }
    case .scheduleNotification(let notification):
      await NotificationScheduler.shared.scheduleNotifications(
        [notification],
        fromPaywallId: paywallViewController.paywall.identifier,
        factory: dependencyContainer
      )
    case let .userAttributesUpdated(attributes: attributes):
      // Attributes is an array of {key, value} objects, convert to dictionary
      var attributesDict: [String: Any] = [:]
      for attribute in attributes.arrayValue {
        if let key = attribute["key"].string {
          attributesDict[key] = attribute["value"].object
        }
      }
      dependencyContainer.identityManager.mergeUserAttributesAndNotify(attributesDict)
    case let .requestCallback(name, behavior, requestId, _):
      Logger.debug(
        logLevel: .debug,
        scope: .paywallViewController,
        message: "Custom callback requested",
        info: [
          "name": name,
          "behavior": behavior.rawValue,
          "requestId": requestId
        ]
      )
    }
  }

  /// Runs a custom store checkout step once any purchase in flight has finished,
  /// so it can't take over that purchase's state, and holds the purchase slot
  /// while it runs.
  @MainActor
  private func runCustomStoreCheckoutStep(_ step: @escaping () async -> Void) async {
    while let purchaseInFlight = purchaseTask {
      await purchaseInFlight.value
    }
    purchaseTask = Task {
      await step()
      purchaseTask = nil
    }
    await purchaseTask?.value
  }
}
#endif

// MARK: - IdentityResetHandling
extension Superwall: IdentityResetHandling {
  func attributesKeptAcrossReset() -> [String: Any?] {
    Self.attributesKeptAcrossReset(
      adServicesAttribution: dependencyContainer.attributionPoster.cachedAttribution(),
      acquisitionAttributes: dependencyContainer.mmpAttributionManager.cachedAcquisitionAttributes(),
      integrationAttributes: dependencyContainer.attributionFetcher.integrationAttributesKeptAcrossReset(),
      firstDeepLinkAttributes: dependencyContainer.deepLinkRouter.firstDeepLinkAttributesKeptAcrossReset()
    )
  }

  /// Combines what a new user keeps across a reset, cleaned as
  /// `setUserAttributes(_:)` cleans attributes. Later sources win a clash.
  ///
  /// - Parameters:
  ///   - adServicesAttribution: The cached ASA attribution. Install-scoped;
  ///     AdServices state lives in app-specific storage and survives a reset.
  ///   - acquisitionAttributes: The cached MMP `acquisition_*` payload, also
  ///     install-scoped. The new user gets it rather than a new match: the
  ///     backend only matches within the 7-day install window, so a logout
  ///     after that would otherwise leave the new user without attributes.
  ///   - integrationAttributes: The install-scoped half of the integration
  ///     attributes and the device identifiers. The other half describes the
  ///     person signing out.
  ///   - firstDeepLinkAttributes: The first deep link of the first app session
  ///     and the custom product page it belongs to. Install-scoped.
  static func attributesKeptAcrossReset(
    adServicesAttribution: [String: Any],
    acquisitionAttributes: [String: Any],
    integrationAttributes: [String: Any?],
    firstDeepLinkAttributes: [String: Any]
  ) -> [String: Any?] {
    var kept: [String: Any?] = [:]
    for (key, value) in adServicesAttribution {
      kept[key] = value
    }
    for (key, value) in acquisitionAttributes {
      kept[key] = value
    }
    for (key, value) in integrationAttributes {
      kept[key] = value
    }
    for (key, value) in firstDeepLinkAttributes {
      kept[key] = value
    }
    return sanitizedUserAttributes(kept)
  }

  func identityDidReset() {
    if !grantedEntitlements.isEmpty {
      Logger.debug(
        logLevel: .warn,
        scope: .grantedEntitlements,
        message: "The user was reset but grantedEntitlements persist across reset() "
          + "and identify(). Set grantedEntitlements again if the new user shouldn't inherit them."
      )
    }
    // Cancel any in-flight attribution post before wiping its storage, so a
    // late-completing post can't race the new user's state.
    dependencyContainer.attributionPoster.cancelInFlight()
    dependencyContainer.storage.reset()

    // Drops the person-scoped integration attributes and saves the rest
    // again, since the wipe above deleted them from disk.
    dependencyContainer.attributionFetcher.resetIntegrationAttributes()
    resetEnqueuedIntegrationAttributes()

    #if canImport(WebKit)
    dependencyContainer.paywallManager.resetCache()
    #endif
    presentationItems.reset()
    Task {
      await dependencyContainer.configManager.reset()
      await Superwall.shared.track(InternalSuperwallEvent.Reset())

      #if os(iOS) || os(macOS) || os(visionOS)
        await dependencyContainer.attributionPoster.getAdServicesTokenIfNeeded()
      #endif
    }
  }
}
