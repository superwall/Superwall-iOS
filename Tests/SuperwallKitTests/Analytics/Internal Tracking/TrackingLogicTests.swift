//
//  InternalEventLogicTests.swift
//
//
//  Created by Yusuf Tör on 22/04/2022.
//
// swiftlint:disable all

import Testing
import Foundation

@testable import SuperwallKit

struct TrackingLogicTests {
  @Test func processParameters_superwallEvent_noParams() async {
    // Given
    let event = InternalSuperwallEvent.AppLaunch()

    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
  }
  /*
  func testProcessParameters_superwallEvent_noParams_firedTwice() {
    // Given
    let event = SuperwallEvent.AppLaunch()
    let storage = StorageMock(internalTriggeredEvents: [
      event.rawName: [.stub()]
    ])

    // When
    let parameters = TrackingLogic.processParameters(
      fromTrackableEvent: event,
      storage: storage
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.audienceFilterParams["$count_24h"] as! Int == 2)
  }*/

  @Test func processParameters_userEvent_noParams() async {
    // Given
    let event = UserInitiatedPlacement.Track(
      rawName: "test",
      canImplicitlyTriggerPaywall: false,
      isFeatureGatable: false
    )

    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(!(parameters.audienceFilterParams["$is_standard_event"] as! Bool))
    #expect(!(parameters.audienceFilterParams["$is_feature_gatable"] as! Bool))
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
  }
  /*
  func testProcessParameters_userEvent_noParams_firedTwice() {
    // Given
    let event = UserInitiatedPlacement.Track(
      rawName: "test",
      canImplicitlyTriggerPaywall: false
    )
    let storage = StorageMock(internalTriggeredEvents: [
      "test": [.stub()]
    ])

    // When
    let parameters = TrackingLogic.processParameters(
      fromTrackableEvent: event,
      storage: storage
    )

    #expect(!(parameters.audienceFilterParams["$is_standard_event"] as! Bool))
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.audienceFilterParams["$count_24h"] as! Int == 2)
  }
*/

  @Test func processParameters_paywallLoad() async {
    // Given
    let eventName = "TestName"
    let event = InternalSuperwallEvent.PaywallLoad(
      state: .start,
      placementData:
        PlacementData
        .stub()
        .setting(\.name, to: eventName)
    )
    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.audienceFilterParams["$is_triggered_from_event"] as! Bool)
    #expect(
      parameters.audienceFilterParams["$event_name"] as! String == "paywallResponseLoad_start")
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.delegateParams["is_triggered_from_event"] as! Bool)
  }

  @Test func processParameters_attributes_withCustomParams() async {
    // Given
    let event = InternalSuperwallEvent.UserAttributes(
      appInstalledAtString: "abc",
      audienceFilterParams: [
        "myCustomParam": "hello",
        "otherParam": true,
      ]
    )
    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.audienceFilterParams["$application_installed_at"] as! String == "abc")
    #expect(parameters.audienceFilterParams["$event_name"] as! String == "user_attributes")
    #expect(parameters.audienceFilterParams["myCustomParam"] as! String == "hello")
    #expect(parameters.audienceFilterParams["otherParam"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.delegateParams["application_installed_at"] as! String == "abc")
    #expect(parameters.delegateParams["myCustomParam"] as! String == "hello")
    #expect(parameters.delegateParams["otherParam"] as! Bool)
  }

  @Test func processParameters_superwallEvent_customParams_containsDollar() async {
    // Given
    let event = InternalSuperwallEvent.UserAttributes(
      appInstalledAtString: "abc",
      audienceFilterParams: [
        "$myCustomParam": "hello",
        "otherParam": true,
      ]
    )
    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.audienceFilterParams["$application_installed_at"] as! String == "abc")
    #expect(parameters.audienceFilterParams["$event_name"] as! String == "user_attributes")
    #expect(parameters.audienceFilterParams["$myCustomParam"] == nil)
    #expect(parameters.audienceFilterParams["otherParam"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.delegateParams["application_installed_at"] as! String == "abc")
    #expect(parameters.delegateParams["$myCustomParam"] == nil)
    #expect(parameters.delegateParams["otherParam"] as! Bool)
  }

  @Test func processParameters_superwallEvent_customParams_containArray() async {
    // Given
    let event = InternalSuperwallEvent.UserAttributes(
      appInstalledAtString: "abc",
      audienceFilterParams: [
        "myCustomParam": ["hello"],
        "otherParam": true,
      ]
    )
    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.audienceFilterParams["$application_installed_at"] as! String == "abc")
    #expect(parameters.audienceFilterParams["$event_name"] as! String == "user_attributes")
    #expect(parameters.audienceFilterParams["myCustomParam"] == nil)
    #expect(parameters.audienceFilterParams["otherParam"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.delegateParams["application_installed_at"] as! String == "abc")
    #expect(parameters.delegateParams["myCustomParam"] == nil)
    #expect(parameters.delegateParams["otherParam"] as! Bool)
  }

  @Test func processParameters_superwallEvent_customParams_containDictionary() async {
    // Given
    let event = InternalSuperwallEvent.UserAttributes(
      appInstalledAtString: "abc",
      audienceFilterParams: [
        "myCustomParam": ["one": "two"],
        "otherParam": true,
      ]
    )
    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.audienceFilterParams["$application_installed_at"] as! String == "abc")
    #expect(parameters.audienceFilterParams["$event_name"] as! String == "user_attributes")
    #expect(parameters.audienceFilterParams["myCustomParam"] as! [String: String] == ["one": "two"])
    #expect(parameters.audienceFilterParams["otherParam"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.delegateParams["application_installed_at"] as! String == "abc")
    #expect(parameters.delegateParams["myCustomParam"] as! [String: String] == ["one": "two"])
    #expect(parameters.delegateParams["otherParam"] as! Bool)
  }

  @Test func processParameters_superwallEvent_customParams_containsDate() async {
    // Given
    let date = Date(timeIntervalSince1970: 1_650_534_735)
    let event = InternalSuperwallEvent.UserAttributes(
      appInstalledAtString: "abc",
      audienceFilterParams: [
        "myCustomParam": date,
        "otherParam": true,
      ]
    )
    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.audienceFilterParams["$application_installed_at"] as! String == "abc")
    #expect(parameters.audienceFilterParams["$event_name"] as! String == "user_attributes")
    #expect(parameters.audienceFilterParams["myCustomParam"] as! String == date.isoString)
    #expect(parameters.audienceFilterParams["otherParam"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.delegateParams["application_installed_at"] as! String == "abc")
    #expect(parameters.delegateParams["myCustomParam"] as! String == date.isoString)
    #expect(parameters.delegateParams["otherParam"] as! Bool)
  }

  @Test func processParameters_superwallEvent_customParams_containsUrl() async {
    // Given
    let url = URL(string: "https://www.google.com")!
    let event = InternalSuperwallEvent.UserAttributes(
      appInstalledAtString: "abc",
      audienceFilterParams: [
        "myCustomParam": url,
        "otherParam": true,
      ]
    )
    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.audienceFilterParams["$application_installed_at"] as! String == "abc")
    #expect(parameters.audienceFilterParams["$event_name"] as! String == "user_attributes")
    #expect(parameters.audienceFilterParams["myCustomParam"] as! String == url.absoluteString)
    #expect(parameters.audienceFilterParams["otherParam"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.delegateParams["application_installed_at"] as! String == "abc")
    #expect(parameters.delegateParams["myCustomParam"] as! String == url.absoluteString)
    #expect(parameters.delegateParams["otherParam"] as! Bool)
  }

  @Test func processParameters_superwallEvent_customParams_nilValue() async {
    // Given
    let event = InternalSuperwallEvent.UserAttributes(
      appInstalledAtString: "abc",
      audienceFilterParams: [
        "myCustomParam": nil,
        "otherParam": true,
      ]
    )
    // When
    let parameters = await TrackingLogic.processParameters(
      fromTrackableEvent: event,
      appSessionId: "abc"
    )

    #expect(parameters.audienceFilterParams["$is_standard_event"] as! Bool)
    #expect(parameters.audienceFilterParams["$application_installed_at"] as! String == "abc")
    #expect(parameters.audienceFilterParams["$event_name"] as! String == "user_attributes")
    #expect(parameters.audienceFilterParams["myCustomParam"] == nil)
    #expect(parameters.audienceFilterParams["otherParam"] as! Bool)
    #expect(parameters.delegateParams["is_superwall"] as! Bool)
    #expect(parameters.delegateParams["application_installed_at"] as! String == "abc")
    #expect(parameters.delegateParams["myCustomParam"] == nil)
    #expect(parameters.delegateParams["otherParam"] as! Bool)
  }

  // MARK: - didStartNewSession

  @Test @MainActor
  func didStartNewSession_canTriggerPaywall_paywallAlreadyPresented() async {
    let dependencyContainer = DependencyContainer()

    let messageHandler = PaywallMessageHandler(
      receiptManager: dependencyContainer.receiptManager,
      factory: dependencyContainer,
      permissionHandler: FakePermissionHandler(),
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )
    let webView = SWWebView(
      isiOSAppOnMac: false,
      messageHandler: messageHandler,
      isOnDeviceCacheEnabled: true,
      factory: dependencyContainer
    )
    let paywallVc = PaywallViewControllerMock(
      paywall: .stub(),
      deviceHelper: dependencyContainer.deviceHelper,
      factory: dependencyContainer,
      storage: dependencyContainer.storage,
      network: dependencyContainer.network,
      webView: webView,
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      cache: nil,
      paywallArchiveManager: nil,
      customCallbackRegistry: dependencyContainer.customCallbackRegistry
    )

    let outcome = await TrackingLogic.canTriggerPaywall(
      InternalSuperwallEvent.AppInstall(
        appInstalledAtString: "", hasExternalPurchaseController: false),
      triggers: Set(["app_install"]),
      paywallViewController: paywallVc
    )
    #expect(outcome == .dontTriggerPaywall)
  }

  @Test func didStartNewSession_canTriggerPaywall_isntTrigger() async {
    let outcome = await TrackingLogic.canTriggerPaywall(
      InternalSuperwallEvent.AppInstall(
        appInstalledAtString: "", hasExternalPurchaseController: false),
      triggers: [],
      paywallViewController: nil
    )
    #expect(outcome == .dontTriggerPaywall)
  }

  @Test func didStartNewSession_canTriggerPaywall_isAllowedInternalEvent() async {
    let outcome = await TrackingLogic.canTriggerPaywall(
      InternalSuperwallEvent.AppInstall(
        appInstalledAtString: "", hasExternalPurchaseController: false),
      triggers: ["app_install"],
      paywallViewController: nil
    )
    #expect(outcome == .triggerPaywall)
  }

  @Test func didStartNewSession_canTriggerPaywall_isNotInternalEvent() async {
    let outcome = await TrackingLogic.canTriggerPaywall(
      UserInitiatedPlacement.Track(
        rawName: "random_event", canImplicitlyTriggerPaywall: true, isFeatureGatable: false),
      triggers: ["random_event"],
      paywallViewController: nil
    )
    #expect(outcome == .triggerPaywall)
  }

  // MARK: - CheckNotSuperwallEvent

  @Test func checkNotSuperwallEvent_isSuperwallEvent() {
    do {
      try TrackingLogic.checkNotSuperwallEvent("paywall_open")
      Issue.record("Should have failed")
    } catch {}
  }

  // Its parameters are left out of the logs, and Superwall reads it as the SDK's own.
  @Test func checkNotSuperwallEvent_isPrivateSuperwallEvent() {
    #expect(throws: (any Error).self) {
      try TrackingLogic.checkNotSuperwallEvent("sdk_environment")
    }
  }

  @Test func checkNotSuperwallEvent_isNotSuperwallEvent() {
    do {
      try TrackingLogic.checkNotSuperwallEvent("my_random_event")
    } catch {
      Issue.record("Should have failed")
    }
  }

  // MARK: - isNotDisabledVerboseEvent

  // This happens when config is null
  @Test func isNotDisabledVerboseEvent_nullVerboseEvents() {
    let event = InternalSuperwallEvent.SessionStart()
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: nil,
      isSandbox: true
    )
    #expect(result)
  }

  @Test func isNotDisabledVerboseEvent_isSandbox_disabledEvents() {
    let event = InternalSuperwallEvent.SessionStart()
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: true,
      isSandbox: true
    )
    #expect(result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_noDisabledEvents_presentationReq() {
    let placement = InternalSuperwallEvent.PresentationRequest(
      placementData: .stub(), type: .presentation, status: .presentation, statusReason: nil,
      factory: DependencyContainer())
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      placement,
      disableVerbosePlacements: false,
      isSandbox: false
    )
    #expect(result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_disabledEvents_presentationReq() {
    let placement = InternalSuperwallEvent.PresentationRequest(
      placementData: .stub(), type: .presentation, status: .presentation, statusReason: nil,
      factory: DependencyContainer())
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      placement,
      disableVerbosePlacements: true,
      isSandbox: false
    )
    #expect(!result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_disabledEvents_paywallLoadStart() {
    let event = InternalSuperwallEvent.PaywallLoad(state: .start, placementData: nil)
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: true,
      isSandbox: false
    )
    #expect(!result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_noDisabledEvents_paywallLoadStart() {
    let event = InternalSuperwallEvent.PaywallLoad(state: .start, placementData: nil)
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: false,
      isSandbox: false
    )
    #expect(result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_disabledEvents_paywallLoadComplete() {
    let event = InternalSuperwallEvent.PaywallLoad(
      state: .complete(paywallInfo: .stub()), placementData: nil)
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: true,
      isSandbox: false
    )
    #expect(!result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_noDisabledEvents_paywallLoadComplete() {
    let event = InternalSuperwallEvent.PaywallLoad(
      state: .complete(paywallInfo: .stub()), placementData: nil)
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: false,
      isSandbox: false
    )
    #expect(result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_disabledEvents_productsLoadStart() {
    let event = InternalSuperwallEvent.PaywallProductsLoad(
      state: .start, paywallInfo: .stub(), placementData: nil)
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: true,
      isSandbox: false
    )
    #expect(!result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_noDisabledEvents_productsLoadStart() {
    let event = InternalSuperwallEvent.PaywallLoad(
      state: .complete(paywallInfo: .stub()), placementData: nil)
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: false,
      isSandbox: false
    )
    #expect(result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_disabledEvents_webviewLoadStart() {
    let event = InternalSuperwallEvent.PaywallWebviewLoad(state: .start, paywallInfo: .stub())
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: true,
      isSandbox: false
    )
    #expect(!result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_noDisabledEvents_webviewLoadStart() {
    let event = InternalSuperwallEvent.PaywallLoad(
      state: .complete(paywallInfo: .stub()), placementData: nil)
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: false,
      isSandbox: false
    )
    #expect(result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_noDisabledEvents_sessionStart() {
    let event = InternalSuperwallEvent.SessionStart()
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: false,
      isSandbox: false
    )
    #expect(result)
  }

  @Test func isNotDisabledVerboseEvent_isNotSandbox_disabledEvents_sessionStart() {
    let event = InternalSuperwallEvent.SessionStart()
    let result = TrackingLogic.isNotDisabledVerbosePlacement(
      event,
      disableVerbosePlacements: true,
      isSandbox: false
    )
    #expect(result)
  }

  // MARK: - Non-finite numbers, dates and deep link query values

  @Test func processParameters_dropsNonFiniteNumbersAtAnyDepth() async {
    let event = UserInitiatedPlacement.Track(
      rawName: "evt",
      canImplicitlyTriggerPaywall: false,
      audienceFilterParams: [
        "nan": Double.nan,
        "inf": Double.infinity,
        "negInf": -Double.infinity,
        "finite": 1.5,
        "int": 2,
        "bool": true,
        "nested": ["nan": Double.nan, "ok": 2, "deeper": ["inf": -Double.infinity]] as [String: Any]
      ],
      isFeatureGatable: false
    )

    let parameters = await TrackingLogic.processParameters(fromTrackableEvent: event, appSessionId: "s")

    #expect(parameters.audienceFilterParams["nan"] == nil)
    #expect(parameters.audienceFilterParams["inf"] == nil)
    #expect(parameters.delegateParams["negInf"] == nil)
    #expect(parameters.audienceFilterParams["finite"] as? Double == 1.5)
    #expect(parameters.audienceFilterParams["int"] as? Int == 2)
    #expect(parameters.audienceFilterParams["bool"] as? Bool == true)
    let nested = parameters.audienceFilterParams["nested"] as? [String: Any]
    #expect(nested?["nan"] == nil)
    #expect(nested?["ok"] as? Int == 2)
    #expect((nested?["deeper"] as? [String: Any])?.isEmpty == true)

    // The cleaned event encodes for /events.
    var data = PlacementData(name: "evt", parameters: JSON(parameters.audienceFilterParams), createdAt: Date())
    data.id = "id"
    let endpoint = Endpoint<EndpointKinds.Superwall, EventsResponse>.events(
      eventsRequest: EventsRequest(events: [data.jsonData])
    )
    #expect(endpoint?.components?.bodyData != nil)
  }

  @Test func processParameters_dropsNonFiniteNumbersOfEveryNumberType() async {
    let event = UserInitiatedPlacement.Track(
      rawName: "evt",
      canImplicitlyTriggerPaywall: false,
      audienceFilterParams: [
        "cgFloatNan": CGFloat.nan,
        "floatInf": Float.infinity,
        "decimalNan": Decimal.nan,
        "numberNan": NSNumber(value: Double.nan),
        "cgFloat": CGFloat(1.5),
        "float": Float(2.5),
        "nested": ["cgFloatInf": CGFloat.infinity, "floatNan": Float.nan, "float": Float(3.5)] as [String: Any]
      ],
      isFeatureGatable: false
    )

    let parameters = await TrackingLogic.processParameters(fromTrackableEvent: event, appSessionId: "s")

    #expect(parameters.audienceFilterParams["cgFloatNan"] == nil)
    #expect(parameters.audienceFilterParams["floatInf"] == nil)
    #expect(parameters.audienceFilterParams["decimalNan"] == nil)
    #expect(parameters.audienceFilterParams["numberNan"] == nil)
    #expect(parameters.delegateParams["cgFloatNan"] == nil)
    #expect(parameters.audienceFilterParams["cgFloat"] as? CGFloat == 1.5)
    #expect(parameters.audienceFilterParams["float"] as? Float == 2.5)
    let nested = parameters.audienceFilterParams["nested"] as? [String: Any]
    #expect(nested?.count == 1)
    #expect(nested?["float"] as? Float == 3.5)

    var data = PlacementData(name: "evt", parameters: JSON(parameters.audienceFilterParams), createdAt: Date())
    data.id = "id"
    #expect((try? JSONEncoder().encode(EventsRequest(events: [data.jsonData]))) != nil)
  }

  @Test func processParameters_keepsArrayPositionsWhenANumberIsNonFinite() async throws {
    let event = UserInitiatedPlacement.Track(
      rawName: "evt",
      canImplicitlyTriggerPaywall: false,
      audienceFilterParams: [
        "location": [
          "coords": [Double.nan, 51.5, CGFloat.infinity, 3] as [Any],
          "rows": [[1, Double.infinity], [2.5]] as [[Any]]
        ] as [String: Any]
      ],
      isFeatureGatable: false
    )

    let parameters = await TrackingLogic.processParameters(fromTrackableEvent: event, appSessionId: "s")

    let location = try #require(parameters.audienceFilterParams["location"] as? [String: Any])
    let coords = try #require(location["coords"] as? [Any])
    #expect(coords.count == 4)
    #expect(coords[0] is NSNull)
    #expect(coords[1] as? Double == 51.5)
    #expect(coords[2] is NSNull)
    #expect(coords[3] as? Int == 3)
    let rows = try #require(location["rows"] as? [[Any]])
    #expect(rows[0][0] as? Int == 1)
    #expect(rows[0][1] is NSNull)
    #expect(rows[1][0] as? Double == 2.5)

    var data = PlacementData(name: "evt", parameters: JSON(parameters.audienceFilterParams), createdAt: Date())
    data.id = "id"
    let body = try JSONEncoder().encode(EventsRequest(events: [data.jsonData]))
    let sent = try JSON(data: body)["events"][0]["parameters"]["location"]["coords"].arrayObject
    #expect(sent?.count == 4)
    #expect(sent?[0] is NSNull)
    #expect(sent?[1] as? Double == 51.5)
  }

  @Test func eventsEndpoint_dropsOnlyTheEventThatCantBeEncoded() throws {
    let good = JSON(["event_id": "good", "parameters": ["k": 1]])
    let bad = JSON(["event_id": "bad", "parameters": ["k": Double.nan]])
    let good2 = JSON(["event_id": "good2"])

    let endpoint = Endpoint<EndpointKinds.Superwall, EventsResponse>.events(
      eventsRequest: EventsRequest(events: [good, bad, good2])
    )

    let body = try #require(endpoint?.components?.bodyData)
    let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
    let ids = (json?["events"] as? [[String: Any]])?.compactMap { $0["event_id"] as? String }
    #expect(ids == ["good", "good2"])
  }

  @Test func eventsEndpoint_isNilWhenNoEventCanBeEncoded() {
    let bad = JSON(["event_id": "bad", "parameters": ["k": Double.nan]])

    let endpoint = Endpoint<EndpointKinds.Superwall, EventsResponse>.events(
      eventsRequest: EventsRequest(events: [bad])
    )

    #expect(endpoint == nil)
  }

  @Test func processParameters_sendsDatesAndUrlsAsStrings() async {
    let event = UserInitiatedPlacement.Track(
      rawName: "evt",
      canImplicitlyTriggerPaywall: false,
      audienceFilterParams: [
        "date": Date(timeIntervalSince1970: 1_700_000_000.123),
        "epoch": Date(timeIntervalSince1970: 0),
        "url": URL(string: "https://x.com/a?b=1")!
      ],
      isFeatureGatable: false
    )

    let parameters = await TrackingLogic.processParameters(fromTrackableEvent: event, appSessionId: "s")

    #expect(parameters.audienceFilterParams["date"] as? String == "2023-11-14T22:13:20.123Z")
    #expect(parameters.audienceFilterParams["epoch"] as? String == "1970-01-01T00:00:00.000Z")
    #expect(parameters.audienceFilterParams["url"] as? String == "https://x.com/a?b=1")
  }

  @Test func deepLink_typesQueryValues() {
    let url = URL(string: "myapp://h/p?j=1f&k=1d&o=0x10&n=inf&l=NaN&p=99999999999&q=+5&u=007&x=1.&y=.5&r=1e5&c=FALSE&e=&=x")!
    let params = InternalSuperwallEvent.DeepLink(url: url).audienceFilterParams

    // Hex, inf, NaN and f/d suffixes stay strings.
    #expect(params["j"] as? String == "1f")
    #expect(params["k"] as? String == "1d")
    #expect(params["o"] as? String == "0x10")
    #expect(params["n"] as? String == "inf")
    #expect(params["l"] as? String == "NaN")
    #expect(params["p"] as? Int == 99_999_999_999)
    #expect(params["q"] as? Int == 5)
    #expect(params["u"] as? Int == 7)
    #expect(params["x"] as? Double == 1.0)
    #expect(params["y"] as? Double == 0.5)
    #expect(params["r"] as? Double == 100_000)
    #expect(params["c"] as? Bool == false)
    #expect(params["e"] == nil)
    #expect(params[""] == nil)
  }

  @Test func deepLink_keepsAWholeNumberThatIsTooLongAsAString() {
    let url = URL(string: "myapp://h/p?max=9223372036854775807&over=9223372036854775808&id=12345678901234567890&neg=-99999999999999999999&dec=12345678901234567890.5")!
    let params = InternalSuperwallEvent.DeepLink(url: url).audienceFilterParams

    #expect(params["max"] as? Int == Int.max)
    #expect(params["over"] as? String == "9223372036854775808")
    #expect(params["id"] as? String == "12345678901234567890")
    #expect(params["neg"] as? String == "-99999999999999999999")
    #expect(params["dec"] as? Double == 12_345_678_901_234_567_890.5)
  }

  @Test func placementNameParams() {
    let params = TrackingLogic.placementNameParams("campaign_trigger", isStandardEvent: false)
    #expect(params["$event_name"] as? String == "campaign_trigger")
    #expect(params["event_name"] as? String == "campaign_trigger")
    #expect(params["$is_standard_event"] as? Bool == false)
    #expect(params.count == 3)
  }

  @Test func placementDataForConfirmingAssignments() {
    let custom = TrackingLogic.placementDataForConfirmingAssignments(
      ofPlacementNamed: "campaign_trigger"
    )
    #expect(custom.name == "campaign_trigger")
    #expect(custom.parameters["$event_name"].string == "campaign_trigger")
    #expect(custom.parameters["event_name"].string == "campaign_trigger")
    #expect(custom.parameters["$is_standard_event"].bool == false)

    let standard = TrackingLogic.placementDataForConfirmingAssignments(
      ofPlacementNamed: "app_open"
    )
    #expect(standard.parameters["$is_standard_event"].bool == true)
  }

  @Test func isSuperwallEventName() {
    #expect(TrackingLogic.isSuperwallEventName("app_open"))
    #expect(TrackingLogic.isSuperwallEventName("paywall_decline"))
    #expect(!TrackingLogic.isSuperwallEventName("campaign_trigger"))
  }
}
