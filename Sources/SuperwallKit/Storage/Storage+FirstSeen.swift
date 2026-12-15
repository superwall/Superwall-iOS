//
//  Storage+FirstSeen.swift
//  SuperwallKit
//
//  Created by Yusuf Tör on 15/12/2026.
//

import Foundation

extension Storage {
  /// Tracks and stores first seen for the user.
  func recordFirstSeenTracked() {
    queue.async {
      if self.unsyncedDidTrackFirstSeen {
        return
      }

      Task {
        await Superwall.shared.track(InternalSuperwallEvent.FirstSeen())
      }
      self.save(true, forType: DidTrackFirstSeen.self)
      if self.get(FirstSeenDate.self) == nil {
        self.save(Date(), forType: FirstSeenDate.self)
      }
      self.unsyncedDidTrackFirstSeen = true
    }
  }

  /// When the user was first seen, or `nil` for a user first seen by a version
  /// of the SDK that didn't save it.
  ///
  /// A new user's date is saved here when `first_seen` hasn't been tracked yet,
  /// so that whatever asks before then gets the date too.
  func firstSeenDate() -> Date? {
    return queue.sync {
      if let firstSeenDate = get(FirstSeenDate.self) {
        return firstSeenDate
      }
      if unsyncedDidTrackFirstSeen {
        return nil
      }
      let firstSeenDate = Date()
      save(firstSeenDate, forType: FirstSeenDate.self)
      return firstSeenDate
    }
  }
}
