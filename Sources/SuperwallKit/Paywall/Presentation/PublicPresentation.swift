//
//  File.swift
//
//
//  Created by Jake Mor on 10/9/21.
//
// swiftlint:disable function_body_length

import Combine
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension Superwall {
  // MARK: - Dismiss
  /// Dismisses the presented paywall.
  ///
  /// - Parameter completion: An optional completion block that gets called after the paywall is dismissed.
  /// Defaults to `nil`.
  @objc public func dismiss(completion: (() -> Void)? = nil) {
    Task { [weak self] in
      await self?.dismiss()
      completion?()
    }
  }

  /// Objective-C-only method. Dismisses the presented paywall.
  @available(swift, obsoleted: 1.0)
  @objc public func dismiss() {
    Task { [weak self] in
      await self?.dismiss()
    }
  }

  /// Dismisses the presented paywall, if one exists.
  ///
  /// Does nothing on watchOS and tvOS, which can't show paywalls.
  @MainActor
  @nonobjc
  public func dismiss() async {
    #if canImport(WebKit)
    guard let paywallViewController = paywallViewController else {
      return
    }
    await withCheckedContinuation { continuation in
      dismiss(
        paywallViewController,
        result: .declined
      ) {
        continuation.resume()
      }
    }
    #endif
  }

  #if canImport(WebKit)
  /// Dismisses the presented paywall, if it exists, in order to present a different one.
  @MainActor
  func dismissForNextPaywall() async {
    guard let paywallViewController = paywallViewController else {
      return
    }

    await withCheckedContinuation { continuation in
      dismiss(
        paywallViewController,
        result: .declined,
        closeReason: .forNextPaywall
      ) {
        continuation.resume()
      }
    }
  }
  #endif

  // MARK: - Register

  /// Registers a placement to access a feature. When the placement is added to a campaign on the Superwall dashboard, it can show a paywall.
  ///
  /// This shows a paywall to the user when: A placement you provide is added to a campaign on the [Superwall Dashboard](https://superwall.com/dashboard); the user matches an audience filter in the campaign; and the user doesn't have an active subscription.
  ///
  /// Before using this method, you'll first need to create a campaign and add the placement to the campaign on the [Superwall Dashboard](https://superwall.com/dashboard).
  ///
  /// The paywall shown to the user is determined by the audience filters defined in the campaign. When a user is assigned a paywall within an audience, they will continue to see that paywall unless you remove the paywall from the audience or reset assignments to the paywall.
  ///
  /// - Parameters:
  ///   -  placement: The name of the placement you wish to register.
  ///   - params: Optional parameters you'd like to pass with your placement. These can be referenced within the audience filters of your campaign. Keys beginning with `$` are reserved for Superwall and will be dropped. Values can be any JSON encodable value, URLs or Dates. Arrays and dictionaries as values are not supported at this time, and will be dropped. Defaults to `nil`.
  ///   - handler: An optional handler whose functions provide status updates for a paywall. Defaults to `nil`.
  ///   - feature: A completion block containing a feature that you wish to paywall. Access to this block is remotely configurable via the [Superwall Dashboard](https://superwall.com/dashboard). If the paywall is set to _Non Gated_, this will be called when the paywall is dismissed or if the user is already paying. If the paywall is _Gated_, this will be called only if the user is already paying or if they begin paying. If no paywall is configured, this gets called immediately. This will not be called in the event of an error, which you can detect via the `handler`.
  public func register(
    placement: String,
    params: [String: Any]? = nil,
    handler: PaywallPresentationHandler? = nil,
    feature: @escaping () -> Void
  ) {
    internallyRegister(
      placement: placement,
      params: params,
      handler: handler,
      feature: feature
    )
  }

  /// Registers an placement which, when added to a campaign on the Superwall dashboard, can show a paywall.
  ///
  /// This shows a paywall to the user when: A placement you provide is added to a campaign on the [Superwall Dashboard](https://superwall.com/dashboard); the user matches an audience filter in the campaign; and the user doesn't have an active subscription.
  ///
  /// Before using this method, you'll first need to create a campaign and add the placement to the campaign on the [Superwall Dashboard](https://superwall.com/dashboard).
  ///
  /// The paywall shown to the user is determined by the audience filters defined in the campaign. When a user is assigned a paywall within an audience, they will continue to see that paywall unless you remove the paywall from the audience or reset assignments to the paywall.
  ///
  /// - Parameters:
  ///   -  placement: The name of the placement you wish to register.
  ///   - params: Optional parameters you'd like to pass with your placement. These can be referenced within the audience filters of your campaign. Keys beginning with `$` are reserved for Superwall and will be dropped. Values can be any JSON encodable value, URLs or Dates. Arrays and dictionaries as values are not supported at this time, and will be dropped. Defaults to `nil`.
  ///   - handler: An optional handler whose functions provide status updates for a paywall. Defaults to `nil`.
  public func register(
    placement: String,
    params: [String: Any]? = nil,
    handler: PaywallPresentationHandler? = nil
  ) {
    internallyRegister(placement: placement, params: params, handler: handler)
  }

  private func internallyRegister(
    placement: String,
    params: [String: Any]? = nil,
    handler: PaywallPresentationHandler? = nil,
    feature completion: (() -> Void)? = nil
  ) {
    let publisher = PassthroughSubject<PaywallState, Never>()
    // The main queue serializes this registration's state before calling the host.
    var lifecycle = RegistrationLifecycle(gated: true, subscribed: false)
    var sentWillDismiss = false

    publisher
      .receive(on: DispatchQueue.main)
      .subscribe(
        Subscribers.Sink(
          receiveCompletion: { _ in },
          receiveValue: { [weak self] state in
            guard lifecycle.phase != .finished else { return }
            switch state {
            case .presented(let paywallInfo):
              guard lifecycle.phase == .waiting else { return }
              lifecycle = RegistrationLifecycle(gated: paywallInfo.featureGatingBehavior == .gated, subscribed: false)
              guard lifecycle.receive(.present).contains(.onPresent) else { return }
              // Register custom callback handler if provided
              if let callbackHandler = handler?.onCustomCallbackHandler {
                self?.dependencyContainer.customCallbackRegistry.register(
                  paywallIdentifier: paywallInfo.identifier,
                  handler: callbackHandler
                )
              }
              handler?.onPresentHandler?(paywallInfo)
            case let .willDismiss(paywallInfo, paywallResult):
              guard !sentWillDismiss else { return }
              sentWillDismiss = true
              if let handler = handler?.onWillDismissHandler {
                handler(paywallInfo, paywallResult)
              } else {
                handler?.onWillDismissHandlerObjc?(
                  paywallInfo,
                  paywallResult.convertForObjc(),
                  paywallResult.product
                )
              }
            case let .dismissed(paywallInfo, paywallResult):
              let reason = paywallInfo.closeReason
              let gated = paywallInfo.featureGatingBehavior == .gated
              let signal: RegistrationLifecycle.Signal
              switch paywallResult {
              case .purchased: signal = .purchased
              case .restored: signal = .restored
              case .declined: signal = .decline
              }
              let replacing = signal == .decline && reason == .forNextPaywall
              let webFailure = signal == .decline && reason == .webViewFailedToLoad
              // A failed web view can close before the presenter reports opening.
              if webFailure && !gated && lifecycle.phase == .waiting {
                lifecycle = RegistrationLifecycle(gated: false, subscribed: false)
                _ = lifecycle.receive(.present)
              }
              let callbacks = lifecycle.receive(webFailure && gated ? .error : signal)
              guard !callbacks.isEmpty else { return }
              if replacing {
                lifecycle = RegistrationLifecycle(gated: true, subscribed: false)
                sentWillDismiss = false
              }
              // Unregister custom callback handler
              self?.dependencyContainer.customCallbackRegistry.unregister(
                paywallIdentifier: paywallInfo.identifier
              )
              if let handler = handler?.onDismissHandler {
                handler(paywallInfo, paywallResult)
              } else {
                handler?.onDismissHandlerObjc?(
                  paywallInfo,
                  paywallResult.convertForObjc(),
                  paywallResult.product
                )
              }
              if !replacing && callbacks.contains(.feature) { completion?() }
              if webFailure && gated {
                let error = InternalPresentationLogic.presentationError(
                  domain: "SWKPresentationError",
                  code: 106,
                  title: "Webview Failed",
                  value: "Trying to present gated paywall but the webview could not load."
                )
                handler?.onErrorHandler?(error)
              }
            case .skipped(let reason):
              let callbacks = lifecycle.receive(.skip)
              guard callbacks.contains(.onSkip) else { return }
              if let handler = handler?.onSkipHandler {
                handler(reason)
              } else {
                handler?.onSkipHandlerObjc?(reason.toObjc())
              }
              if callbacks.contains(.feature) { completion?() }
            case .presentationError(let error):
              guard lifecycle.receive(.error).contains(.onError) else { return }
              handler?.onErrorHandler?(error)  // otherwise turning internet off would give unlimited access
            }
          }
        ))

    // Queue the work behind any register call already in flight and return.
    // `register` can be called from any thread, so the queue has to be safe to
    // add to from any thread.
    registerTaskCoordinator.enqueue { [weak self] in
      await self?.trackAndPresentPaywall(
        forPlacement: placement,
        params: params,
        paywallOverrides: nil,
        isFeatureGatable: completion != nil,
        publisher: publisher,
        feature: completion
      )
    }
  }

  /// Objective-C-only convenience method. Registers a placement which, when added to a campaign on the Superwall dashboard, can show a paywall.
  ///
  /// This shows a paywall to the user when: A placement you provide is added to a campaign on the [Superwall Dashboard](https://superwall.com/dashboard); the user matches an audience in the campaign; and the user doesn't have an active subscription.
  ///
  /// Before using this method, you'll first need to create a campaign and add the placement to the campaign on the [Superwall Dashboard](https://superwall.com/dashboard).
  ///
  /// The paywall shown to the user is determined by the audience filters defined in the campaign. When a user is assigned a paywall within an audience, they will continue to see that paywall unless you remove the paywall from the audience or reset assignments to the paywall.
  ///
  /// - Parameters:
  ///   -  placement: The name of the placement you wish to register.
  @available(swift, obsoleted: 1.0)
  @objc public func register(placement: String) {
    internallyRegister(placement: placement)
  }

  /// Objective-C-only convenience method. Registers a placement which, when added to a campaign on the Superwall dashboard, can show a paywall.
  ///
  /// This shows a paywall to the user when: A placement you provide is added to a campaign on the [Superwall Dashboard](https://superwall.com/dashboard); the user matches an audience in the campaign; and the user doesn't have an active subscription.
  ///
  /// Before using this method, you'll first need to create a campaign and add the placement to the campaign on the [Superwall Dashboard](https://superwall.com/dashboard).
  ///
  /// The paywall shown to the user is determined by the audience filters defined in the campaign. When a user is assigned a paywall within an audience, they will continue to see that paywall unless you remove the paywall from the audience or reset assignments to the paywall.
  ///
  /// - Parameters:
  ///   -  placement: The name of the placement you wish to register.
  ///   - params: Optional parameters you'd like to pass with your placement. These can be referenced within the audience filters of your campaign. Keys beginning with `$` are reserved for Superwall and will be dropped. Values can be any JSON encodable value, URLs or Dates. Arrays and dictionaries as values are not supported at this time, and will be dropped. Defaults to `nil`.
  @available(swift, obsoleted: 1.0)
  @objc public func register(
    placement: String,
    params: [String: Any]?
  ) {
    internallyRegister(placement: placement, params: params)
  }

  private func trackAndPresentPaywall(
    forPlacement placement: String,
    params: [String: Any]? = nil,
    paywallOverrides: PaywallOverrides? = nil,
    isFeatureGatable: Bool,
    publisher: PassthroughSubject<PaywallState, Never>,
    feature: (() -> Void)? = nil
  ) async {
    do {
      try TrackingLogic.checkNotSuperwallEvent(placement)
    } catch {
      publisher.send(.presentationError(error))
      publisher.send(completion: .finished)
      return
    }

    let trackableEvent = UserInitiatedPlacement.Track(
      rawName: placement,
      canImplicitlyTriggerPaywall: false,
      audienceFilterParams: params ?? [:],
      isFeatureGatable: isFeatureGatable
    )
    let trackResult = await track(trackableEvent)

    let presentationRequest = dependencyContainer.makePresentationRequest(
      .explicitTrigger(trackResult.data),
      paywallOverrides: paywallOverrides,
      isPaywallPresented: isPaywallPresented,
      type: .presentation
    )
    #if canImport(WebKit)
    await internallyPresent(presentationRequest, publisher)
    #else
    await internallyPresent(presentationRequest, publisher, feature: feature)
    #endif
  }
}
// Generated from lean/SDKCore.lean by pnpm core:generate. Do not edit.
/// One request. The owner serializes signals and invokes the returned callbacks in order.
struct RegistrationLifecycle: Sendable, Equatable {
  enum Phase: Sendable { case waiting, showing, finished }
  enum Signal: String, Sendable {
    case present, skip, error, decline, purchased, restored, cancelled, failed, pending
  }
  enum Dismissal: String, Sendable { case declined, purchased, restored }
  enum Callback: Sendable, Equatable {
    case onPresent, onSkip, onError, onWillDismiss(Dismissal), onDismiss(Dismissal), feature
  }

  private(set) var phase: Phase = .waiting
  let isGated: Bool
  private let grant: Bool
  private static let policies = [true, true, true, true, false, false, false, true]

  /// e2e-d4 is open. The default retains the shipping policy.
  init(gated: Bool, subscribed: Bool, unlockSubscriber: Bool = false) {
    isGated = gated
    grant = Self.policies[(gated ? 4 : 0) + (subscribed ? 2 : 0) + (unlockSubscriber ? 1 : 0)]
  }

  mutating func receive(_ signal: Signal) -> [Callback] {
    let (next, callbacks) = transition(signal)
    phase = next
    return callbacks
  }

  private func transition(_ signal: Signal) -> (Phase, [Callback]) {
    switch (phase, signal) {
    case (.waiting, .present):
      return (.showing, [.onPresent])
    case (.waiting, .skip):
      return (.finished, [.onSkip, .feature])
    case (.waiting, .error):
      return (.finished, [.onError])
    case (.showing, .error):
      return (.finished, [.onError])
    case (.showing, .decline):
      return grant ? (.finished, [.onWillDismiss(.declined), .onDismiss(.declined), .feature]) : (.finished, [.onWillDismiss(.declined), .onDismiss(.declined)])
    case (.showing, .purchased):
      return (.finished, [.onWillDismiss(.purchased), .onDismiss(.purchased), .feature])
    case (.showing, .restored):
      return (.finished, [.onWillDismiss(.restored), .onDismiss(.restored), .feature])
    default: return (phase, [])
    }
  }
}
