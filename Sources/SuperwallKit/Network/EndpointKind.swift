//
//  EndpointKind.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 25/09/2024.
//

import Foundation

protocol EndpointKind {
  associatedtype RequestData
  static var jsonDecoder: JSONDecoder { get }
  static var jsonEncoder: JSONEncoder { get }
  static func prepare(
    _ request: inout URLRequest,
    with data: RequestData
  ) async

  static func makeDefaultComponents(
    factory: ApiFactory,
    host: EndpointHost
  ) -> ApiHostConfig
}

extension EndpointKind {
  static func makeDefaultComponents(
    factory: ApiFactory,
    host: EndpointHost
  ) -> ApiHostConfig {
    factory.makeDefaultComponents(host: host)
  }
}

struct SuperwallRequestData {
  let factory: ApiFactory
  var requestId = UUID().uuidString
  var isForDebugging = false
  /// The user the request's events were tracked for, when they wait in a queue
  /// before they're sent.
  var eventIdentity: EventIdentity?
}

/// The user an event was tracked for.
struct EventIdentity: Equatable {
  let appUserId: String?
  let aliasId: String
  /// The IDs of the entitlements the user had, as the entitlements header
  /// lists them.
  var activeEntitlementIds: String?

  /// Reads a user together with the entitlements they have.
  ///
  /// The two are kept in different places. If the user was replaced while the
  /// entitlements were read, they may be the new user's, so both are read
  /// again.
  static func read(
    user: () -> EventIdentity,
    activeEntitlementIds: () -> String
  ) -> EventIdentity {
    var eventIdentity = user()
    while true {
      eventIdentity.activeEntitlementIds = activeEntitlementIds()
      let latestUser = user()
      if latestUser.aliasId == eventIdentity.aliasId {
        return eventIdentity
      }
      eventIdentity = latestUser
    }
  }

  /// The user an event names, with the entitlements they have.
  ///
  /// An event that names its user from inside the identity can't read their
  /// entitlements there. While that user is still `current`, they're the
  /// current ones. Once another user has replaced them, they're not known,
  /// and a request keeps the entitlements it was made with.
  func completed(from current: EventIdentity) -> EventIdentity {
    if activeEntitlementIds == nil,
      aliasId == current.aliasId {
      return current
    }
    return self
  }

  /// Makes `headers` describe this user, if they name a different one.
  ///
  /// An alias stays with its user until they're replaced, so headers with the
  /// same alias are left alone: they have the user's latest app user ID, which
  /// may have been set after the event was tracked.
  func applied(to headers: [String: String]) -> [String: String] {
    if headers["X-Alias-ID"] == aliasId {
      return headers
    }
    var headers = headers
    headers["X-App-User-ID"] = appUserId ?? ""
    headers["X-Alias-ID"] = aliasId
    if let activeEntitlementIds = activeEntitlementIds {
      headers["X-Entitlements"] = activeEntitlementIds
    }
    return headers
  }
}

enum EndpointKinds {
  enum Superwall: EndpointKind {
    static var jsonDecoder = JSONDecoder.fromSnakeCase
    static var jsonEncoder = JSONEncoder.toSnakeCase

    static func prepare(
      _ request: inout URLRequest,
      with data: SuperwallRequestData
    ) async {
      var headers = await data.factory.makeHeaders(
        fromRequest: request,
        isForDebugging: data.isForDebugging,
        requestId: data.requestId
      )
      if let eventIdentity = data.eventIdentity {
        headers = eventIdentity.applied(to: headers)
      }

      for header in headers {
        request.setValue(
          header.value,
          forHTTPHeaderField: header.key
        )
      }
    }
  }

  enum SubscriptionsAPI: EndpointKind {
    static var jsonDecoder = JSONDecoder.subscriptionsApi
    static var jsonEncoder = JSONEncoder()

    static func prepare(
      _ request: inout URLRequest,
      with data: SuperwallRequestData
    ) async {
      let headers = await data.factory.makeHeaders(
        fromRequest: request,
        isForDebugging: data.isForDebugging,
        requestId: data.requestId
      )

      for header in headers {
        request.setValue(
          header.value,
          forHTTPHeaderField: header.key
        )
      }
    }
  }
}
