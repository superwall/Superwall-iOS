//
//  PaywallInterfaceStyle.swift
//  SuperwallKit
//

#if canImport(WebKit)
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Decides whether a paywall's native views (its background, the loading
/// placeholder, its buttons and the status bar) use the dark style.
///
/// The paywall page follows ``Superwall/setInterfaceStyle(to:)`` before the
/// system setting, so the native views behind it must too, or a page forced
/// light sits on the dark background with white status bar text.
enum PaywallInterfaceStyle {
  /// The override set with ``Superwall/setInterfaceStyle(to:)`` wins. Without
  /// one, the style the paywall's own traits resolve to, which follows a style
  /// the app forces on its window as well as the system setting.
  static func isDark(
    override: InterfaceStyle?,
    traitsAreDark: Bool
  ) -> Bool {
    if let override = override {
      return override == .dark
    }
    return traitsAreDark
  }

  /// The paywall's background for the style, falling back to its light color
  /// when it has no dark one.
  static func backgroundColor(
    light: PlatformColor,
    dark: PlatformColor?,
    isDark: Bool
  ) -> PlatformColor {
    if isDark {
      return dark ?? light
    }
    return light
  }

  /// The style the paywall's page is told it has, in place of the device's, so
  /// the page and the native views behind it can't disagree. One of the
  /// `interfaceStyle` values the page already knows.
  static func templateToken(isDark: Bool) -> String {
    let style: InterfaceStyle = isDark ? .dark : .light
    return style.description
  }

  /// What the app had set on the paywall when the SDK forced a style on it,
  /// to put back once the override is cleared.
  struct AppStyle {
    #if os(macOS)
    let appearance: NSAppearance?
    #else
    let style: UIUserInterfaceStyle
    #endif
  }

  #if os(macOS)
  /// The appearance to force on the paywall's view, or `nil` to inherit the
  /// window's.
  static func appearance(for override: InterfaceStyle?) -> NSAppearance? {
    switch override {
    case .light:
      return NSAppearance(named: .aqua)
    case .dark:
      return NSAppearance(named: .darkAqua)
    case nil:
      return nil
    }
  }

  /// Whether an appearance is a dark one.
  static func isDark(_ appearance: NSAppearance?) -> Bool {
    return appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }
  #else
  /// The style to force on the paywall's view controller, so the page's
  /// `prefers-color-scheme` and the native buttons agree with the override.
  static func userInterfaceStyle(for override: InterfaceStyle?) -> UIUserInterfaceStyle {
    switch override {
    case .light:
      return .light
    case .dark:
      return .dark
    case nil:
      return .unspecified
    }
  }

  /// The status bar style that reads over a background.
  static func statusBarStyle(over backgroundColor: UIColor?) -> UIStatusBarStyle {
    if backgroundColor?.isDarkColor == true {
      return .lightContent
    }
    return .darkContent
  }
  #endif
}

#if os(macOS)
/// The paywall's root view on macOS, which tells the paywall when its
/// appearance changes: the system's, or one the app sets on its window.
final class PaywallRootView: NSView {
  var effectiveAppearanceDidChange: (() -> Void)?

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    effectiveAppearanceDidChange?()
  }
}
#endif
#endif
