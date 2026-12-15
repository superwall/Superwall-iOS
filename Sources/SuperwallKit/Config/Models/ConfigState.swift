//
//  File.swift
//  
//
//  Created by Yusuf Tör on 03/06/2023.
//

import Combine
import Foundation

enum ConfigState: Equatable {
  static func == (lhs: ConfigState, rhs: ConfigState) -> Bool {
    switch (lhs, rhs) {
    case (.failed, .failed),
      (.retrieving, .retrieving),
      (.retrying, .retrying):
      return true
    case let (.retrieved(config1), .retrieved(config2)):
      return config1.requestId == config2.requestId
    default:
      return false
    }
  }

  case retrieving
  case retrying
  case retrieved(Config)
  /// The config couldn't be fetched. `configState` stays here until the
  /// config is fetched again: see `ConfigManager.fetchConfigurationIfFailed()`.
  case failed(Error)

  /// Why the config couldn't be fetched, if it couldn't.
  var failure: Error? {
    if case .failed(let error) = self {
      return error
    }
    return nil
  }

  func getConfig() -> Config? {
    switch self {
    case .retrieved(let config):
      return config
    default:
      return nil
    }
  }
}

extension Publisher where Output == ConfigState, Failure == Error {
  /// Waits for a config, and throws the fetch's error if the fetch fails or has
  /// already failed, rather than waiting for a later fetch.
  ///
  /// - Parameter currentState: Reads the state the config store holds now.
  ///   Publications are delivered one at a time, so a failure can still be on
  ///   its way to subscribers after `ConfigManager.fetchConfigurationIfFailed()`
  ///   has started another fetch, with that fetch's `.retrieving` queued behind
  ///   it. A failure only ends the wait while the store still holds one;
  ///   otherwise it's from an earlier fetch, and the newer state follows it.
  func configOrThrow(currentState: @escaping () -> ConfigState) async throws -> Config {
    try await tryCompactMap { state -> Config? in
      if let error = state.failure {
        guard currentState().failure != nil else {
          return nil
        }
        throw error
      }
      return state.getConfig()
    }
    .throwableAsync()
  }
}
