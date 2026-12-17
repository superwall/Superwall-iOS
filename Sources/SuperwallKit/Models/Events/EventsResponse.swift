//
//  EventsResponse.swift
//  Superwall
//
//  Created by Yusuf Tör on 02/03/2022.
//
// swiftlint:disable identifier_name

import Foundation

struct EventsResponse: Codable {
  enum Status: String, Codable {
    case ok
    case partialSuccess
    /// A status this version of the SDK doesn't know.
    case unknown

    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      let rawValue = try container.decode(RawValue.self)
      self = Status(rawValue: rawValue) ?? .unknown
    }
  }
  var status: Status
  var invalidIndexes: [Int]?

  /// Which of the request's events reached Superwall.
  var delivery: EventsDelivery {
    switch status {
    case .ok:
      return .delivered(rejectedIndexes: [])
    case .partialSuccess:
      // Without the indexes there's no telling which events were taken.
      guard let invalidIndexes = invalidIndexes else {
        return .failed
      }
      return .delivered(rejectedIndexes: Set(invalidIndexes))
    case .unknown:
      return .failed
    }
  }
}

/// Which events of an `/events` request reached Superwall.
enum EventsDelivery: Equatable {
  /// The request failed, so none did as far as the SDK can tell. Sending it
  /// again would end the same way, or Superwall may already have the events.
  case failed
  /// The request never reached Superwall, because there was no connection or
  /// its servers couldn't be found, so none did. Sending it again costs
  /// Superwall nothing, however often that fails.
  case notSent
  /// The request failed for a reason that can pass, such as a timeout or a
  /// server error, so none did as far as the SDK can tell. Sending it again
  /// later may work, but each try may add to what the servers are struggling
  /// with.
  case failedForNow
  /// The request succeeded, apart from the events at `rejectedIndexes`.
  case delivered(rejectedIndexes: Set<Int>)

  /// How a request that threw `error` ended.
  static func failure(from error: Error) -> EventsDelivery {
    if let error = error as? URLError {
      switch error.code {
      case .notConnectedToInternet,
        .cannotFindHost,
        .dnsLookupFailed,
        .cannotConnectToHost,
        .dataNotAllowed,
        .internationalRoamingOff,
        .callIsActive:
        return .notSent
      case .timedOut,
        .networkConnectionLost,
        .secureConnectionFailed:
        return .failedForNow
      default:
        return .failed
      }
    }
    if case NetworkError.http(let statusCode) = error,
      !TaskRetryLogic.isTerminal(statusCode: statusCode) {
      return .failedForNow
    }
    return .failed
  }

  /// How the event at `index` in the request ended.
  func result(at index: Int) -> EventUploadResult {
    switch self {
    case .failed,
      .notSent,
      .failedForNow:
      return .failed
    case .delivered(let rejectedIndexes):
      return rejectedIndexes.contains(index) ? .rejected : .delivered
    }
  }
}

/// How sending a queued event ended.
enum EventUploadResult: Equatable {
  /// It reached Superwall.
  case delivered
  /// It reached Superwall, which turned it down. Sending the same event again
  /// would end the same way.
  case rejected
  /// It didn't reach Superwall as far as the SDK can tell: its upload failed,
  /// or it was dropped from the queue before being sent.
  case failed
}

/// A step in sending a queued event.
enum EventUploadStep: Equatable {
  /// The event was handed to the network. It may reach Superwall even if
  /// nothing more is heard, such as when the app quits during the upload.
  case started
  /// The last step, reported once for every queued event. An event dropped
  /// from the queue before being sent finishes without having started.
  case finished(EventUploadResult)
}
