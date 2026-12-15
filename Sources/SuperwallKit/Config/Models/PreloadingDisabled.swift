//
//  File.swift
//  
//
//  Created by Yusuf Tör on 24/11/2022.
//

import Foundation

struct PreloadingDisabled: Codable, Equatable {
  let all: Bool
  let triggers: Set<String>

  private enum CodingKeys: String, CodingKey {
    case all
    case triggers
  }

  /// A placement name in `triggers`: the backend sends either a string or `{"event_name": ...}`.
  private enum TriggerName: Decodable {
    case name(String)
    case other

    private enum CodingKeys: String, CodingKey {
      case eventName
    }

    init(from decoder: Decoder) throws {
      if let name = try? decoder.singleValueContainer().decode(String.self) {
        self = .name(name)
      } else if let container = try? decoder.container(keyedBy: CodingKeys.self),
        let name = try? container.decode(String.self, forKey: .eventName) {
        self = .name(name)
      } else {
        self = .other
      }
    }
  }

  init(
    all: Bool,
    triggers: Set<String>
  ) {
    self.all = all
    self.triggers = triggers
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    all = try container.decode(Bool.self, forKey: .all)
    let names = try container.decodeIfPresent([TriggerName].self, forKey: .triggers) ?? []
    triggers = Set(names.compactMap {
      if case .name(let name) = $0 {
        return name
      }
      return nil
    })
  }
}

// MARK: - Stubbable

extension PreloadingDisabled: Stubbable {
  static func stub() -> PreloadingDisabled {
    return PreloadingDisabled(
      all: false,
      triggers: []
    )
  }
}
