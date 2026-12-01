//
//  File.swift
//  
//
//  Created by Yusuf Tör on 23/09/2022.
//

#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Combine

enum PresentationRequestType: Equatable, CustomStringConvertible {
  /// Presenting via ``Superwall/register(placement:params:handler:feature:)``.
  case presentation

  #if canImport(WebKit)
  /// Get the paywall view controller via
  /// ``Superwall/getPaywall(forPlacement:params:paywallOverrides:delegate:)``.
  case getPaywall(PaywallViewControllerDelegateAdapter)
  #else
  /// Never made on watchOS and tvOS, which have no paywall view controllers.
  case getPaywall(Never)
  #endif

  /// Get the presentation result via ``Superwall/getPresentationResult(forPlacement:)``
  case getPresentationResult

  /// Get the presentation result from a placement that's used internally.
  case handleImplicitTrigger

  /// Get the presentation result for a `paywall_decline` placement to decide whether to
  /// close the paywall view controller or not.
  case paywallDeclineCheck

  /// Confirm all the assignments
  case confirmAllAssignments

  var isGettingPresentationResult: Bool {
    switch self {
    case .presentation,
      .getPaywall:
      return false
    case .getPresentationResult,
      .handleImplicitTrigger,
      .paywallDeclineCheck,
      .confirmAllAssignments:
      return true
    }
  }

  var shouldConfirmAssignments: Bool {
    switch self {
    case .presentation,
      .getPaywall,
      .getPresentationResult,
      .handleImplicitTrigger,
      .confirmAllAssignments:
      return true
    case .paywallDeclineCheck:
      return false
    }
  }

  /// Whether a holdout or no-match result tracks `trigger_fire` and, for a holdout, saves the
  /// audience occurrence.
  ///
  /// `getPresentationResult` and the paywall decline check only ask for the result, so neither
  /// records a trigger fire or uses up an occurrence, just as neither does for a paywall result.
  /// Of the two, only `getPresentationResult` confirms assignments.
  var shouldTrackTriggerFire: Bool {
    switch self {
    case .presentation,
      .getPaywall,
      .handleImplicitTrigger,
      .confirmAllAssignments:
      return true
    case .getPresentationResult,
      .paywallDeclineCheck:
      return false
    }
  }

  var description: String {
    switch self {
    case .presentation:
      return "presentation"
    case .getPaywall:
      return "getPaywallViewController"
    case .getPresentationResult:
      return "getPresentationResult"
    case .handleImplicitTrigger,
      .paywallDeclineCheck:
      return "getImplicitPresentationResult"
    case .confirmAllAssignments:
      return "confirmAllAssignments"
    }
  }

  #if canImport(WebKit)
  func getPaywallVcDelegateAdapter() -> PaywallViewControllerDelegateAdapter? {
    switch self {
    case .getPaywall(let adapter):
      return adapter
    default:
      return nil
    }
  }

  func hasObjcDelegate() -> Bool {
    switch self {
    case .getPaywall(let adapter):
      return adapter.hasObjcDelegate
    default:
      return false
    }
  }
  #endif

  static func == (lhs: PresentationRequestType, rhs: PresentationRequestType) -> Bool {
    switch (lhs, rhs) {
    case (.handleImplicitTrigger, .handleImplicitTrigger),
      (.paywallDeclineCheck, .paywallDeclineCheck),
      (.getPresentationResult, .getPresentationResult),
      (.presentation, .presentation),
      (.getPaywall, .getPaywall),
      (.confirmAllAssignments, .confirmAllAssignments):
      return true
    default:
      return false
    }
  }
}

/// Defines the information needed to request the presentation of a paywall.
struct PresentationRequest {
  /// The type of trigger (implicit/explicit/fromIdentifier), and associated data.
  let presentationInfo: PresentationInfo

  /// The view controller to present the paywall on, if any.
  var presenter: PlatformViewController?

  /// Overrides the default behavior and products of a paywall.
  var paywallOverrides: PaywallOverrides?

  /// When the audience filter was evaluated for this request, which is after it waits for the
  /// config and subscription status, not when the placement was registered. Entitlements that
  /// arrive later weren't seen by the audience.
  var audienceEvaluatedAt: Date?

  /// The entitlements the matched audience saw active when its filter was evaluated. Nil until
  /// then.
  var entitlementIdsSeenByAudience: Set<String>?

  /// The source function type that initiated the presentation request.
  var presentationSourceType: String? {
    switch presentationInfo {
    case .implicitTrigger:
      return "implicit"
    case .explicitTrigger,
      .fromIdentifier:
      switch flags.type {
      case .getPaywall:
        return "getPaywall"
      case .presentation:
        return "register"
      case .paywallDeclineCheck,
        .handleImplicitTrigger,
        .getPresentationResult,
        .confirmAllAssignments:
        return nil
      }
    }
  }

  struct Flags {
    var isDebuggerLaunched: Bool
    var subscriptionStatus: AnyPublisher<SubscriptionStatus, Never>
    var isPaywallPresented: Bool
    var type: PresentationRequestType
  }
  var flags: Flags

  /// A `Just` publisher that that emits the request object once and finishes.
  var publisher: AnyPublisher<Self, Error> {
    Just(self)
      .setFailureType(to: Error.self)
      .eraseToAnyPublisher()
  }
}

extension PresentationRequest: Stubbable {
  // Note: If making a stub in a test and needing to change things like
  // configManager, this may not work because the original one will be
  // deallocated and cause a crash. You'll need to create the request yourself.
  static func stub() -> PresentationRequest {
    let dependencyContainer = DependencyContainer()
    return dependencyContainer.makePresentationRequest(
      .explicitTrigger(.stub()),
      paywallOverrides: nil,
      isDebuggerLaunched: false,
      isPaywallPresented: false,
      type: .presentation
    )
  }
}
