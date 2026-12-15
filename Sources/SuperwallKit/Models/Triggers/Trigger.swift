//
//  Trigger.swift
//  Superwall
//
//  Created by Yusuf Tör on 02/03/2022.
//

import Foundation

struct Trigger: Codable, Hashable, Equatable {
  enum CodingKeys: String, CodingKey {
    case audiences = "rules"
    case placementName = "eventName"
  }

  var placementName: String
  var audiences: [TriggerRule]

  /// The trigger's position in the config. When several triggers share a placement name,
  /// the last one is used, whatever order the `Set` holding them iterates in.
  var documentOrder = 0

  static func == (lhs: Trigger, rhs: Trigger) -> Bool {
    lhs.placementName == rhs.placementName && lhs.audiences == rhs.audiences
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(placementName)
    hasher.combine(audiences)
  }
}

extension Trigger: Stubbable {
  static func stub() -> Trigger {
    return Trigger(
      placementName: "campaign_trigger",
      audiences: []
    )
  }
}
