//
//  BackgroundLoad.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 16/12/2026.
//

import Foundation

/// Work that starts on a background queue straight away, and that callers
/// can wait for.
final class BackgroundLoad: @unchecked Sendable {
  private let queue: DispatchQueue
  private let lock = NSLock()
  private var isDone = false

  init(label: String) {
    queue = DispatchQueue(label: label, qos: .userInitiated)
  }

  func start(_ work: @escaping () -> Void) {
    queue.async { [self] in
      work()
      lock.lock()
      isDone = true
      lock.unlock()
    }
  }

  /// Returns once the work has finished. `work` must never call this.
  func wait() {
    lock.lock()
    let isDone = self.isDone
    lock.unlock()
    if isDone {
      return
    }
    // Waiting on the queue, rather than a semaphore, lends it this thread's
    // priority, so the main thread isn't held up by lower-priority work.
    queue.sync {}
  }
}
