import XCTest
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
        let repeated = AdvancedAnalysis.Day(date: today, goals: [:], wearable: .init(heartRateSlots: [0: changed, 1: changed]))
        XCTAssertTrue(AdvancedAnalysis.build(baseline + [quiet], now: today).changes.isEmpty)
        XCTAssertEqual(AdvancedAnalysis.build(baseline + [repeated], now: today).changes.first?.slots, 2)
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
    func testMedGemmaChecklistWhenModelIsInstalled() async throws {
        try XCTSkipUnless(BrainDumpModelArtifact.medGemma.hasVerifiedInstallation)
        let goals: [ActivityMapGoal] = [.steps, .exercise, .steps, .water, .sleep]
        let catalog = ImprovementChecklist.candidates(today: [.steps: 0.52, .exercise: 0.5, .water: 0.75, .sleep: 0.8],
                                                       recent: [], settings: AppSettings()).filter { goals.contains($0.goal) }
        let items = try await ImprovementChecklist.choose(goals: goals, catalog: catalog,
                                                           context: "Profile: Movement Focus", provider: .medGemma)
        let selected = try XCTUnwrap(items, "MedGemma returned an incomplete checklist.")
        XCTAssertEqual(selected.map(\.goal), goals)
        XCTAssertEqual(Set(selected.map(\.id)).count, 5)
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
