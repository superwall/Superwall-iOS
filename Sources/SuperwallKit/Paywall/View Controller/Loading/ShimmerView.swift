//
//  File.swift
//  
//
//  Created by Yusuf Tör on 05/10/2022.
//

#if canImport(WebKit)
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
/// The placeholder shown while a paywall loads, with a highlight sweeping
/// across it.
///
/// A Mac window has no orientation, so the placeholder follows the shape of
/// the view: the landscape one when it's wider than it is tall.
final class ShimmerView: NSView {
  private(set) var isLightBackground: Bool
  private let placeholderView = NSImageView()
  private let shimmerImageView = NSImageView()
  private var isShowingLandscape: Bool?

  private lazy var gradientLayer: CAGradientLayer = {
    let gradientLayer = CAGradientLayer()
    gradientLayer.frame = bounds
    gradientLayer.startPoint = CGPoint(x: 0.0, y: 1.0)
    gradientLayer.endPoint = CGPoint(x: 1.0, y: 1.0)

    gradientLayer.colors = Self.gradientColors(isLightBackground: isLightBackground)
    gradientLayer.locations = [0, 0.5, 1.0]
    gradientLayer.add(animation, forKey: animation.keyPath)
    return gradientLayer
  }()

  private lazy var animation: CABasicAnimation = {
    let animation = CABasicAnimation(keyPath: "locations")
    animation.fromValue = [-1.0, -0.5, 0.0]
    animation.toValue = [1.0, 1.5, 2.0]
    animation.repeatCount = .infinity
    animation.duration = 2.0
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    animation.isRemovedOnCompletion = false
    return animation
  }()

  init(
    backgroundColor: NSColor,
    tintColor: NSColor,
    isLightBackground: Bool
  ) {
    self.isLightBackground = isLightBackground
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    translatesAutoresizingMaskIntoConstraints = false

    for imageView in [placeholderView, shimmerImageView] {
      imageView.imageScaling = .scaleProportionallyUpOrDown
      imageView.translatesAutoresizingMaskIntoConstraints = false
      imageView.wantsLayer = true
      addSubview(imageView)
      NSLayoutConstraint.activate([
        imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
        imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        imageView.topAnchor.constraint(equalTo: topAnchor),
        imageView.bottomAnchor.constraint(equalTo: bottomAnchor)
      ])
    }
    restyle(
      backgroundColor: backgroundColor,
      tintColor: tintColor,
      isLightBackground: isLightBackground
    )
    updatePlaceholder()
  }

  /// Colours the placeholder for the paywall's background, when it's made and
  /// whenever the paywall's interface style changes while it loads.
  func restyle(
    backgroundColor: NSColor,
    tintColor: NSColor,
    isLightBackground: Bool
  ) {
    self.isLightBackground = isLightBackground
    layer?.backgroundColor = backgroundColor.cgColor
    placeholderView.contentTintColor = tintColor.withAlphaComponent(0.25)
    shimmerImageView.contentTintColor = tintColor.withAlphaComponent(1.0)
    gradientLayer.colors = Self.gradientColors(isLightBackground: isLightBackground)
  }

  private static func gradientColors(isLightBackground: Bool) -> [CGColor] {
    let edgesColor = NSColor.white.withAlphaComponent(0.0).cgColor
    let centerColor = NSColor.white.withAlphaComponent(isLightBackground ? 0.5 : 0.2).cgColor
    return [edgesColor, centerColor, edgesColor]
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    updatePlaceholder()
    shimmerImageView.layer?.mask = gradientLayer
    gradientLayer.frame = shimmerImageView.bounds
  }

  private func updatePlaceholder() {
    let isLandscape = bounds.width > bounds.height
    guard isLandscape != isShowingLandscape else {
      return
    }
    isShowingLandscape = isLandscape
    let name = isLandscape
      ? "SuperwallKit_paywall_placeholder_landscape"
      : "SuperwallKit_paywall_placeholder"
    let image = Bundle.module.image(forResource: name)
    image?.isTemplate = true
    placeholderView.image = image
    shimmerImageView.image = image
    alphaValue = isLandscape ? 0.4 : 1
  }
}
#else
final class ShimmerView: UIImageView {
  private(set) var isLightBackground: Bool
  private lazy var gradientLayer: CAGradientLayer = {
    let gradientLayer = CAGradientLayer()
    gradientLayer.frame = self.bounds
    gradientLayer.startPoint = CGPoint(x: 0.0, y: 1.0)
    gradientLayer.endPoint = CGPoint(x: 1.0, y: 1.0)

    gradientLayer.colors = Self.gradientColors(isLightBackground: isLightBackground)
    gradientLayer.locations = [0, 0.5, 1.0]
    gradientLayer.add(animation, forKey: animation.keyPath)
    return gradientLayer
  }()

  private var placeholderImage: UIImage {
    if UIWindow.isLandscape {
      guard let placeholder = UIImage(
        named: "SuperwallKit_paywall_placeholder_landscape",
        in: Bundle.module,
        compatibleWith: nil
      ) else {
        return UIImage()
      }
      alpha = 0.4
      return placeholder
    } else {
      guard let placeholder = UIImage(
        named: "SuperwallKit_paywall_placeholder",
        in: Bundle.module,
        compatibleWith: nil
      ) else {
        return UIImage()
      }
      alpha = 1
      return placeholder
    }
  }

  private lazy var animation: CABasicAnimation = {
    let animation = CABasicAnimation(keyPath: "locations")
    animation.fromValue = [-1.0, -0.5, 0.0]
    animation.toValue = [1.0, 1.5, 2.0]
    animation.repeatCount = .infinity
    animation.duration = 2.0
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    animation.isRemovedOnCompletion = false
    return animation
  }()

  private let shimmerImageView = UIImageView()

  init(
    backgroundColor: UIColor,
    tintColor: UIColor,
    isLightBackground: Bool
  ) {
    self.isLightBackground = isLightBackground
    super.init(frame: .zero)

    // add the shimmer
    addSubview(shimmerImageView)
    NSLayoutConstraint.activate([
      shimmerImageView.leadingAnchor.constraint(equalTo: leadingAnchor),
      shimmerImageView.trailingAnchor.constraint(equalTo: trailingAnchor),
      shimmerImageView.topAnchor.constraint(equalTo: topAnchor),
      shimmerImageView.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    restyle(
      backgroundColor: backgroundColor,
      tintColor: tintColor,
      isLightBackground: isLightBackground
    )

    translatesAutoresizingMaskIntoConstraints = false
    shimmerImageView.translatesAutoresizingMaskIntoConstraints = false

    image = placeholderImage
    shimmerImageView.image = placeholderImage

    contentMode = .scaleAspectFit
    shimmerImageView.contentMode = .scaleAspectFit

    clipsToBounds = true
    shimmerImageView.clipsToBounds = true

    shimmerImageView.layer.mask = gradientLayer
  }

  /// Colours the placeholder for the paywall's background, when it's made and
  /// whenever the paywall's interface style changes while it loads.
  func restyle(
    backgroundColor: UIColor,
    tintColor: UIColor,
    isLightBackground: Bool
  ) {
    self.isLightBackground = isLightBackground
    self.tintColor = tintColor.withAlphaComponent(0.25)
    shimmerImageView.tintColor = tintColor.withAlphaComponent(1.0)
    self.backgroundColor = backgroundColor
    shimmerImageView.backgroundColor = backgroundColor
    gradientLayer.colors = Self.gradientColors(isLightBackground: isLightBackground)
  }

  private static func gradientColors(isLightBackground: Bool) -> [CGColor] {
    let edgesColor = UIColor.white.withAlphaComponent(0.0).cgColor
    let centerColor = UIColor.white.withAlphaComponent(isLightBackground ? 0.5 : 0.2).cgColor
    return [edgesColor, centerColor, edgesColor]
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    gradientLayer.frame = bounds
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    image = placeholderImage
    shimmerImageView.image = placeholderImage
  }
}
#endif
#endif
