//
//  File.swift
//  
//
//  Created by Yusuf Tör on 06/08/2024.
//

import Foundation
import Combine

/// A class that handles the `Set` of ``Entitlement`` objects retrieved from
/// the Superwall dashboard.
@objc(SWKEntitlementsInfo)
@objcMembers
public final class EntitlementsInfo: NSObject, ObservableObject, @unchecked Sendable {
  // MARK: - Public vars
  /// All entitlements, regardless of whether they're active or not.
  public private(set) var all: Set<Entitlement> {
    get {
      return queue.sync {
        return backingAll
      }
    }
    set {
      queue.async {
        self.backingAll = newValue
      }
    }
  }

  /// The inactive entitlements.
  public var inactive: Set<Entitlement> {
    return queue.sync {
      return backingAll.subtracting(backingActive)
    }
  }

  /// The active entitlements.
  public var active: Set<Entitlement> {
    return queue.sync {
      return backingActive
    }
  }

  /// A `Set` of active ``Entitlement`` objects redeemed via the web.
  public var web: Set<Entitlement> {
    let entitlements = storage.get(LatestRedeemResponse.self)?
      .customerInfo
      .entitlements
      .filter { $0.isActive } ?? []
    return Set(entitlements)
  }

  /// The entitlements granted via ``Superwall/grantedEntitlements``.
  ///
  /// Loaded from storage once and kept in memory: it's read on every status
  /// publish, and a storage miss — the common case, since most apps never
  /// grant — isn't memoized by the cache, so reading through would hit disk
  /// every time.
  var granted: Set<Entitlement> {
    return queue.sync {
      if let granted = backingGranted {
        return granted
      }
      let granted = storage.get(GrantedEntitlements.self) ?? []
      backingGranted = granted
      return granted
    }
  }

  func setGranted(_ granted: Set<Entitlement>) {
    queue.sync {
      backingGranted = granted
      storage.save(granted, forType: GrantedEntitlements.self)
    }
  }

  // MARK: - Internal vars
  /// The entitlements that belong to each product ID.
  var entitlementsByProductId: [String: Set<Entitlement>] = [:] {
    didSet {
      storage.save(entitlementsByProductId, forType: EntitlementsByProductId.self)
      self.all = Set(entitlementsByProductId.values.joined())
    }
  }

  // MARK: - Private vars
  /// The backing variable for ``EntitlementsInfo/active``.
  private var backingActive: Set<Entitlement> = []

  /// The backing variable for `granted`; `nil` until first read.
  private var backingGranted: Set<Entitlement>?

  /// The backing variable for ``EntitlementsInfo/all``.
  private var backingAll: Set<Entitlement> = []

  private unowned let storage: Storage
  private unowned let delegateAdapter: SuperwallDelegateAdapter
  private let queue = DispatchQueue(label: "com.superwall.entitlementsinfo.queue")

  init(
    storage: Storage,
    delegateAdapter: SuperwallDelegateAdapter,
    isTesting: Bool = false
  ) {
    self.storage = storage
    self.delegateAdapter = delegateAdapter
    super.init()
    if isTesting {
      return
    }

    queue.async { [weak self] in
      guard let self = self else {
        return
      }
      entitlementsByProductId = self.storage.get(EntitlementsByProductId.self) ?? [:]

      backingAll = Set(entitlementsByProductId.values.joined())
    }
  }

  // MARK: - Public API

  /// Returns a `Set` of ``Entitlement``s belonging to a given `productId`.
  ///
  /// - Parameter productId: A `String` representing a `productId`
  /// - Returns: A `Set` of ``Entitlement``s
  public func byProductId(_ productId: String) -> Set<Entitlement> {
    return queue.sync {
      entitlementsByProductId[productId] ?? []
    }
  }

  /// Returns a `Set` of ``Entitlement`` objects belonging to a given set of `productId`s.
  ///
  /// - Parameter productIds: A `Set` of `String`s representing product identifiers.
  /// - Returns: A `Set` of ``Entitlement`` objects.
  public func byProductIds(_ productIds: Set<String>) -> Set<Entitlement> {
    return queue.sync {
      var entitlements: Set<Entitlement> = []
      for productId in productIds {
        if let productEntitlements = entitlementsByProductId[productId] {
          entitlements.formUnion(productEntitlements)
        }
      }
      return entitlements
    }
  }

  // MARK: - Private API

  func subscriptionStatusDidSet(_ subscriptionStatus: SubscriptionStatus) {
    queue.async { [weak self] in
      guard let self = self else {
        return
      }
      switch subscriptionStatus {
      case .active(let entitlements):
        // An active status can hold entitlements that aren't active, such as web ones
        // decoded with isActive false. They don't belong in `active`.
        self.backingActive = entitlements.filter { $0.isActive }
      default:
        self.backingActive = []
      }
    }
  }

  func setEntitlementsFromConfig(_ entitlementsByProductId: [String: Set<Entitlement>]) {
    queue.async { [weak self] in
      guard let self = self else {
        return
      }
      self.entitlementsByProductId = entitlementsByProductId
    }
  }
}
