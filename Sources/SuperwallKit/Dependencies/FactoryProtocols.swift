//
//  File.swift
//
//
//  Created by Yusuf Tör on 03/01/2023.
//

import Combine
import StoreKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if canImport(WebKit)
protocol ViewControllerFactory: AnyObject {
  @MainActor
  func makePaywallViewController(
    for paywall: Paywall,
    withCache cache: PaywallViewControllerCache?,
    withPaywallArchiveManager archiveManager: PaywallArchiveManager?,
    delegate: PaywallViewControllerDelegateAdapter?
  ) -> PaywallViewController

  #if !os(macOS)
  @MainActor
  func makeDebugViewController(withDatabaseId id: String?) -> DebugViewController
  #endif
}

protocol CacheFactory: AnyObject {
  func makeCache() -> PaywallViewControllerCache
}

#endif
protocol PaywallArchiveManagerFactory: AnyObject {
  func makePaywallArchiveManager() -> PaywallArchiveManager
}

#if canImport(WebKit)
protocol VariablesFactory: AnyObject {
  /// - Parameter interfaceStyle: The paywall's own light or dark style, which
  ///   replaces the device's. `nil` leaves the device's.
  func makeJsonVariables(
    products: [ProductVariable]?,
    computedPropertyRequests: [ComputedPropertyRequest],
    placement: PlacementData?,
    interfaceStyle: String?
  ) async -> JSON
}

#endif
protocol RequestFactory: AnyObject {
  func makePaywallRequest(
    placementData: PlacementData?,
    responseIdentifiers: ResponseIdentifiers,
    overrides: PaywallRequest.Overrides?,
    isDebuggerLaunched: Bool,
    presentationSourceType: String?
  ) -> PaywallRequest

  func makePresentationRequest(
    _ presentationInfo: PresentationInfo,
    paywallOverrides: PaywallOverrides?,
    presenter: PlatformViewController?,
    isDebuggerLaunched: Bool?,
    isPaywallPresented: Bool,
    type: PresentationRequestType
  ) -> PresentationRequest
}

protocol AudienceFilterAttributesFactory: AnyObject {
  func makeAudienceFilterAttributes(
    forPlacement placement: PlacementData?,
    withComputedProperties computedPropertyRequests: [ComputedPropertyRequest]
  ) async -> [String: Any]
}

protocol FeatureFlagsFactory: AnyObject {
  func makeFeatureFlags() -> FeatureFlags?
}

protocol ComputedPropertyRequestsFactory: AnyObject {
  func makeComputedPropertyRequests() -> [ComputedPropertyRequest]
}

protocol ConfigManagerFactory: AnyObject {
  func makeStaticPaywall(
    withId paywallId: String?,
    isDebuggerLaunched: Bool
  ) -> Paywall?

  /// Whether the purchases load could change what the SDK knows about
  /// `entitlementIds`, and so whether callers have to wait for it.
  ///
  /// The load re-merges the web and granted sources when it lands, so it isn't
  /// only the App Store half that can move. But both of those assign
  /// `customerInfo` themselves as they change — the redeemer when web
  /// entitlements arrive, and the granted-entitlements setter on both its
  /// paths — so the copy read during the window is never behind on them. That
  /// leaves the device half, which is why only App Store products count.
  func purchasesLoadCouldChange(entitlementIds: Set<String>) -> Bool
}

protocol IdentityFactory: AnyObject {
  func makeIdentityInfo() async -> IdentityInfo
  func makeIdentityManager() -> IdentityManager
}

protocol EventIdentityFactory: AnyObject {
  /// The user that events tracked now belong to, with the entitlements they
  /// have.
  func makeEventIdentity() -> EventIdentity
}

protocol TransactionManagerFactory: AnyObject {
  func makeTransactionManager() -> TransactionManager
}

protocol LocaleIdentifierFactory: AnyObject {
  func makeLocaleIdentifier() -> String?
}

protocol DeviceHelperFactory: AnyObject {
  func makeDeviceInfo() -> DeviceInfo
  func makeIsSandbox() -> Bool
  func makeSessionDeviceAttributes() async -> [String: Any]
}

protocol HasExternalPurchaseControllerFactory: AnyObject {
  func makeHasExternalPurchaseController() -> Bool
}

struct DummyDecodable: Decodable {}

protocol ApiFactory: AnyObject {
  // TODO: Think of an alternative way such that we don't need to do this:
  // swiftlint:disable implicitly_unwrapped_optional
  var api: Api! { get }
  var storage: Storage! { get }
  var deviceHelper: DeviceHelper! { get }
  var configManager: ConfigManager! { get }
  var identityManager: IdentityManager! { get }
  // swiftlint:enable implicitly_unwrapped_optional

  func makeHeaders(
    fromRequest request: URLRequest,
    isForDebugging: Bool,
    requestId: String
  ) async -> [String: String]

  func makeDeviceId() -> String

  func makeDefaultComponents(
    host: EndpointHost
  ) -> ApiHostConfig
}

protocol StoreTransactionFactory: AnyObject {
  func makeStoreTransaction(from transaction: SK1Transaction) async -> StoreTransaction

  func makeStoreTransaction(from transaction: SK2Transaction) async -> StoreTransaction

  func makeStoreTransaction(from transaction: CustomStoreTransaction) async -> StoreTransaction
}

protocol OptionsFactory: AnyObject {
  func makeSuperwallOptions() -> SuperwallOptions
}

protocol TriggerFactory: AnyObject {
  func makeTriggers() -> Set<String>
}

protocol PurchasedTransactionsFactory: AnyObject {
  func makePurchasingCoordinator() -> PurchasingCoordinator
  func purchase(product: StoreProduct) async -> PurchaseResult
  func restorePurchases() async -> RestorationResult
}

protocol UserAttributesPlacementFactory: AnyObject {
  func makeUserAttributesPlacement() -> InternalSuperwallEvent.UserAttributes
}

protocol ReceiptFactory: AnyObject {
  func loadPurchasedProducts(config: Config?) async
  func restorePurchases(
    from customerInfo: CustomerInfo,
    grantedEntitlements: Set<Entitlement>,
    config: Config
  ) async
  /// The purchases load that config was published ahead of, if any.
  var initialPurchasesLoad: Task<Void, Never>? { get }
  func refreshSK1Receipt() async
  func isFreeTrialAvailable(for product: StoreProduct) async -> Bool
  var isTestMode: Bool { get }
  var testModeFreeTrialOverride: FreeTrialOverride { get }
}

protocol ConfigAttributesFactory: AnyObject {
  func makeConfigAttributes() -> InternalSuperwallEvent.ConfigAttributes
}

protocol WebEntitlementFactory: AnyObject {
  func makeIsContainerReady() -> Bool
  func makeDeviceId() -> String
  func makeAppUserId() -> String?
  func makeAliasId() -> String
  func makeEntitlementsMaxAge() -> Seconds?
  func makeHasConfig() -> Bool
}

protocol RestoreAccessFactory: AnyObject {
  func makeRestoreAccessURL() -> URL?
}

protocol ConfigStateFactory: AnyObject {
  /// The config right now, or `nil` if it hasn't arrived.
  func currentConfig() -> Config?

  /// Waits for the config, and throws if its fetch fails. See
  /// `ConfigManager.configOrThrow()`.
  func waitForConfig() async throws -> Config
}

protocol AppIdFactory: AnyObject {
  func makeAppId() -> String?
}
