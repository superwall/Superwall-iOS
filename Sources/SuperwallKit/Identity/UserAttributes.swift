//
//  UserAttributes.swift
//  Superwall
//
//  Created by Yusuf Tör on 04/03/2022.
//

import Foundation

extension Superwall {
  /// Sets user attributes for use in paywalls and on the Superwall dashboard.
  ///
  /// If an attribute already exists, its value will be overwritten while other attributes remain unchanged.
  /// This is useful for analytics and campaign audience filters you may define in the Superwall Dashboard.
  /// **Note:** These attributes should not be used as a source of truth for sensitive information.
  ///
  /// Here's how you might set user attributes after retrieving your user's data:
  ///  ```swift
  ///  var attributes: [String: Any] = [
  ///   "name": user.name,
  ///   "apnsToken": user.apnsTokenString,
  ///   "email": user.email,
  ///   "username": user.username,
  ///   "profilePic": user.profilePicUrl
  ///  ]
  ///  await Superwall.shared.setUserAttributes(attributes)
  ///  ```
  /// See [Setting User Attributes](https://docs.superwall.com/docs/setting-user-properties) for more.
  ///
  /// - Parameter attributes: A `[String: Any?]` dictionary used to describe any custom
  /// attributes you'd like to store for the user. Values can be any JSON encodable value, `URL`s, which are
  /// stored as their absolute string, or `Date`s, which are stored as ISO 8601 strings in UTC. Other
  /// values are dropped.
  /// Note: Keys beginning with `$` are reserved for Superwall and will be dropped. An `email` that isn't
  /// a valid email address is sent as `nil`, which removes it.
  ///
  /// Note: `idfv`, `idfa` and `attStatus` are owned by the SDK, which keeps them
  /// in step with the device. A value you set on one of those keys is replaced
  /// the next time the app becomes active or you set an integration attribute.
  public func setUserAttributes(_ attributes: [String: Any?]) {
    dependencyContainer.attributionFetcher?.forgetSyncedDeviceIdentifiers(
      ifChangedBy: attributes
    )
    mergeAttributes(attributes)
  }

  /// The Objective-C method for setting user attributes for use in your paywalls and the dashboard.
  ///
  /// If the existing user attributes dictionary already has a value for a given property, the old
  /// value is overwritten. Existing properties will not be affected.
  /// Useful for analytics and campaign audience filters you may define in the Superwall Dashboard.
  /// They should **not** be used as a source of truth for sensitive information.
  ///
  /// Here's how you might set user attributes after retrieving your user's data:
  ///
  ///  ```
  ///  NSDictionary *userAttributes = @{ key : value, key2 : value2};
  ///  [[Superwall sharedInstance] setUserAttributes:userAttributes];
  ///  ```
  ///
  /// - Parameters:
  ///   - attributes: An `NSDictionary` used to describe any custom
  /// attributes you'd like to store for the user. Values can be any JSON encodable value, `URL`s, which are
  /// stored as their absolute string, or `Date`s, which are stored as ISO 8601 strings in UTC. Other
  /// values are dropped.
  /// Note: Keys beginning with `$` are reserved for Superwall and will be dropped. An `email` that isn't
  /// a valid email address is sent as `nil`, which removes it.
  @available(swift, obsoleted: 1.0)
  @objc public func setUserAttributes(_ attributes: NSDictionary) {
    let swiftDictionary = Self.userAttributes(from: attributes)

    dependencyContainer.attributionFetcher?.forgetSyncedDeviceIdentifiers(
      ifChangedBy: swiftDictionary
    )
    mergeAttributes(swiftDictionary)
  }

  /// The string-keyed values of an Objective-C dictionary. Values are read
  /// with `object(forKey:)`, since `value(forKey:)` treats a key beginning
  /// with `@` as a key path and throws for one the dictionary doesn't answer.
  static func userAttributes(from attributes: NSDictionary) -> [String: Any?] {
    var swiftDictionary: [String: Any?] = [:]
    for case let key as String in attributes.allKeys {
      swiftDictionary[key] = attributes.object(forKey: key)
    }
    return swiftDictionary
  }

  /// The Objective-C method for removing user attributes for use in your paywalls and the dashboard.
  ///
  ///  Example:
  ///  ```
  ///  [[Superwall sharedInstance] removeUserAttributes:@[@"key1", @"key2"]];
  ///  ```
  ///
  /// - Parameter keys: An array containing the keys you wish to remove from the user attributes dictionary.
  @available(swift, obsoleted: 1.0)
  @objc public func removeUserAttributes(_ keys: [String]) {
    let userAttributes: [String: Any?] = keys.reduce([:]) { dictionary, key in
      var dictionary = dictionary
      dictionary[key] = Any?.none
      return dictionary
    }
    setUserAttributes(userAttributes)
  }

  private func mergeAttributes(_ attributes: [String: Any?]) {
    dependencyContainer.identityManager.mergeUserAttributes(
      Self.sanitizedUserAttributes(attributes)
    )
  }

  /// The attributes `setUserAttributes(_:)` would merge: without keys
  /// beginning with `$`, which are reserved for Superwall, or values that
  /// can't be represented as JSON, and with schema-constrained values checked.
  /// `Date`s become ISO 8601 strings in UTC and `URL`s their absolute string.
  static func sanitizedUserAttributes(_ attributes: [String: Any?]) -> [String: Any?] {
    var customAttributes: [String: Any?] = [:]

    for key in attributes.keys {
      if let value = attributes[key] {
        if key.starts(with: "$") {
          // preserve $ for Superwall-only values
          continue
        }
        let value = jsonRepresentable(value)
        if JSONSerialization.isValidJSONObject([key: value]) {
          customAttributes[key] = sanitizeAttribute(key: key, value: value)
        }
      }
    }

    return customAttributes
  }

  /// A `Date` as an ISO 8601 string in UTC and a `URL` as its absolute
  /// string, including inside arrays and dictionaries. Anything else as it is.
  private static func jsonRepresentable(_ value: Any?) -> Any? {
    guard let value = value else {
      return nil
    }
    switch value {
    case let date as Date:
      return date.isoString
    case let url as URL:
      return url.absoluteString
    case let array as [Any?]:
      return array.map { jsonRepresentable($0) ?? NSNull() }
    case let dictionary as [String: Any?]:
      return dictionary.mapValues { jsonRepresentable($0) ?? NSNull() }
    default:
      return value
    }
  }

  /// Validates attribute values that have server-side schema constraints.
  ///
  /// The checkout API rejects `context.identity.email` unless it is either a
  /// valid email address or `null`. Apps that set a placeholder like `"none"`
  /// would silently break the Stripe checkout flow, so the SDK parses the
  /// value through ``Email`` and drops it when invalid.
  private static func sanitizeAttribute(key: String, value: Any?) -> Any? {
    guard let stringValue = value as? String else {
      return value
    }

    switch key {
    case "email":
      guard let email = Email(stringValue) else {
        Logger.debug(
          logLevel: .warn,
          scope: .identityManager,
          message: "Invalid email user attribute — sending null to server"
        )
        return nil
      }
      return email.rawValue

    default:
      return value
    }
  }
}
