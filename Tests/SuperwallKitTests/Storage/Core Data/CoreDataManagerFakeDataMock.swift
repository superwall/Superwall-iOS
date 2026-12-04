//
//  File.swift
//  
//
//  Created by Yusuf Tör on 11/07/2022.
//

import CoreData
@testable import SuperwallKit

final class CoreDataManagerFakeDataMock: CoreDataManager {
  var internalOccurrenceCount: Int

  init(internalOccurrenceCount: Int = 1) {
    self.internalOccurrenceCount = internalOccurrenceCount
    super.init(coreDataStack: CoreDataStackMock())
  }

  private let savedOccurrencesLock = NSLock()
  private var _savedOccurrences: [TriggerAudienceOccurrence] = []
  var savedOccurrences: [TriggerAudienceOccurrence] {
    savedOccurrencesLock.lock(); defer { savedOccurrencesLock.unlock() }
    return _savedOccurrences
  }

  override func countAudienceOccurrences(for ruleOccurrence: TriggerAudienceOccurrence) async -> Int {
    return internalOccurrenceCount
  }

  override func save(
    triggerAudienceOccurrence audienceOccurence: TriggerAudienceOccurrence,
    completion: ((ManagedTriggerRuleOccurrence) -> Void)? = nil
  ) {
    savedOccurrencesLock.lock()
    _savedOccurrences.append(audienceOccurence)
    savedOccurrencesLock.unlock()
    super.save(triggerAudienceOccurrence: audienceOccurence, completion: completion)
  }
}
