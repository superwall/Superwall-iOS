//
//  File.swift
//
//
//  Created by Yusuf Tör on 21/07/2022.
//
// swiftlint:disable array_constructor

import Foundation

enum ConfigLogic {
  enum TriggerAudienceError: Error {
    case noVariantsFound
    case invalidState
  }

  static func chooseVariant(
    from variants: [VariantOption],
    randomiser: (Range<Int>) -> Int = Int.random(in:)
  ) throws -> Experiment.Variant {
    if variants.isEmpty {
      throw TriggerAudienceError.noVariantsFound
    }

    // If there's only one variant, return it.
    if variants.count == 1,
      let variant = variants.first {
      return variant.toExperimentVariant()
    }

    // A negative percentage counts as 0%.
    let percentages = variants.map { max(0, $0.percentage) }

    // Calculate the total sum of variant percentages.
    let variantSum = percentages.reduce(0, +)

    // If all variants have 0% set, choose a random one.
    if variantSum == 0 {
      let randomIndex = randomiser(0..<variants.count)
      return variants[randomIndex].toExperimentVariant()
    }

    // Choose a random threshold within the total sum.
    let randomThreshold = randomiser(0..<variantSum)
    var cumulativeSum = 0

    // Iterate through variants and return the first that crosses the threshold.
    for (variant, percentage) in zip(variants, percentages) {
      cumulativeSum += percentage
      if randomThreshold < cumulativeSum {
        return variant.toExperimentVariant()
      }
    }

    throw TriggerAudienceError.invalidState
  }

  /// Gets the audiences per unique experiment group. If any trigger belongs to an experiment whose audience has
  /// already been retrieved, it gets skipped.
  ///
  /// - Parameters:
  ///   - triggers: A set of triggers
  ///
  /// - Returns: A `Set` of `TriggerRule` arrays.
  static func getAudienceFiltersPerCampaign(
    from triggers: Set<Trigger>
  ) -> Set<[TriggerRule]> {
    var campaignIds: Set<String> = []
    var uniqueTriggerAudiences: Set<[TriggerRule]> = []
    for trigger in triggers {
      guard let firstAudience = trigger.audiences.first else {
        continue
      }
      let campaignId = firstAudience.experiment.groupId

      if campaignIds.contains(campaignId) {
        continue
      }

      campaignIds.insert(campaignId)
      uniqueTriggerAudiences.insert(trigger.audiences)
    }
    return uniqueTriggerAudiences
  }

  /// Updates existing assignments by removing, replacing or inserting new
  /// ones based on the given triggers.
  static func chooseAssignments(
    fromTriggers triggers: Set<Trigger>,
    assignments: Set<Assignment>
  ) -> Set<Assignment> {
    var assignments = assignments
    let groupedTriggerAudiences = getAudienceFiltersPerCampaign(from: triggers)

    // Loop through each trigger and each of its audiences.
    for audienceGroup in groupedTriggerAudiences {
      for audience in audienceGroup {
        let experimentId = audience.experiment.id
        let availableVariantIds = Set(audience.experiment.variants.map { $0.id })

        // Check whether we already have an assignment for the experiment.
        if let index = assignments.firstIndex(where: { $0.experimentId == experimentId }) {
          let confirmedVariant = assignments[index].variant
          // If the existing variant is still available, continue.
          if availableVariantIds.contains(confirmedVariant.id) {
            continue
          }
          // Remove the assignment with an invalid variant.
          assignments.remove(at: index)
        }

        // Choose a new variant for the experiment.
        guard let newVariant = try? Self.chooseVariant(from: audience.experiment.variants) else {
          continue
        }
        assignments.insert(
          Assignment(
            experimentId: experimentId,
            variant: newVariant,
            isSentToServer: false
          )
        )
      }
    }

    return assignments
  }

  /// Removes any triggers whose preloading has been remotely disabled.
  static func filterTriggers(
    _ triggers: Set<Trigger>,
    removing preloadingDisabled: PreloadingDisabled
  ) -> Set<Trigger> {
    if preloadingDisabled.all {
      return []
    }

    return triggers.filter {
      !preloadingDisabled.triggers.contains($0.placementName)
    }
  }

  /// Loops through assignments retrieved from the server to get variants by id.
  /// Returns updated assignments.
  static func transferAssignments(
    fromServer serverAssignments: [PostbackAssignment],
    toDisk localAssignments: Set<Assignment>,
    triggers: Set<Trigger>
  ) -> Set<Assignment> {
    var localAssignments = localAssignments

    for serverAssignment in serverAssignments {
      // Get the trigger with the matching experiment ID
      guard
        let trigger = triggers.first(
          where: { $0.audiences.contains(where: { $0.experiment.id == serverAssignment.experimentId }) }
        )
      else {
        continue
      }
      // Get the variant from the trigger with the matching variant ID
      guard
        let triggerVariant = trigger.audiences.compactMap({
          $0.experiment.variants.first { $0.id == serverAssignment.variantId }
        }).first
      else {
        continue
      }

      // Insert or replace an assignment that has the same experiment ID
      // with the new variant.
      localAssignments.update(with:
        Assignment(
          experimentId: serverAssignment.experimentId,
          variant: triggerVariant.toExperimentVariant(),
          isSentToServer: true
        )
      )
    }

    return localAssignments
  }

  static func getStaticPaywall(
    withId paywallId: String?,
    config: Config?,
    deviceLocale: String
  ) -> Paywall? {
    guard let paywallId = paywallId else {
      return nil
    }
    guard let config = config else {
      return nil
    }

    // If the available locales contains the exact device locale, load the response the old way.
    if config.locales.contains(deviceLocale) {
      return nil
    }
    if deviceLocale.split(separator: "_").first == nil {
      return nil
    }

    // The same goes for a shorter locale that's available, unless it's "en": then, and when
    // no matching locale is available, load the paywall responses from static config.
    if let shortLocale = shortLocale(of: deviceLocale, in: config.locales),
      shortLocale != "en" {
      return nil
    }
    return config.paywalls.first { $0.identifier == paywallId }
  }

  /// The listed locale a paywall falls back to when `locale` itself isn't
  /// listed: its part before the first `_` (`sr-Latn` for `sr-Latn_RS`),
  /// else, for a locale with a script, the language before the `-` (`sr`).
  /// `split` drops empty parts, so a locale of "" or "_" has none.
  static func shortLocale(of locale: String, in locales: Set<String>) -> String? {
    guard let short = locale.split(separator: "_").first.map(String.init) else {
      return nil
    }
    if locales.contains(short) {
      return short
    }
    if let language = short.split(separator: "-").first.map(String.init),
      language != short,
      locales.contains(language) {
      return language
    }
    return nil
  }

  static func getActiveTreatmentPaywallIds(
    fromTriggers triggers: Set<Trigger>,
    assignments: Set<Assignment>,
    expressionEvaluator: ExpressionEvaluating
  ) async -> Set<String> {
    var assignments = assignments

    let audienceFiltersPerCampaign = getAudienceFiltersPerCampaign(from: triggers)

    // Collect all experiment IDs and determine which ones should be skipped.
    var allExperimentIds = Set<String>()
    var skippedExperimentIds = Set<String>()

    for campaignAudienceFilters in audienceFiltersPerCampaign {
      // Within a campaign only the first matching IF_TRUE audience is preloaded, since a
      // placement shows the first audience that matches.
      var foundIfTrueMatch = false

      for audienceFilter in campaignAudienceFilters {
        let experimentId = audienceFilter.experiment.id
        allExperimentIds.insert(experimentId)

        switch audienceFilter.preload.behavior {
        case .ifTrue:
          if foundIfTrueMatch {
            skippedExperimentIds.insert(experimentId)
            continue
          }
          let outcome = await expressionEvaluator.evaluateExpression(
            fromAudienceFilter: audienceFilter,
            placementData: nil
          )
          if case .noMatch = outcome {
            skippedExperimentIds.insert(experimentId)
          } else {
            foundIfTrueMatch = true
          }
        case .never:
          skippedExperimentIds.insert(experimentId)
        case .always:
          break
        }
      }
    }

    // Keep only assignments whose experiment IDs are in the active set and not marked as skipped.
    assignments = Set(assignments.filter { assignment in
      allExperimentIds.contains(assignment.experimentId) &&
      !skippedExperimentIds.contains(assignment.experimentId)
    })

    // Extract and return paywall IDs from treatment variants.
    let identifiers = Set(assignments.compactMap { assignment in
      if assignment.variant.type == .treatment,
        let paywallId = assignment.variant.paywallId {
        return paywallId
      }
      return nil
    })

    return identifiers
  }

  /// When several triggers share a placement name, keeps the last one in the config.
  static func getTriggersByPlacementName(from triggers: Set<Trigger>) -> [String: Trigger] {
    return triggers.reduce(into: [String: Trigger]()) { result, trigger in
      if let kept = result[trigger.placementName],
        kept.documentOrder > trigger.documentOrder {
        return
      }
      result[trigger.placementName] = trigger
    }
  }

  /// Gets the paywall IDs that no longer exist in the newly retrieved config.
  static func getRemovedOrChangedPaywallIds(
    oldConfig: Config,
    newConfig: Config
  ) -> Set<String> {
    let oldPaywalls = oldConfig.paywalls
    let newPaywalls = newConfig.paywalls

    let oldPaywallIds = Set(oldPaywalls.map { $0.identifier })
    let newPaywallIds = Set(newPaywalls.map { $0.identifier })

    // The cache keys of each old identifier. An identifier listed more than once can have
    // several, and the cached paywall may have come from any of them.
    let oldPaywallCacheKeys = Dictionary(
      oldPaywalls.map { ($0.identifier, Set([$0.cacheKey])) }
    ) { $0.union($1) }

    let removedPaywallIds = oldPaywallIds.subtracting(newPaywallIds)

    // Find identifiers that are no longer in the new configuration or whose cacheKey has changed
    let removedOrChangedPaywallIds =
      removedPaywallIds
      .union(
        newPaywalls.filter { paywall in
          guard let oldCacheKeys = oldPaywallCacheKeys[paywall.identifier] else {
            return false
          }
          return oldCacheKeys != [paywall.cacheKey]
        }
        .map { $0.identifier }
      )

    return removedOrChangedPaywallIds
  }

  /// Returns the entitlements mapped to a product ID.
  static func extractEntitlements(
    from config: Config
  ) -> [String: Set<Entitlement>] {
    return Dictionary(
      config.products.map { ($0.id, $0.entitlements) }
    ) { $0.union($1) }
  }
}

// MARK: - Unloading Paywalls
extension ConfigLogic {
  /// The paywalls the user is assigned to in any audience of `triggers`,
  /// whether or not they'd be preloaded.
  static func getAssignedPaywallIds(
    fromTriggers triggers: Set<Trigger>,
    assignments: Set<Assignment>
  ) -> Set<String> {
    let experimentIds = Set(
      triggers.flatMap { $0.audiences.map { $0.experiment.id } }
    )
    let paywallIds = assignments.compactMap { assignment -> String? in
      if !experimentIds.contains(assignment.experimentId) {
        return nil
      }
      if assignment.variant.type != .treatment {
        return nil
      }
      return assignment.variant.paywallId
    }
    return Set(paywallIds)
  }
}
