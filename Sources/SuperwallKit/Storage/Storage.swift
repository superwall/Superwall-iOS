//
//  CacheManager.swift
//  
//
//  Created by Brian Anglin on 8/3/21.
//

import Foundation

class Storage {
  private static let mmpInstallAttributionWindow: TimeInterval = 7 * 24 * 60 * 60

  /// The interface that manages core data.
  let coreDataManager: CoreDataManager

  /// The API key, set on configure.
  var apiKey = ""

  /// The API key for debugging, set when handling a deep link.
  var debugKey = ""

  /// Indicates whether first seen has been tracked.
  var didTrackFirstSeen: Bool {
    get {
      queue.sync {
        _didTrackFirstSeen
      }
    }
    set {
      queue.async { [weak self] in
        self?.didTrackFirstSeen = newValue
      }
    }
  }
  private var _didTrackFirstSeen = false

  /// Indicates whether first seen has been tracked.
  var didTrackFirstSession: Bool {
    get {
      queue.sync {
        _didTrackFirstSession
      }
    }
    set {
      queue.async { [weak self] in
        self?.didTrackFirstSession = newValue
      }
    }
  }
  private var _didTrackFirstSession = false

  /// Whether a first-session deep link has been stored. Kept in memory so
  /// later deep links don't read the disk.
  private var _didRecordFirstSessionDeepLink = false

  /// Indicates whether static config hasn't been called before.
  ///
  /// Users upgrading from older SDK versions will not have called static config.
  /// This means that we'll need to wait for assignments before firing triggers.
  var neverCalledStaticConfig = false

  /// The assignments for the user loaded from the cache.
  private var assignments: Set<Assignment>? {
    get {
      queue.sync {
        self._assignments
      }
    }
    set {
      queue.async { [weak self] in
        self?._assignments = newValue
      }
    }
  }
  private var _assignments: Set<Assignment>?

  private let queue = DispatchQueue(label: "com.superwall.storage")

  /// The disk cache.
  private let cache: Cache

  private unowned let factory: DeviceHelperFactory & HasExternalPurchaseControllerFactory

  // MARK: - Configuration

  init(
    factory: DeviceHelperFactory & HasExternalPurchaseControllerFactory,
    cache: Cache = .makeDefault(),
    coreDataManager: CoreDataManager? = nil
  ) {
    self.cache = cache
    self.factory = factory

    // Migration must run before any reads from cache, including the reads
    // below and IdentityManager.init() which reads AliasId/AppUserId.
    // Without this, users upgrading from SDK v3 (data store v2) could get
    // a new alias ID assigned before V2Migrator moves their data from
    // Documents to Application Support.
    //
    // It must also run before the Core Data store is opened, so that
    // V5Migrator can move the store while nothing is using it.
    Storage.migrateData(cache: cache)

    self.coreDataManager = coreDataManager ?? CoreDataManager()

    self._didTrackFirstSeen = self.cache.read(DidTrackFirstSeen.self) == true

    // If we've already tracked firstSeen, then it can't be the first session. Useful for those upgrading.
    if _didTrackFirstSeen {
      self._didTrackFirstSession = true
    } else {
      self._didTrackFirstSession = self.cache.read(DidTrackFirstSession.self) == true
    }

    self._didRecordFirstSessionDeepLink = self.cache.read(FirstSessionDeepLinkURL.self) != nil
  }

  func configure(apiKey: String) {
    updateSdkVersion()
    clearCachesIfApiKeyChanged(newApiKey: apiKey)
    self.apiKey = apiKey
  }

  private func clearCachesIfApiKeyChanged(newApiKey: String) {
    let previousApiKey = cache.read(LastApiKey.self)

    if let previousApiKey, previousApiKey != newApiKey {
      cache.delete(LatestConfig.self)
      cache.delete(LatestEnrichment.self)
      cache.delete(IsTestModeActiveSubscription.self)
    }

    if previousApiKey != newApiKey {
      cache.write(newApiKey, forType: LastApiKey.self)
    }
  }

  private static func migrateData(cache: Cache) {
    let version = cache.read(Version.self) ?? cache.read(Version.self, fromDirectory: .appSpecificDocuments) ?? .v1
    FileManagerMigrator.migrate(
      fromVersion: version,
      cache: cache
    )
  }

  /// Checks to see whether a user has upgraded from normal to static config.
  /// This blocks triggers until assignments is returned.
  private func updateSdkVersion() {
    let actualSdkVersion = sdkVersion
    let previousSdkVersion = cache.read(SdkVersion.self)

    if actualSdkVersion != previousSdkVersion {
      save(actualSdkVersion, forType: SdkVersion.self)
    }

    if previousSdkVersion == nil {
      neverCalledStaticConfig = true
    }
  }

  /// Clears data that is user specific.
  func reset() {
    coreDataManager.deleteAllEntities()
    cache.cleanUserFiles()
    cache.cleanUserCodes()

    queue.async { [weak self] in
      self?._assignments = nil
      self?._didTrackFirstSeen = false
    }

    recordFirstSeenTracked()
  }

  // MARK: - Custom
  /// Tracks and stores first seen for the user.
	func recordFirstSeenTracked() {
    queue.async {
      if self._didTrackFirstSeen {
        return
      }

      Task {
        await Superwall.shared.track(InternalSuperwallEvent.FirstSeen())
      }
      self.save(true, forType: DidTrackFirstSeen.self)
      self.save(Date(), forType: FirstSeenDate.self)
      self._didTrackFirstSeen = true
    }
	}

  func recordFirstSessionTracked() {
    queue.async {
      if self._didTrackFirstSession {
        return
      }

      self.save(true, forType: DidTrackFirstSession.self)
      self._didTrackFirstSession = true
    }
  }

  /// Records the app install
  func recordAppInstall(
    trackPlacement: @escaping (Trackable) async -> TrackingResult
  ) {
    let didTrackAppInstall = get(DidTrackAppInstall.self) ?? false
    if didTrackAppInstall {
      return
    }

    let hasExternalPurchaseController = factory.makeHasExternalPurchaseController()
    let deviceInfo = factory.makeDeviceInfo()

    Task {
      let appInstall = InternalSuperwallEvent.AppInstall(
        appInstalledAtString: deviceInfo.appInstalledAtString,
        hasExternalPurchaseController: hasExternalPurchaseController
      )
      _ = await trackPlacement(appInstall)
    }
    save(true, forType: DidTrackAppInstall.self)
  }

  /// Fires the initial install-attribution match and persists completion.
  ///
  /// Returns the spawned task (or `nil` if the request already completed) so
  /// callers and tests can await the match before inspecting persisted state.
  @discardableResult
  func recordMMPInstallAttributionMatch(
    matchInstall: @escaping () async -> Bool
  ) -> Task<Void, Never>? {
    let didCompleteAttributionRequest = get(DidCompleteMMPInstallAttributionRequest.self) ?? false
    if didCompleteAttributionRequest {
      return nil
    }

    return Task { [weak self] in
      let didCompleteRequest = await matchInstall()
      guard didCompleteRequest else {
        return
      }

      self?.save(true, forType: DidCompleteMMPInstallAttributionRequest.self)
    }
  }

  func hasTrackedAppInstall() -> Bool {
    get(DidTrackAppInstall.self) ?? false
  }

  func shouldAttemptInitialMMPInstallAttributionMatch(
    hadTrackedAppInstallBeforeConfigure: Bool,
    appInstalledAtString: String
  ) -> Bool {
    let didCompleteRequest = get(DidCompleteMMPInstallAttributionRequest.self) ?? false
    if didCompleteRequest {
      return false
    }

    let isEligible = get(IsEligibleForMMPInstallAttributionMatch.self) ?? false
    if hadTrackedAppInstallBeforeConfigure && !isEligible {
      return false
    }

    guard isMMPInstallAttributionWindowOpen(appInstalledAtString: appInstalledAtString) else {
      return false
    }

    save(true, forType: IsEligibleForMMPInstallAttributionMatch.self)
    return true
  }

  private func isMMPInstallAttributionWindowOpen(appInstalledAtString: String) -> Bool {
    if appInstalledAtString.isEmpty {
      return true
    }

    let formatterWithFractionalSeconds = ISO8601DateFormatter()
    formatterWithFractionalSeconds.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

    let formatter = ISO8601DateFormatter()

    guard
      let appInstallDate =
        formatterWithFractionalSeconds.date(from: appInstalledAtString)
          ?? formatter.date(from: appInstalledAtString)
    else {
      return true
    }

    return Date().timeIntervalSince(appInstallDate) <= Self.mmpInstallAttributionWindow
  }

  func clearCachedSessionEvents() {
    cache.delete(Transactions.self)
  }

  func trackPaywallOpen() {
    let totalPaywallViews = get(TotalPaywallViews.self) ?? 0
    save(totalPaywallViews + 1, forType: TotalPaywallViews.self)
    save(Date(), forType: LastPaywallView.self)
  }

  /// Overwrites the existing assignments with a new `Set` of assignments to disk.
  func overwriteAssignments(_ newAssignments: Set<Assignment>) {
    let assignments = getAssignments()

    // No need to save again if they're exactly the same assignments.
    if assignments.isFullyEqual(to: newAssignments) {
      return
    }

    save(newAssignments, forType: Assignments.self)
    self.assignments = newAssignments
  }

  /// Saves a confirmed assignment, unless the user no longer holds it (after a reset or identify).
  func updateAssignment(_ newAssignment: Assignment) {
    var assignments = getAssignments()
    guard assignments.contains(where: { $0 === newAssignment }) else { return }
    assignments.update(with: newAssignment)

    save(assignments, forType: Assignments.self)
    self.assignments = assignments
  }

  func getAssignments() -> Set<Assignment> {
    if let assignments = assignments {
      return assignments
    } else {
      let assignments = get(Assignments.self) ?? []
      self.assignments = assignments
      return assignments
    }
  }

// MARK: - Cache Reading & Writing
  func get<Key: Storable>(_ keyType: Key.Type) -> Key.Value? {
    return cache.read(keyType)
  }

  func get<Key: Storable>(_ keyType: Key.Type) -> Key.Value? where Key.Value: Decodable {
    return cache.read(keyType)
  }

  func save<Key: Storable>(_ value: Key.Value, forType keyType: Key.Type) {
    return cache.write(value, forType: keyType)
  }

  func save<Key: Storable>(_ value: Key.Value, forType keyType: Key.Type) where Key.Value: Encodable {
    return cache.write(value, forType: keyType)
  }

  func delete<Key: Storable>(_ keyType: Key.Type) {
    return cache.delete(keyType)
  }

  func delete<Key: Storable>(_ keyType: Key.Type) where Key.Value: Encodable {
    return cache.delete(keyType)
  }
}

// MARK: - First Session Deep Link
extension Storage {
  /// Records the first deep link received during the first app session.
  ///
  /// App Store custom product pages can each specify a deep link that's
  /// delivered on the first app open after install. Only the first deep link
  /// of the first app session is recorded, and it's kept across identity
  /// resets because it describes the install.
  ///
  /// - Parameters:
  ///   - original: The deep link as the app received it.
  ///   - resolved: The deep link mapped from a Superwall app-link, if it was one.
  /// - Returns: `true` if this call recorded the URL, `false` if the first
  ///   app session has already ended or a deep link was already recorded.
  func recordFirstSessionDeepLink(
    original: URL,
    resolved: URL
  ) -> Bool {
    queue.sync {
      if _didTrackFirstSession {
        return false
      }
      if _didRecordFirstSessionDeepLink {
        return false
      }
      save(resolved.absoluteString, forType: FirstSessionDeepLinkURL.self)
      save(
        EnrichmentDeepLink(
          originalUrl: original.absoluteString,
          resolvedUrl: resolved.absoluteString
        ),
        forType: FirstSessionDeepLinkLookup.self
      )
      _didRecordFirstSessionDeepLink = true
      return true
    }
  }
}
