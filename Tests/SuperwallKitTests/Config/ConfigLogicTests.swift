//
//  File.swift
//
//
//  Created by Yusuf Tör on 16/08/2022.
//
// swiftlint:disable all

import Testing

@testable import SuperwallKit

struct ConfigLogicTests {
  // MARK: - Choose Variant
  @Test func chooseVariant_noVariants() {
    do {
      let _ = try ConfigLogic.chooseVariant(from: [])
      Issue.record("Should have produced an error")
    } catch let error as ConfigLogic.TriggerAudienceError {
      #expect(error == ConfigLogic.TriggerAudienceError.noVariantsFound)
    } catch {
      Issue.record("Should have produced a no variant error")
    }
  }

  @Test func chooseVariant_onlyOneVariant_zeroSum() {
    do {
      let options: [VariantOption] = [
        .stub()
          .setting(\.percentage, to: 0)
      ]
      let variant = try ConfigLogic.chooseVariant(from: options)
      #expect(options.first!.toExperimentVariant() == variant)
    } catch {
      Issue.record("Shouldn't fail")
    }
  }

  @Test func chooseVariant_1PercentSum() {
    do {
      let options: [VariantOption] = [
        .stub()
          .setting(\.percentage, to: 1),
        .stub()
          .setting(\.percentage, to: 0),
        .stub()
          .setting(\.percentage, to: 0),
      ]
      let variant = try ConfigLogic.chooseVariant(from: options)
      #expect(options.first!.toExperimentVariant() == variant)
    } catch {
      Issue.record("Shouldn't fail")
    }
  }

  @Test func chooseVariant_manyVariants_zeroSum() {
    do {
      let options: [VariantOption] = [
        .stub()
          .setting(\.percentage, to: 0),
        .stub()
          .setting(\.percentage, to: 0),
      ]
      let variant = try ConfigLogic.chooseVariant(
        from: options,
        randomiser: { range in
          // Force choosing the first variant
          return 0
        }
      )
    } catch {
      Issue.record("Shouldn't fail")
    }
  }

  @Test func chooseVariant_oneActiveVariant_chooseFirst() {
    do {
      let options: [VariantOption] = [
        .stub()
          .setting(\.percentage, to: 100),
        .stub()
          .setting(\.percentage, to: 0),
        .stub()
          .setting(\.percentage, to: 0),
      ]
      let variant = try ConfigLogic.chooseVariant(from: options)
      #expect(options.first!.toExperimentVariant() == variant)
    } catch {
      Issue.record("Shouldn't fail")
    }
  }

  @Test func chooseVariant_99PercentSumVariants_chooseLast() {
    do {
      let options: [VariantOption] = [
        .stub()
          .setting(\.percentage, to: 33),
        .stub()
          .setting(\.percentage, to: 33),
        .stub()
          .setting(\.percentage, to: 33),
      ]
      let variant = try ConfigLogic.chooseVariant(
        from: options,
        randomiser: { range in
          #expect(range == 0..<99)
          return 98
        }
      )
      #expect(options.last!.toExperimentVariant() == variant)
    } catch {
      Issue.record("Shouldn't fail")
    }
  }

  @Test func chooseVariant_99PercentSumVariants_chooseMiddle() {
    do {
      let options: [VariantOption] = [
        .stub()
          .setting(\.percentage, to: 33),
        .stub()
          .setting(\.percentage, to: 33),
        .stub()
          .setting(\.percentage, to: 33),
      ]
      let variant = try ConfigLogic.chooseVariant(
        from: options,
        randomiser: { range in
          #expect(range == 0..<99)
          return 65
        }
      )
      #expect(options[1].toExperimentVariant() == variant)
    } catch {
      Issue.record("Shouldn't fail")
    }
  }

  @Test func chooseVariant_99PercentSumVariants_chooseFirst() {
    do {
      let options: [VariantOption] = [
        .stub()
          .setting(\.percentage, to: 33),
        .stub()
          .setting(\.percentage, to: 33),
        .stub()
          .setting(\.percentage, to: 33),
      ]
      let variant = try ConfigLogic.chooseVariant(
        from: options,
        randomiser: { range in
          #expect(range == 0..<99)
          return 0
        }
      )
      #expect(options.first!.toExperimentVariant() == variant)
    } catch {
      Issue.record("Shouldn't fail")
    }
  }

  @Test func chooseVariant_distribution() throws {
    // MARK: Given
    let variants: [VariantOption] = [
      .stub()
        .setting(\.id, to: "A")
        .setting(\.percentage, to: 85),
      .stub()
        .setting(\.id, to: "B")
        .setting(\.percentage, to: 5),
      .stub()
        .setting(\.id, to: "C")
        .setting(\.percentage, to: 5),
      .stub()
        .setting(\.id, to: "D")
        .setting(\.percentage, to: 5),
    ]

    // Initialize counters for each variant
    var selectionCounts: [String: Int] = ["A": 0, "B": 0, "C": 0, "D": 0]

    // Number of iterations
    let iterations = 100_000

    // MARK: When
    // Run chooseVariant multiple times and count selections
    for _ in 1...iterations {
      let selectedVariant = try ConfigLogic.chooseVariant(from: variants)
      selectionCounts[selectedVariant.id, default: 0] += 1
    }

    // MARK: Then
    // Calculate observed percentages
    let observedPercentages: [String: Double] = selectionCounts.mapValues {
      Double($0) / Double(iterations) * 100
    }

    // Define expected percentages
    let expectedPercentages: [String: Double] = ["A": 85.0, "B": 5.0, "C": 5.0, "D": 5.0]

    // Define acceptable margin of error (e.g., +-1%)
    let marginOfError = 1.0

    // Assert that each observed percentage is within the acceptable range
    for (variantID, expectedPercentage) in expectedPercentages {
      guard let observedPercentage = observedPercentages[variantID] else {
        Issue.record("Variant \(variantID) was not selected at all.")
        continue
      }
      #expect(
        abs(observedPercentage - expectedPercentage) <= marginOfError,
        "Variant \(variantID) selection percentage \(observedPercentage)% is not within \(marginOfError)% of expected \(expectedPercentage)%."
      )
    }

    // Optional: Print the results for debugging purposes
    print("Variant Selection Distribution after \(iterations) iterations:")
    for (variantID, count) in selectionCounts {
      let percentage = observedPercentages[variantID] ?? 0.0
      print("Variant \(variantID): \(count) selections (\(String(format: "%.2f", percentage))%)")
    }
  }

  // MARK: - Helper Method for chooseVariant

  /// Helper method to access the chooseVariant function.
  /// Adjust the access level based on where chooseVariant is defined.
  static func chooseVariant(
    from variants: [VariantOption]
  ) throws -> Experiment.Variant {
    return try ConfigLogic.chooseVariant(from: variants)
  }

  // MARK: - getRulesPerTriggerGroup

  @Test func getRulesPerTriggerGroup_noTriggers() {
    let rules = ConfigLogic.getAudienceFiltersPerCampaign(from: [])
    #expect(rules.isEmpty)
  }

  @Test func getRulesPerTriggerGroup_noRules() {
    let rules = ConfigLogic.getAudienceFiltersPerCampaign(from: [
      .stub()
        .setting(\.audiences, to: [])
    ])
    #expect(rules.isEmpty)
  }

  @Test func getRulesPerTriggerGroup_threeTriggersTwoWithSameGroupId() {
    let trigger1 = Trigger.stub()
      .setting(
        \.audiences,
        to: [
          .stub()
            .setting(\.experiment.groupId, to: "1")
        ])
    let trigger2 = Trigger.stub()
      .setting(
        \.audiences,
        to: [
          .stub()
            .setting(\.experiment.groupId, to: "1")
        ])
    let trigger3 = Trigger.stub()
      .setting(
        \.audiences,
        to: [
          .stub()
            .setting(\.experiment.groupId, to: "2")
        ])
    let rules = ConfigLogic.getAudienceFiltersPerCampaign(from: [
      trigger1, trigger2, trigger3,
    ])
    #expect(rules.count == 2)
    #expect(rules.contains(trigger3.audiences))
    #expect(rules.contains(trigger1.audiences))
  }

  // MARK: - Assign Variants
  @Test func assignVariants_noTriggers() {
    // Given
    let confirmedAssignments = Set([
      Assignment(
        experimentId: "exp1",
        variant: Experiment.Variant(
          id: "1",
          type: .treatment,
          paywallId: "abc"
        ),
        isSentToServer: true
      )
    ])

    // When
    let assignments = ConfigLogic.chooseAssignments(
      fromTriggers: [],
      assignments: confirmedAssignments
    )

    // Then
    #expect(assignments == confirmedAssignments)
  }

  @Test func chooseVariant_1Percent99Percent_choose1Percent() {
    do {
      let options: [VariantOption] = [
        .stub()
          .setting(\.percentage, to: 1),
        .stub()
          .setting(\.percentage, to: 99),
      ]
      let variant = try ConfigLogic.chooseVariant(
        from: options,
        randomiser: { range in
          #expect(range == 0..<100)
          return 0
        }
      )
      #expect(options.first!.toExperimentVariant() == variant)
    } catch {
      Issue.record("Should have produced a no variant error")
    }
  }

  @Test func chooseAssignments_noRules() {
    // Given
    let confirmedAssignments = Set([
      Assignment(
        experimentId: "exp1",
        variant: Experiment.Variant(
          id: "1",
          type: .treatment,
          paywallId: "abc"
        ),
        isSentToServer: true
      )
    ])
    // When
    let variant = ConfigLogic.chooseAssignments(
      fromTriggers: [
        .stub()
          .setting(\.audiences, to: [])
      ],
      assignments: confirmedAssignments
    )

    // Then
    #expect(variant == confirmedAssignments)
  }

  @Test func chooseAssignments_variantAsOfYetUnconfirmed() {
    // Given
    let variantId = "abc"
    let paywallId = "edf"
    let experimentId = "3"
    let experimentGroupId = "13"
    let variantOption: VariantOption = .stub()
      .setting(\.id, to: variantId)
      .setting(\.paywallId, to: paywallId)
      .setting(\.type, to: .treatment)

    // When
    let variant = ConfigLogic.chooseAssignments(
      fromTriggers: [
        .stub()
          .setting(
            \.audiences,
            to: [
              .stub()
                .setting(
                  \.experiment,
                  to: .stub()
                    .setting(\.id, to: experimentId)
                    .setting(\.groupId, to: experimentGroupId)
                    .setting(
                      \.variants,
                      to: [
                        variantOption
                      ])
                )
            ])
      ],
      assignments: []
    )

    // When
    #expect(variant.count == 1)
    #expect(variant.first!.variant == variantOption.toExperimentVariant())
  }

  @Test func chooseAssignments_variantAlreadyConfirmed() {
    // Given
    let variantId = "abc"
    let paywallId = "edf"
    let experimentId = "3"
    let experimentGroupId = "13"
    let variantOption: VariantOption = .stub()
      .setting(\.id, to: variantId)
      .setting(\.paywallId, to: paywallId)
      .setting(\.type, to: .treatment)
    let confirmedAssignments = Set([
      Assignment(
        experimentId: experimentId,
        variant: variantOption.toExperimentVariant(),
        isSentToServer: true
      )
    ])

    // When
    let assignments = ConfigLogic.chooseAssignments(
      fromTriggers: [
        .stub()
          .setting(
            \.audiences,
            to: [
              .stub()
                .setting(
                  \.experiment,
                  to: .stub()
                    .setting(\.id, to: experimentId)
                    .setting(\.groupId, to: experimentGroupId)
                    .setting(
                      \.variants,
                      to: [
                        variantOption
                      ])
                )
            ])
      ],
      assignments: confirmedAssignments
    )

    // Then
    #expect(assignments.count == 1)
    #expect(assignments.first!.variant == variantOption.toExperimentVariant())
  }

  @Test func chooseAssignments_variantAlreadyConfirmed_nowUnavailable() {
    // Given
    let paywallId = "edf"
    let experimentId = "3"
    let experimentGroupId = "13"
    let newVariantOption: VariantOption = .stub()
      .setting(\.id, to: "newVariantId")
      .setting(\.paywallId, to: paywallId)
      .setting(\.type, to: .treatment)
    let oldVariantOption: VariantOption = .stub()
      .setting(\.id, to: "oldVariantId")
      .setting(\.paywallId, to: paywallId)
      .setting(\.type, to: .treatment)
    let confirmedAssignments = Set([
      Assignment(
        experimentId: experimentId,
        variant: oldVariantOption.toExperimentVariant(),
        isSentToServer: true
      )
    ])

    // When
    let assignments = ConfigLogic.chooseAssignments(
      fromTriggers: [
        .stub()
          .setting(
            \.audiences,
            to: [
              .stub()
                .setting(
                  \.experiment,
                  to: .stub()
                    .setting(\.id, to: experimentId)
                    .setting(\.groupId, to: experimentGroupId)
                    .setting(
                      \.variants,
                      to: [
                        newVariantOption
                      ])
                )
            ])
      ],
      assignments: confirmedAssignments
    )

    // Then
    #expect(assignments.count == 1)
    #expect(assignments.first!.variant == newVariantOption.toExperimentVariant())
  }

  @Test func chooseAssignments_variantAlreadyConfirmed_nowNoVariants() {
    // Given
    let paywallId = "edf"
    let experimentId = "3"
    let experimentGroupId = "13"
    let oldVariantOption: VariantOption = .stub()
      .setting(\.id, to: "oldVariantId")
      .setting(\.paywallId, to: paywallId)
      .setting(\.type, to: .treatment)
    let confirmedAssignments = Set([
      Assignment(
        experimentId: experimentId,
        variant: oldVariantOption.toExperimentVariant(),
        isSentToServer: true
      )
    ])

    // When
    let assignments = ConfigLogic.chooseAssignments(
      fromTriggers: [
        .stub()
          .setting(
            \.audiences,
            to: [
              .stub()
                .setting(
                  \.experiment,
                  to: .stub()
                    .setting(\.id, to: experimentId)
                    .setting(\.groupId, to: experimentGroupId)
                    .setting(\.variants, to: [])
                )
            ])
      ],
      assignments: confirmedAssignments
    )

    // Then
    #expect(assignments.isEmpty)
  }

  // MARK: - transferAssignmentsFromServerToDisk

  @Test func transferAssignmentsFromServerToDisk_noAssignments() {
    let variant: Experiment.Variant = .init(id: "def", type: .treatment, paywallId: "ghi")
    let localAssignments = Set([
      Assignment(experimentId: "abc", variant: variant, isSentToServer: false)
    ])
    let result = ConfigLogic.transferAssignments(
      fromServer: [],
      toDisk: localAssignments,
      triggers: [.stub()]
    )
    #expect(result == localAssignments)
  }

  @Test func transferAssignmentsFromServerToDisk_overwriteConfirmedAssignment() {
    let experimentId = "abc"
    let variantId = "def"

    let serverAssignments: [PostbackAssignment] = [
      PostbackAssignment(
        experimentId: experimentId,
        variantId: variantId
      )
    ]
    let oldVariantOption: VariantOption = .stub()
    let variantOption: VariantOption = .stub()
      .setting(\.id, to: variantId)
    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experimentId)
                  .setting(\.variants, to: [variantOption])
              )
          ])
    ]
    let unconfirmedVariant = Experiment.Variant(id: "mno", type: .treatment, paywallId: "pqr")
    let localAssignments = Set([
      Assignment(
        experimentId: experimentId,
        variant: oldVariantOption.toExperimentVariant(),
        isSentToServer: true
      ),
      Assignment(
        experimentId: "jkl",
        variant: unconfirmedVariant,
        isSentToServer: false
      )
    ])

    let assignments = ConfigLogic.transferAssignments(
      fromServer: serverAssignments,
      toDisk: localAssignments,
      triggers: triggers
    )

    #expect(assignments.count == 2, "Should be overriding the assignment by experiment ID, check the equality func")
    #expect(assignments.first(where: { $0.experimentId == experimentId })!.variant == variantOption.toExperimentVariant())
    #expect(assignments.first(where: { $0.experimentId == "jkl" })!.variant == unconfirmedVariant)
  }

  @Test func transferAssignmentsFromServerToDisk_multipleAssignments() {
    let experimentId1 = "abc"
    let variantId1 = "def"

    let experimentId2 = "ghi"
    let variantId2 = "klm"

    let assignments: [PostbackAssignment] = [
      PostbackAssignment(
        experimentId: experimentId1,
        variantId: variantId1
      ),
      PostbackAssignment(
        experimentId: experimentId2,
        variantId: variantId2
      ),
    ]
    let unusedVariantOption1: VariantOption = .stub()
      .setting(\.id, to: "unusedOption1")
    let variantOption1: VariantOption = .stub()
      .setting(\.id, to: variantId1)
    let variantOption2: VariantOption = .stub()
      .setting(\.id, to: variantId2)
    let unusedVariantOption2: VariantOption = .stub()
      .setting(\.id, to: "unusedOption2")

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experimentId1)
                  .setting(\.variants, to: [variantOption1, unusedVariantOption1])
              ),
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experimentId2)
                  .setting(\.variants, to: [variantOption2, unusedVariantOption2])
              ),
          ])
    ]

    let unconfirmedVariant = Experiment.Variant(id: "mno", type: .treatment, paywallId: "pqr")
    let localAssignments = Set([
      Assignment(
        experimentId: "jkl",
        variant: unconfirmedVariant,
        isSentToServer: false
      )
    ])

    let result = ConfigLogic.transferAssignments(
      fromServer: assignments,
      toDisk: localAssignments,
      triggers: triggers
    )
    #expect(result.count == 3)
    #expect(result.first(where: { $0.experimentId == experimentId1 })?.variant == variantOption1.toExperimentVariant())
    #expect(result.first(where: { $0.experimentId == experimentId2 })?.variant == variantOption2.toExperimentVariant())
    #expect(result.first(where: { $0.experimentId == "jkl" })?.variant == unconfirmedVariant)
  }

  @Test func transferAssignments_noMatchingTrigger() {
    let variant = Experiment.Variant(id: "v1", type: .treatment, paywallId: "p1")
    let local = Set([Assignment(experimentId: "exp1", variant: variant, isSentToServer: false)])

    let serverAssignment = PostbackAssignment(experimentId: "nonexistent", variantId: "v1")
    let triggers: Set<Trigger> = [.stub()] // Does not include experimentId "nonexistent"

    let result = ConfigLogic.transferAssignments(
      fromServer: [serverAssignment],
      toDisk: local,
      triggers: triggers
    )

    #expect(result == local)
  }

  /// Server assignment with no matching trigger is ignored
  @Test func transferAssignments_noMatchingVariant() {
    let trigger = Trigger.stub()
      .setting(\.audiences, to: [
        .stub()
          .setting(
            \.experiment,
            to: .stub()
              .setting(\.id, to: "exp1")
              .setting(\.variants, to: [VariantOption.stub().setting(\.id, to: "v2")])
          )]
      )
    let local = Set<Assignment>()
    let serverAssignment = PostbackAssignment(experimentId: "exp1", variantId: "v1")

    let result = ConfigLogic.transferAssignments(
      fromServer: [serverAssignment],
      toDisk: local,
      triggers: [trigger]
    )

    #expect(result == local)
  }

  // MARK: - getStaticPaywall

  @Test func getStaticPaywall_noPaywallId() {
    let response = ConfigLogic.getStaticPaywall(
      withId: nil,
      config: .stub(),
      deviceLocale: "en_GB"
    )
    #expect(response == nil)
  }

  @Test func getStaticPaywall_noConfig() {
    let response = ConfigLogic.getStaticPaywall(
      withId: "abc",
      config: nil,
      deviceLocale: "en_GB"
    )
    #expect(response == nil)
  }

  @Test func getStaticPaywall_deviceLocaleSpecifiedInConfig() {
    let locale = "en_GB"
    let dependencyContainer = DependencyContainer()
    let response = ConfigLogic.getStaticPaywall(
      withId: "abc",
      config: .stub()
        .setting(\.locales, to: [locale]),
      deviceLocale: locale
    )
    #expect(response == nil)
  }

  @Test func getStaticPaywall_shortLocaleContainsEn() {
    let paywallId = "abc"
    let locale = "en_GB"
    let config: Config = .stub()
      .setting(\.locales, to: ["de_DE"])
      .setting(
        \.paywalls,
        to: [
          .stub(),
          .stub()
            .setting(\.identifier, to: paywallId),
        ])

    let response = ConfigLogic.getStaticPaywall(
      withId: paywallId,
      config: config,
      deviceLocale: locale
    )

    #expect(response == config.paywalls[1])
  }

  @Test func getStaticPaywall_shortLocaleNotContainedInConfig() {
    let paywallId = "abc"
    let locale = "de_DE"
    let config: Config = .stub()
      .setting(\.locales, to: [])
      .setting(
        \.paywalls,
        to: [
          .stub(),
          .stub()
            .setting(\.identifier, to: paywallId),
        ])

    let response = ConfigLogic.getStaticPaywall(
      withId: paywallId,
      config: config,
      deviceLocale: locale
    )

    #expect(response == config.paywalls[1])
  }

  @Test func getStaticPaywallResponse_shortLocaleContainedInConfig() {
    let paywallId = "abc"
    let locale = "de_DE"
    let config: Config = .stub()
      .setting(\.locales, to: ["de"])
      .setting(
        \.paywalls,
        to: [
          .stub(),
          .stub()
            .setting(\.identifier, to: paywallId),
        ])

    let response = ConfigLogic.getStaticPaywall(
      withId: paywallId,
      config: config,
      deviceLocale: locale
    )

    #expect(response == nil)
  }

  @Test func getStaticPaywall_scriptLocaleLanguageContainedInConfig() {
    let paywallId = "abc"
    let config: Config = .stub()
      .setting(\.locales, to: ["sr"])
      .setting(
        \.paywalls,
        to: [
          .stub(),
          .stub()
            .setting(\.identifier, to: paywallId),
        ])

    let response = ConfigLogic.getStaticPaywall(
      withId: paywallId,
      config: config,
      deviceLocale: "sr-Latn_RS"
    )

    #expect(response == nil)
  }

  @Test func getStaticPaywall_scriptLocaleLanguageNotContainedInConfig() {
    let paywallId = "abc"
    let config: Config = .stub()
      .setting(\.locales, to: ["de"])
      .setting(
        \.paywalls,
        to: [
          .stub(),
          .stub()
            .setting(\.identifier, to: paywallId),
        ])

    let response = ConfigLogic.getStaticPaywall(
      withId: paywallId,
      config: config,
      deviceLocale: "sr-Latn_RS"
    )

    #expect(response == config.paywalls[1])
  }

  // MARK: - getAllActiveTreatmentPaywallIds
  @Test func getAllActiveTreatmentPaywallIds_onlyConfirmedAssignments_treatment_alwaysPreload() async
  {
    let paywallId1 = "abc"
    let experiment1 = "def"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
              .setting(\.preload, to: .init(behavior: .always))
          ])
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: paywallId1, type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      )
    ])

    let evaluator = ExpressionEvaluatorMock(outcome: .match(audience: .stub()))

    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: evaluator
    )
    #expect(ids == [paywallId1])
  }

  @Test func getAllActiveTreatmentPaywallIds_onlyConfirmedAssignments_treatment_neverPreload() async
  {
    let paywallId1 = "abc"
    let experiment1 = "def"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
              .setting(\.preload, to: .init(behavior: .never))
          ])
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: paywallId1, type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      )
    ])

    let evaluator = ExpressionEvaluatorMock(outcome: .match(audience: .stub()))

    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: evaluator
    )
    #expect(ids.isEmpty)
  }

  @Test func
    getAllActiveTreatmentPaywallIds_onlyConfirmedAssignments_treatment_ifTrue_evaluatesFalse()
    async
  {
    let paywallId1 = "abc"
    let experiment1 = "def"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
              .setting(\.preload, to: .init(behavior: .ifTrue))
          ])
    ]

    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: paywallId1, type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      )
    ])

    let evaluator = ExpressionEvaluatorMock(outcome: .noMatch(.stub()))

    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: evaluator
    )
    #expect(ids.isEmpty)
  }

  @Test func
    getAllActiveTreatmentPaywallIds_onlyConfirmedAssignments_treatment_ifTrue_evaluatesTrue()
    async
  {
    let paywallId1 = "abc"
    let experiment1 = "def"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
              .setting(\.preload, to: .init(behavior: .ifTrue))
          ])
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: paywallId1, type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      )
    ])

    let evaluator = ExpressionEvaluatorMock(outcome: .match(.stub()))

    
    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: evaluator
    )
    #expect(ids == [paywallId1])
  }

  @Test func
    getAllActiveTreatmentPaywallIds_onlyConfirmedAssignments_treatment_multipleTriggerSameGroupId()
    async
  {
    let paywallId1 = "abc"
    let experiment1 = "def"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
          ]),
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
          ]),
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: paywallId1, type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      )
    ])

    let evaluator = ExpressionEvaluatorMock(outcome: .match(audience: .stub()))

    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: evaluator
    )
    #expect(ids == [paywallId1])
  }

  @Test func getAllActiveTreatmentPaywallIds_onlyConfirmedAssignments_holdout() async {
    let experiment1 = "def"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
          ])
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: "variantId1", type: .holdout, paywallId: nil),
        isSentToServer: true
      )
    ])
    let evaluator = ExpressionEvaluatorMock(outcome: .match(audience: .stub()))

    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: evaluator
    )
    #expect(ids.isEmpty)
  }

  @Test func getAllActiveTreatmentPaywallIds_onlyConfirmedAssignments_filterOldOnes() async {
    let paywallId1 = "abc"
    let experiment1 = "def"
    let paywallId2 = "efg"
    let experiment2 = "ghi"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
          ])
    ]

    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: "variantId1", type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      ),
      Assignment(
        experimentId: experiment2,
        variant: .init(id: "variantId2", type: .treatment, paywallId: paywallId2),
        isSentToServer: true
      )
    ])

    let evaluator = ExpressionEvaluatorMock(outcome: .match(audience: .stub()))

    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: evaluator
    )
    #expect(ids == [paywallId1])
  }

  @Test func getAllActiveTreatmentPaywallIds_confirmedAndUnconfirmedAssignments_filterOldOnes() async
  {
    let paywallId1 = "abc"
    let experiment1 = "def"
    let paywallId2 = "efg"
    let experiment2 = "ghi"
    let paywallId3 = "jik"
    let experiment3 = "klo"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.groupId, to: "a")
                  .setting(\.id, to: experiment1)
              )
          ]),
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.groupId, to: "b")
                  .setting(\.id, to: experiment3)
              )
          ]),
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: "variantId1", type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      ),
      Assignment(
        experimentId: experiment2,
        variant: .init(id: "variantId2", type: .treatment, paywallId: paywallId2),
        isSentToServer: true
      ),
      Assignment(
        experimentId: experiment3,
        variant: .init(id: "variantId3", type: .treatment, paywallId: paywallId3),
        isSentToServer: false
      )
    ])

    let evaluator = ExpressionEvaluatorMock(outcome: .match(audience: .stub()))

    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: evaluator
    )
    #expect(ids == [paywallId1, paywallId3])
  }

  // MARK: - getActiveTreatmentPaywallIds
  @Test func test_getActiveTreatmentPaywallIds() async {
    let paywallId1 = "abc"
    let experiment1 = "def"
    let experiment2 = "sdf"
    let paywallId2 = "wer"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
          ])
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: "variantId1", type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      ),
      Assignment(
        experimentId: experiment2,
        variant: .init(id: "variantId2", type: .treatment, paywallId: paywallId2),
        isSentToServer: true
      )
    ])
    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: ExpressionEvaluatorMock(outcome: .match(.stub()))
    )
    #expect(ids == [paywallId1])
  }

  @Test func test_getActiveTreatmentPaywallIds_holdout() async {
    let paywallId1 = "abc"
    let experiment1 = "def"
    let experiment2 = "sdf"
    let paywallId2 = "wer"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
          ])
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: "variantId1", type: .holdout, paywallId: paywallId1),
        isSentToServer: true
      ),
      Assignment(
        experimentId: experiment2,
        variant: .init(id: "variantId2", type: .treatment, paywallId: paywallId2),
        isSentToServer: true
      )
    ])
    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: ExpressionEvaluatorMock(outcome: .match(.stub()))
    )
    #expect(ids.isEmpty)
  }

  @Test func test_getActiveTreatmentPaywallIds_confirmedAndUnconfirmedAssignments() async {
    let paywallId1 = "abc"
    let experiment1 = "def"
    let experiment2 = "sdf"
    let paywallId2 = "wer"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.id, to: experiment1)
              )
          ])
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: "variantId1", type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      ),
      Assignment(
        experimentId: experiment2,
        variant: .init(id: "variantId2", type: .treatment, paywallId: paywallId2),
        isSentToServer: false
      )
    ])
    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: ExpressionEvaluatorMock(outcome: .match(.stub()))
    )
    #expect(ids == [paywallId1])
  }

  @Test func test_getActiveTreatmentPaywallIds_confirmedAndUnconfirmedAssignments_removeDuplicateRules() async {
    let paywallId1 = "abc"
    let experiment1 = "def"
    let experiment2 = "sdf"
    let paywallId2 = "wer"

    let triggers: Set<Trigger> = [
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.groupId, to: "abc")
                  .setting(\.id, to: experiment1)
              )
          ]),
      .stub()
        .setting(
          \.audiences,
          to: [
            .stub()
              .setting(
                \.experiment,
                to: .stub()
                  .setting(\.groupId, to: "abc")
                  .setting(\.id, to: experiment1)
              )
          ]),
    ]
    let assignments = Set([
      Assignment(
        experimentId: experiment1,
        variant: .init(id: "variantId1", type: .treatment, paywallId: paywallId1),
        isSentToServer: true
      ),
      Assignment(
        experimentId: experiment2,
        variant: .init(id: "variantId2", type: .treatment, paywallId: paywallId2),
        isSentToServer: true
      )
    ])
    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: ExpressionEvaluatorMock(outcome: .match(.stub()))
    )
    #expect(ids == [paywallId1])
  }

  @Test func getTriggerDictionary() {
    let firstTrigger: Trigger = .stub()
      .setting(\.placementName, to: "abc")

    let secondTrigger: Trigger = .stub()
      .setting(\.placementName, to: "def")

    let triggers: Set<Trigger> = [
      firstTrigger, secondTrigger,
    ]
    let dictionary = ConfigLogic.getTriggersByPlacementName(from: triggers)
    #expect(dictionary["abc"] == firstTrigger)
    #expect(dictionary["def"] == secondTrigger)
  }
  // MARK: - Filter Triggers

  @Test func filterTriggers_noTriggers() {
    let disabled = PreloadingDisabled(
      all: true,
      triggers: ["app_open"]
    )
    let triggers = ConfigLogic.filterTriggers(
      [],
      removing: disabled
    )
    #expect(triggers.isEmpty)
  }

  @Test func filterTriggers_disableAll() {
    let disabled = PreloadingDisabled(
      all: true,
      triggers: []
    )
    let triggers: Set<Trigger> = [
      Trigger(placementName: "app_open", audiences: []),
      Trigger(placementName: "campaign_trigger", audiences: [.stub()]),
    ]
    let filteredTriggers = ConfigLogic.filterTriggers(
      triggers,
      removing: disabled
    )
    #expect(filteredTriggers.isEmpty)
  }

  @Test func filterTriggers_disableSome() {
    let disabled = PreloadingDisabled(
      all: false,
      triggers: ["app_open"]
    )
    let triggers: Set<Trigger> = [
      Trigger(placementName: "app_open", audiences: []),
      Trigger(placementName: "campaign_trigger", audiences: [.stub()]),
    ]
    let filteredTriggers = ConfigLogic.filterTriggers(
      triggers,
      removing: disabled
    )
    #expect(filteredTriggers.count == 1)
    #expect(filteredTriggers.first!.placementName == "campaign_trigger")
  }

  @Test func filterTriggers_disableNone() {
    let disabled = PreloadingDisabled(
      all: false,
      triggers: []
    )
    let triggers: Set<Trigger> = [
      Trigger(placementName: "app_open", audiences: []),
      Trigger(placementName: "campaign_trigger", audiences: [.stub()]),
    ]
    let filteredTriggers = ConfigLogic.filterTriggers(
      triggers,
      removing: disabled
    )
    #expect(filteredTriggers.count == 2)
  }

  // MARK: - getRemovedOrChangedPaywalls

  @Test func getRemovedOrChangedPaywallIds_allPaywallsRemoved() {
    let paywall = Paywall.stub()
    let oldConfig = Config.stub()
      .setting(\.paywalls, to: [paywall])
    let newConfig = Config.stub()
      .setting(\.paywalls, to: [])

    let result = ConfigLogic.getRemovedOrChangedPaywallIds(
      oldConfig: oldConfig,
      newConfig: newConfig
    )

    #expect(result == Set([paywall.identifier]))
  }

  @Test func getRemovedOrChangedPaywallIds_noPaywallsRemoved() {
    let oldConfig = Config.stub()
    let newConfig = Config.stub()

    let result = ConfigLogic.getRemovedOrChangedPaywallIds(
      oldConfig: oldConfig,
      newConfig: newConfig
    )

    #expect(result.isEmpty)
  }

  @Test func getRemovedOrChangedPaywallIds_cacheKeyChanged() {
    let oldPaywall = Paywall.stub()
    let newPaywall = Paywall.stub()
      .setting(\.cacheKey, to: "444")

    let oldConfig = Config.stub()
      .setting(\.paywalls, to: [oldPaywall])
    let newConfig = Config.stub()
      .setting(\.paywalls, to: [newPaywall])

    let result = ConfigLogic.getRemovedOrChangedPaywallIds(
      oldConfig: oldConfig,
      newConfig: newConfig
    )

    #expect(result == Set([oldPaywall.identifier]))
  }

  @Test func getRemovedOrChangedPaywallIds_cacheKeyChanged_andOneRemoved() {
    let removedPaywall = Paywall.stub()
      .setting(\.identifier, to: "3368")
    let oldPaywall = Paywall.stub()
    let newPaywall = Paywall.stub()
      .setting(\.cacheKey, to: "444")

    let oldConfig = Config.stub()
      .setting(\.paywalls, to: [removedPaywall, oldPaywall])
    let newConfig = Config.stub()
      .setting(\.paywalls, to: [newPaywall])

    let result = ConfigLogic.getRemovedOrChangedPaywallIds(
      oldConfig: oldConfig,
      newConfig: newConfig
    )

    #expect(result == Set([oldPaywall.identifier, removedPaywall.identifier]))
  }

  // MARK: - extractEntitlements

  @Test func extractEntitlements_noEntitlements() {
    let productId = "123"
    let entitlement = Entitlement.stub()
    let config = Config(
      buildId: "poWduJZYQbCA8QbWLrjJC",
      triggers: [.stub()],
      paywalls: [.stub()],
      logLevel: 0,
      locales: [],
      appSessionTimeout: 3_600_000,
      featureFlags: .stub(),
      preloadingDisabled: .stub(),
      attribution: .init(appleSearchAds: .init(enabled: true)),
      products: [
        .init(
          name: "test",
          type: .appStore(.init(id: productId)),
          id: productId,
          entitlements: [entitlement]
        )
      ]
    )
    let entitlements = ConfigLogic.extractEntitlements(from: config)

    #expect(entitlements[productId] == [entitlement])
  }

  // MARK: - Invalid or repeated config values

  @Test func chooseVariant_negativeSum_choosesTheVariantWithAPositivePercentage() throws {
    let variants: [VariantOption] = [
      .stub().setting(\.percentage, to: -10).setting(\.id, to: "a"),
      .stub().setting(\.percentage, to: 5).setting(\.id, to: "b")
    ]
    let first = try ConfigLogic.chooseVariant(from: variants, randomiser: { $0.lowerBound })
    #expect(first.id == "b")
    let last = try ConfigLogic.chooseVariant(from: variants, randomiser: { $0.upperBound - 1 })
    #expect(last.id == "b")
  }

  @Test func chooseVariant_negativePercentage_countsAsZero() throws {
    let variants: [VariantOption] = [
      .stub().setting(\.percentage, to: 10).setting(\.id, to: "a"),
      .stub().setting(\.percentage, to: -10).setting(\.id, to: "b"),
      .stub().setting(\.percentage, to: 5).setting(\.id, to: "c")
    ]
    var ranges: [Range<Int>] = []
    let first = try ConfigLogic.chooseVariant(from: variants, randomiser: { range in
      ranges.append(range)
      return range.lowerBound
    })
    let last = try ConfigLogic.chooseVariant(from: variants, randomiser: { range in
      ranges.append(range)
      return range.upperBound - 1
    })

    #expect(ranges == [0..<15, 0..<15])
    #expect(first.id == "a")
    #expect(last.id == "c")
  }

  @Test func chooseVariant_allPercentagesZeroOrNegative_choosesARandomVariant() throws {
    let variants: [VariantOption] = [
      .stub().setting(\.percentage, to: -10).setting(\.id, to: "a"),
      .stub().setting(\.percentage, to: 0).setting(\.id, to: "b")
    ]
    var ranges: [Range<Int>] = []
    let variant = try ConfigLogic.chooseVariant(from: variants, randomiser: { range in
      ranges.append(range)
      return 1
    })

    #expect(ranges == [0..<2])
    #expect(variant.id == "b")
  }

  @Test func getRemovedOrChangedPaywallIds_duplicateIdentifiersWithDifferentCacheKeys_countAsChanged() {
    // The cached paywall may have come from either old entry, so it's reloaded.
    let oldConfig = Config.stub()
      .setting(\.paywalls, to: [
        Paywall.stub().setting(\.cacheKey, to: "1"),
        Paywall.stub().setting(\.cacheKey, to: "2")
      ])
    let newConfig = Config.stub()
      .setting(\.paywalls, to: [Paywall.stub().setting(\.cacheKey, to: "2")])

    let result = ConfigLogic.getRemovedOrChangedPaywallIds(
      oldConfig: oldConfig,
      newConfig: newConfig
    )

    #expect(result == [Paywall.stub().identifier])
  }

  @Test func getRemovedOrChangedPaywallIds_duplicateIdentifiersWithTheSameCacheKey_areUnchanged() {
    let oldConfig = Config.stub()
      .setting(\.paywalls, to: [
        Paywall.stub().setting(\.cacheKey, to: "2"),
        Paywall.stub().setting(\.cacheKey, to: "2")
      ])
    let newConfig = Config.stub()
      .setting(\.paywalls, to: [Paywall.stub().setting(\.cacheKey, to: "2")])

    let result = ConfigLogic.getRemovedOrChangedPaywallIds(
      oldConfig: oldConfig,
      newConfig: newConfig
    )

    #expect(result.isEmpty)
  }

  private struct MatchingEvaluator: ExpressionEvaluating {
    let matchingExperimentIds: Set<String>

    func evaluateExpression(
      fromAudienceFilter rule: TriggerRule,
      placementData: PlacementData?
    ) async -> TriggerAudienceOutcome {
      if matchingExperimentIds.contains(rule.experiment.id) {
        return .match(audience: rule)
      }
      return .noMatch(.stub())
    }
  }

  @Test func getActiveTreatmentPaywallIds_onlyFirstMatchingIfTrueAudiencePerCampaign() async {
    // [IF_TRUE ✓, IF_TRUE ✓, IF_TRUE ✗, ALWAYS, IF_TRUE ✓, NEVER] preloads the first IF_TRUE and the ALWAYS.
    let behaviors: [(String, TriggerRule.TriggerPreload.TriggerPreloadBehavior)] = [
      ("ift1", .ifTrue), ("ift2", .ifTrue), ("ift3", .ifTrue),
      ("always", .always), ("ift5", .ifTrue), ("never", .never)
    ]
    let audiences: [TriggerRule] = behaviors.map { id, behavior in
      .stub()
        .setting(\.experiment, to: .stub().setting(\.id, to: id).setting(\.groupId, to: "g"))
        .setting(\.preload, to: .init(behavior: behavior))
    }
    let triggers: Set<Trigger> = [.stub().setting(\.audiences, to: audiences)]
    let assignments = Set(behaviors.map { id, _ in
      Assignment(
        experimentId: id,
        variant: .init(id: "v_\(id)", type: .treatment, paywallId: "pw_\(id)"),
        isSentToServer: true
      )
    })

    let ids = await ConfigLogic.getActiveTreatmentPaywallIds(
      fromTriggers: triggers,
      assignments: assignments,
      expressionEvaluator: MatchingEvaluator(matchingExperimentIds: ["ift1", "ift2", "ift5"])
    )

    #expect(ids == ["pw_ift1", "pw_always"])
  }

  @Test func extractEntitlements_unionsDuplicateProductIds() {
    let pro = Entitlement(id: "pro")
    let plus = Entitlement(id: "plus")
    let config = Config.stub()
      .setting(\.products, to: [
        .init(name: nil, type: .appStore(.init(id: "com.app.annual")), id: "com.app.annual", entitlements: [pro]),
        .init(name: nil, type: .appStore(.init(id: "com.app.annual")), id: "com.app.annual", entitlements: [plus])
      ])

    #expect(ConfigLogic.extractEntitlements(from: config)["com.app.annual"] == [pro, plus])
  }

  // MARK: - getAssignedPaywallIds

  private func trigger(_ placementName: String, experimentIds: [String]) -> Trigger {
    return Trigger.stub()
      .setting(\.placementName, to: placementName)
      .setting(
        \.audiences,
        to: experimentIds.map { id in
          TriggerRule.stub()
            .setting(\.experiment, to: .stub().setting(\.id, to: id))
        }
      )
  }

  private func assignment(
    _ experimentId: String,
    type: Experiment.Variant.VariantType = .treatment,
    paywallId: String?
  ) -> Assignment {
    return Assignment(
      experimentId: experimentId,
      variant: .init(id: "v_\(experimentId)", type: type, paywallId: paywallId),
      isSentToServer: true
    )
  }

  @Test func getAssignedPaywallIds_everyAudienceOfTheTriggers() {
    let triggers: Set<Trigger> = [
      trigger("car", experimentIds: ["car1", "car2"]),
      trigger("cdl", experimentIds: ["cdl1"])
    ]
    let assignments: Set<Assignment> = [
      assignment("car1", paywallId: "pw_car1"),
      assignment("car2", paywallId: "pw_car2"),
      assignment("cdl1", paywallId: "pw_cdl1")
    ]

    let ids = ConfigLogic.getAssignedPaywallIds(fromTriggers: triggers, assignments: assignments)

    #expect(ids == ["pw_car1", "pw_car2", "pw_cdl1"])
  }

  @Test func getAssignedPaywallIds_leavesOutOtherTriggersAssignments() {
    let triggers: Set<Trigger> = [trigger("car", experimentIds: ["car1"])]
    let assignments: Set<Assignment> = [
      assignment("car1", paywallId: "pw_car1"),
      assignment("moto1", paywallId: "pw_moto1")
    ]

    let ids = ConfigLogic.getAssignedPaywallIds(fromTriggers: triggers, assignments: assignments)

    #expect(ids == ["pw_car1"])
  }

  @Test func getAssignedPaywallIds_leavesOutHoldouts() {
    let triggers: Set<Trigger> = [trigger("car", experimentIds: ["car1", "car2"])]
    let assignments: Set<Assignment> = [
      assignment("car1", type: .holdout, paywallId: nil),
      assignment("car2", paywallId: "pw_car2")
    ]

    let ids = ConfigLogic.getAssignedPaywallIds(fromTriggers: triggers, assignments: assignments)

    #expect(ids == ["pw_car2"])
  }

  @Test func getAssignedPaywallIds_countsAnAudienceThatIsNeverPreloaded() {
    let neverPreloaded = Trigger.stub()
      .setting(\.placementName, to: "car")
      .setting(
        \.audiences,
        to: [
          TriggerRule.stub()
            .setting(\.experiment, to: .stub().setting(\.id, to: "car1"))
            .setting(\.preload, to: .init(behavior: .never))
        ]
      )

    let ids = ConfigLogic.getAssignedPaywallIds(
      fromTriggers: [neverPreloaded],
      assignments: [assignment("car1", paywallId: "pw_car1")]
    )

    #expect(ids == ["pw_car1"])
  }

  @Test func getAssignedPaywallIds_noTriggers() {
    let ids = ConfigLogic.getAssignedPaywallIds(
      fromTriggers: [],
      assignments: [assignment("car1", paywallId: "pw_car1")]
    )

    #expect(ids.isEmpty)
  }
}
