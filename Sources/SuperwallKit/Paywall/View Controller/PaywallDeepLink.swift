//
//  PaywallDeepLink.swift
//  SuperwallKit
//

#if canImport(WebKit)
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Opens a deep link a paywall asked for.
enum PaywallDeepLink {
  /// Opens a URL and calls back on the main actor with whether it was opened.
  typealias Opener = (_ url: URL, _ completion: @escaping @MainActor (Bool) -> Void) -> Void

  /// Opens `url`, then, once it has opened, reports it and closes the paywall when
  /// `shouldDismiss`. A link nothing can open leaves the paywall open and isn't reported,
  /// as on Android, rather than closing the paywall on a screen that never appears.
  @MainActor
  static func open(
    _ url: URL,
    shouldDismiss: Bool,
    using opener: Opener,
    didOpen: @escaping @MainActor () -> Void,
    dismiss: @escaping @MainActor () -> Void
  ) {
    opener(url) { success in
      guard success else {
        Logger.debug(
          logLevel: .warn,
          scope: .paywallViewController,
          message: "Nothing could open the deep link, so the paywall stays open.",
          info: ["url": url]
        )
        return
      }
      didOpen()
      if shouldDismiss {
        dismiss()
      }
    }
  }

  /// Opens `url` with the system.
  static let openWithSystem: Opener = { url, completion in
    #if os(macOS)
    let opened = NSWorkspace.shared.open(url)
    Task { @MainActor in completion(opened) }
    #else
    guard let sharedApplication = PlatformApplication.sharedApplication else {
      Task { @MainActor in completion(false) }
      return
    }
    sharedApplication.open(url, options: [:]) { opened in
      Task { @MainActor in completion(opened) }
    }
    #endif
  }
}
#endif
