//
//  IdentityManagerTests.swift
//
//
//  Created by Superwall on 02/12/2024.
//
// swiftlint:disable all

import Testing
import Foundation
@testable import SuperwallKit

struct IdentityManagerTests {
  /// Dates and URLs, which the docs say can be set, are kept as strings
  /// instead of being dropped.
  @Test
  func sanitizedUserAttributesKeepsDatesAndUrlsAsStrings() throws {
    let sanitized = Superwall.sanitizedUserAttributes([
      "signedUpAt": Date(timeIntervalSince1970: 1_700_000_000.123),
      "site": URL(string: "https://superwall.com/a?b=c"),
      "nan": Double.nan,
      "removed": nil
    ])

    #expect(sanitized["signedUpAt"] as? String == "2023-11-14T22:13:20.123Z")
    #expect(sanitized["site"] as? String == "https://superwall.com/a?b=c")
    #expect(sanitized["nan"] == nil)
    #expect(sanitized.keys.contains("removed"))
  }

  @Test
  func sanitizedUserAttributesConvertsDatesInsideArraysAndDictionaries() throws {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let sanitized = Superwall.sanitizedUserAttributes([
      "list": [date, nil, 1] as [Any?],
      "map": ["at": date] as [String: Any]
    ])

    let list = try #require(sanitized["list"] as? [Any])
    #expect(list.first as? String == "2023-11-14T22:13:20.000Z")
    #expect(list[1] is NSNull)
    let map = try #require(sanitized["map"] as? [String: Any])
    #expect(map["at"] as? String == "2023-11-14T22:13:20.000Z")
  }

  @Test
  func objectiveCAttributesKeepKeysBeginningWithAt() {
    let dictionary: NSDictionary = [
      "@source": "ad",
      "@count": "five",
      "name": "Jo",
      "nothing": NSNull(),
      1: "not a string key"
    ]

    let attributes = Superwall.userAttributes(from: dictionary)

    #expect(attributes.count == 4)
    #expect(attributes["@source"] as? String == "ad")
    #expect(attributes["@count"] as? String == "five")
    #expect(attributes["name"] as? String == "Jo")
    #expect(attributes["nothing"] as? NSNull != nil)
  }

  @Test
  func mergeUserAttributesAndNotify_callsNotifyCallback() async throws {
    // Given
    let dependencyContainer = DependencyContainer()
    var notifiedAttributes: [String: Any]?

    let identityManager = IdentityManager(
      deviceHelper: dependencyContainer.deviceHelper,
      storage: dependencyContainer.storage,
      sdkContext: AppSdkContext(configManager: dependencyContainer.configManager),
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      notifyUserChange: { attributes in
        notifiedAttributes = attributes
      }
    )

    // When
    identityManager.mergeUserAttributesAndNotify(["testKey": "testValue"])

    // Then: merges apply before they return.

    #expect(notifiedAttributes != nil, "notifyUserChange should have been called")
    #expect(notifiedAttributes?["testKey"] as? String == "testValue")
  }

  @Test
  func mergeUserAttributes_doesNotCallNotifyCallback() async throws {
    // Given
    let dependencyContainer = DependencyContainer()
    var notifyCallCount = 0

    let identityManager = IdentityManager(
      deviceHelper: dependencyContainer.deviceHelper,
      storage: dependencyContainer.storage,
      sdkContext: AppSdkContext(configManager: dependencyContainer.configManager),
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      notifyUserChange: { _ in
        notifyCallCount += 1
      }
    )

    // When
    identityManager.mergeUserAttributes(["testKey": "testValue"])

    // Then: merges apply before they return.

    #expect(notifyCallCount == 0, "notifyUserChange should NOT have been called for regular mergeUserAttributes")
  }

  @Test
  func mergeUserAttributesAndNotify_mergesAttributesCorrectly() async throws {
    // Given
    let dependencyContainer = DependencyContainer()
    var notifiedAttributes: [String: Any]?

    let identityManager = IdentityManager(
      deviceHelper: dependencyContainer.deviceHelper,
      storage: dependencyContainer.storage,
      sdkContext: AppSdkContext(configManager: dependencyContainer.configManager),
      webEntitlementRedeemer: dependencyContainer.webEntitlementRedeemer,
      notifyUserChange: { attributes in
        notifiedAttributes = attributes
      }
    )

    // First set some initial attributes
    identityManager.mergeUserAttributes(["existingKey": "existingValue"])

    // When - add new attributes via mergeUserAttributesAndNotify
    identityManager.mergeUserAttributesAndNotify(["newKey": "newValue"])

    // Then - callback should receive merged attributes
    #expect(notifiedAttributes != nil)
    #expect(notifiedAttributes?["existingKey"] as? String == "existingValue")
    #expect(notifiedAttributes?["newKey"] as? String == "newValue")
  }
}
