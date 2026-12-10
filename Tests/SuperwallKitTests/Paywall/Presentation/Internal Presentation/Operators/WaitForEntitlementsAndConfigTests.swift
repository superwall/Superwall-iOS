//
//  File.swift
//  
//
//  Created by Yusuf Tör on 05/12/2022.
//

import XCTest
import Testing
@testable import SuperwallKit
import Combine

@available(iOS 16.0, *)
final class WaitForEntitlementsAndConfigTests: XCTestCase {
  var cancellables: [AnyCancellable] = []
  let dependencyContainer = DependencyContainer()
  var identityManager: IdentityManager {
    return dependencyContainer.identityManager
  }
  
  override func setUp() async throws {
    identityManager.reset()
  }

  func test_waitForEntitlementsAndConfig_noIdentity_unknownStatus() async {
    let expectation1 = expectation(description: "Got identity")

    let unknownPublisher = CurrentValueSubject<SubscriptionStatus, Never>(.unknown)
      .eraseToAnyPublisher()
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: unknownPublisher)

    let statePublisher = PassthroughSubject<PaywallState, Never>()
    let stateExpectation = expectation(description: "Output a state")
    stateExpectation.expectedFulfillmentCount = 2

    statePublisher.sink { completion in
      stateExpectation.fulfill()
    } receiveValue: { state in
      stateExpectation.fulfill()
    }
    .store(in: &cancellables)

    Task {
      do {
        try await Superwall.shared.waitForSubsStatusAndConfig(
          request,
          paywallStatePublisher: statePublisher,
          dependencyContainer: dependencyContainer
        )
      } catch {
        expectation1.fulfill()
      }
    }

    Task.detached {
      try? await Task.sleep(nanoseconds: 500_000_000)
      self.dependencyContainer.configManager.store.update(ConfigUpdate.retrieved(.stub()))
    }

    await fulfillment(of: [expectation1, stateExpectation], timeout: 6.5)
  }

  func test_waitForEntitlementsAndConfig_noIdentity_unknownStatus_becomesActive() async {
    let expectation1 = expectation(description: "Got identity")
    expectation1.isInverted = true

    let unknownPublisher = CurrentValueSubject<SubscriptionStatus, Never>(.unknown)
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: unknownPublisher.eraseToAnyPublisher())

    let statePublisher = PassthroughSubject<PaywallState, Never>()
    let stateExpectation = expectation(description: "Output a state")
    stateExpectation.isInverted = true

    statePublisher.sink { completion in
      stateExpectation.fulfill()
    } receiveValue: { state in
      stateExpectation.fulfill()
    }
    .store(in: &cancellables)

    Task {
      do {
        try await Superwall.shared.waitForSubsStatusAndConfig(
          request,
          paywallStatePublisher: statePublisher,
          dependencyContainer: dependencyContainer
        )
      } catch {
        expectation1.fulfill()
      }
    }

    try? await Task.sleep(nanoseconds: UInt64(1 * 1_000_000_000))

    unknownPublisher.send(.active([.stub()]))

    await fulfillment(of: [expectation1, stateExpectation], timeout: 5.5)
  }

  func test_waitForEntitlementsAndConfig_activeStatus_noConfig_hasConfigAfterDelay() async {
    let expectation1 = expectation(description: "Got identity")

    let activePublisher = CurrentValueSubject<SubscriptionStatus, Never>(.active([.stub()]))
      .eraseToAnyPublisher()
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: activePublisher)

    let statePublisher = PassthroughSubject<PaywallState, Never>()

    statePublisher.sink { completion in
      XCTFail()
    } receiveValue: { state in
      XCTFail()
    }
    .store(in: &cancellables)

    Task.detached {
      try? await Task.sleep(nanoseconds: 500_000_000)
      self.dependencyContainer.configManager.store.update(ConfigUpdate.retrieved(.stub()))
    }

    do {
      try await Superwall.shared.waitForSubsStatusAndConfig(
        request,
        paywallStatePublisher: statePublisher,
        dependencyContainer: dependencyContainer
      )
      expectation1.fulfill()
    } catch {
      XCTFail()
    }

    await fulfillment(of: [expectation1], timeout: 1.1)
  }

  func test_waitForEntitlementsAndConfig_noIdentity_activeStatus_hasConfig() async {
    let expectation = expectation(description: "Got identity")
    expectation.isInverted = true

    let activePublisher = CurrentValueSubject<SubscriptionStatus, Never>(.active([.stub()]))
      .eraseToAnyPublisher()

    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: activePublisher)

    // Sleep to allow reset to complete, then set identity as false.
    try? await Task.sleep(nanoseconds: 1_000_000_000)
    identityManager.identitySubject.send(false)

    Task {
      try await Superwall.shared.waitForSubsStatusAndConfig(request, dependencyContainer: dependencyContainer)
      expectation.fulfill()
    }

    await fulfillment(of: [expectation], timeout: 0.1)
  }

  func test_waitToPresent_inactiveStatus_noConfig() {
    let expectation = expectation(description: "Got identity")
    expectation.isInverted = true

    let inactivePublisher = CurrentValueSubject<SubscriptionStatus, Never>(.inactive)
      .eraseToAnyPublisher()
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: inactivePublisher)

    Task {
      try await Superwall.shared.waitForSubsStatusAndConfig(request, dependencyContainer: dependencyContainer)
      expectation.fulfill()
    }

    wait(for: [expectation], timeout: 0.1)
  }

  func test_waitForEntitlementsAndConfig_inactiveStatus_configFailed() {
    // The app is in the foreground, so the failed config is fetched again.
    dependencyContainer.network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    let expectation1 = expectation(description: "Got identity")
    expectation1.isInverted = true

    let inactivePublisher = CurrentValueSubject<SubscriptionStatus, Never>(.inactive)
      .eraseToAnyPublisher()
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: inactivePublisher)

    let statePublisher = PassthroughSubject<PaywallState, Never>()
    let stateExpectation = expectation(description: "Output a state")
    stateExpectation.expectedFulfillmentCount = 2

    statePublisher.sink { completion in
      stateExpectation.fulfill()
    } receiveValue: { state in
      if case .presentationError(_) = state {
        stateExpectation.fulfill()
      }
    }
    .store(in: &cancellables)

    let error = NetworkError.noInternet
    dependencyContainer.configManager.store.update(ConfigUpdate.failed(error))

    Task {
      try await Superwall.shared.waitForSubsStatusAndConfig(
        request,
        paywallStatePublisher: statePublisher,
        dependencyContainer: dependencyContainer
      )
      expectation1.fulfill()
    }

    // The failed config is fetched again and waited for, rather than failing
    // straight away. The presentation fails once that fetch fails too.
    let refetchStarted = expectation(description: "Config fetched again")
    Task {
      for _ in 0..<100 where dependencyContainer.configManager.store.state.configState.failure != nil {
        try? await Task.sleep(nanoseconds: 1_000_000)
      }
      if dependencyContainer.configManager.store.state.configState.failure == nil {
        refetchStarted.fulfill()
      }
      dependencyContainer.configManager.store.update(ConfigUpdate.failed(error))
    }

    wait(for: [refetchStarted, expectation1, stateExpectation], timeout: 1)
  }

  func test_waitForEntitlementsAndConfig_inactiveStatus_hasConfig_noIdentity() {
    let expectation1 = expectation(description: "Got identity")
    expectation1.isInverted = true

    let entitlementsInfo = EntitlementsInfo(
      storage: dependencyContainer.storage,
      delegateAdapter: dependencyContainer.delegateAdapter,
      isTesting: true
    )
    let inactivePublisher = CurrentValueSubject<SubscriptionStatus, Never>(.inactive)
      .eraseToAnyPublisher()
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: inactivePublisher)


    let statePublisher = PassthroughSubject<PaywallState, Never>()
    let stateExpectation = expectation(description: "Output a state")
    stateExpectation.isInverted = true

    statePublisher.sink { completion in
      stateExpectation.fulfill()
    } receiveValue: { state in
      stateExpectation.fulfill()
    }
    .store(in: &cancellables)

    dependencyContainer.configManager.store.update(ConfigUpdate.retrieved(.stub()))
    let truePublisher = CurrentValueSubject<Bool, Never>(true)
      .eraseToAnyPublisher()

    Task {
      // Sleep to allow reset to complete, then set identity as false.
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      identityManager.identitySubject.send(false)

      try await Superwall.shared.waitForSubsStatusAndConfig(
        request,
        paywallStatePublisher: statePublisher,
        dependencyContainer: dependencyContainer
      )
      expectation1.fulfill()
    }

    wait(for: [expectation1, stateExpectation], timeout: 0.1)
  }

  func test_waitForEntitlementsAndConfig_inactiveStatus_hasConfig_hasIdentity() {
    let expectation1 = expectation(description: "Got identity")

    let inactivePublisher = CurrentValueSubject<SubscriptionStatus, Never>(.inactive)
      .eraseToAnyPublisher()
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: inactivePublisher)

    let statePublisher = PassthroughSubject<PaywallState, Never>()
    let stateExpectation = expectation(description: "Output a state")
    stateExpectation.isInverted = true

    statePublisher.sink { completion in
      stateExpectation.fulfill()
    } receiveValue: { state in
      stateExpectation.fulfill()
    }
    .store(in: &cancellables)

    dependencyContainer.configManager.store.update(ConfigUpdate.retrieved(.stub()))

    Task {
      // Sleep to allow reset to complete, then set identity as true.
      identityManager.identitySubject.send(true)

      try await Superwall.shared.waitForSubsStatusAndConfig(
        request,
        paywallStatePublisher: statePublisher,
        dependencyContainer: dependencyContainer
      )
      expectation1.fulfill()
    }

    wait(for: [expectation1, stateExpectation], timeout: 0.1)
  }
}

@Suite("Waiting for a config that failed to load")
struct WaitForFailedConfigTests {
  @available(iOS 16.0, macOS 13.0, watchOS 9.0, *)
  @Test(
    "In the background, a failed config isn't fetched again and the presentation fails straight away",
    .timeLimit(.minutes(1))
  )
  func backgroundFailsStraightAway() async {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    network.isWaitingForForegroundValue = true
    dependencyContainer.network = network
    dependencyContainer.configManager.store.update(ConfigUpdate.failed(NetworkError.noInternet))
    let inactivePublisher = CurrentValueSubject<SubscriptionStatus, Never>(.inactive)
      .eraseToAnyPublisher()
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: inactivePublisher)

    await #expect(throws: PresentationPipelineError.self) {
      try await Superwall.shared.waitForSubsStatusAndConfig(
        request,
        dependencyContainer: dependencyContainer
      )
    }
    #expect(dependencyContainer.configManager.store.state.configState.failure != nil)
  }

  @available(iOS 16.0, macOS 13.0, watchOS 9.0, *)
  @Test(
    "In the background, a failed config that's already being fetched again isn't waited for",
    .timeLimit(.minutes(1))
  )
  func backgroundDoesNotWaitForAStartedFetch() async {
    let dependencyContainer = DependencyContainer()
    let network = NetworkMock(
      options: SuperwallOptions(),
      factory: dependencyContainer
    )
    network.isWaitingForForegroundValue = true
    dependencyContainer.network = network
    // The fetch was started in the foreground and is waiting for the app to come back to it.
    dependencyContainer.configManager.store.update(ConfigUpdate.failed(NetworkError.noInternet))
    dependencyContainer.configManager.store.update(ConfigUpdate.retrievingAfterFailure)
    let inactivePublisher = CurrentValueSubject<SubscriptionStatus, Never>(.inactive)
      .eraseToAnyPublisher()
    let request = PresentationRequest.stub()
      .setting(\.flags.subscriptionStatus, to: inactivePublisher)

    await #expect(throws: PresentationPipelineError.self) {
      try await Superwall.shared.waitForSubsStatusAndConfig(
        request,
        dependencyContainer: dependencyContainer
      )
    }
    #expect(dependencyContainer.configManager.store.state.configState == .retrieving)
  }
}
