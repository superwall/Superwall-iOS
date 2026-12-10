//
//  PaywallViewControllerCacheState.swift
//  SuperwallKit
//
//  Created by Superwall on 05/11/2026.
//

#if canImport(WebKit)
import Foundation

typealias PaywallViewControllerCacheStore = StateStore<
  PaywallViewControllerCacheContext,
  PaywallViewControllerCacheState
>

/// The paywall view controllers kept for reuse, and which one is on screen.
/// Changed only by ``PaywallViewControllerCacheUpdate`` reducers, which
/// ``PaywallViewControllerCacheAction``s apply.
///
/// Only ``PaywallViewControllerCacheUpdate`` can set the fields (through
/// ``applying(_:)``), and it keeps ``presentedKey``
/// pointing at a cached controller, so a controller saved later under the
/// same key is never taken for the one on screen.
struct PaywallViewControllerCacheState {
  /// The cached view controllers, keyed by ``PaywallCacheLogic/key(identifier:locale:)``.
  private(set) var controllers: [String: PaywallViewController] = [:]
  /// The key of the cached view controller on screen, if any. Always one of
  /// the keys in ``controllers``.
  private(set) var presentedKey: String?
  /// The view controllers an unload dropped, by key, without keeping them
  /// alive. The app or a presentation may still hold one and show it, and it's
  /// then cached again.
  private(set) var unloaded: [String: UnloadedController] = [:]

  var presentedController: PaywallViewController? {
    guard let presentedKey else {
      return nil
    }
    return controllers[presentedKey]
  }
}

/// A view controller an unload dropped, for as long as something else keeps
/// it alive.
struct UnloadedController {
  weak var controller: PaywallViewController?
}

/// The ways ``PaywallViewControllerCacheState`` can change.
enum PaywallViewControllerCacheUpdate: Reducer {
  /// A controller was saved under a key, replacing any saved there before.
  /// Replacing the controller on screen means the one on screen is no longer
  /// cached.
  case saved(PaywallViewController, key: String)
  /// The controllers under these keys were removed. Removing the one on
  /// screen means nothing cached is on screen.
  case removed(keys: Set<String>)
  /// The controllers under these keys were unloaded. Unlike a removed one, an
  /// unloaded controller that appears later is cached again.
  case unloaded(keys: Set<String>)
  /// This controller appeared, with this key. If it was unloaded and nothing
  /// has been cached under the key since, it's cached again. Nothing cached is
  /// on screen if another controller is cached under the key, or none is.
  case presented(PaywallViewController, key: String)
  /// This controller was dismissed. Does nothing if another controller is the
  /// one on screen, as when one paywall is shown while another finishes
  /// closing.
  case dismissed(PaywallViewController)

  func reduce(_ state: PaywallViewControllerCacheState) -> PaywallViewControllerCacheState {
    state.applying(self)
  }
}

extension PaywallViewControllerCacheState {
  /// The state after `update`. The only place the fields change.
  func applying(_ update: PaywallViewControllerCacheUpdate) -> PaywallViewControllerCacheState {
    var state = self
    switch update {
    case let .saved(controller, key):
      if state.presentedKey == key,
        state.controllers[key] !== controller {
        state.presentedKey = nil
      }
      state.controllers[key] = controller
      state.unloaded.removeValue(forKey: key)
    case .removed(let keys):
      for key in keys {
        state.controllers.removeValue(forKey: key)
        state.unloaded.removeValue(forKey: key)
      }
      if let presentedKey = state.presentedKey,
        keys.contains(presentedKey) {
        state.presentedKey = nil
      }
    case .unloaded(let keys):
      state.unloaded = state.unloaded.filter { $0.value.controller != nil }
      for key in keys {
        if let controller = state.controllers.removeValue(forKey: key) {
          state.unloaded[key] = UnloadedController(controller: controller)
        }
      }
      if let presentedKey = state.presentedKey,
        keys.contains(presentedKey) {
        state.presentedKey = nil
      }
    case let .presented(controller, key):
      if state.controllers[key] == nil,
        state.unloaded[key]?.controller === controller {
        state.controllers[key] = controller
        state.unloaded.removeValue(forKey: key)
      }
      state.presentedKey = state.controllers[key] === controller ? key : nil
    case .dismissed(let controller):
      if state.presentedController === controller {
        state.presentedKey = nil
      }
    }
    return state
  }
}

/// Everything the cache's actions need. ``PaywallViewControllerCache``
/// provides it in the SDK, and tests provide a fake.
protocol PaywallViewControllerCacheContext: AnyObject {
  var store: PaywallViewControllerCacheStore { get }

  /// Lets go of view controllers the cache no longer holds. Called with the
  /// store unlocked. The controllers must be let go of on the main thread,
  /// since dropping the last reference to one tears down its views.
  func release(_ released: ReleasedControllers)
}

/// View controllers the cache has dropped, held until they're released on
/// the main thread.
///
/// Only this box holds them once the store has dropped them, so whoever
/// empties it lets go of the last reference the cache had.
final class ReleasedControllers: @unchecked Sendable {
  private(set) var controllers: [PaywallViewController]

  init(_ controllers: [PaywallViewController]) {
    self.controllers = controllers
  }

  /// Empties the box.
  func empty() {
    controllers = []
  }
}

/// Every change to the cache. Each runs with the store locked, and releases
/// the controllers it drops once the store is unlocked.
enum PaywallViewControllerCacheAction: StoreAction {
  /// Saves a view controller, replacing any under the same key.
  case save(PaywallViewController, key: String)
  /// Removes the view controller under a key.
  case remove(key: String)
  /// Removes every view controller but the one on screen, and forgets the
  /// unloaded ones, so one the app shows later isn't cached again.
  case removeAllExceptPresented
  /// Removes these view controllers, apart from the one on screen and any
  /// that's no longer the one cached under its key.
  case unload([PaywallViewController])
  /// This view controller appeared, with this key.
  case presented(PaywallViewController, key: String)
  /// This view controller was dismissed.
  case dismissed(PaywallViewController)

  func execute(in context: PaywallViewControllerCacheContext) {
    let update: PaywallViewControllerCacheUpdate
    var dropped: [PaywallViewController] = []

    switch self {
    case let .save(controller, key):
      update = .saved(controller, key: key)
      if let old = context.store.read({ $0.controllers[key] }),
        old !== controller {
        dropped = [old]
      }
    case .remove(let key):
      update = .removed(keys: [key])
      dropped = context.store.read { $0.controllers[key] }.map { [$0] } ?? []
    case .removeAllExceptPresented:
      let removed = context.store.read { state in
        state.controllers.filter { $0.key != state.presentedKey }
      }
      let unloadedKeys = context.store.read { Set($0.unloaded.keys) }
      update = .removed(keys: unloadedKeys.union(removed.keys))
      dropped = Array(removed.values)
    case .unload(let controllers):
      let removed = context.store.read { state in
        state.controllers.filter { key, cached in
          if key == state.presentedKey {
            return false
          }
          return controllers.contains { $0 === cached }
        }
      }
      update = .unloaded(keys: Set(removed.keys))
      dropped = Array(removed.values)
    case let .presented(controller, key):
      update = .presented(controller, key: key)
    case .dismissed(let controller):
      update = .dismissed(controller)
    }

    context.store.update(update)

    if dropped.isEmpty {
      return
    }
    let released = ReleasedControllers(dropped)
    context.store.deferUntilUnlocked {
      context.release(released)
    }
  }
}
#endif
