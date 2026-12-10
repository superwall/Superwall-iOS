//
//  File.swift
//  
//
//  Created by Yusuf Tör on 06/09/2024.
//
// swiftlint:disable function_body_length

import Foundation
internal import Superscript

final class EvaluationContext: HostContext {
  let storage: Storage

  /// The placement the audience filter is being checked for, if there is one.
  let placement: PlacementData?

  init(
    storage: Storage,
    placement: PlacementData?
  ) {
    self.storage = storage
    self.placement = placement
  }

  func computedProperty(name: String, args: String, callback: ResultCallback) {
    callback.onResult(result: value(ofProperty: name, args: args))
  }

  func deviceProperty(name: String, args: String, callback: ResultCallback) {
    callback.onResult(result: value(ofProperty: name, args: args))
  }

  /// The property's value as JSON, or an empty string if it has none.
  ///
  /// The evaluator holds the thread it was called on until it has the answer, so
  /// this answers on that thread and never from a `Task`. Evaluations run on Swift
  /// concurrency's threads, and there are only as many of those as the device has
  /// cores. With each one held by an evaluation, a task would have none left to
  /// run on, and every evaluation would wait forever along with all the app's
  /// other async work.
  func value(ofProperty name: String, args: String) -> String {
    guard
      let type = ComputedPropertyRequestType.allCases.first(where: { $0.description == name }),
      let argsData = args.data(using: .utf8),
      let passableValues = try? JSONDecoder().decode([PassableValue].self, from: argsData),
      case let .string(placementName)? = passableValues.first
    else {
      return ""
    }

    // The placement being checked has already been saved, so a count includes it
    // without adding one. Passing it on means the time since that same placement
    // is measured from the one before it.
    var number = storage.coreDataManager.getComputedPropertySincePlacementAndWait(
      placement,
      request: ComputedPropertyRequest(
        type: type,
        placementName: placementName
      )
    )
    if number == nil, placement?.name == placementName {
      // Only a time since can be missing. The first time a placement happens
      // there's none before it, so it's measured from itself.
      number = 0
    }

    guard
      let number = number,
      let jsonData = try? JSONEncoder().encode(toPassableValue(from: number)),
      let jsonString = String(data: jsonData, encoding: .utf8)
    else {
      return ""
    }
    return jsonString
  }

  /// How far back a placement count goes.
  enum PlacementCountWindow: Equatable {
    /// Counts the placements from this date onwards.
    case since(Date)

    /// Counts every placement.
    case allTime

    var startDate: Date? {
      switch self {
      case .since(let date):
        return date
      case .allTime:
        return nil
      }
    }
  }

  /// The window a placement count covers, ending at `now`, or `nil` if `type`
  /// isn't a placement count.
  ///
  /// A month is one calendar month back from `now`, so it's 28 to 31 days long.
  /// It's counted on the Gregorian calendar whichever calendar the device uses,
  /// so that a month is the same length for everyone.
  static func placementCountWindow(
    for type: ComputedPropertyRequestType,
    now: Date = Date(),
    calendar: Calendar = Calendar(identifier: .gregorian)
  ) -> PlacementCountWindow? {
    let hour: TimeInterval = 60 * 60
    let day = 24 * hour

    switch type {
    case .placementsInHour:
      return .since(now.addingTimeInterval(-hour))
    case .placementsInDay:
      return .since(now.addingTimeInterval(-day))
    case .placementsInWeek:
      return .since(now.addingTimeInterval(-7 * day))
    case .placementsInMonth:
      let monthAgo = calendar.date(byAdding: .month, value: -1, to: now)
      return .since(monthAgo ?? now.addingTimeInterval(-30 * day))
    case .placementsSinceInstall:
      return .allTime
    case .minutesSince,
      .hoursSince,
      .daysSince,
      .monthsSince,
      .yearsSince:
      return nil
    }
  }
}

extension Dictionary where Key == String, Value == Any {
  func toPassableValue() -> PassableValue {
    let passableMap = self.mapValues { SuperwallKit.toPassableValue(from: $0) }
    return PassableValue.map(passableMap)
  }
}

// swiftlint:disable:next cyclomatic_complexity
func toPassableValue(from anyValue: Any) -> PassableValue {
  if let number = anyValue as? NSNumber {
    // Check if it is a boolean
    if CFGetTypeID(number) == CFBooleanGetTypeID() {
      return .bool(number.boolValue)
    }
    if CFNumberIsFloatType(number) {
      let value = double(from: number)
      if !value.isFinite {
        // JSON can't hold NaN or infinity, so the values for the audience filter
        // couldn't be encoded and no filter would match.
        return .null
      }
      if Int(exactly: value) == nil {
        // It has a fraction or is too large for an `Int`. A `Float` or `CGFloat`
        // matches none of the cases below, and would be cut down to an `Int`.
        return .float(value)
      }
    }
    // If not a boolean, let the switch handle the rest
  }

  switch anyValue {
  case is NSNull:
    // A field the SDK explicitly reported as unknown. Without this it would fall
    // through to the `default` case and come out as an empty map, which can't be
    // compared to anything.
    return .null
  case let value as Int:
    return .int(value)
  case let value as UInt64:
    return .uint(value)
  case let value as Double:
    return .float(value)
  case let value as String:
    return .string(value)
  case let value as Bool:
    return .bool(value)
  case let value as Data:
    return .bytes(value)
  case let value as [Any]:
    return .list(value.map { toPassableValue(from: $0) })
  case let value as JSON:
    // SwiftyJSON's `int` isn't used: it gives a value for every number and bool,
    // cutting off a fraction and wrapping a number too large for an `Int`.
    if value.type == .null {
      return .null
    } else if value.type == .number {
      return passableNumber(value.numberValue)
    } else if value.type == .bool {
      return .bool(value.boolValue)
    } else if let string = value.string {
      return .string(string)
    } else if let array = value.array {
      return .list(array.map { toPassableValue(from: $0) })
    } else if let object = value.dictionaryObject {
      let passableMap = object.reduce(into: [:]) { result, pair in
        result[pair.0] = toPassableValue(from: pair.1)
      }
      return .map(passableMap)
    }
    let passableMap = value.reduce(into: [:]) { result, pair in
      result[pair.0] = toPassableValue(from: pair.1)
    }
    return .map(passableMap)
  case let value as [AnyHashable: Any]:
    let stringKeyMap = value.compactMap { key, value -> (String, Any)? in
      if let key = key as? String {
        return (key, value)
      }
      return nil
    }
    let passableMap = stringKeyMap.reduce(into: [:]) { result, pair in
      result[pair.0] = toPassableValue(from: pair.1)
    }

    return .map(passableMap)
  case let value as PassableValue:
    return value
  default:
    return toPassableValue(from: JSON(anyValue))
  }
}

/// A number read from JSON: an integer when it's whole and fits an `Int` or a `UInt64`,
/// otherwise a float.
/// NaN and infinity become null.
private func passableNumber(_ number: NSNumber) -> PassableValue {
  if CFNumberIsFloatType(number) {
    let value = double(from: number)
    if !value.isFinite {
      return .null
    }
    if let int = Int(exactly: value) {
      return .int(int)
    }
    return .float(value)
  }
  if let int = Int(exactly: number) {
    return .int(int)
  }
  if let uint = UInt64(exactly: number) {
    return .uint(uint)
  }
  // A negative number too large for an `Int`, which happens where an `Int` is 32 bits.
  return .float(number.doubleValue)
}

/// The number as a `Double`. A 32-bit float goes through its shortest text form, so
/// `Float(9.99)` is `9.99` and not `9.989999771118164`, the nearest `Double` to what it stores.
private func double(from number: NSNumber) -> Double {
  let type = CFNumberGetType(number)
  if type == .float32Type || type == .floatType {
    return Double("\(number.floatValue)") ?? number.doubleValue
  }
  return number.doubleValue
}
