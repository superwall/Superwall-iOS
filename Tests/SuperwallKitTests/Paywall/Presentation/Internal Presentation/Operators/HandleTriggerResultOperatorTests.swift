//
//  File.swift
//
//
//  Created by Yusuf Tör on 05/12/2022.
//

import Foundation
import Testing
@testable import SuperwallKit
import Combine

@Suite(.serialized)
final class HandleTriggerResultOperatorTests {
  var cancellables: [AnyCancellable] = []

  @Test func handleTriggerResult_paywall() async {
    let input = AudienceFilterEvaluationOutcome(
      triggerResult: .paywall(.init(id: "", groupId: "", variant: .init(id: "", type: .treatment, paywallId: "")))
    )

    let statePublisher = PassthroughSubject<PaywallState, Never>()

    await confirmation(expectedCount: 0) { stateConfirmation in
      statePublisher.sink { state in
        stateConfirmation()
      }
      .store(in: &cancellables)

      do {
        _ = try await Superwall.shared.getExperiment(
          request: .stub(),
          audienceOutcome: input,
          debugInfo: [:],
          paywallStatePublisher: statePublisher,
          storage: StorageMock()
        )
      } catch {
        Issue.record()
      }
    }
  }

  @Test func handleTriggerResult_holdout() async {
    //TODO: THis doesn't take into account activateSession
    let experimentId = "abc"
    let input = AudienceFilterEvaluationOutcome(
      triggerResult: .holdout(.init(id: experimentId, groupId: "", variant: .init(id: "", type: .treatment, paywallId: "")))
    )

    let statePublisher = PassthroughSubject<PaywallState, Never>()

    await confirmation(expectedCount: 2) { stateConfirmation in
      statePublisher.sink { completion in
        switch completion {
        case .finished:
          stateConfirmation()
        default:
          break
        }
      } receiveValue: { state in
        switch state {
        case .skipped(let reason):
          switch reason {
          case .holdout(let experiment):
            #expect(experiment.id == experimentId)
            stateConfirmation()
          default:
            break
          }
        default:
          break
        }
      }
      .store(in: &cancellables)

      do {
        _ = try await Superwall.shared.getExperiment(
          request: .stub(),
          audienceOutcome: input,
          debugInfo: [:],
          paywallStatePublisher: statePublisher,
          storage: StorageMock()
        )
        Issue.record("Should fail")
      } catch {
        if let error = error as? PresentationPipelineError,
          case .holdout = error {

        } else {
          Issue.record("Wrong error type")
        }
      }
    }
  }

  @Test func handleTriggerResult_noRuleMatch() async {
    let input = AudienceFilterEvaluationOutcome(
      triggerResult: .noAudienceMatch([])
    )

    let statePublisher = PassthroughSubject<PaywallState, Never>()

    await confirmation(expectedCount: 2) { stateConfirmation in
      statePublisher.sink { completion in
        switch completion {
        case .finished:
          stateConfirmation()
        default:
          break
        }
      } receiveValue: { state in
        switch state {
        case .skipped(let reason):
          switch reason {
          case .noAudienceMatch:
            stateConfirmation()
          default:
            break
          }
        default:
          break
        }
      }
      .store(in: &cancellables)

      do {
        _ = try await Superwall.shared.getExperiment(
          request: .stub(),
          audienceOutcome: input,
          debugInfo: [:],
          paywallStatePublisher: statePublisher,
          storage: StorageMock()
        )
        Issue.record("Should fail")
      } catch {
        if let error = error as? PresentationPipelineError,
          case .noAudienceMatch = error {

        } else {
          Issue.record("Wrong error type")
        }
      }
    }
  }

  @Test func handleTriggerResult_eventNotFound() async {
    let input = AudienceFilterEvaluationOutcome(
      triggerResult: .placementNotFound
    )

    let statePublisher = PassthroughSubject<PaywallState, Never>()

    await confirmation(expectedCount: 2) { stateConfirmation in
      statePublisher.sink { completion in
        switch completion {
        case .finished:
          stateConfirmation()
        default:
          break
        }
      } receiveValue: { state in
        switch state {
        case .skipped(let reason):
          switch reason {
          case .placementNotFound:
            stateConfirmation()
          default:
            break
          }
        default:
          break
        }
      }
      .store(in: &cancellables)

      do {
        _ = try await Superwall.shared.getExperiment(
          request: .stub(),
          audienceOutcome: input,
          debugInfo: [:],
          paywallStatePublisher: statePublisher,
          storage: StorageMock()
        )
        Issue.record("Should fail")
      } catch {
        if let error = error as? PresentationPipelineError,
          case .placementNotFound = error {

        } else {
          Issue.record("Wrong error type")
        }
      }
    }
  }

  @Test func handleTriggerResult_error() async {
    let outputError = NSError(
      domain: "Test",
      code: 1
    )
    let input = AudienceFilterEvaluationOutcome(
      triggerResult: .error(outputError)
    )

    let statePublisher = PassthroughSubject<PaywallState, Never>()

    await confirmation(expectedCount: 2) { stateConfirmation in
      statePublisher.sink { completion in
        switch completion {
        case .finished:
          stateConfirmation()
        default:
          break
        }
      } receiveValue: { state in
        switch state {
        case .presentationError(let error):
          #expect(error as NSError == outputError)
          stateConfirmation()
        default:
          break
        }
      }
      .store(in: &cancellables)

      do {
        _ = try await Superwall.shared.getExperiment(
          request: .stub(),
          audienceOutcome: input,
          debugInfo: [:],
          paywallStatePublisher: statePublisher,
          storage: StorageMock()
        )
        Issue.record("Should fail")
      } catch {
        if let error = error as? PresentationPipelineError,
           case .noPaywallViewController = error {

        } else {
          Issue.record("Wrong error type")
        }
      }
    }
  }

  /// Records the `trigger_fire` results tracked for one placement while a check runs.
  private final class TriggerFireCapture: SuperwallDelegate {
    private let placementName: String
    private let lock = NSLock()
    private var _results: [String] = []
    var results: [String] {
      lock.lock(); defer { lock.unlock() }
      return _results
    }

    init(placementName: String) {
      self.placementName = placementName
    }

    func handleSuperwallEvent(withInfo eventInfo: SuperwallEventInfo) {
      guard case let .triggerFire(placementName, result) = eventInfo.event else {
        return
      }
      // Other suites track trigger fires through the same shared instance.
      if placementName != self.placementName {
        return
      }
      let name: String
      switch result {
      case .holdout: name = "holdout"
      case .noAudienceMatch: name = "no_rule_match"
      default: name = "other"
      }
      lock.lock(); _results.append(name); lock.unlock()
    }
  }

  private func triggerFires(
    for type: PresentationRequestType,
    result: InternalTriggerResult
  ) async -> [String] {
    let placementName = "trigger_fire_check_\(UUID().uuidString)"
    let capture = TriggerFireCapture(placementName: placementName)
    let previousDelegate = Superwall.shared.delegate
    Superwall.shared.delegate = capture
    defer { Superwall.shared.delegate = previousDelegate }

    let placement = PlacementData(name: placementName, parameters: [:], createdAt: Date())
    let request = Superwall.shared.dependencyContainer.makePresentationRequest(
      .explicitTrigger(placement),
      isDebuggerLaunched: false,
      isPaywallPresented: false,
      type: type
    )
    // Tracking awaits the delegate call, so the fire has arrived once this returns.
    _ = try? await Superwall.shared.getExperiment(
      request: request,
      audienceOutcome: AudienceFilterEvaluationOutcome(triggerResult: result),
      debugInfo: [:],
      storage: StorageMock()
    )
    return capture.results
  }

  /// `getPresentationResult` is a query: it doesn't track `trigger_fire` for a holdout or no
  /// match, just as it doesn't for a paywall.
  @Test func getExperiment_getPresentationResult_doesNotTrackTriggerFire() async {
    let holdout: InternalTriggerResult = .holdout(
      .init(id: "abc", groupId: "", variant: .init(id: "", type: .holdout, paywallId: ""))
    )
    #expect(await triggerFires(for: .getPresentationResult, result: holdout).isEmpty)
    #expect(await triggerFires(for: .getPresentationResult, result: .noAudienceMatch([])).isEmpty)
    #expect(await triggerFires(for: .paywallDeclineCheck, result: holdout).isEmpty)
  }

  @Test func getExperiment_presentationsTrackTriggerFire() async {
    let holdout: InternalTriggerResult = .holdout(
      .init(id: "abc", groupId: "", variant: .init(id: "", type: .holdout, paywallId: ""))
    )
    #expect(await triggerFires(for: .presentation, result: holdout) == ["holdout"])
    #expect(await triggerFires(for: .handleImplicitTrigger, result: .noAudienceMatch([])) == ["no_rule_match"])
  }

  private func savedOccurrences(for type: PresentationRequestType) async -> [TriggerAudienceOccurrence] {
    let coreDataManager = CoreDataManagerFakeDataMock()
    let request = Superwall.shared.dependencyContainer.makePresentationRequest(
      .explicitTrigger(PlacementData(name: "occurrence_check", parameters: [:], createdAt: Date())),
      isDebuggerLaunched: false,
      isPaywallPresented: false,
      type: type
    )
    var outcome = AudienceFilterEvaluationOutcome(
      triggerResult: .holdout(
        .init(id: "abc", groupId: "", variant: .init(id: "", type: .holdout, paywallId: ""))
      )
    )
    outcome.unsavedOccurrence = .stub()
    _ = try? await Superwall.shared.getExperiment(
      request: request,
      audienceOutcome: outcome,
      debugInfo: [:],
      storage: StorageMock(coreDataManager: coreDataManager)
    )
    return coreDataManager.savedOccurrences
  }

  /// Asking for the result doesn't use up a holdout audience's occurrence limit, so a later
  /// `register` still matches it.
  @Test func getExperiment_holdoutQueriesDoNotSaveOccurrence() async {
    #expect(await savedOccurrences(for: .getPresentationResult).isEmpty)
    #expect(await savedOccurrences(for: .paywallDeclineCheck).isEmpty)
  }

  @Test func getExperiment_holdoutPresentationsSaveOccurrence() async {
    #expect(await savedOccurrences(for: .presentation) == [.stub()])
    #expect(await savedOccurrences(for: .handleImplicitTrigger) == [.stub()])
  }
}
