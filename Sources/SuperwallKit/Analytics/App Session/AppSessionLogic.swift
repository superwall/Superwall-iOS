//
//  File.swift
//  
//
//  Created by Yusuf Tör on 04/05/2022.
//

import Foundation

enum AppSessionLogic {
  /// Tells you if the session started depending on when the app was last closed and the specified session timeout.
  ///
  /// - Parameters:
  ///   - lastAppClose: The date when the app was last closed.
  ///   - timeout: The timeout for the session, as defined by the config, in milliseconds. By default, this value is 1 hour.
  static func didStartNewSession(
    _ lastAppClose: Date?,
    withSessionTimeout timeout: Milliseconds?
  ) -> Bool {
    GeneratedSession.starts(elapsedMs: lastAppClose.map { -$0.timeIntervalSinceNowInMilliseconds }, timeoutMs: timeout)
  }
}
// Generated from lean/SDKCore.lean by pnpm core:generate. Do not edit.
/// A launch or a foreground return strictly past the timeout, in milliseconds.
enum GeneratedSession {
  static func starts(elapsedMs: Double?, timeoutMs: Double?) -> Bool {
    guard let elapsedMs else { return true }
    return elapsedMs > Double(timeoutMs ?? 3600000)
  }
}
