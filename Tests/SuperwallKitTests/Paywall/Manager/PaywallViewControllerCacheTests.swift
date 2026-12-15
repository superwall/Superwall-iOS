//
//  PaywallCacheTests.swift
//
//
//  Created by Yusuf Tör on 09/03/2022.
//

// swiftlint:disable all

import Foundation
import Testing
@testable import SuperwallKit

struct PaywallViewControllerCacheTests {
  @Test
  @MainActor
  func saveAndRetrievePaywall() throws {
    // Given
    let dependencyContainer = DependencyContainer()
    let locale = dependencyContainer.deviceHelper.localeIdentifier
    let paywallCache = PaywallViewControllerCache(deviceLocaleString: locale)
    let id = "myid"
    let key = PaywallCacheLogic.key(identifier: id, locale: locale)
    let paywall = dependencyContainer.makePaywallViewController(
      for: .stub(),
      withCache: paywallCache,
      withPaywallArchiveManager: nil,
      delegate: nil
    )
    paywall.cacheKey = key

    // When
    paywallCache.save(paywall, forKey: key)

    let cachedPaywall = paywallCache.getPaywallViewController(forKey: key)

    // Then
    #expect(cachedPaywall == paywall)
  }

  @Test
  @MainActor
  func saveAndRemovePaywall_withId() {
    // Given
    let dependencyContainer = DependencyContainer()
    let locale = dependencyContainer.deviceHelper.localeIdentifier
    let paywallCache = PaywallViewControllerCache(deviceLocaleString: locale)
    let id = "myid"
    let key = PaywallCacheLogic.key(identifier: id, locale: locale)
    let paywall = dependencyContainer.makePaywallViewController(
      for: .stub(),
      withCache: paywallCache,
      withPaywallArchiveManager: nil,
      delegate: nil
    )
    paywall.cacheKey = key

    // When
    paywallCache.save(paywall, forKey: key)

    var cachedPaywall = paywallCache.getPaywallViewController(forKey: key)

    #expect(cachedPaywall == paywall)

    paywallCache.removePaywallViewController(forKey: key)

    // Then
    cachedPaywall = paywallCache.getPaywallViewController(forKey: key)

    #expect(cachedPaywall == nil)
  }

  @Test
  @MainActor
  func clearCache() {
    // Given
    let dependencyContainer = DependencyContainer()
    let locale = dependencyContainer.deviceHelper.localeIdentifier
    let paywallCache = PaywallViewControllerCache(deviceLocaleString: locale)
    let paywallId1 = "id1"
    let key1 = PaywallCacheLogic.key(identifier: paywallId1, locale: locale)

    let paywall1 = dependencyContainer.makePaywallViewController(
      for: .stub(),
      withCache: paywallCache,
      withPaywallArchiveManager: nil,
      delegate: nil
    )
    paywall1.cacheKey = key1

    let paywallId2 = "id2"
    let key2 = PaywallCacheLogic.key(identifier: paywallId2, locale: locale)
    let paywall2 = dependencyContainer.makePaywallViewController(
      for: .stub(),
      withCache: paywallCache,
      withPaywallArchiveManager: nil,
      delegate: nil
    )
    paywall2.cacheKey = key2

    // When
    paywallCache.save(paywall1, forKey: key1)
    paywallCache.save(paywall2, forKey: key2)

    let cachedPaywall1 = paywallCache.getPaywallViewController(forKey: key1)
    let cachedPaywall2 = paywallCache.getPaywallViewController(forKey: key2)

    #expect(cachedPaywall1 == paywall1)
    #expect(cachedPaywall2 == paywall2)

    paywallCache.removeAll()

    // Then
    let nilPaywall1 = paywallCache.getPaywallViewController(forKey: key1)
    let nilPaywall2 = paywallCache.getPaywallViewController(forKey: key2)

    #expect(nilPaywall1 == nil)
    #expect(nilPaywall2 == nil)
  }

  // MARK: - Unloading

  /// A cache holding a view controller for each of `paywallIds`, under a key
  /// for `locale`.
  @MainActor
  private func makeCache(
    paywallIds: [String],
    locale: String = "en_US",
    dependencyContainer: DependencyContainer
  ) -> (PaywallViewControllerCache, [String: PaywallViewController]) {
    let cache = PaywallViewControllerCache(deviceLocaleString: locale)
    var controllers: [String: PaywallViewController] = [:]
    for paywallId in paywallIds {
      let controller = dependencyContainer.makePaywallViewController(
        for: .stub().setting(\.identifier, to: paywallId),
        withCache: cache,
        withPaywallArchiveManager: nil,
        delegate: nil
      )
      let key = PaywallCacheLogic.key(identifier: paywallId, locale: locale)
      controller.cacheKey = key
      cache.save(controller, forKey: key)
      controllers[paywallId] = controller
    }
    return (cache, controllers)
  }

  private func cached(_ cache: PaywallViewControllerCache) -> Set<ObjectIdentifier> {
    return cache.store.read { Set($0.controllers.values.map(ObjectIdentifier.init)) }
  }

  @Test("Unloading paywalls removes their view controllers and leaves the rest")
  @MainActor
  func unloadPaywallIds() throws {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(paywallIds: ["a", "b", "c"], dependencyContainer: dependencyContainer)

    cache.unload(paywallIds: ["a", "b", "not cached"])

    #expect(cached(cache) == [ObjectIdentifier(try #require(controllers["c"]))])
  }

  @Test("Unloading a paywall removes the view controller cached for it under another locale")
  @MainActor
  func unloadPaywallCachedUnderAnotherLocale() {
    let dependencyContainer = DependencyContainer()
    let (cache, _) = makeCache(paywallIds: ["a"], locale: "fr_FR", dependencyContainer: dependencyContainer)

    cache.unload(paywallIds: ["a"])

    #expect(cached(cache).isEmpty)
  }

  @Test("Unloading without ids removes every view controller")
  @MainActor
  func unloadAll() {
    let dependencyContainer = DependencyContainer()
    let (cache, _) = makeCache(paywallIds: ["a", "b"], dependencyContainer: dependencyContainer)

    cache.unload(paywallIds: nil)

    #expect(cached(cache).isEmpty)
  }

  @Test("Unloading keeps the view controller on screen", arguments: [true, false])
  @MainActor
  func unloadKeepsPresented(byId: Bool) throws {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(paywallIds: ["a", "b"], dependencyContainer: dependencyContainer)
    let onScreen = try #require(controllers["a"])
    cache.markPresented(onScreen, forKey: onScreen.cacheKey)

    cache.unload(paywallIds: byId ? ["a", "b"] : nil)

    #expect(cached(cache) == [ObjectIdentifier(onScreen)])
    #expect(cache.activePaywallViewController === onScreen)
  }

  @Test("Unloading keeps a view controller the SDK has asked to show before it appears", arguments: [true, false])
  @MainActor
  func unloadKeepsRequested(byId: Bool) throws {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(paywallIds: ["a", "b"], dependencyContainer: dependencyContainer)
    let requested = try #require(controllers["a"])
    requested.store.update(PaywallViewUpdate.sdkPresentationRequested)
    #expect(cache.activePaywallViewController == nil)

    cache.unload(paywallIds: byId ? ["a", "b"] : nil)

    #expect(cached(cache) == [ObjectIdentifier(requested)])
  }

  @Test("A view controller shown after its paywall was unloaded is the one on screen, and is cached again")
  @MainActor
  func presentedAfterUnload() throws {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(paywallIds: ["a"], dependencyContainer: dependencyContainer)
    let heldByApp = try #require(controllers["a"])
    cache.unload(paywallIds: nil)
    #expect(cached(cache).isEmpty)

    cache.markPresented(heldByApp, forKey: heldByApp.cacheKey)

    #expect(cache.activePaywallViewController === heldByApp)
    cache.unload(paywallIds: nil)
    #expect(cached(cache) == [ObjectIdentifier(heldByApp)])

    cache.markDismissed(heldByApp)
    #expect(cache.activePaywallViewController == nil)
    cache.unload(paywallIds: nil)
    #expect(cached(cache).isEmpty)
  }

  @Test("A view controller shown after its paywall was unloaded and loaded again isn't taken for the new one")
  @MainActor
  func presentedAfterUnloadAndReload() throws {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(paywallIds: ["a"], dependencyContainer: dependencyContainer)
    let heldByApp = try #require(controllers["a"])
    cache.unload(paywallIds: nil)
    let reloaded = dependencyContainer.makePaywallViewController(
      for: .stub().setting(\.identifier, to: "a"),
      withCache: cache,
      withPaywallArchiveManager: nil,
      delegate: nil
    )
    cache.save(reloaded, forKey: heldByApp.cacheKey)

    cache.markPresented(heldByApp, forKey: heldByApp.cacheKey)

    #expect(cache.activePaywallViewController == nil)
    #expect(cached(cache) == [ObjectIdentifier(reloaded)])
  }

  @Test("A view controller shown after its paywall was unloaded and the cache was reset isn't cached again")
  @MainActor
  func presentedAfterUnloadAndReset() throws {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(paywallIds: ["a"], dependencyContainer: dependencyContainer)
    let heldByApp = try #require(controllers["a"])
    cache.unload(paywallIds: nil)
    cache.removeAll()

    cache.markPresented(heldByApp, forKey: heldByApp.cacheKey)

    #expect(cache.activePaywallViewController == nil)
    #expect(cached(cache).isEmpty)
  }

  @Test("Unloading lets go of the view controller")
  @MainActor
  func unloadReleases() {
    let dependencyContainer = DependencyContainer()
    let cache = PaywallViewControllerCache(deviceLocaleString: "en_US")
    weak var unloaded: PaywallViewController?
    autoreleasepool {
      let controller = dependencyContainer.makePaywallViewController(
        for: .stub().setting(\.identifier, to: "a"),
        withCache: cache,
        withPaywallArchiveManager: nil,
        delegate: nil
      )
      cache.save(controller, forKey: "a_en_US")
      unloaded = controller
    }
    #expect(unloaded != nil)

    autoreleasepool {
      cache.unload(paywallIds: ["a"])
    }

    #expect(unloaded == nil)
  }
}
