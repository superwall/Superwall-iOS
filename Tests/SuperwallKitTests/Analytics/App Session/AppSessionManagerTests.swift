//
//  AppSessionManagerTests.swift
//  
//
//  Created by Yusuf Tör on 19/05/2022.
//
// swiftlint:disable all

import XCTest
@testable import SuperwallKit

class AppSessionManagerTests: XCTestCase {
  var dependencyContainer: DependencyContainer!
  var appSessionManager: AppSessionManager!
  let delegate = AppManagerDelegateMock()

  private let center = SessionNotificationCenter()
  private let becameActive = XCTestExpectation(description: "Session refresh completed")

  override func setUp() async throws {
    try await super.setUp()
    dependencyContainer = DependencyContainer()
    appSessionManager = AppSessionManager(
      configManager: dependencyContainer.configManager,
      identityManager: dependencyContainer.identityManager,
      storage: dependencyContainer.storage,
      delegate: delegate,
      republishIfAdConsentChanged: { [becameActive] in becameActive.fulfill() },
      notificationCenter: center,
      trackSDKEnvironment: {}
    )
    dependencyContainer.appSessionManager = appSessionManager
    await fulfillment(of: Array(center.registrations.values), timeout: 5)
  }

  override func tearDown() {
    appSessionManager = nil
    dependencyContainer = nil
    super.tearDown()
  }

  @MainActor
  func testAppWillResignActive() {
    XCTAssertNil(appSessionManager.appSession.endAt)
    center.post(name: UIApplication.willResignActiveNotification, object: nil)
    XCTAssertNotNil(appSessionManager.appSession.endAt)
  }

  @MainActor
  func testAppWillTerminate() {
    XCTAssertNil(appSessionManager.appSession.endAt)
    center.post(name: UIApplication.willTerminateNotification, object: nil)
    XCTAssertNotNil(appSessionManager.appSession.endAt)
  }

  @MainActor
  func testAppWillBecomeActive_newSession() async {
    let oldAppSession = appSessionManager.appSession
    center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    await fulfillment(of: [becameActive], timeout: 5)
    XCTAssertNotEqual(appSessionManager.appSession.id, oldAppSession.id)
  }

  @MainActor
  func testAppWillBecomeActive_closeAndOpen() async {
    let oldAppSession = appSessionManager.appSession
    center.post(name: UIApplication.willResignActiveNotification, object: nil)
    XCTAssertNotNil(appSessionManager.appSession.endAt)

    center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    await fulfillment(of: [becameActive], timeout: 5)
    XCTAssertNil(appSessionManager.appSession.endAt)
    XCTAssertEqual(appSessionManager.appSession.id, oldAppSession.id)
  }
}

/// The manager installs observers on the main actor after initialization.
/// Wait for the real registrations before sending each notification once.
private final class SessionNotificationCenter: NotificationCenter, @unchecked Sendable {
  let registrations = [
    UIApplication.willResignActiveNotification: XCTestExpectation(description: "Observing resign active"),
    UIApplication.willTerminateNotification: XCTestExpectation(description: "Observing termination"),
    UIApplication.didBecomeActiveNotification: XCTestExpectation(description: "Observing activation")
  ]

  override func addObserver(
    _ observer: Any,
    selector: Selector,
    name: Notification.Name?,
    object: Any?
  ) {
    super.addObserver(observer, selector: selector, name: name, object: object)
    if let name { registrations[name]?.fulfill() }
  }
}
