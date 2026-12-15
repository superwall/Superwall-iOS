//
//  File.swift
//
//
//  Created by Yusuf Tör on 23/12/2022.
//
// swiftlint:disable function_body_length file_length

#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Combine
import UserNotifications

/// Contains all of the SDK's core utility objects that are normally directly injected as dependencies.
///
/// This conforms to protocol factory methods which can be used to make objects that have
/// dependencies injected into them.
///
/// Objects only need `unowned` references to the dependencies injected into them because
/// `DependencyContainer` is owned by the `Superwall` class.
final class DependencyContainer {
  // swiftlint:disable implicitly_unwrapped_optional
  var configManager: ConfigManager!
  var identityManager: IdentityManager!
  var storeKitManager: StoreKitManager!
  var appSessionManager: AppSessionManager!
  var tcfConsentObserver: TCFConsentObserver!
  var storage: Storage!
  var network: Network!
  var paywallManager: PaywallManager!
  var paywallRequestManager: PaywallRequestManager!
  var deviceHelper: DeviceHelper!
  var placementsQueue: PlacementsQueue!
  #if canImport(WebKit)
  var debugManager: DebugManager!
  #endif
  var api: Api!
  var transactionManager: TransactionManager!
  #if canImport(WebKit)
  var customStoreCheckoutHandler: CustomStoreCheckoutHandler!
  #endif
  var delegateAdapter: SuperwallDelegateAdapter!
  var purchaseManager: PurchaseManager!
  var receiptManager: ReceiptManager!
  var purchaseController: PurchaseController!
  var productsManager: ProductsManager!
  var entitlementsInfo: EntitlementsInfo!
  var attributionPoster: AttributionPoster!
  var mmpAttributionManager: MMPAttributionManager!
  var webEntitlementRedeemer: WebEntitlementRedeemer!
  var deepLinkRouter: DeepLinkRouter!
  var attributionFetcher: AttributionFetcher!
  var testModeManager: TestModeManager!
  var notificationTokenManager: NotificationTokenManager!
  #if canImport(WebKit)
  let permissionHandler = PermissionHandler()
  #endif
  let customCallbackRegistry = CustomCallbackRegistry()
  // swiftlint:enable implicitly_unwrapped_optional
  let paywallArchiveManager = PaywallArchiveManager()

  #if canImport(WebKit)
  private var _customerCenterManager: CustomerCenterManager?

  /// Builds the dependencies backing the Customer Center and owns its presentation state.
  ///
  /// Built lazily on first access rather than in `init`, since `DependencyContainer.init` is not
  /// itself main-actor-isolated (many test suites, and potentially host apps, construct it off the
  /// main thread), while `CustomerCenterManager` is `@MainActor`. All production call sites
  /// (`Superwall.presentCustomerCenter`/`dismissCustomerCenter`/the Objective-C variant) are
  /// themselves `@MainActor`, so this accessor is only ever reached from the main actor.
  @MainActor
  var customerCenterManager: CustomerCenterManager {
    if let manager = _customerCenterManager {
      return manager
    }
    let manager = CustomerCenterManager(container: self)
    _customerCenterManager = manager
    return manager
  }

  #endif
  /// Whether the debugger is open. watchOS and tvOS have no debugger.
  var isDebuggerLaunchedNow: Bool {
    #if canImport(WebKit)
    return debugManager.isDebuggerLaunched
    #else
    return false
    #endif
  }

  init(
    apiKey: String = "",
    purchaseController controller: PurchaseController? = nil,
    options: SuperwallOptions? = nil,
    cache: Cache = .makeDefault()
  ) {
    delegateAdapter = SuperwallDelegateAdapter()
    storage = Storage(factory: self, cache: cache)
    storage.configure(apiKey: apiKey)
    entitlementsInfo = EntitlementsInfo(
      storage: storage,
      delegateAdapter: delegateAdapter
    )
    let options = options ?? SuperwallOptions()

    // In test environments, always bypass the app transaction check
    if TestModeManager.isTestEnvironment {
      options.shouldBypassAppTransactionCheck = true
    }

    productsManager = ProductsManager(
      entitlementsInfo: entitlementsInfo,
      storeKitVersion: options.storeKitVersion
    )
    network = Network(
      options: options,
      factory: self
    )
    storeKitManager = StoreKitManager(productsManager: productsManager)

    purchaseController = controller ?? AutomaticPurchaseController(factory: self, entitlementsInfo: entitlementsInfo)

    receiptManager = ReceiptManager(
      storeKitVersion: options.storeKitVersion,
      shouldBypassAppTransactionCheck: options.shouldBypassAppTransactionCheck,
      productsManager: productsManager,
      receiptDelegate: purchaseController as? ReceiptDelegate,
      factory: self,
      storage: storage
    )

    webEntitlementRedeemer = WebEntitlementRedeemer(
      network: network,
      storage: storage,
      entitlementsInfo: entitlementsInfo,
      delegate: delegateAdapter,
      purchaseController: purchaseController,
      receiptManager: receiptManager,
      factory: self
    )

    paywallRequestManager = PaywallRequestManager(
      storeKitManager: storeKitManager,
      network: network,
      factory: self
    )
    paywallManager = PaywallManager(
      factory: self,
      paywallRequestManager: paywallRequestManager
    )

    api = Api(networkEnvironment: options.networkEnvironment)

    deviceHelper = DeviceHelper(
      api: api,
      storage: storage,
      network: network,
      entitlementsInfo: entitlementsInfo,
      receiptManager: receiptManager,
      factory: self
    )

    configManager = ConfigManager(
      options: options,
      storeKitManager: storeKitManager,
      storage: storage,
      network: network,
      paywallManager: paywallManager,
      deviceHelper: deviceHelper,
      entitlementsInfo: entitlementsInfo,
      webEntitlementRedeemer: webEntitlementRedeemer,
      factory: self
    )

    attributionFetcher = AttributionFetcher(
      storage: storage,
      deviceHelper: deviceHelper,
      webEntitlementRedeemer: webEntitlementRedeemer
    )

    attributionPoster = AttributionPoster(
      storage: storage,
      network: network,
      configManager: configManager,
      attributionFetcher: attributionFetcher
    )

    placementsQueue = PlacementsQueue(
      network: network,
      configManager: configManager
    )

    identityManager = IdentityManager(
      deviceHelper: deviceHelper,
      storage: storage,
      sdkContext: AppSdkContext(configManager: configManager),
      webEntitlementRedeemer: webEntitlementRedeemer
    ) { [weak self] newAttributes in
      Task { @MainActor in
        self?.delegateAdapter.userAttributesDidChange(newAttributes: newAttributes)
      }
    }

    // Created after `identityManager` since it reads the current user's
    // attributes when merging install-attribution results.
    mmpAttributionManager = MMPAttributionManager(
      network: network,
      storage: storage,
      identityManager: identityManager,
      configManager: configManager
    )

    testModeManager = TestModeManager(
      identityManager: identityManager,
      deviceHelper: deviceHelper,
      storage: storage,
      statusSink: SuperwallTestModeStatusSink(
        hasExternalPurchaseController: { [unowned self] in
          self.makeHasExternalPurchaseController()
        },
        grantedEntitlements: { [unowned self] in
          self.entitlementsInfo.granted
        }
      )
    )

    deviceHelper.testModeManager = testModeManager

    notificationTokenManager = makeNotificationTokenManager()

    appSessionManager = AppSessionManager(
      configManager: configManager,
      identityManager: identityManager,
      storage: storage,
      delegate: self
    )

    tcfConsentObserver = TCFConsentObserver()

    #if canImport(WebKit)
    debugManager = DebugManager(
      storage: storage,
      factory: self
    )
    deepLinkRouter = DeepLinkRouter(
      webEntitlementRedeemer: webEntitlementRedeemer,
      debugManager: debugManager,
      configManager: configManager,
      storage: storage,
      identityManager: identityManager
    )
    #else
    deepLinkRouter = DeepLinkRouter(
      webEntitlementRedeemer: webEntitlementRedeemer,
      configManager: configManager,
      storage: storage,
      identityManager: identityManager
    )
    #endif
    purchaseManager = PurchaseManager(
      storeKitVersion: options.storeKitVersion,
      storeKitManager: storeKitManager,
      receiptManager: receiptManager,
      identityManager: identityManager,
      storage: storage,
      factory: self
    )

    transactionManager = TransactionManager(
      storeKitManager: storeKitManager,
      receiptManager: receiptManager,
      purchaseController: purchaseController,
      placementsQueue: placementsQueue,
      purchaseManager: purchaseManager,
      productsManager: productsManager,
      postPurchaseRedeemer: webEntitlementRedeemer,
      factory: self
    )
    #if canImport(WebKit)
    customStoreCheckoutHandler = CustomStoreCheckoutHandler(
      transactionManager: transactionManager,
      storeKitManager: storeKitManager,
      factory: self
    )
    #endif
  }
}

// MARK: - Notifications
extension DependencyContainer {
  private func makeNotificationTokenManager() -> NotificationTokenManager {
    return NotificationTokenManager(
      storage: storage,
      notificationSettings: {
        let settings: UNNotificationSettings = await UNUserNotificationCenter.current().notificationSettings()
        return NotificationSettingsSnapshot(settings)
      },
      hasConfig: { [weak configManager] in
        configManager?.config != nil
      },
      isFeatureEnabled: { [weak configManager] in
        configManager?.config?.featureFlags.userNotifications == true
      },
      isTrackingAllowed: { [weak configManager] in
        guard let configManager = configManager else {
          return false
        }
        return configManager.options.eventTrackingBehavior != .none
      },
      identity: { [weak identityManager] in
        NotificationTokenManager.Identity(
          aliasId: identityManager?.aliasId ?? "",
          appUserId: identityManager?.appUserId
        )
      },
      deviceId: { [weak deviceHelper] in deviceHelper?.vendorId ?? "" },
      track: { event, onDelivery in
        await Superwall.shared.track(event, onDelivery: onDelivery).isQueuedForSending
      },
      appVersion: deviceHelper.appVersion,
      sdkVersion: sdkVersion
    )
  }
}

// MARK: - IdentityFactory
extension DependencyContainer: IdentityFactory {
  func makeIdentityInfo() -> IdentityInfo {
    return IdentityInfo(
      aliasId: identityManager.aliasId,
      appUserId: identityManager.appUserId
    )
  }

  func makeIdentityManager() -> IdentityManager {
    return identityManager
  }
}

extension DependencyContainer: TransactionManagerFactory {
  func makeTransactionManager() -> TransactionManager {
    return transactionManager
  }
}

// MARK: - TestModeManagerFactory
extension DependencyContainer: TestModeManagerFactory {
  func makeTestModeManager() -> TestModeManager {
    return testModeManager
  }
}

#if canImport(WebKit)
// MARK: - CacheFactory
extension DependencyContainer: CacheFactory {
  func makeCache() -> PaywallViewControllerCache {
    return PaywallViewControllerCache(deviceLocaleString: deviceHelper.localeIdentifier)
  }
}

#endif
// MARK: - PaywallArchiveManagerFactory
extension DependencyContainer: PaywallArchiveManagerFactory {
  func makePaywallArchiveManager() -> PaywallArchiveManager {
    return paywallArchiveManager
  }
}

// MARK: - DeviceInfofactory
extension DependencyContainer: DeviceHelperFactory {
  func makeDeviceInfo() -> DeviceInfo {
    return DeviceInfo(
      appInstalledAtString: deviceHelper.appInstalledAtString,
      locale: deviceHelper.localeIdentifier
    )
  }

  func makeIsSandbox() -> Bool {
    if testModeManager.isTestMode {
      return true
    }
    return deviceHelper.isSandbox == "true"
  }

  func makeSessionDeviceAttributes() async -> [String: Any] {
    var attributes = await deviceHelper.getTemplateDevice()
    attributes["utcDate"] = nil
    attributes["localDate"] = nil
    attributes["localDate"] = nil
    attributes["localTime"] = nil
    attributes["utcTime"] = nil
    attributes["utcDateTime"] = nil
    attributes["localDateTime"] = nil

    return attributes
  }
}

// MARK: - DeviceInfofactory
extension DependencyContainer: LocaleIdentifierFactory {
  func makeLocaleIdentifier() -> String? {
    return configManager.options.localeIdentifier
  }
}

#if canImport(WebKit)
// MARK: - ViewControllerFactory
extension DependencyContainer: ViewControllerFactory {
  @MainActor
  func makePaywallViewController(
    for paywall: Paywall,
    withCache cache: PaywallViewControllerCache?,
    withPaywallArchiveManager archiveManager: PaywallArchiveManager?,
    delegate: PaywallViewControllerDelegateAdapter?
  ) -> PaywallViewController {
    let messageHandler = PaywallMessageHandler(
      receiptManager: receiptManager,
      factory: self,
      permissionHandler: permissionHandler,
      customCallbackRegistry: customCallbackRegistry
    )
    let webView = SWWebView(
      isiOSAppOnMac: deviceHelper.isiOSAppOnMac,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: paywall.onDeviceCache == .enabled,
      factory: self
    )
    let paywallViewController = PaywallViewController(
      paywall: paywall,
      eventDelegate: Superwall.shared,
      delegate: delegate,
      deviceHelper: deviceHelper,
      factory: self,
      storage: storage,
      network: network,
      webView: webView,
      webEntitlementRedeemer: webEntitlementRedeemer,
      cache: cache,
      paywallArchiveManager: paywallArchiveManager,
      customCallbackRegistry: customCallbackRegistry
    )

    webView.delegate = paywallViewController
    messageHandler.delegate = paywallViewController

    return paywallViewController
  }

  #if !os(macOS)
  @MainActor
  func makeDebugViewController(withDatabaseId id: String?) -> DebugViewController {
    let viewController = DebugViewController(
      storeKitManager: storeKitManager,
      network: network,
      paywallRequestManager: paywallRequestManager,
      paywallManager: paywallManager,
      debugManager: debugManager,
      factory: self
    )
    viewController.paywallDatabaseId = id
    viewController.modalPresentationStyle = .overFullScreen
    return viewController
  }
  #endif
}

extension DependencyContainer: VariablesFactory {
  func makeJsonVariables(
    products: [ProductVariable]?,
    computedPropertyRequests: [ComputedPropertyRequest],
    placement: PlacementData?,
    interfaceStyle: String?
  ) async -> JSON {
    var templateDeviceDict = await deviceHelper.getDeviceAttributes(
      since: placement,
      computedPropertyRequests: computedPropertyRequests
    )
    if let interfaceStyle = interfaceStyle {
      templateDeviceDict["interfaceStyle"] = interfaceStyle
    }

    return Variables(
      products: products,
      params: placement?.parameters,
      userAttributes: identityManager.userAttributes,
      templateDeviceDictionary: templateDeviceDict
    ).templated()
  }
}

#endif
// MARK: - PaywallRequestFactory
extension DependencyContainer: RequestFactory {
  func makePaywallRequest(
    placementData: PlacementData? = nil,
    responseIdentifiers: ResponseIdentifiers,
    overrides: PaywallRequest.Overrides? = nil,
    isDebuggerLaunched: Bool,
    presentationSourceType: String?
  ) -> PaywallRequest {
    return PaywallRequest(
      placementData: placementData,
      responseIdentifiers: responseIdentifiers,
      overrides: overrides ?? PaywallRequest.Overrides(),
      isDebuggerLaunched: isDebuggerLaunched,
      presentationSourceType: presentationSourceType,
      retryCount: 6
    )
  }

  func makePresentationRequest(
    _ presentationInfo: PresentationInfo,
    paywallOverrides: PaywallOverrides? = nil,
    presenter: PlatformViewController? = nil,
    isDebuggerLaunched: Bool? = nil,
    isPaywallPresented: Bool,
    type: PresentationRequestType
  ) -> PresentationRequest {
    return PresentationRequest(
      presentationInfo: presentationInfo,
      presenter: presenter,
      paywallOverrides: paywallOverrides,
      flags: .init(
        isDebuggerLaunched: isDebuggerLaunched ?? isDebuggerLaunchedNow,
        subscriptionStatus: Superwall.shared.$subscriptionStatus.eraseToAnyPublisher(),
        isPaywallPresented: isPaywallPresented,
        type: type
      )
    )
  }
}

// MARK: - ApiFactory
extension DependencyContainer: ApiFactory {
  func makeHeaders(
    fromRequest request: URLRequest,
    isForDebugging: Bool,
    requestId: String
  ) async -> [String: String] {
    let key = isForDebugging ? storage.debugKey : storage.apiKey
    let auth = "Bearer \(key)"
    let headers = [
      "Authorization": auth,
      "X-Platform": "iOS",
      "X-Platform-Environment": "SDK",
      "X-Platform-Wrapper": deviceHelper.platformWrapper ?? "",
      "X-App-User-ID": identityManager.appUserId ?? "",
      "X-Alias-ID": identityManager.aliasId,
      "X-URL-Scheme": deviceHelper.urlScheme,
      "X-Vendor-ID": deviceHelper.vendorId,
      "X-App-Version": deviceHelper.appVersion,
      "X-OS-Version": deviceHelper.osVersion,
      "X-Device-Model": deviceHelper.model,
      "X-Device-Locale": deviceHelper.localeIdentifier,
      "X-Device-Language-Code": deviceHelper.languageCode,
      "X-Device-Currency-Code": deviceHelper.currencyCode,
      "X-Device-Currency-Symbol": deviceHelper.currencySymbol,
      "X-Device-Timezone-Offset": deviceHelper.secondsFromGMT,
      "X-App-Install-Date": deviceHelper.appInstalledAtString,
      "X-Radio-Type": deviceHelper.radioType,
      "X-Device-Interface-Style": deviceHelper.interfaceStyle,
      "X-SDK-Version": sdkVersion,
      "X-Request-Id": requestId,
      "X-Bundle-ID": deviceHelper.bundleId,
      "X-Low-Power-Mode": deviceHelper.isLowPowerModeEnabled,
      "X-Is-Sandbox": deviceHelper.isSandbox,
      "X-Static-Config-Build-Id": configManager.config?.buildId ?? "",
      "X-Current-Time": Date().isoString,
      "X-Retry-Count": "\(configManager.configRetryCount)",
      "X-Entitlements": activeEntitlementIds,
      "Content-Type": "application/json"
    ]
    return headers
  }

  func makeDefaultComponents(host: EndpointHost) -> ApiHostConfig {
    return api.getConfig(host: host)
  }

  private var activeEntitlementIds: String {
    return entitlementsInfo.active.map { $0.id }.joined(separator: ",")
  }

  /// The user that events tracked now belong to, with the entitlements they
  /// have.
  func makeEventIdentity() -> EventIdentity {
    var eventIdentity = identityManager.eventIdentity
    while true {
      eventIdentity.activeEntitlementIds = activeEntitlementIds
      // The user and their entitlements are kept in different places. If the
      // user was replaced while the entitlements were read, they may be the
      // new user's, so both are read again.
      let latestIdentity = identityManager.eventIdentity
      if latestIdentity.aliasId == eventIdentity.aliasId {
        return eventIdentity
      }
      eventIdentity = latestIdentity
    }
  }
}

// MARK: - Audience Filter Params
extension DependencyContainer: AudienceFilterAttributesFactory {
  func makeAudienceFilterAttributes(
    forPlacement placement: PlacementData?,
    withComputedProperties computedPropertyRequests: [ComputedPropertyRequest]
  ) async -> [String: Any] {
    var userAttributes = identityManager.userAttributes
    userAttributes["isLoggedIn"] = identityManager.isLoggedIn

    let deviceAttributes = await deviceHelper.getDeviceAttributes(
      since: placement,
      computedPropertyRequests: computedPropertyRequests,
      reportingUnknownFieldsAsNull: true
    )
    return [
      "user": userAttributes,
      "device": deviceAttributes,
      "params": placement?.parameters.dictionaryObject ?? ""
    ]
  }
}

// MARK: - ConfigManagerFactory
extension DependencyContainer: ConfigManagerFactory {
  /// Gets the paywall response from the static config, if the device locale starts with "en" and no more specific version can be found.
  func makeStaticPaywall(
    withId paywallId: String?,
    isDebuggerLaunched: Bool
  ) -> Paywall? {
    if isDebuggerLaunched {
      return nil
    }
    let deviceInfo = makeDeviceInfo()
    return ConfigLogic.getStaticPaywall(
      withId: paywallId,
      config: configManager.config,
      deviceLocale: deviceInfo.locale
    )
  }

  func purchasesLoadCouldChange(entitlementIds: Set<String>) -> Bool {
    if entitlementIds.isEmpty {
      return false
    }
    guard let config = configManager.config else {
      // Without config we can't rule the load out, so say yes and let the
      // caller wait.
      return true
    }
    return config.products.contains { product in
      guard case .appStore = product.type else {
        return false
      }
      return product.entitlements.contains { entitlementIds.contains($0.id) }
    }
  }
}

// MARK: - StoreTransactionFactory
extension DependencyContainer: StoreTransactionFactory {
  func makeStoreTransaction(from transaction: SK1Transaction) async -> StoreTransaction {
    return StoreTransaction(
      transaction: SK1StoreTransaction(transaction: transaction),
      configRequestId: configManager.config?.requestId ?? "",
      appSessionId: appSessionManager.appSession.id
    )
  }

  func makeStoreTransaction(from transaction: SK2Transaction) async -> StoreTransaction {
    return StoreTransaction(
      transaction: SK2StoreTransaction(transaction: transaction),
      configRequestId: configManager.config?.requestId ?? "",
      appSessionId: appSessionManager.appSession.id
    )
  }

  func makeStoreTransaction(from transaction: CustomStoreTransaction) async -> StoreTransaction {
    return StoreTransaction(
      transaction: transaction,
      configRequestId: configManager.config?.requestId ?? "",
      appSessionId: appSessionManager.appSession.id
    )
  }
}

// MARK: - Options Factory
extension DependencyContainer: OptionsFactory {
  func makeSuperwallOptions() -> SuperwallOptions {
    return configManager.options
  }
}

// MARK: - Triggers Factory
extension DependencyContainer: TriggerFactory {
  func makeTriggers() -> Set<String> {
    return Set(configManager.triggersByPlacementName.keys)
  }
}

// MARK: - Purchase Controller Factory
extension DependencyContainer: HasExternalPurchaseControllerFactory {
  func makeHasExternalPurchaseController() -> Bool {
    return purchaseController.isInternal == false
  }

  func makeExternalPurchaseController() -> any PurchaseController {
    return purchaseController
  }
}

// MARK: - Feature Flags Factory
extension DependencyContainer: FeatureFlagsFactory {
  func makeFeatureFlags() -> FeatureFlags? {
    return configManager.config?.featureFlags
  }
}

// MARK: - Computed Property Requests Factory
extension DependencyContainer: ComputedPropertyRequestsFactory {
  func makeComputedPropertyRequests() -> [ComputedPropertyRequest] {
    return configManager.config?.allComputedProperties ?? []
  }
}

// MARK: - Purchased Transactions Factory
extension DependencyContainer: PurchasedTransactionsFactory {
  func makePurchasingCoordinator() -> PurchasingCoordinator {
    return purchaseManager.coordinator
  }

  func purchase(product: StoreProduct) async -> PurchaseResult {
    return await purchaseManager.purchase(product: product)
  }

  func restorePurchases() async -> RestorationResult {
    return await purchaseManager.restorePurchases()
  }
}

// MARK: - User Attributes Placement Factory
extension DependencyContainer: UserAttributesPlacementFactory {
  func makeUserAttributesPlacement() -> InternalSuperwallEvent.UserAttributes {
    return InternalSuperwallEvent.UserAttributes(
      appInstalledAtString: deviceHelper.appInstalledAtString,
      audienceFilterParams: identityManager.userAttributes
    )
  }
}

// MARK: - Receipt Factory
extension DependencyContainer: ReceiptFactory {
  func loadPurchasedProducts(config: Config? = nil) async {
    await receiptManager.loadPurchasedProducts(config: config)
  }

  func restorePurchases(
    from customerInfo: CustomerInfo,
    grantedEntitlements: Set<Entitlement>,
    config: Config
  ) async {
    await receiptManager.restorePurchases(
      from: customerInfo,
      grantedEntitlements: grantedEntitlements,
      config: config
    )
  }

  /// nil means the load already finished, or config was never published early.
  /// It is also nil for the moment before `processConfig` stores the task; a
  /// purchase started that early skips the wait, which only affects whether the
  /// transaction is reported as a trial start.
  var initialPurchasesLoad: Task<Void, Never>? {
    configManager.initialPurchasesLoad
  }

  func refreshSK1Receipt() async {
    return await receiptManager.refreshSK1Receipt()
  }

  func isFreeTrialAvailable(for product: StoreProduct) async -> Bool {
    // Check test mode override first. It's `.useDefault` while test mode is off.
    switch testModeManager.freeTrialOverride {
    case .useDefault:
      break
    case .forceAvailable:
      return true
    case .forceUnavailable:
      return false
    }
    // Config can be published before the first purchases load finishes (see
    // `ConfigManager.fetchConfiguration`). Only the upgrade check inside reads
    // what that load computes, so it waits there rather than here.
    return await receiptManager.isFreeTrialAvailable(
      for: product,
      waitingFor: initialPurchasesLoad
    )
  }

  var isTestMode: Bool {
    testModeManager.isTestMode
  }

  var testModeFreeTrialOverride: FreeTrialOverride {
    testModeManager.freeTrialOverride
  }
}

// MARK: - Config Attributes Factory
extension DependencyContainer: ConfigAttributesFactory {
  func makeConfigAttributes() -> InternalSuperwallEvent.ConfigAttributes {
    let hasSwiftDelegate = delegateAdapter.swiftDelegate != nil
    let hasObjcDelegate = delegateAdapter.objcDelegate != nil

    return InternalSuperwallEvent.ConfigAttributes(
      options: configManager.options,
      hasExternalPurchaseController: purchaseController.isInternal == false,
      hasDelegate: hasSwiftDelegate || hasObjcDelegate
    )
  }
}

// MARK: WebEntitlementFactory
extension DependencyContainer: WebEntitlementFactory {
  /// Properties like `deviceHelper` are implicitly unwrapped optionals set after
  /// init. Tests create a bare `DependencyContainer` without fully configuring it,
  /// so background tasks in `WebEntitlementRedeemer` must check this before
  /// accessing factory methods to avoid a nil dereference.
  func makeIsContainerReady() -> Bool {
    return configManager != nil
  }

  func makeDeviceId() -> String {
    return "$SuperwallDevice:\(deviceHelper.vendorId)"
  }

  func makeAppUserId() -> String? {
    return identityManager.appUserId
  }

  func makeAliasId() -> String {
    return identityManager.aliasId
  }

  func makeEntitlementsMaxAge() -> Seconds? {
    return configManager.config?.web2appConfig?.entitlementsMaxAge
  }

  func makeHasConfig() -> Bool {
    return configManager.config != nil
  }
}

// MARK: - RestoreAccessFactory
extension DependencyContainer: RestoreAccessFactory {
  func makeRestoreAccessURL() -> URL? {
    return configManager.config?.web2appConfig?.restoreAccessURL
  }
}

// MARK: - ConfigStateFactory
extension DependencyContainer: ConfigStateFactory {
  func waitForConfig() async throws -> Config {
    return try await configManager.configOrThrow()
  }

  func currentConfig() -> Config? {
    return configManager.config
  }
}

// MARK: - AppIdFactory
extension DependencyContainer: AppIdFactory {
  func makeAppId() -> String? {
    return configManager.config?.iosAppId
  }
}
