//
//  PaywallOffScreenWindowTests.swift
//  SuperwallKit
//
//  Created by Superwall on 16/12/2026.
//
// swiftlint:disable all

import Combine
import Foundation
import Testing
import UIKit
@testable import SuperwallKit

/// Counts how many times the app hears the paywall finished.
private final class FinishCountingDelegate: PaywallViewControllerDelegate {
  var results: [PaywallResult] = []

  func paywall(
    _ paywall: PaywallViewController,
    didFinishWith result: PaywallResult,
    shouldDismiss: Bool
  ) {
    results.append(result)
  }
}

/// A `getPaywall` view controller the app showed as a window's root and asks
/// for again after closing that window.
@Suite("A paywall that's still the root of a window it was shown in")
@MainActor
struct PaywallOffScreenWindowTests {
  /// The view controller holds its dependencies unowned and starts tasks that
  /// outlive the test, so anything it depends on lives for the whole process.
  private static var retained: [AnyObject] = []

  private func makeViewController() -> (PaywallViewController, DependencyContainer) {
    let container = DependencyContainer()
    Self.retained.append(container)
    let webView = SWWebView(
      isiOSAppOnMac: false,
      messageHandler: PaywallMessageHandler(
        receiptManager: container.receiptManager,
        factory: container,
        permissionHandler: FakePermissionHandler(),
        customCallbackRegistry: container.customCallbackRegistry
      ),
      isOnDeviceCacheEnabled: true,
      factory: container
    )
    let viewController = PaywallViewController(
      paywall: .stub(),
      deviceHelper: container.deviceHelper,
      factory: container,
      storage: container.storage,
      network: container.network,
      webView: webView,
      webEntitlementRedeemer: container.webEntitlementRedeemer,
      cache: nil,
      paywallArchiveManager: nil,
      customCallbackRegistry: container.customCallbackRegistry
    )
    Self.retained.append(viewController)
    return (viewController, container)
  }

  /// What `getPaywall` does with the view controller before returning it.
  private func claim(
    _ viewController: PaywallViewController,
    in container: DependencyContainer,
    delegate: FinishCountingDelegate? = nil,
    placement: String = "placement"
  ) {
    let adapter = PaywallViewControllerDelegateAdapter(swiftDelegate: delegate, objcDelegate: nil)
    Self.retained.append(adapter)
    if let delegate {
      Self.retained.append(delegate)
    }
    let request = container.makePresentationRequest(
      .implicitTrigger(PlacementData(name: placement, parameters: [:], createdAt: Date())),
      isDebuggerLaunched: false,
      isPaywallPresented: false,
      type: .getPaywall(adapter)
    )
    viewController.set(
      request: request,
      paywall: .stub(),
      paywallStatePublisher: PassthroughSubject(),
      unsavedOccurrence: nil
    )
  }

  /// A window the app has closed: it has no scene, and still has the paywall's view.
  private func makeClosedWindow(root: UIViewController, holding viewController: PaywallViewController) -> UIWindow {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
    window.windowScene = nil
    window.rootViewController = root
    window.addSubview(viewController.view)
    return window
  }

  @Test("A claim made before its view has loaded leaves the view unloaded")
  func claimBeforeTheViewLoads() {
    let (viewController, container) = makeViewController()
    claim(viewController, in: container)
    #expect(!viewController.isViewLoaded)
  }

  @Test("A closed window stops having the paywall as its root when the paywall is claimed again")
  func claimLeavesAClosedWindow() {
    let (viewController, container) = makeViewController()
    let window = makeClosedWindow(root: viewController, holding: viewController)

    claim(viewController, in: container)

    #expect(window.rootViewController == nil)
  }

  @Test("A paywall that never heard its closed window went away finishes that presentation")
  func claimFinishesThePresentationInAClosedWindow() async {
    let (viewController, container) = makeViewController()
    let delegate = FinishCountingDelegate()
    claim(viewController, in: container, delegate: delegate)
    viewController.loadViewIfNeeded()
    viewController.viewWillAppear(false)
    viewController.viewDidAppear(false)
    #expect(viewController.isPresented)
    let window = makeClosedWindow(root: viewController, holding: viewController)

    claim(viewController, in: container, delegate: delegate)

    #expect(window.rootViewController == nil)
    for _ in 0..<250 where viewController.isPresented {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    #expect(!viewController.isPresented)
    #expect(delegate.results.count == 1)
  }

  @Test("Shown again straight after leaving a closed window, the paywall is presented for the new request")
  func shownAgainForTheNewRequest() {
    let (viewController, container) = makeViewController()
    claim(viewController, in: container, placement: "first")
    viewController.loadViewIfNeeded()
    viewController.viewWillAppear(false)
    viewController.viewDidAppear(false)
    #expect(viewController.info.presentedByPlacementWithName == "first")
    let window = makeClosedWindow(root: viewController, holding: viewController)

    claim(viewController, in: container, placement: "second")
    #expect(window.rootViewController == nil)
    viewController.viewWillAppear(false)
    viewController.viewDidAppear(false)

    #expect(viewController.isPresented)
    #expect(viewController.info.presentedByPlacementWithName == "second")
  }

  @Test(
    "The app that showed the paywall in the closed window hears it finished, not the one asking for it next",
    arguments: [false, true]
  )
  func finishGoesToTheDelegateOfTheClosedWindow(isShownAgainBeforeTheDismissalFinishes: Bool) async {
    let (viewController, container) = makeViewController()
    let first = FinishCountingDelegate()
    let second = FinishCountingDelegate()
    claim(viewController, in: container, delegate: first)
    viewController.loadViewIfNeeded()
    viewController.viewWillAppear(false)
    viewController.viewDidAppear(false)
    let window = makeClosedWindow(root: viewController, holding: viewController)

    claim(viewController, in: container, delegate: second)
    #expect(window.rootViewController == nil)
    if isShownAgainBeforeTheDismissalFinishes {
      viewController.viewWillAppear(false)
      viewController.viewDidAppear(false)
    }

    for _ in 0..<250 where first.results.isEmpty && second.results.isEmpty {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    // Long enough for a second, wrong call to land.
    try? await Task.sleep(nanoseconds: 200_000_000)
    #expect(first.results.count == 1)
    #expect(second.results.isEmpty)
  }

  @Test("A hidden window stops having the paywall as its root too")
  func claimLeavesAHiddenWindow() {
    guard let scene = UIApplication.sharedApplication?.connectedScenes.first as? UIWindowScene else {
      return
    }
    let (viewController, container) = makeViewController()
    let window = UIWindow(windowScene: scene)
    window.rootViewController = viewController
    window.addSubview(viewController.view)
    #expect(window.isHidden)

    claim(viewController, in: container)

    #expect(window.rootViewController == nil)
  }

  @Test("A closed window with another root keeps it")
  func claimKeepsAnotherRoot() {
    let (viewController, container) = makeViewController()
    let other = UIViewController()
    let window = makeClosedWindow(root: other, holding: viewController)

    claim(viewController, in: container)

    #expect(window.rootViewController === other)
  }

  @Test("A window that's on screen keeps the paywall as its root")
  func onScreenWindowKeepsThePaywall() {
    guard let scene = UIApplication.sharedApplication?.connectedScenes.first as? UIWindowScene else {
      return
    }
    let (viewController, _) = makeViewController()
    let window = UIWindow(windowScene: scene)
    window.rootViewController = viewController
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    viewController.stopBeingRootOfOffScreenWindow()

    #expect(window.rootViewController === viewController)
  }
}
