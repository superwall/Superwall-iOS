@testable import SuperwallKit
import Foundation
import Testing

@MainActor
struct RegistrationCallbackTests {
  private func callbacks(_ states: [PaywallState]) -> [String] {
    var events: [String] = []
    let handler = PaywallPresentationHandler()
    handler.onPresent { _ in events.append("present") }
    handler.onWillDismiss { _, _ in events.append("willDismiss") }
    handler.onDismiss { _, _ in events.append("dismiss") }
    handler.onSkip { _ in events.append("skip") }
    handler.onError { events.append("error:\(($0 as NSError).code)") }
    let receive = Superwall.registrationReceiver(registry: CustomCallbackRegistry(), handler: handler) {
      events.append("feature")
    }
    for state in states { receive(state) }
    return events
  }

  private func info(_ gating: FeatureGatingBehavior, _ reason: PaywallCloseReason) -> PaywallInfo {
    var wall = Paywall.stub()
    wall.featureGating = gating
    wall.closeReason = reason
    return wall.getInfo(fromPlacement: nil)
  }

  @Test func skipAndErrorAreTerminal() {
    let skip = PaywallState.skipped(.noAudienceMatch)
    let error = PaywallState.presentationError(NSError(domain: "test", code: 123))
    #expect(callbacks([skip, skip, error]) == ["skip", "feature"])
    #expect(callbacks([error, error, skip]) == ["error:123"])
  }

  @Test func duplicateDismissalAndLateSignalsCannotUnlockTwice() {
    let wall = info(.gated, .systemLogic)
    let events = callbacks([
      .presented(wall), .presented(wall),
      .willDismiss(wall, .restored), .willDismiss(wall, .restored),
      .dismissed(wall, .restored), .dismissed(wall, .restored),
      .skipped(.noAudienceMatch), .presentationError(NSError(domain: "test", code: 123))
    ])
    #expect(events == ["present", "willDismiss", "dismiss", "feature"])
  }

  @Test func replacementDefersFeatureUntilTheNextDismissal() {
    let first = info(.nonGated, .forNextPaywall)
    let next = info(.nonGated, .manualClose)
    let events = callbacks([
      .presented(first), .willDismiss(first, .declined), .dismissed(first, .declined),
      .presented(next), .willDismiss(next, .declined), .dismissed(next, .declined)
    ])
    #expect(events == ["present", "willDismiss", "dismiss", "present", "willDismiss", "dismiss", "feature"])
  }

  @Test func webFailureBeforePresentationRespectsGating() {
    let gated = info(.gated, .webViewFailedToLoad)
    let open = info(.nonGated, .webViewFailedToLoad)
    #expect(callbacks([.dismissed(gated, .declined), .presented(gated)]) == ["dismiss", "error:106"])
    #expect(callbacks([.dismissed(open, .declined), .presented(open)]) == ["dismiss", "feature"])
  }
}
