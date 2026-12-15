//
//  EntitlementProcessor.swift
//  SuperwallKit
//
//  Created by Claude on 11/09/2025.
//
// swiftlint:disable all

import Foundation
import StoreKit

/// The latest subscription on device.
public enum LatestSubscription: Sendable {
  /// The offer type for the subscription.
  public enum OfferType: String, Sendable, Codable {
    case trial
    case code
    case promotional
    case winback
  }
  public typealias PeriodType = OfferType

  /// The state of the subscription.
  public enum State: String, Sendable, Codable {
    case inGracePeriod
    case subscribed
    case expired
    case inBillingRetryPeriod
    case revoked
  }
}

/// Protocol to abstract over different transaction types for entitlement processing
protocol EntitlementTransaction {
  var productId: String { get }
  var transactionId: String { get }
  var purchaseDate: Date { get }
  var originalPurchaseDate: Date { get }
  var expirationDate: Date? { get }
  var isRevoked: Bool { get }
  var entitlementProductType: EntitlementTransactionType { get }
  var willRenew: Bool { get }
  var renewedAt: Date? { get }
  var isInGracePeriod: Bool { get }
  var isInBillingRetryPeriod: Bool { get }
  var isActive: Bool { get }
  var offerType: LatestSubscription.OfferType? { get }
  var subscriptionGroupId: String? { get }
}

/// Common product types for entitlement processing
enum EntitlementTransactionType {
  case consumable
  case nonConsumable
  case autoRenewable
  case nonRenewable
}

/// What StoreKit reports about one subscription group.
struct ResolvedSubscriptionStatus: Sendable {
  let state: LatestSubscription.State?
  let willRenew: Bool

  /// The offer the transaction that was asked about was bought with.
  let offerType: LatestSubscription.OfferType?

  /// When the billing grace period ends, if StoreKit reports one.
  let gracePeriodExpiresAt: Date?

  /// The product the group's subscription is on, which is the one its newest
  /// transaction is for. `nil` when StoreKit doesn't say.
  let productId: String?

  init(
    state: LatestSubscription.State?,
    willRenew: Bool,
    offerType: LatestSubscription.OfferType?,
    gracePeriodExpiresAt: Date? = nil,
    productId: String? = nil
  ) {
    self.state = state
    self.willRenew = willRenew
    self.offerType = offerType
    self.gracePeriodExpiresAt = gracePeriodExpiresAt
    self.productId = productId
  }
}

/// Protocol for providing subscription status information
protocol SubscriptionStatusProvider {
  /// The status of the subscription group `transaction` belongs to, or `nil`
  /// when there's none to report.
  func resolveStatus(for transaction: any EntitlementTransaction) async -> ResolvedSubscriptionStatus?
}

/// Default implementation using StoreKit directly
struct StoreKitSubscriptionStatusProvider: SubscriptionStatusProvider {
  func resolveStatus(for transaction: any EntitlementTransaction) async -> ResolvedSubscriptionStatus? {
    guard let transaction = transaction as? Transaction else {
      return nil
    }
    let status = await transaction.subscriptionStatus

    var offerType: LatestSubscription.OfferType?
    if #available(iOS 17.2, macOS 14.2, watchOS 10.2, tvOS 17.2, visionOS 1.1, *) {
      offerType = getOfferType(from: transaction)
    }

    return ResolvedSubscriptionStatus(
      state: getSubscriptionState(from: status),
      willRenew: getWillAutoRenew(from: status),
      offerType: offerType,
      gracePeriodExpiresAt: getGracePeriodExpirationDate(from: status),
      productId: getProductId(from: status)
    )
  }

  func getProductId(from status: StoreKit.Product.SubscriptionInfo.Status?) -> String? {
    if case let .verified(transaction) = status?.transaction {
      return transaction.productID
    }
    return nil
  }

  func getWillAutoRenew(from status: StoreKit.Product.SubscriptionInfo.Status?) -> Bool {
    if case let .verified(info) = status?.renewalInfo {
      return info.willAutoRenew
    }
    return false
  }

  func getSubscriptionState(from status: StoreKit.Product.SubscriptionInfo.Status?) -> LatestSubscription.State? {
    switch status?.state {
    case .inGracePeriod:
      return .inGracePeriod
    case .subscribed:
      return .subscribed
    case .expired:
      return .expired
    case .inBillingRetryPeriod:
      return .inBillingRetryPeriod
    case .revoked:
      return .revoked
    default:
      return nil
    }
  }

  func getGracePeriodExpirationDate(from status: StoreKit.Product.SubscriptionInfo.Status?) -> Date? {
    if case let .verified(info) = status?.renewalInfo {
      return info.gracePeriodExpirationDate
    }
    return nil
  }

  @available(iOS 17.2, macOS 14.2, watchOS 10.2, tvOS 17.2, visionOS 1.1, *)
  func getOfferType(from transaction: any EntitlementTransaction) -> LatestSubscription.OfferType? {
    guard let transaction = transaction as? Transaction else {
      return nil
    }
    if transaction.offer?.type == .winBack {
      return .winback
    }
    guard let offer = transaction.offer else {
      return nil
    }
    switch offer.type {
    case .introductory:
      return .trial
    case .code:
      return .code
    case .promotional:
      return .promotional
    default:
      return nil
    }
  }
}

/// Utility for processing entitlements from transaction data
enum EntitlementProcessor {
  /// Process transactions into subscription and non-subscription transaction objects
  static func processTransactions(
    from transactions: [any EntitlementTransaction]
  ) -> (nonSubscriptions: [NonSubscriptionTransaction], subscriptions: [SubscriptionTransaction]) {
    var nonSubscriptions: [NonSubscriptionTransaction] = []
    var subscriptions: [SubscriptionTransaction] = []

    for transaction in transactions {
      switch transaction.entitlementProductType {
      case .consumable,
        .nonConsumable:
        nonSubscriptions.append(
          NonSubscriptionTransaction(
            transactionId: transaction.transactionId,
            productId: transaction.productId,
            purchaseDate: transaction.purchaseDate,
            isConsumable: transaction.entitlementProductType == .consumable,
            isRevoked: transaction.isRevoked,
            store: .appStore
          )
        )
      case .autoRenewable,
        .nonRenewable:
        subscriptions.append(
          SubscriptionTransaction(
            transactionId: transaction.transactionId,
            productId: transaction.productId,
            purchaseDate: transaction.purchaseDate,
            willRenew: transaction.willRenew,
            isRevoked: transaction.isRevoked,
            isInGracePeriod: transaction.isInGracePeriod,
            isInBillingRetryPeriod: transaction.isInBillingRetryPeriod,
            isActive: transaction.isActive,
            expirationDate: transaction.expirationDate,
            offerType: transaction.offerType,
            subscriptionGroupId: transaction.subscriptionGroupId,
            store: .appStore
          )
        )
      }
    }

    return (nonSubscriptions, subscriptions)
  }

  // MARK: - Grant Sources

  /// One independent source of a grant for a single entitlement.
  ///
  /// Transactions within an App Store subscription group replace one another, so
  /// at most one is live at a time. Separate groups don't affect each other, and
  /// neither does a lifetime purchase. Each source is resolved on its own and the
  /// entitlement is active if any source grants it, so a refund in one group
  /// can't cancel a paid, active subscription in another.
  struct GrantSource {
    /// The newest transaction in this source that hasn't been refunded, if any.
    let unrevokedRepresentative: (any EntitlementTransaction)?

    /// The newest transaction in this source, refunded or not.
    let lastKnownRepresentative: any EntitlementTransaction

    /// Every product bought in this source, refunded or not.
    let productIds: Set<String>
    let isLifetime: Bool
    var isActive: Bool
    var expiresAt: Date?
    var renewedAt: Date?
    var willRenew: Bool
    var state: LatestSubscription.State?
    var offerType: LatestSubscription.OfferType?

    /// What StoreKit reported for this source's subscription group, if it was
    /// asked. This can be about a product that isn't in this source, in which
    /// case ``state`` and ``willRenew`` don't follow it.
    var groupStatus: ResolvedSubscriptionStatus?

    /// Whether any transaction in this source is still unrevoked. A source whose
    /// every transaction has been revoked grants nothing, whatever the
    /// group's status says.
    var hasUnrevokedTransaction: Bool {
      return unrevokedRepresentative != nil
    }

    /// The transaction that describes this source.
    ///
    /// While the source grants access, only a purchase that still counts may
    /// describe it, or a refund would name the product unlocking the
    /// entitlement. Once it grants nothing, the most recent purchase describes
    /// it whether or not it was refunded, which tells a refund apart from a
    /// subscription that ran out.
    ///
    /// This reads `isActive` every time because the group's status can turn on
    /// a source that the transaction dates alone called lapsed.
    var representative: any EntitlementTransaction {
      if isActive,
        let unrevokedRepresentative = unrevokedRepresentative {
        return unrevokedRepresentative
      }
      return lastKnownRepresentative
    }

    /// The transaction whose subscription group is asked for its status.
    ///
    /// Prefers one that still counts, since that names the subscription the
    /// customer holds. Unlike ``representative`` it never changes, so the
    /// status lookup can't depend on a value that the lookup goes on to change.
    var statusTransaction: any EntitlementTransaction {
      return unrevokedRepresentative ?? lastKnownRepresentative
    }

    var latestProductId: String {
      return representative.productId
    }

    var latestPurchaseDate: Date {
      return representative.purchaseDate
    }

    /// When this source was last bought into, refunded or not.
    var lastPurchaseDate: Date {
      return lastKnownRepresentative.purchaseDate
    }
  }

  /// Splits an entitlement's transactions into independent grant sources,
  /// resolving each one from the transaction dates alone.
  static func grantSources(
    for transactions: [any EntitlementTransaction]
  ) -> [GrantSource] {
    let now = Date()
    let lifetimeKey = "lifetime"
    var bucketKeys: [String] = []
    var buckets: [String: [any EntitlementTransaction]] = [:]

    for transaction in transactions {
      let key: String

      switch transaction.entitlementProductType {
      case .nonConsumable:
        // A revoked lifetime purchase grants nothing.
        if transaction.isRevoked {
          continue
        }
        key = lifetimeKey
      case .autoRenewable,
        .nonRenewable:
        // Products in the same subscription group replace one another, so they
        // resolve together. Anything without a group, such as a non-renewing
        // subscription, stands alone under its product ID.
        key = transaction.subscriptionGroupId.map { "group:\($0)" } ?? "product:\(transaction.productId)"
      case .consumable:
        // Consumables never grant an entitlement.
        continue
      }

      if buckets[key] == nil {
        bucketKeys.append(key)
      }
      buckets[key, default: []].append(transaction)
    }

    return bucketKeys.compactMap { key -> GrantSource? in
      guard
        let bucket = buckets[key],
        let lastKnownRepresentative = bucket.max(by: { $0.purchaseDate < $1.purchaseDate })
      else {
        return nil
      }
      let isLifetime = key == lifetimeKey
      let unrevoked = bucket.filter { !$0.isRevoked }

      var source = GrantSource(
        unrevokedRepresentative: unrevoked.max { $0.purchaseDate < $1.purchaseDate },
        lastKnownRepresentative: lastKnownRepresentative,
        productIds: Set(bucket.map(\.productId)),
        isLifetime: isLifetime,
        // A lifetime purchase never expires. Everything else grants access for
        // as long as an unrevoked transaction still has time left on it.
        isActive: isLifetime || unrevoked.contains { ($0.expirationDate ?? .distantPast) > now },
        expiresAt: isLifetime ? nil : unrevoked.compactMap(\.expirationDate).max(),
        renewedAt: unrevoked
          .filter { $0.entitlementProductType == .autoRenewable && $0.originalPurchaseDate < $0.purchaseDate }
          .map(\.purchaseDate)
          .max(),
        willRenew: false,
        state: nil,
        offerType: nil
      )
      source.willRenew = source.representative.willRenew
      return source
    }
  }

  /// Picks the source that describes the entitlement.
  ///
  /// Prefers whatever is granting access: a lifetime purchase, then the active
  /// source with the most time left on it. That way `state`, `willRenew`,
  /// `expiresAt` and `latestProductId` all describe the same subscription. When
  /// nothing is active it's the most recent purchase, so a lapsed entitlement
  /// still reports its last known state.
  static func representativeSource(from sources: [GrantSource]) -> GrantSource? {
    if let lifetime = sources.first(where: { $0.isLifetime && $0.isActive }) {
      return lifetime
    }

    let activeSources = sources.filter { $0.isActive }

    if activeSources.isEmpty {
      return sources.max { $0.latestPurchaseDate < $1.latestPurchaseDate }
    }

    return activeSources.max {
      ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture)
    }
  }

  /// Picks the source of the most recently bought subscription.
  ///
  /// The `latestSubscription` device variables are about which subscription was
  /// bought last, not which one is granting access, so this differs from
  /// ``representativeSource(from:)``: a yearly bought last year has more time
  /// left than a monthly bought yesterday, but the monthly is the latest one.
  /// A refunded purchase still counts as bought.
  static func latestSubscriptionSource(from sources: [GrantSource]) -> GrantSource? {
    return sources
      .filter { !$0.isLifetime }
      .max { $0.lastPurchaseDate < $1.lastPurchaseDate }
  }

  /// Process entitlements from transactions, enriching them with metadata
  static func buildEntitlementsFromTransactions(
    from transactionsByEntitlement: [String: [any EntitlementTransaction]],
    rawEntitlementsByProductId: [String: Set<Entitlement>],
    productIdsByEntitlementId: [String: Set<String>]
  ) -> [String: Set<Entitlement>] {
    return buildEntitlements(
      from: transactionsByEntitlement,
      sourcesByEntitlement: transactionsByEntitlement.mapValues { grantSources(for: $0) },
      rawEntitlementsByProductId: rawEntitlementsByProductId,
      productIdsByEntitlementId: productIdsByEntitlementId
    )
  }

  /// Builds the entitlements from grant sources that have already been resolved.
  private static func buildEntitlements(
    from transactionsByEntitlement: [String: [any EntitlementTransaction]],
    sourcesByEntitlement: [String: [GrantSource]],
    rawEntitlementsByProductId: [String: Set<Entitlement>],
    productIdsByEntitlementId: [String: Set<String>]
  ) -> [String: Set<Entitlement>] {
    var processedEntitlementsByProductId: [String: Set<Entitlement>] = [:]

    for (entitlementId, transactions) in transactionsByEntitlement {
      let sources = sourcesByEntitlement[entitlementId] ?? []
      let isActive = sources.contains { $0.isActive }
      let describingSource = representativeSource(from: sources)

      // A renewal counts whichever source it happened in, so this isn't taken
      // from the source describing the entitlement.
      let renewedAt = sources.compactMap(\.renewedAt).max()
      // A refunded purchase or a consumable never unlocked the entitlement, so
      // neither dates its start.
      let startsAt = transactions
        .filter { !$0.isRevoked && $0.entitlementProductType != .consumable }
        .map(\.originalPurchaseDate)
        .min()

      // Find all product IDs for this entitlement from server config
      let productIds = productIdsByEntitlementId[entitlementId] ?? []

      for productId in productIds {
        // Get the raw entitlement info for this product
        guard let rawEntitlements = rawEntitlementsByProductId[productId] else {
          continue
        }
        var enrichedEntitlements: Set<Entitlement> = []

        for rawEntitlement in rawEntitlements where rawEntitlement.id == entitlementId {
          let enrichedEntitlement = Entitlement(
            id: rawEntitlement.id,
            type: rawEntitlement.type,
            isActive: isActive,
            productIds: productIds,
            latestProductId: describingSource?.latestProductId,
            store: .appStore,
            startsAt: startsAt,
            renewedAt: renewedAt,
            expiresAt: describingSource?.expiresAt,
            isLifetime: describingSource?.isLifetime ?? false,
            willRenew: describingSource?.willRenew ?? false,
            state: describingSource?.state,
            offerType: describingSource?.offerType
          )
          enrichedEntitlements.insert(enrichedEntitlement)
        }

        processedEntitlementsByProductId[productId, default: []].formUnion(enrichedEntitlements)
      }
    }

    // Add entitlements from config that have no transactions
    // This ensures all entitlements are available even if never purchased
    let processedEntitlementIds = Set(transactionsByEntitlement.keys)
    for (productId, rawEntitlements) in rawEntitlementsByProductId {
      for rawEntitlement in rawEntitlements {
        // If this entitlement wasn't processed (no transactions for this entitlement ID),
        // add it as inactive to preserve the full entitlement structure
        if !processedEntitlementIds.contains(rawEntitlement.id) {
          processedEntitlementsByProductId[productId, default: []].insert(rawEntitlement)
        }
      }
    }

    return processedEntitlementsByProductId
  }

  /// Build entitlements with live subscription data from StoreKit
  ///
  /// - Parameter onLapsedProductIds: Called with the products of every
  ///   subscription group that grants nothing, even if one of its transactions
  ///   still looks active.
  static func buildEntitlementsWithLiveSubscriptionData(
    from transactionsByEntitlement: [String: [any EntitlementTransaction]],
    rawEntitlementsByProductId: [String: Set<Entitlement>],
    productIdsByEntitlementId: [String: Set<String>],
    subscriptions: inout [SubscriptionTransaction],
    subscriptionStatusProvider: SubscriptionStatusProvider,
    enableExperimentalDeviceVariables: Bool = false,
    onLatestSubscriptionUpdate: ((LatestSubscription.State?, Bool?, LatestSubscription.OfferType?) -> Void)? = nil,
    onLapsedProductIds: ((Set<String>) -> Void)? = nil
  ) async -> [String: Set<Entitlement>] {
    var sourcesByEntitlement: [String: [GrantSource]] = [:]
    var lapsedProductIds: Set<String> = []
    var latestSubscription: GrantSource?

    // The same subscription group can back several entitlements, so a status
    // is kept by the transaction it was asked for. The value is optional too:
    // a `nil` in here means there was no status to report.
    var statusCache: [String: ResolvedSubscriptionStatus?] = [:]

    for (entitlementId, transactions) in transactionsByEntitlement {
      var sources = grantSources(for: transactions)
      let unlockingProductIds = productIdsByEntitlementId[entitlementId] ?? []

      for index in sources.indices {
        // A lifetime purchase has no subscription group to ask about.
        if sources[index].isLifetime {
          continue
        }
        let statusTransaction = sources[index].statusTransaction

        let resolvedStatus: ResolvedSubscriptionStatus?
        if let cached = statusCache[statusTransaction.transactionId] {
          resolvedStatus = cached
        } else {
          resolvedStatus = await subscriptionStatusProvider.resolveStatus(for: statusTransaction)
          statusCache[statusTransaction.transactionId] = resolvedStatus
        }

        guard let status = resolvedStatus else {
          continue
        }

        sources[index].groupStatus = status

        // The status is about the product the group's subscription is on now.
        // After a move to a product in the same group that doesn't unlock this
        // entitlement, it says nothing about this source beyond the
        // subscription being over.
        let describesThisSource = status.productId.map { productId in
          unlockingProductIds.contains(productId) || sources[index].productIds.contains(productId)
        } ?? true

        if describesThisSource {
          sources[index].willRenew = status.willRenew
          sources[index].state = status.state
        }

        // Apple keeps access during a billing grace period, but the
        // transaction's expiry date is already behind us. A group whose every
        // transaction was refunded has no access to keep.
        let isInGracePeriod = status.state == .inGracePeriod
          && sources[index].hasUnrevokedTransaction
          && describesThisSource

        // The group's status only speaks for its own group. `Transaction.all`
        // can hold a transaction without a revocation date or with a future
        // expiry date even though the subscription as a whole is revoked or
        // expired.
        switch status.state {
        case .revoked,
          .expired:
          sources[index].isActive = false
          // The transactions can't be active when their subscription isn't.
          for subscriptionIndex in subscriptions.indices
          where sources[index].productIds.contains(subscriptions[subscriptionIndex].productId) {
            subscriptions[subscriptionIndex].isActive = false
          }
        case .inGracePeriod:
          if isInGracePeriod {
            sources[index].isActive = true
            // Access lasts until the grace period ends, so that's when it expires.
            if let gracePeriodExpiresAt = status.gracePeriodExpiresAt,
              gracePeriodExpiresAt > (sources[index].expiresAt ?? .distantPast) {
              sources[index].expiresAt = gracePeriodExpiresAt
            }
          }
        case .subscribed,
          .inBillingRetryPeriod,
          nil:
          break
        }

        // The status has the offer of the transaction it was asked about. A
        // source that grants nothing is described by its most recent purchase,
        // which can be a refunded one with an offer of its own.
        let describingTransaction = sources[index].representative
        if describingTransaction.transactionId == statusTransaction.transactionId {
          sources[index].offerType = status.offerType
        } else {
          sources[index].offerType = describingTransaction.offerType
        }

        if describesThisSource,
          let subscriptionIndex = subscriptions.firstIndex(
            where: { $0.transactionId == statusTransaction.transactionId }
          ) {
          subscriptions[subscriptionIndex].willRenew = status.willRenew
          subscriptions[subscriptionIndex].isInGracePeriod = isInGracePeriod
          subscriptions[subscriptionIndex].isInBillingRetryPeriod = status.state == .inBillingRetryPeriod
          if isInGracePeriod {
            subscriptions[subscriptionIndex].isActive = true
            if let gracePeriodExpiresAt = status.gracePeriodExpiresAt,
              gracePeriodExpiresAt > (subscriptions[subscriptionIndex].expirationDate ?? .distantPast) {
              subscriptions[subscriptionIndex].expirationDate = gracePeriodExpiresAt
            }
          }
        }
      }

      sourcesByEntitlement[entitlementId] = sources

      for source in sources where !source.isActive {
        lapsedProductIds.formUnion(source.productIds)
      }

      // The latest subscription is the most recently bought one across every
      // entitlement, so it doesn't depend on the order entitlements come in.
      if let candidate = latestSubscriptionSource(from: sources),
        candidate.lastPurchaseDate > (latestSubscription?.lastPurchaseDate ?? .distantPast) {
        latestSubscription = candidate
      }
    }

    onLapsedProductIds?(lapsedProductIds)

    if let latestSubscription = latestSubscription {
      // These describe the customer's latest subscription, whichever product
      // it's on, so they follow the group's status.
      onLatestSubscriptionUpdate?(
        latestSubscription.groupStatus?.state ?? latestSubscription.state,
        latestSubscription.groupStatus?.willRenew ?? latestSubscription.willRenew,
        latestSubscription.offerType
      )
    }

    return buildEntitlements(
      from: transactionsByEntitlement,
      sourcesByEntitlement: sourcesByEntitlement,
      rawEntitlementsByProductId: rawEntitlementsByProductId,
      productIdsByEntitlementId: productIdsByEntitlementId
    )
  }
}

// MARK: - StoreKit Transaction Adapter
extension Transaction: EntitlementTransaction {
  var productId: String { productID }
  var transactionId: String { String(id) }
  var isRevoked: Bool { revocationDate != nil }

  var entitlementProductType: EntitlementTransactionType {
    switch self.productType {
    case .consumable:
      return .consumable
    case .nonConsumable:
      return .nonConsumable
    case .autoRenewable:
      return .autoRenewable
    case .nonRenewable:
      return .nonRenewable
    default:
      return .consumable
    }
  }

  var willRenew: Bool { false } // Will be set separately from subscription status
  var renewedAt: Date? {
    // Detect renewal by comparing original purchase date with purchase date
    originalPurchaseDate < purchaseDate ? purchaseDate : nil
  }

  var isInGracePeriod: Bool { false } // Will be updated later from subscription status
  var isInBillingRetryPeriod: Bool { false } // Will be updated later from subscription status
  var isActive: Bool {
    guard !isRevoked else { return false }
    if let expiration = expirationDate {
      return expiration > Date()
    }
    return entitlementProductType == .nonConsumable
  }

  var offerType: LatestSubscription.OfferType? {
    if #available(iOS 17.2, macOS 14.2, watchOS 10.2, tvOS 17.2, visionOS 1.1, *) {
      if offer?.type == .winBack {
        return .winback
      }
      guard let offer = offer else {
        return nil
      }
      switch offer.type {
      case .introductory:
        return .trial
      case .code:
        return .code
      case .promotional:
        return .promotional
      default:
        return nil
      }
    }
    return nil
  }

  var subscriptionGroupId: String? {
    subscriptionGroupID
  }
}
