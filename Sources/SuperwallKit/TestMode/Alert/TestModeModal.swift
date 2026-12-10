//
//  TestModeModal.swift
//  Superwall
//
//  Created by Claude on 2026-01-27.
//

#if canImport(WebKit)
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Result from the test mode modal.
struct TestModeModalResult {
  /// The selected entitlements with their states.
  let entitlements: Set<Entitlement>

  /// The selected free trial override setting.
  let freeTrialOverride: FreeTrialOverride

  /// What the tester chose the last time the modal closed, for when it can't
  /// be shown. Nothing saved means no entitlements, and a choice for an
  /// entitlement that isn't in `availableEntitlements` is left out, as the
  /// modal leaves it out.
  static func saved(
    in defaults: UserDefaults,
    availableEntitlements: [String],
    initialFreeTrialOverride: FreeTrialOverride
  ) -> TestModeModalResult {
    let selections = TestModeSettingsStore.loadSelections(from: defaults)
      .filter { availableEntitlements.contains($0.key) }
    return TestModeModalResult(
      entitlements: TestModeSettingsStore.entitlements(from: selections),
      freeTrialOverride: TestModeSettingsStore.loadFreeTrialOverride(
        from: defaults,
        fallback: initialFreeTrialOverride
      )
    )
  }
}

#if !os(macOS)
/// Presents the test mode modal when a user is first detected as being in test mode.
enum TestModeModal {
  @MainActor
  static func present(
    reason: TestModeReason,
    userId: String,
    isIdentified: Bool,
    hasPurchaseController: Bool,
    availableEntitlements: [String],
    initialFreeTrialOverride: FreeTrialOverride,
    apiKey: String,
    networkEnvironment: SuperwallOptions.NetworkEnvironment,
    defaults: UserDefaults = .standard,
    from viewController: UIViewController
  ) async -> TestModeModalResult {
    await withCheckedContinuation { continuation in
      let modal = TestModeModalViewController(
        reason: reason,
        userId: userId,
        isIdentified: isIdentified,
        hasPurchaseController: hasPurchaseController,
        availableEntitlements: availableEntitlements,
        initialFreeTrialOverride: initialFreeTrialOverride,
        apiKey: apiKey,
        networkEnvironment: networkEnvironment,
        defaults: defaults
      )
      modal.onDismiss = { entitlements, freeTrialOverride in
        continuation.resume(returning: TestModeModalResult(
          entitlements: entitlements,
          freeTrialOverride: freeTrialOverride
        ))
      }

      let navController = TestModeNavigationController(rootViewController: modal)
      navController.onClose = { [weak modal] in
        modal?.closeWithoutOK()
      }
      navController.navigationBar.isHidden = true
      navController.modalPresentationStyle = .pageSheet

      let presenter = topPresenter(from: viewController)
      presenter.present(navController, animated: true)

      // UIKit silently refuses when the presenter is already showing
      // something, which would leave this waiting forever. Fall back to the
      // tester's saved choices so config can still finish loading.
      if navController.presentingViewController == nil {
        Logger.debug(
          logLevel: .warn,
          scope: .superwallCore,
          message: "Couldn't show the test mode sheet, so using the saved test mode settings."
        )
        modal.finish()
      } else {
        // That only catches a refusal UIKit makes on the spot. A sheet it
        // accepted can still never reach the screen, and then nothing would
        // ever close it, so stop waiting for that one too.
        giveUpIfNeverShown(navController, modal: modal)
      }
    }
  }

  /// How long an accepted sheet gets to start appearing. UIKit starts a
  /// presentation on the next turn of the run loop, so this only passes for a
  /// sheet that is never going to show.
  static let noShowTimeout: TimeInterval = 3

  /// Falls back to the saved settings if `navController` still hasn't started
  /// appearing after `timeout`. Config waits on this sheet, so one that never
  /// shows would otherwise leave every `register` call waiting for good.
  static func giveUpIfNeverShown(
    _ navController: TestModeNavigationController,
    modal: TestModeModalViewController,
    after timeout: TimeInterval = noShowTimeout
  ) {
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
      if navController.hasStartedAppearing {
        return
      }
      Logger.debug(
        logLevel: .warn,
        scope: .superwallCore,
        message: "The test mode sheet never appeared, so using the saved test mode settings."
      )
      // Take it back from UIKit so it can't turn up later with nothing listening.
      if navController.presentingViewController != nil {
        navController.dismiss(animated: false, completion: nil)
      }
      modal.finish()
    }
  }

  /// Walks up from `viewController` to the screen on top, skipping any that
  /// are on their way out, so the modal can sit above sheets like the
  /// Customer Center.
  static func topPresenter(from viewController: UIViewController) -> UIViewController {
    var presenter = viewController
    while let presented = presenter.presentedViewController,
      !presented.isBeingDismissed {
      presenter = presented
    }
    return presenter
  }
}

/// Reports when the whole sheet closes, including when the screen below it is
/// dismissed and takes the sheet with it without OK being tapped. Pushing a
/// detail screen inside the sheet doesn't count.
final class TestModeNavigationController: UINavigationController {
  var onClose: (() -> Void)?

  /// Set once UIKit starts putting the sheet on screen.
  private(set) var hasStartedAppearing = false

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    hasStartedAppearing = true
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // Still around if it's only covered by something presented on top.
    if view.window != nil || presentedViewController != nil {
      return
    }
    onClose?()
  }
}

extension TestModeModalViewController {
  /// Hands back the selections, at most once.
  func finish() {
    let onDismiss = self.onDismiss
    self.onDismiss = nil
    onDismiss?(buildEntitlements(), selectedFreeTrialOverride)
  }

  /// Saves and hands back the selections as OK would, for when the sheet
  /// closes some other way.
  func closeWithoutOK() {
    saveSettings()
    finish()
  }
}
#endif
#endif
