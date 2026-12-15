//
//  CacheKey.swift
//  Superwall
//
//  Created by Yusuf Tör on 08/03/2022.
//

import Foundation

enum SearchPathDirectory {
  /// Saves to the caches directory, which can be cleared by
  /// the system at any time.
  case cache

  /// Specific to the user.
  case userSpecificDocuments

  /// Specific to the app as a whole.
  case appSpecificDocuments
}

protocol Storable {
  static var key: String { get }
  static var directory: SearchPathDirectory { get }
  associatedtype Value
}

enum AppUserId: Storable {
  static var key: String {
    "store.appUserId"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = String
}

enum AliasId: Storable {
  static var key: String {
    "store.aliasId"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = String
}

enum Seed: Storable {
  static var key: String {
    "store.seed"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Int
}

/// Whether the identified user's seed is still waiting on the config to say
/// if it's derived from their id.
enum SeedAwaitsConfig: Storable {
  static var key: String {
    "store.seedAwaitsConfig"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Bool
}

enum DidTrackAppInstall: Storable {
  static var key: String {
    "store.didTrackAppInstall"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

enum DidCompleteMMPInstallAttributionRequest: Storable {
  static var key: String {
    // Preserve the existing cache key so upgrades don't re-run install attribution.
    "store.didCompleteMMPInstallAttributionMatch"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

enum IsEligibleForMMPInstallAttributionMatch: Storable {
  static var key: String {
    "store.isEligibleForMMPInstallAttributionMatch"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

/// The decoded MMP `acquisition_*` payload from the last successful install
/// match, cached so we can re-apply it to a new user's attributes after
/// `reset()`. Install-scoped: the install source doesn't change
/// when one user logs out and another logs in on the same device. The backend
/// match only runs within the 7-day install window, so re-matching after a
/// reset can't be relied on — caching the resolved payload lets us repopulate
/// the new user deterministically, without re-hitting the backend.
enum MMPAcquisitionDataStorage: Storable {
  static var key: String {
    "store.mmpAcquisitionData"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = [String: JSON]
}

enum DidTrackFirstSeen: Storable {
  static var key: String {
    "store.didTrackFirstSeen.v2"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Bool
}

enum FirstSeenDate: Storable {
  static var key: String {
    "store.firstSeenDate"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Date
}

enum DidCacheLegacyTransactions: Storable {
  static var key: String {
    "store.didCacheLegacyTransactions"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

enum DidTrackFirstSession: Storable {
  static var key: String {
    "store.didTrackFirstSession"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

/// The first deep link of the first app session, for custom product page
/// attribution. Install-scoped: a new user keeps it across a reset.
enum FirstSessionDeepLinkURL: Storable {
  static var key: String {
    "store.firstSessionDeepLinkUrl"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = String
}

enum DidCleanUserAttributes: Storable {
  static var key: String {
    "store.didCleanUserAttributes"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Bool
}

enum UserAttributes: Storable {
  static var key: String {
    "store.userAttributes"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = [String: Any]
}

enum Transactions: Storable {
  static var key: String {
    "store.transactions.v2"
  }
  static var directory: SearchPathDirectory = .cache
  typealias Value = [StoreTransaction]
}

enum PurchasingProductIds: Storable {
  static var key: String {
    "store.purchasingProductIds"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Set<String>
}

enum Version: Storable {
  static var key: String {
    "store.version"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = DataStoreVersion
}

enum LastPaywallView: Storable {
  static var key: String {
    "store.lastPaywallView"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Date
}

enum TotalPaywallViews: Storable {
  static var key: String {
    "store.totalPaywallViews"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Int
}

enum Assignments: Storable {
  static var key: String {
    "store.confirmedAssignments.v2"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Set<Assignment>
}

enum SdkVersion: Storable {
  static var key: String {
    "store.sdkVersion"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = String
}

/// The hash of the SDKs the app was last sent with, so the list goes up only when
/// it changes. One per install, not per app version, and app-specific so it
/// survives `reset()`.
enum SDKEnvironmentHash: Storable {
  static var key: String {
    "store.sdkEnvironmentHash"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = String
}

enum EntitlementsByProductId: Storable {
  static var key: String {
    "store.entitlementsByProductId"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = [String: Set<Entitlement>]
}

enum SubscriptionStatusKey: Storable {
  static var key: String {
    "store.subscriptionStatus"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = SubscriptionStatus
}

enum GrantedEntitlements: Storable {
  static var key: String {
    "store.grantedEntitlements"
  }
  // App-specific so that `Storage.reset()` doesn't wipe it: the developer owns
  // this bucket and its lifecycle, including across `reset()`/`identify()`.
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Set<Entitlement>
}

enum SurveyAssignmentKey: Storable {
  static var key: String {
    "store.surveyAssignmentKey"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = String
}

enum DisableVerbosePlacements: Storable {
  static var key: String {
    "store.disableVerboseEvents"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

enum IsTestModeActiveSubscription: Storable {
  static var key: String {
    "store.isTestModeActiveSubscription"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

enum LatestConfig: Storable {
  static var key: String {
    "store.config"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Config
}

enum LatestEnrichment: Storable {
  static var key: String {
    "store.enrichment"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Enrichment
}

/// Apple Search Ads attribution is install-scoped — the campaign that drove
/// the install doesn't change when a user logs out and another user logs in
/// on the same device. So all the AdServices state lives in
/// `.appSpecificDocuments`, surviving `reset()`. The cached
/// attribution dict (``AdServicesAttributionDataStorage``) is re-applied to
/// the new user's attributes after a reset so they pick up the same
/// `apple_search_ads_*` / `acquisition_*` keys without re-fetching.
enum AdServicesTokenStorage: Storable {
  static var key: String {
    "store.adServicesToken"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = String
}

/// Retry bookkeeping for the Apple Search Ads token post.
///
/// The presence of an entry under ``AdServicesTokenStorage`` is treated as a
/// "successfully posted to backend" sentinel. While we're still trying, this
/// secondary record tracks how many attempts we've made and when, so we can
/// bound retries (Apple's attribution endpoint only yields useful data within
/// ~24h of install).
enum AdServicesAttributionAttemptsStorage: Storable {
  static var key: String {
    "store.adServicesAttributionAttempts"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = AdServicesAttributionAttempts
}

/// Set when `AAAttribution.attributionToken()` returns a permanent error
/// (e.g. `platformNotSupported` / `attributionUnsupported`). Without this,
/// such devices would re-attempt the SDK call on every launch indefinitely
/// — the attempt budget doesn't cover them because we intentionally don't
/// bump it for non-transient errors.
enum AdServicesAttributionUnsupportedStorage: Storable {
  static var key: String {
    "store.adServicesAttributionUnsupported"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

/// The decoded attribution payload from the backend, cached so we can
/// re-apply it to a new user's attributes after `reset()`.
/// Install-scoped: the same campaign keys apply to whichever user is logged
/// in on this install.
enum AdServicesAttributionDataStorage: Storable {
  static var key: String {
    "store.adServicesAttributionData"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = [String: JSON]
}

enum SK2TransactionIds: Storable {
  static var key: String {
    "store.syncedSK2TransactionIds"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Set<UInt64>
}

enum LatestRedeemResponse: Storable {
  static var key: String {
    "store.latestRedeemResponse"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = RedeemResponse
}

enum LastWebEntitlementsFetchDate: Storable {
  static var key: String {
    "store.LastWebEntitlementsFetchDate"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = Date
}

enum PendingStripeCheckoutPollStorage: Storable {
  static var key: String {
    "store.PendingStripeCheckoutPollStorage"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = PendingStripeCheckoutPollState
}

enum PendingTeleportStorage: Storable {
  static var key: String {
    "store.PendingTeleportStorage"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = PendingTeleportState
}

enum LatestCustomerInfo: Storable {
  static var key: String {
    "store.CustomerInfo"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = CustomerInfo
}

enum IntegrationAttributes: Storable {
  static var key: String {
    "store.IntegrationAttributes"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = [String: String]
}

enum LatestDeviceCustomerInfo: Storable {
  static var key: String {
    "store.DeviceCustomerInfo"
  }
  static var directory: SearchPathDirectory = .userSpecificDocuments
  typealias Value = CustomerInfo
}

enum AppTransactionIdSent: Storable {
  static var key: String {
    "store.appTransactionIdSent"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = Bool
}

enum LastApiKey: Storable {
  static var key: String {
    "store.lastApiKey"
  }
  static var directory: SearchPathDirectory = .appSpecificDocuments
  typealias Value = String
}
