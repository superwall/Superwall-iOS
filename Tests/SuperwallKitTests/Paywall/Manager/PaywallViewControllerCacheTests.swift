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

  /// A cache holding a view controller under each of `keys`.
  @MainActor
  private func makeCache(
    keys: [String],
    dependencyContainer: DependencyContainer
  ) -> (PaywallViewControllerCache, [String: PaywallViewController]) {
    let locale = dependencyContainer.deviceHelper.localeIdentifier
    let cache = PaywallViewControllerCache(deviceLocaleString: locale)
    var controllers: [String: PaywallViewController] = [:]
    for key in keys {
      let controller = dependencyContainer.makePaywallViewController(
        for: .stub(),
        withCache: cache,
        withPaywallArchiveManager: nil,
        delegate: nil
      )
      controller.cacheKey = key
      cache.save(controller, forKey: key)
      controllers[key] = controller
    }
    return (cache, controllers)
  }

  @Test("Unloading keys removes those view controllers and leaves the rest")
  @MainActor
  func unloadKeys() {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(keys: ["a", "b", "c"], dependencyContainer: dependencyContainer)

    cache.unload(keys: ["a", "b", "not cached"])

    #expect(cache.getPaywallViewController(forKey: "a") == nil)
    #expect(cache.getPaywallViewController(forKey: "b") == nil)
    #expect(cache.getPaywallViewController(forKey: "c") === controllers["c"])
  }

  @Test("Unloading without keys removes every view controller")
  @MainActor
  func unloadAll() {
    let dependencyContainer = DependencyContainer()
    let (cache, _) = makeCache(keys: ["a", "b"], dependencyContainer: dependencyContainer)

    cache.unload(keys: nil)

    #expect(cache.getPaywallViewController(forKey: "a") == nil)
    #expect(cache.getPaywallViewController(forKey: "b") == nil)
  }

  @Test("Unloading keeps the view controller on screen", arguments: [true, false])
  @MainActor
  func unloadKeepsPresented(byKey: Bool) throws {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(keys: ["a", "b"], dependencyContainer: dependencyContainer)
    let onScreen = try #require(controllers["a"])
    cache.markPresented(onScreen, forKey: "a")

    cache.unload(keys: byKey ? ["a", "b"] : nil)

    #expect(cache.getPaywallViewController(forKey: "a") === onScreen)
    #expect(cache.activePaywallViewController === onScreen)
    #expect(cache.getPaywallViewController(forKey: "b") == nil)
  }

  @Test("Unloading keeps a view controller the SDK has asked to show before it appears", arguments: [true, false])
  @MainActor
  func unloadKeepsRequested(byKey: Bool) throws {
    let dependencyContainer = DependencyContainer()
    let (cache, controllers) = makeCache(keys: ["a", "b"], dependencyContainer: dependencyContainer)
    let requested = try #require(controllers["a"])
    requested.store.update(PaywallViewUpdate.sdkPresentationRequested)
    #expect(cache.activePaywallViewController == nil)

    cache.unload(keys: byKey ? ["a", "b"] : nil)

    #expect(cache.getPaywallViewController(forKey: "a") === requested)
    #expect(cache.getPaywallViewController(forKey: "b") == nil)
  }

  @Test("Unloading lets go of the view controller")
  @MainActor
  func unloadReleases() {
    let dependencyContainer = DependencyContainer()
    let locale = dependencyContainer.deviceHelper.localeIdentifier
    let cache = PaywallViewControllerCache(deviceLocaleString: locale)
    weak var unloaded: PaywallViewController?
    autoreleasepool {
      let controller = dependencyContainer.makePaywallViewController(
        for: .stub(),
        withCache: cache,
        withPaywallArchiveManager: nil,
        delegate: nil
      )
      cache.save(controller, forKey: "a")
      unloaded = controller
    }
    #expect(unloaded != nil)

    autoreleasepool {
      cache.unload(keys: ["a"])
    }

    #expect(unloaded == nil)
  }
}
