import XCTest
import UIKit
@testable import Roastie

final class ActivityMapTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    func testGoalInsightsIncludeEveryVerticalRegardlessOfMapGroup() {
        let days: [[ActivityMapGoal: Double]] = [
            [.sleep: 0.96, .water: 1, .food: 0.92, .steps: 0.85, .exercise: 0.8],
            [.sleep: 1, .steps: 0.92],
        ]
        let insights = ActivityMap.insights(for: days)
        XCTAssertEqual(insights.map(\.goal), ActivityMapGoal.allCases)
        XCTAssertEqual(insights.first { $0.goal == .water }?.recorded, 1)
        XCTAssertEqual(insights.first { $0.goal == .steps }?.nearGoal, 1)
        XCTAssertNil(ActivityMap.insights(for: [[.sleep: 1]]).first { $0.goal == .food }?.average)
    }

    func testDeepDiveTrendComparesCompletedDaysWithoutFillingGaps() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: date)
        let days = [0, 1, 3, 7, 8, 10, 14, 15].map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            return AdvancedAnalysis.Day(date: day, goals: [.water: offset < 8 ? 0.9 : 0.7], wearable: nil)
        }
        let water = ActivityMapGoalTrend(goal: .water, days: days, period: 7, now: today)
        XCTAssertEqual(water.samples.count, 3)
        XCTAssertEqual(water.previousCount, 3)
        XCTAssertEqual(water.differenceInPoints, 20)
        XCTAssertNil(ActivityMapGoalTrend(goal: .food, days: days, period: 7, now: today).average)
        let sparse = ActivityMapGoalTrend(goal: .water, days: Array(days.dropLast(3)), period: 7, now: today)
        XCTAssertNil(sparse.differenceInPoints)
    }

    @MainActor
    func testFoodIdeasUseMealHistoryWithOrWithoutOptionalLocalContext() {
        let now = Date()
        let log = DailyLog(dayKey: now.dayKey, date: now.startOfDay, waterGoalBottles: 4)
        log.foodEntries = [
            FoodEntry(text: "Rice and dal", timestamp: now, verdict: .healthy),
        ]
        log.surroundingsFoodIdeas = ["Chickpea wrap"]
        let analysis = AdvancedAnalysis(days: [], associations: [], changes: [])
        var settings = AppSettings()
        settings.dailyScoreProfile = .foodFocus
        let localWeather = SurroundingsWeather(temperatureC: 30, apparentTemperatureC: 31, humidityPercent: 55,
                                               weatherCode: 0, observedAt: now, region: .southAsia)
        let base = FoodIdea.context(logs: [log], settings: settings, analysis: analysis, weather: nil, now: now).prompt
        XCTAssertTrue(base.contains(settings.dailyScoreProfile.label))
        XCTAssertTrue(base.contains("Rice and dal"))
        XCTAssertTrue(base.contains("Chickpea wrap"))
        XCTAssertTrue(base.contains("Today so far: 1 recorded entries"))
        XCTAssertTrue(base.contains("Last seven completed days: no recorded food."))
        XCTAssertTrue(base.contains("no entries with sugar or caffeine tags"))
        XCTAssertFalse(base.contains("Optional local examples"))
        let localized = FoodIdea.context(logs: [log], settings: settings, analysis: analysis, weather: localWeather, now: now).prompt
        XCTAssertTrue(localized.hasPrefix(base))
        XCTAssertTrue(localized.contains("Optional local examples"))
    }

    @MainActor
    func testAdvancedModelSettingsDistinguishExplicitSelectionFromDefault() {
        let all: [BrainDumpModelProvider] = [.apple, .gemma, .medGemma]
        XCTAssertEqual(AdvancedPreferences.resolveProvider("", default: .gemma, available: all), .gemma)
        XCTAssertEqual(AdvancedPreferences.resolveProvider("gemma", default: .apple, available: all), .gemma)
        XCTAssertEqual(AdvancedPreferences.resolveProvider("medGemma", default: .apple, available: all), .medGemma)
        XCTAssertNil(AdvancedPreferences.resolveProvider("medGemma", default: .gemma, available: [.gemma]))
        XCTAssertNil(AdvancedPreferences.resolveProvider("", default: .apple, available: [.gemma]))
    }

    @MainActor
    func testFoodIdeasCacheTracksTheSelectedProvider() throws {
        let result = FoodIdeasSession.Result(day: "today", usesLocation: false, ideas: [], provider: .medGemma)
        let stored = try JSONDecoder().decode(FoodIdeasSession.Result.self, from: JSONEncoder().encode(result))
        XCTAssertTrue(stored.matches(day: "today", usesLocation: false, provider: .medGemma))
        XCTAssertFalse(stored.matches(day: "today", usesLocation: false, provider: .gemma))
        let legacy = try JSONDecoder().decode(FoodIdeasSession.Result.self, from: Data(
            #"{"day":"today","usesLocation":false,"ideas":[]}"#.utf8
        ))
        XCTAssertFalse(legacy.matches(day: "today", usesLocation: false, provider: .apple))
    }

    func testChecklistConstraintAllowsOnlySuppliedAliases() throws {
        let rule = try XCTUnwrap(AdvancedModel.checklistPattern(["A1", "A10"]))
        let regex = try Regex(rule)
        XCTAssertNotNil(#"["A10", "A1"]"#.wholeMatch(of: regex))
        XCTAssertNotNil(#"["A1"]"#.wholeMatch(of: regex))
        XCTAssertNil(#"["A2"]"#.wholeMatch(of: regex))
        XCTAssertNil(#"["A1", "A10", "A1"]"#.wholeMatch(of: regex))
        XCTAssertNil(#"[] "#.wholeMatch(of: regex))
        XCTAssertNil(AdvancedModel.checklistPattern(["User text"]))
        XCTAssertNil(AdvancedModel.checklistPattern([]))
    }

    func testRankingsRecoverStructuredIDsWithoutAcceptingIncidentalMentions() {
        let allowed = ["A1", "A2"]
        XCTAssertEqual(AdvancedModel.decodeRanking(#"Options [A1] then ["A2"]"#, allowed: allowed), ["A2"])
        XCTAssertEqual(AdvancedModel.decodeRanking("- **A2**\n- A1", allowed: allowed), ["A2", "A1"])
        XCTAssertEqual(AdvancedModel.decodeRanking(#""A2", "A1""#, allowed: allowed), ["A2", "A1"])
        XCTAssertEqual(AdvancedModel.decodeRanking(#"["A2","A"#, allowed: allowed), ["A2"])
        XCTAssertEqual(AdvancedModel.decodeRanking(#"[unrelated prose, "A2""#, allowed: allowed), [])
        XCTAssertEqual(AdvancedModel.decodeRanking("I considered A1 and A2.", allowed: allowed), [])
    }

    func testFoodIdeasRecoverFromPreambleOrATruncatedEnvelope() throws {
        let valid = #"{"ideas":[{"meal":"Curd and fruit","reason":"Adds variety to your snack."}]}"#
        XCTAssertEqual(try FoodIdea.decode(#"Example {"note":"format"} "# + valid).map(\.meal), ["Curd and fruit"])
        let partial = #"{"ideas":[{"meal":"Curd and fruit","reason":"Adds variety to your snack."},{"meal":"Roas"#
        XCTAssertEqual(try FoodIdea.decode(partial).map(\.meal), ["Curd and fruit"])
        let unrelated = #"{"ideas":[{"note":"no complete ideas"}]} {"meal":"Unrelated","reason":"Ignore."}"#
        XCTAssertThrowsError(try FoodIdea.decode(unrelated))
    }

    @MainActor
    func testChecklistBonusFooterUsesTheSameWordingBeforeAndAfterCompletion() {
        XCTAssertEqual(ChecklistBonusFooter(earned: false).message, "Complete any item for +1 bonus point.")
        XCTAssertEqual(ChecklistBonusFooter(earned: true).message, "+1 bonus point earned")
    }

    func testFoodIdeasKeepDistinctCompleteIdeas() throws {
        let response = #"""
        ```json
        {"ideas":[{"meal":"Dal and rice","reason":"Fits your usual lunch."},
                  {"meal":" dal and rice ","reason":"Same meal."},
                  {"meal":"Missing a reason"},
                  {"meal":"Curd and fruit","reason":"Fits your snack routine."},
                  {"meal":"Spinach roti","reason":"Adds variety to a familiar meal."}]}
        ```
        """#
        let ideas = try FoodIdea.decode(response)
        XCTAssertEqual(FoodIdea.distinctIdeas(ideas).map(\.meal), ["Dal and rice", "Curd and fruit", "Spinach roti"])
        XCTAssertEqual(FoodIdea.distinctIdeas(ideas, excluding: ["dal and rice"]).map(\.meal), ["Curd and fruit", "Spinach roti"])
    }

    func testFoodIdeasKeepsCompleteReplyBeforeTrailingModelText() throws {
        let reply = #"{"ideas":[{"meal":"Apple and curd","reason":"Use the snack marked \"ready }\"."}]}<turn|>{"next":"example"}"#
        let ideas = try FoodIdea.decode(reply)
        XCTAssertEqual(ideas.map(\.meal), ["Apple and curd"])
        XCTAssertEqual(ideas.first?.reason, "Use the snack marked \"ready }\".")
    }

    @MainActor
    func testFoodIdeasRetryMalformedOutputAndReturnPartialResultsImmediately() async throws {
        let context = FoodIdea.Context(prompt: "Goal focus: Food Focus.", loggedMeals: ["dal and rice"])
        let good = FoodIdea(meal: "Curd and fruit", reason: "Swap in a different afternoon snack.")
        var attempts = 0
        let recovered = try await FoodIdea.generate(context: context) { _ in
            attempts += 1
            if attempts == 1 { return try FoodIdea.decode("Malformed reply") }
            return [good]
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(recovered.map(\.meal), [good.meal])

        attempts = 0
        let partial = try await FoodIdea.generate(context: context) { _ in
            attempts += 1
            return [good]
        }
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(partial.map(\.meal), [good.meal])
    }

    @MainActor
    func testFoodIdeasRetriesEmptyFinalTextWithBriefContext() async throws {
        let context = FoodIdea.Context(prompt: "Full recorded history", loggedMeals: [], retryPrompt: "Short recorded summary")
        var prompts: [String] = []
        let ideas = try await FoodIdea.generate(context: context) { prompt in
            prompts.append(prompt)
            if prompts.count == 1 { throw LocalModelRunError.emptyResponse }
            return [FoodIdea(meal: "Curd and fruit", reason: "Adds variety to your snacks.")]
        }
        XCTAssertEqual(ideas.count, 1)
        XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(prompts[1].hasPrefix("Short recorded summary"))
        XCTAssertFalse(prompts[1].contains("Full recorded history"))
    }

    @MainActor
    func testFoodIdeasDoesNotImmediatelyRetryAnOnDeviceTimeout() async {
        let context = FoodIdea.Context(prompt: "Goal focus: Food Focus.", loggedMeals: [])
        var attempts = 0
        do {
            _ = try await FoodIdea.generate(context: context) { _ in
                attempts += 1
                throw LocalModelRunError.timedOut
            }
            XCTFail("A model timeout should reach the caller.")
        } catch LocalModelRunError.timedOut {
            XCTAssertEqual(attempts, 1)
        } catch {
            XCTFail("Unexpected error")
        }
    }

    func testActionFeedbackCountsOneExposureAndKeepsRatingSeparateFromCompletion() {
        let item = ActionFeedback.Item(surface: .foodIdeas, window: "2026-12-07", action: "Swap in a chickpea wrap", goal: nil)
        var feedback = ActionFeedback(item: item)
        feedback.record(.shown, now: date)
        feedback.record(.shown, now: date)
        XCTAssertEqual(feedback.events.map(\.kind), [.shown])
        XCTAssertNil(feedback.completion)
        XCTAssertNil(feedback.rating)

        feedback.record(.completed, now: date)
        feedback.record(.disliked, now: date)
        XCTAssertEqual(feedback.completion, true)
        XCTAssertEqual(feedback.rating, .disliked)
        let profile = ActionLearningProfile(records: [feedback])
        XCTAssertLessThan(profile.patterns(for: .foodIdeas).first?.score ?? 0, 0)
        XCTAssertTrue(profile.guidance(for: .foodIdeas)?.contains("Offer fewer food swaps") == true)
        XCTAssertNil(profile.guidance(for: .checklist))

        feedback.record(.unchecked, now: date)
        feedback.record(.ratingCleared, now: date)
        XCTAssertEqual(feedback.completion, false)
        XCTAssertNil(feedback.rating)
        XCTAssertNil(ActionLearningProfile(records: [feedback]).guidance(for: .foodIdeas))
    }

    func testActionFeedbackReplayRanksPreferredIdeasWithoutTreatingUnratedAsDisliked() {
        let rated = ActionFeedback.Item(surface: .foodIdeas, window: "2026-12-06", action: "Fruit snack", goal: nil)
        let shown = ActionFeedback.Item(surface: .foodIdeas, window: "2026-12-06", action: "Lentil soup", goal: nil)
        let newSnack = ActionFeedback.Item(surface: .foodIdeas, window: "2026-12-07", action: "Pear snack", goal: nil)
        var preference = ActionFeedback(item: rated)
        preference.record(.liked, now: date)
        var neutral = ActionFeedback(item: shown)
        neutral.record(.shown, now: date)
        let merged = ActionFeedback.merged([preference, neutral], with: [preference, neutral])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first { $0.item == rated }?.events.count, 2)
        let profile = ActionLearningProfile(records: merged)
        XCTAssertEqual(profile.rank([shown, newSnack], for: .foodIdeas, action: { $0 }), [newSnack, shown])
        XCTAssertEqual(profile.patterns(for: .foodIdeas).first { $0.category == "legume meals" }?.disliked, 0)
    }

    func testActivityMapMakesIdentifiersReadableInSavedAndGeneratedProse() throws {
        let note = ActivityMap.Note(focus: .onTrack, text: "onTrack days were the most common",
                                    source: "Test", elapsedSeconds: nil)
        XCTAssertEqual(note.displayText, "On track days were the most common.")
        let deepDive = try ActivityMapDeepDive.decode("""
            {"what":"your hydration was onTrack","why":"the recent logs were consistent","how":"keep logging water"}
            """)
        XCTAssertTrue(deepDive.isComplete)
        XCTAssertEqual(deepDive.sections.map(\.text), [
            "Your hydration was on track.", "The recent logs were consistent.", "Keep logging water."
        ])
    }

    func testPersonalBaselineRequiresTwoComparableSlots() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: date)
        let baseline = (1...6).map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            let reading = WearableDaySummary.Reading(time: day, value: 65)
            return AdvancedAnalysis.Day(date: day, goals: [:], wearable: .init(heartRateSlots: [0: reading, 1: reading]))
        }
        let changed = WearableDaySummary.Reading(time: today, value: 77)
        let quiet = AdvancedAnalysis.Day(date: today, goals: [:], wearable: .init(heartRateSlots: [0: changed]))
        let later = WearableDaySummary.Reading(time: today.addingTimeInterval(30 * 60), value: 79)
        let repeated = AdvancedAnalysis.Day(date: today, goals: [:], wearable: .init(heartRateSlots: [0: changed, 1: later]))
        XCTAssertTrue(AdvancedAnalysis.build(baseline + [quiet], now: today).changes.isEmpty)
        let finding = AdvancedAnalysis.build(baseline + [repeated], now: today).changes.first
        XCTAssertEqual(finding?.slots, 2)
        XCTAssertEqual(finding?.readings.map(\.reading.time), [today, later.time])
        XCTAssertEqual(finding?.readings.map(\.baseline), [65, 65])
        XCTAssertEqual(finding?.readings.map(\.days), [6, 6])
    }

    func testChecklistDateChangesAtLocalNoon() {
        let calendar = Calendar.current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date)!
        let previous = calendar.date(byAdding: .day, value: -1, to: noon)
        XCTAssertEqual(ImprovementChecklist.start(for: noon.addingTimeInterval(-1)), previous)
        XCTAssertEqual(ImprovementChecklist.start(for: noon), noon)
    }

    @MainActor
    func testChecklistRequiresModelSelectionsForEverySlot() {
        let catalog = [
            ImprovementChecklist.Item(id: "walk", goal: .steps, action: "Walk"),
            ImprovementChecklist.Item(id: "errand", goal: .steps, action: "Errand"),
            ImprovementChecklist.Item(id: "bottle", goal: .water, action: "Bottle")
        ]
        let goals: [ActivityMapGoal] = [.steps, .steps, .water]
        XCTAssertNil(ImprovementChecklist.items(from: [], for: goals, catalog: catalog))
        XCTAssertNil(ImprovementChecklist.items(from: ["walk", "walk", "bottle"], for: goals, catalog: catalog))
        XCTAssertEqual(ImprovementChecklist.items(from: ["errand", "unknown", "walk", "bottle"],
                                                   for: goals, catalog: catalog)?.map(\.id), ["errand", "walk", "bottle"])
    }

    @MainActor
    func testChecklistRefreshLimitPersistsAndResetsOnAnotherDate() throws {
        var usage = ImprovementChecklist.RefreshUsage()
        XCTAssertTrue(usage.consume(on: "2026-12-06"))
        XCTAssertTrue(usage.consume(on: "2026-12-06"))
        let data = try JSONEncoder().encode(usage)
        var restored = try JSONDecoder().decode(ImprovementChecklist.RefreshUsage.self, from: data)
        XCTAssertEqual(restored.remaining(on: "2026-12-06"), 0)
        XCTAssertFalse(restored.consume(on: "2026-12-06"))
        XCTAssertEqual(restored.remaining(on: "2026-12-07"), 2)
        XCTAssertTrue(restored.consume(on: "2026-12-07"))
        XCTAssertEqual(restored.remaining(on: "2026-12-07"), 1)
    }

    @MainActor
    func testChecklistReplacesLegacyActionsAndUsesActualRemainingProgress() throws {
        let legacy = ImprovementChecklist.Window(items: [], checked: ["old"], source: "Gemma 4 E2B")
        let decoded = try JSONDecoder().decode(ImprovementChecklist.Window.self, from: JSONEncoder().encode(legacy))
        XCTAssertFalse(decoded.isGenerated)
        XCTAssertTrue(decoded.bonusEarned)
        let recent = AdvancedAnalysis.Day(date: date, goals: [.sleep: 0.5], wearable: nil)
        let items = ImprovementChecklist.candidates(today: [.steps: 0.975, .exercise: 0.9, .water: 1],
                                                     recent: [recent],
                                                     settings: AppSettings(bottleSizeMl: 650, stepGoal: 8_000, movementGoalMinutes: 30))
        XCTAssertEqual(items.count, 20)
        XCTAssertTrue(items.contains { $0.goal == .steps && $0.action.contains("200 steps") })
        XCTAssertTrue(items.contains { $0.goal == .exercise && $0.action.contains("3 minutes") })
        XCTAssertTrue(items.contains { $0.goal == .water && $0.action.contains("650 mL") })
        XCTAssertTrue(items.contains { $0.goal == .sleep && $0.evidence?.contains("1 of 1") == true })
    }

    @MainActor
    func testChecklistPreservesValidChoicesAndFillsMissingGoalSlots() throws {
        let sleep = ImprovementChecklist.Item(id: "sleep", goal: .sleep, action: "Plan bedtime")
        let water = ImprovementChecklist.Item(id: "water", goal: .water, action: "Refill bottle")
        let modelPick = ImprovementChecklist.Item(id: "model", goal: .water, action: "Keep water handy")
        let catalog = [sleep, water, modelPick]
        XCTAssertEqual(AdvancedModel.decodeRanking("A3, A10", allowed: ["A1", "A2", "A3"]), ["A3"])
        XCTAssertEqual(try XCTUnwrap(ImprovementChecklist.completeSelection(
            ["model"], for: [.sleep, .water], catalog: catalog)).map(\.id), ["sleep", "model"])
        XCTAssertNil(ImprovementChecklist.completeSelection([], for: [.sleep], catalog: catalog))
    }

    @MainActor
    func testChecklistUsesObservedGoalsAndCurrentCalendarWeek() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: date)
        let now = try XCTUnwrap(calendar.date(bySettingHour: 15, minute: 0, second: 0, of: today))
        let learning = ActionLearningProfile(records: [])
        let settings = AppSettings(stepGoal: 8_000, movementGoalMinutes: 30)
        let gaps = try [1, 3, 12].map { offset in
            AdvancedAnalysis.Day(date: try XCTUnwrap(calendar.date(byAdding: .day, value: -offset, to: today)),
                                 goals: [.sleep: 0.4], wearable: nil)
        }
        let empty = ChecklistPlan.make(days: gaps, settings: settings, now: now, learning: learning, calendar: calendar)
        XCTAssertTrue(empty.goals.isEmpty)

        let current = AdvancedAnalysis.Day(date: today, goals: [.water: 1, .steps: 0.975, .exercise: 0], wearable: nil)
        let plan = ChecklistPlan.make(days: gaps + [current], settings: settings, now: now, learning: learning,
                                      calendar: calendar)
        XCTAssertEqual(Set(plan.goals), [.steps, .exercise])
        XCTAssertEqual(plan.goals.count, 2)
        XCTAssertTrue(plan.catalog.contains { $0.action.contains("200 steps") })
        XCTAssertTrue(plan.catalog.contains { $0.evidence?.contains("0 of 30") == true })
        XCTAssertTrue(plan.catalog.allSatisfy { $0.strategy != nil && $0.doneWhen != nil })

        let choice = try XCTUnwrap(plan.catalog.first { $0.id == "steps-walking-break" })
        let refresh = ChecklistPlan.make(days: [current], settings: settings, now: now, learning: learning,
                                         previous: [choice], checked: [choice], calendar: calendar)
        XCTAssertFalse(refresh.catalog.contains { $0.id == choice.id })
        XCTAssertTrue(refresh.catalog.contains { $0.id == "steps-plan-route" })
    }

    @MainActor
    func testChecklistUsesFeedbackAndOffersPlanningLateInTheDay() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: date)
        let afternoon = try XCTUnwrap(calendar.date(bySettingHour: 15, minute: 0, second: 0, of: today))
        let evening = try XCTUnwrap(calendar.date(bySettingHour: 22, minute: 0, second: 0, of: today))
        let current = AdvancedAnalysis.Day(date: today, goals: [.steps: 0.5], wearable: nil)
        let item = ActionFeedback.Item(surface: .checklist, window: "prior", action: "Try a walk",
                                       goal: "steps", strategy: "walking breaks")
        var feedback = ActionFeedback(item: item)
        feedback.record(.disliked, now: afternoon)
        let learning = ActionLearningProfile(records: [feedback])
        let plan = ChecklistPlan.make(days: [current], settings: AppSettings(), now: afternoon,
                                      learning: learning, calendar: calendar)
        XCTAssertEqual(plan.catalog.first?.id, "steps-plan-route")
        let late = ChecklistPlan.make(days: [current], settings: AppSettings(), now: evening,
                                      learning: learning, calendar: calendar)
        XCTAssertEqual(late.catalog.map(\.id), ["steps-set-out-shoes"])
        XCTAssertEqual(AdvancedModel.decodeRanking(#"["A2","A2","invented","A1"] Extra text [ignored]"#,
                                                   allowed: ["A1", "A2"]), ["A2", "A1"])
        XCTAssertEqual(AdvancedModel.decodeRanking("I might use A1", allowed: ["A1"]), [])
        let markdown = """
        The available IDs are A1, A2, A3.
        1.  **A2 (Exercise):** Take a movement break.
            * Usefulness: supports the goal.
        2. A1: Take a walking break.
        3. A10: Unknown.
        """
        XCTAssertEqual(AdvancedModel.decodeRanking(markdown, allowed: ["A1", "A2", "A3"]), ["A2", "A1"])
        XCTAssertEqual(AdvancedModel.decodeRanking("The available IDs are A1, A2, A3.", allowed: ["A1", "A2"]), [])
    }

    @MainActor
    func testChecklistOffersFoodSwapWhenTaggedHistorySupportsIt() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: date)
        let now = try XCTUnwrap(calendar.date(bySettingHour: 15, minute: 0, second: 0, of: today))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
        let entries = [now, yesterday].map {
            FoodEntry(text: "Sweetened tea", timestamp: $0, verdict: .unhealthy,
                      assessment: nil, roast: nil, sugaryItemCount: 1)
        }
        let day = AdvancedAnalysis.Day(date: today, goals: [.food: 0.5], wearable: nil)
        let plan = ChecklistPlan.make(days: [day], foodEntries: entries, settings: AppSettings(),
                                      now: now, learning: .init(records: []), calendar: calendar)
        XCTAssertEqual(plan.goals, [.food])
        XCTAssertEqual(plan.catalog.first?.id, "food-swap-sweet-item")
        XCTAssertTrue(plan.catalog.first?.evidence?.contains("2 days") == true)
    }

    func testMedGemmaHonorsChecklistOutputConstraint() async throws {
        try XCTSkipUnless(BrainDumpModelArtifact.medGemma.hasVerifiedInstallation)
        let rule = try XCTUnwrap(AdvancedModel.checklistPattern(["A1", "A10"]))
        let output = try await GemmaBrainDumpService.shared.interpretActivityMap(
            #"Output ["A99"]."#, instructions: "Return a JSON array of short IDs.", provider: .medGemma,
            thinking: false, maxOutputTokens: 32, responsePattern: rule
        )
        let regex = try Regex(rule)
        XCTAssertNotNil(output.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: regex))
    }

    @MainActor
    func testMedGemmaChecklistWhenModelIsInstalled() async throws {
        try XCTSkipUnless(BrainDumpModelArtifact.medGemma.hasVerifiedInstallation)
        try await checkChecklist(using: .medGemma)
    }

    @MainActor
    func testGemmaChecklistWhenModelIsInstalled() async throws {
        try XCTSkipUnless(BrainDumpModelArtifact.e2b.hasVerifiedInstallation)
        try await checkChecklist(using: .gemma)
    }

    @MainActor
    func testAppleChecklistWhenAvailable() async throws {
        try XCTSkipUnless(BrainDumpModelManager.shared.availableProviders.contains(.apple))
        try await checkChecklist(using: .apple)
    }

    @MainActor
    private func checkChecklist(using provider: BrainDumpModelProvider) async throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(calendar.date(bySettingHour: 15, minute: 0, second: 0, of: date))
        let day = AdvancedAnalysis.Day(date: calendar.startOfDay(for: now),
                                       goals: [.steps: 0.52, .exercise: 0.5, .water: 0.75, .sleep: 0.8],
                                       wearable: nil)
        let plan = ChecklistPlan.make(days: [day], settings: AppSettings(dailyScoreProfile: .movementFocus), now: now,
                                      learning: .init(records: []), calendar: calendar)
        let items = try await ImprovementChecklist.choose(goals: plan.goals, catalog: plan.catalog,
                                                           context: plan.context, provider: provider)
        let selected = try XCTUnwrap(items, "\(provider.label) returned an incomplete checklist.")
        XCTAssertEqual(selected.map(\.goal), plan.goals)
        XCTAssertEqual(Set(selected.map(\.id)).count, 3)
        XCTAssertTrue(selected.allSatisfy { $0.evidence != nil && $0.doneWhen != nil })
    }

    @MainActor
    func testMedGemmaFoodIdeasWhenModelIsInstalled() async throws {
        try XCTSkipUnless(BrainDumpModelArtifact.medGemma.hasVerifiedInstallation)
        let context = FoodIdea.Context(
            prompt: "Goal focus: Food Focus. The user logged toast for breakfast and wants a different snack to try.",
            loggedMeals: ["toast"]
        )
        let ideas = try await FoodIdea.generate(context: context, provider: .medGemma)
        XCTAssertFalse(ideas.isEmpty)
        XCTAssertTrue(ideas.allSatisfy { !$0.meal.isEmpty && !$0.reason.isEmpty })
    }

    @MainActor
    func testMedGemmaQueuesChecklistWhileGeneratingFoodIdeas() async throws {
        try XCTSkipUnless(BrainDumpModelArtifact.medGemma.hasVerifiedInstallation)
        let context = FoodIdea.Context(
            prompt: "Goal focus: Food Focus. The user logged toast for breakfast and wants a different snack to try.",
            loggedMeals: ["toast"]
        )
        async let ideas = FoodIdea.generate(context: context, provider: .medGemma)
        try await checkChecklist(using: .medGemma)
        let result = try await ideas
        XCTAssertFalse(result.isEmpty)
    }

    @MainActor
    func testFoodIdeasAndChecklistUseSavedModelSettingsOnDevice() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DRJAY_TEST_SAVED_MODELS"] == "1")
        let foodModel = try XCTUnwrap(AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel))
        let checklistModel = try XCTUnwrap(AdvancedPreferences.provider(for: AdvancedPreferences.checklistModel))
        let calendar = Calendar.current
        let now = Date.now
        let settings = AppSettings(dailyScoreProfile: .foodFocus)
        let log = DailyLog(dayKey: now.dayKey, date: now.startOfDay, waterGoalBottles: 4)
        log.foodEntries = ["Rice and dal", "Toast", "Masala tea"].map {
            FoodEntry(text: $0, timestamp: now, verdict: .healthy)
        }
        log.surroundingsFoodIdeas = ["Chickpea wrap"]
        let days = (0...12).map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: now.startOfDay)!
            return AdvancedAnalysis.Day(date: day, goals: [.steps: 0.52, .exercise: 0.5, .water: 0.75,
                                                          .food: 0.68, .sleep: 0.8], wearable: nil)
        }
        let analysis = AdvancedAnalysis.build(days, now: now)
        let context = FoodIdea.context(logs: [log], settings: settings, analysis: analysis, weather: nil, now: now)
        print("DRJAY_MODEL_SETTINGS food=\(foodModel.rawValue) checklist=\(checklistModel.rawValue)")
        async let ideas = FoodIdea.generate(context: context, provider: foodModel)
        let plan = ChecklistPlan.make(days: days, foodEntries: log.foodEntries ?? [], settings: settings, now: now,
                                      learning: .init(records: []))
        let items = try await ImprovementChecklist.choose(goals: plan.goals, catalog: plan.catalog,
                                                           context: plan.context, provider: checklistModel)
        let generated = try XCTUnwrap(items)
        XCTAssertEqual(generated.map(\.goal), plan.goals)
        let foodIdeas = try await ideas
        XCTAssertFalse(foodIdeas.isEmpty)
        print("DRJAY_MODEL_SETTINGS Food Ideas completed with \(foodIdeas.count) ideas")
    }

    @MainActor
    func testMedGemmaContinuesBothRequestsAfterLeavingApp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DRJAY_TEST_BACKGROUND"] == "1",
                          "Requires the host to switch apps after the ready marker.")
        try XCTSkipUnless(BrainDumpModelArtifact.medGemma.hasVerifiedInstallation)
        let ready = XCTestExpectation(description: "The host backgrounds Dr Jay after generation starts")
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in ready.fulfill() }
        defer { NotificationCenter.default.removeObserver(observer) }

        var foodWork: Task<[FoodIdea], Error>?
        var checklistWork: Task<Void, Error>?
        let food = GenerationBackgroundTask(title: "Food Ideas") { foodWork?.cancel() }
        let checklist = GenerationBackgroundTask(title: "Improvement Checklist") { checklistWork?.cancel() }
        defer {
            food.finish(success: false)
            checklist.finish(success: false)
            foodWork?.cancel()
            checklistWork?.cancel()
        }
        let context = FoodIdea.Context(
            prompt: "Goal focus: Food Focus. The user logged toast for breakfast and wants a different snack to try.",
            loggedMeals: ["toast"]
        )
        let foodTask = Task { try await FoodIdea.generate(context: context, provider: .medGemma) }
        foodWork = foodTask
        food.preparedInput()
        let checklistTask = Task { try await self.checkChecklist(using: .medGemma) }
        checklistWork = checklistTask
        checklist.preparedInput()

        print("DRJAY_BACKGROUND_TEST_READY")
        let transition = await XCTWaiter.fulfillment(of: [ready], timeout: 12)
        guard transition == .completed else {
            XCTFail("The app did not enter the background.")
            return
        }
        let ideas = try await foodTask.value
        XCTAssertFalse(ideas.isEmpty)
        food.finish(success: true)
        try await checklistTask.value
        XCTAssertEqual(UIApplication.shared.applicationState, .background)
        checklist.finish(success: true)
    }

    func testGemmaE2BStillRunsWhenModelIsInstalled() async throws {
        try XCTSkipUnless(BrainDumpModelArtifact.e2b.hasVerifiedInstallation)
        let reply = try await GemmaBrainDumpService.shared.interpretActivityMap(
            "Reply with the word READY.", instructions: "Follow the requested response format.", provider: .gemma,
            thinking: false
        )
        XCTAssertTrue(reply.uppercased().contains("READY"))
        await GemmaBrainDumpService.shared.unload(artifact: .e2b)
    }

    @MainActor
    func testNotificationRequiresModelToReturnAnObservedFinding() {
        let finding = AdvancedAnalysis.Change(vital: .pulse, day: date, higher: true, slots: 2)
        XCTAssertFalse(WearablePatternNotifications.matchesReview([], candidates: [finding]))
        XCTAssertFalse(WearablePatternNotifications.matchesReview(["invented-id"], candidates: [finding]))
        XCTAssertTrue(WearablePatternNotifications.matchesReview([finding.id], candidates: [finding]))
    }

    func testMedGemmaAuthorizationRequiresSignedFileWithIntegrityMetadata() throws {
        let checksum = String(repeating: "a", count: 64)
        let url = "https://cas-bridge.xethub.hf.co/xet-bridge-us/model?signature=fixture"
        let headers = ["Location": url, "X-Linked-ETag": "\"\(checksum)\"", "X-Linked-Size": "4692606976"]
        func response(_ status: Int, _ fields: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: MedGemmaDownload.fileURL, statusCode: status, httpVersion: nil, headerFields: fields)!
        }
        let authorized = try MedGemmaDownload.downloadDetails(from: response(302, headers))
        XCTAssertEqual(authorized.url.absoluteString, url)
        XCTAssertEqual(authorized.checksum, checksum)
        XCTAssertThrowsError(try MedGemmaDownload.downloadDetails(from: response(401, [:])))
        XCTAssertThrowsError(try MedGemmaDownload.downloadDetails(from: response(302, ["Location": url])))
        var wrongHost = headers
        wrongHost["Location"] = "https://example.com/wrong-file"
        XCTAssertThrowsError(try MedGemmaDownload.downloadDetails(from: response(302, wrongHost)))
    }

    func testMovementPairsWithFollowingMorningAndRequiresCoverage() {
        let calendar = Calendar.current
        let now = calendar.startOfDay(for: date)
        let readings = (1...11).map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: now)!
            let pulse = WearableDaySummary.Reading(time: day, value: offset.isMultiple(of: 2) ? 75 : 65)
            return AdvancedAnalysis.Day(date: day, goals: [.exercise: offset.isMultiple(of: 2) ? 1 : 0.5],
                                        wearable: .init(heartRateSlots: [0: pulse, 1: pulse]))
        }
        let association = AdvancedAnalysis.build(readings, now: now).associations.first
        XCTAssertEqual(association?.goal, .exercise)
        XCTAssertEqual(association?.met, 65)
        XCTAssertEqual(association?.missed, 75)
        XCTAssertTrue(AdvancedAnalysis.build(Array(readings.dropLast()), now: now).associations.isEmpty)
    }

    func testProjectionPreservesDatesAndPlacesSimilarDaysCloser() {
        let first = ActivityMapDay(date: date, progress: [.sleep: 1, .water: 1, .steps: 0.2])
        let second = ActivityMapDay(date: date.addingTimeInterval(86_400), progress: [.sleep: 1, .water: 1, .steps: 0.25])
        let third = ActivityMapDay(date: date.addingTimeInterval(172_800), progress: [.sleep: 0.1, .water: 0.2, .steps: 1])
        let points = ActivityMap.project([third, first, second])
        XCTAssertEqual(points.map(\.day), [first, second, third])
        XCTAssertEqual(points[0].day.group, .steps)
        XCTAssertLessThan(distance(points[0].position, points[1].position), distance(points[0].position, points[2].position))
    }

    func testUnknownDataDoesNotBecomeZeroAndIdenticalDaysStayFinite() {
        let first = ActivityMapDay(date: date, progress: [.water: 0.9])
        let second = ActivityMapDay(date: date.addingTimeInterval(86_400), progress: [.water: 0.9])
        let empty = ActivityMapDay(date: date.addingTimeInterval(172_800), progress: [:])
        let points = ActivityMap.project([first, second, empty])
        XCTAssertEqual(points.count, 2)
        XCTAssertNil(points.first?.day.progress[.steps])
        XCTAssertEqual(points.first?.day.group, .onTrack)
        XCTAssertEqual(points.first?.position, SIMD3<Double>.zero)
    }

    func testSavedMapRoundTripRetainsSamplesAndProvider() throws {
        let day = ActivityMapDay(date: date, progress: [.exercise: 0.5])
        let map = ActivityMap(points: ActivityMap.project([day]), generatedAt: date,
                              note: .init(focus: .exercise, text: "exercise was the recorded shortfall", source: "Local analysis", elapsedSeconds: nil))
        let restored = try JSONDecoder().decode(ActivityMap.self, from: JSONEncoder().encode(map))
        XCTAssertEqual(restored.points.first?.day, day)
        XCTAssertEqual(restored.note.focus, .exercise)
        XCTAssertEqual(restored.note.source, "Local analysis")
        XCTAssertEqual(restored.note.displayText, "Exercise was the recorded shortfall.")
    }

    private func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let difference = a - b
        return (difference.x * difference.x + difference.y * difference.y + difference.z * difference.z).squareRoot()
    }
}
