//
//  SDKEnvironmentReporter.swift
//  SuperwallKit
//
//  Created by Jake Mor on 23/10/2026.
//

import Foundation

/// Sends the SDK list on app open, only when it differs from the last one sent.
///
/// It goes up once per change, with no retry: the hash is saved as soon as the event
/// is handed over for sending, so an upload that fails isn't sent again until the
/// SDKs change.
struct SDKEnvironmentReporter {
  /// Whether the event could be sent at all. Checked first, so an app with
  /// tracking off isn't scanned for nothing.
  var isTrackingOn: () -> Bool = { true }
  var scan: () async -> SDKEnvironmentScan
  var savedHash: () -> String?
  var saveHash: (String) -> Void
  /// Tracks the event, and returns whether it was handed over for sending.
  var send: (SDKEnvironmentInfo) async -> Bool

  /// Returns whether it sent the event.
  @discardableResult
  func reportIfChanged() async -> Bool {
    if !isTrackingOn() {
      return false
    }
    let scan = await scan()
    guard scan.sdkHash != savedHash() else {
      return false
    }
    // Saved only once it's handed over, so a launch with `eventTrackingBehavior`
    // set to `.none` doesn't use up the change.
    guard await send(scan.info()) else {
      return false
    }
    saveHash(scan.sdkHash)
    return true
  }

  static func live(superwall: Superwall) -> SDKEnvironmentReporter {
    let storage: Storage = superwall.dependencyContainer.storage
    return SDKEnvironmentReporter(
      isTrackingOn: {
        superwall.dependencyContainer.configManager.options.eventTrackingBehavior != .none
      },
      scan: {
        await SDKEnvironmentCollector.shared.scan()
      },
      savedHash: {
        storage.get(SDKEnvironmentHash.self)
      },
      saveHash: { hash in
        storage.save(hash, forType: SDKEnvironmentHash.self)
      },
      send: { info in
        // Tracking can be turned off during the scan, and the queue learns of
        // that asynchronously, so check the options again.
        if superwall.dependencyContainer.configManager.options.eventTrackingBehavior == .none {
          return false
        }
        // The event goes up as it's tracked, in a request of its own.
        let result = await superwall.track(PrivateSuperwallEvent.SDKEnvironment(info: info))
        return result.isQueuedForSending
      }
    )
  }
}

/// Runs one report at a time, and none after one that sent the event. Configuring
/// and the app becoming active can both start the app launch check at once, and
/// reports that overlapped would each read the old hash and send the same SDKs
/// twice.
actor SDKEnvironmentReportOnce {
  static let shared = SDKEnvironmentReportOnce()
  private var report: Task<Bool, Never>?

  /// Returns whether a report sent the event. A caller that arrives after one has
  /// sent gets that report's result.
  @discardableResult
  func run(_ makeReporter: @escaping @Sendable () -> SDKEnvironmentReporter) async -> Bool {
    // A report that didn't send may have been turned away because tracking was
    // off when it tried. A call that came in while it ran may be the one for
    // tracking coming back on, so it waits its turn and then tries again itself.
    while let running = report {
      if await running.value {
        return true
      }
      if report == running {
        report = nil
      }
    }
    let report = Task {
      await makeReporter().reportIfChanged()
    }
    self.report = report
    let didSend = await report.value
    if !didSend,
      self.report == report {
      self.report = nil
    }
    return didSend
  }
}
