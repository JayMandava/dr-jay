import XCTest
@testable import Roastie

final class LongitudinalInsightsCalculatorTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testSevenLoggedDaysCreateUsableBaseline() {
        let reference = date(2026, 9, 29)
        let logs = (0..<7).map { offset in
            log(daysBefore: offset, reference: reference, sleep: 7, water: 4, food: 85)
        }

        let report = LongitudinalInsightsCalculator.calculate(
            logs: logs,
            period: .sevenDays,
            referenceDate: reference,
            calendar: calendar
        )

        XCTAssertTrue(report.hasMinimumData)
        XCTAssertFalse(report.hasComparisonBaseline)
        XCTAssertEqual(report.trackedDays, 7)
        XCTAssertEqual(report.completeDays, 7)
    }

    func testCurrentWindowImprovementUsesPreviousWindow() {
        let reference = date(2026, 9, 29)
        let current = (0..<7).map { offset in
            log(daysBefore: offset, reference: reference, sleep: 7, water: 4, food: 90)
        }
        let previous = (7..<14).map { offset in
            log(daysBefore: offset, reference: reference, sleep: 5, water: 1, food: 40)
        }

        let report = LongitudinalInsightsCalculator.calculate(
            logs: current + previous,
            period: .sevenDays,
            referenceDate: reference,
            calendar: calendar
        )

        XCTAssertTrue(report.hasComparisonBaseline)
        XCTAssertEqual(report.metrics.first { $0.id == "sleep" }?.direction, .improving)
        XCTAssertEqual(report.metrics.first { $0.id == "water" }?.direction, .improving)
        XCTAssertEqual(report.metrics.first { $0.id == "food" }?.direction, .improving)
    }

    func testStepTrendUsesCompletedDaysAndTheConfiguredGoal() throws {
        let reference = date(2026, 9, 29)
        var counts = [calendar.startOfDay(for: reference): 30_000]
        for offset in 1...14 {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: reference)))
            counts[day] = offset <= 7 ? 6_000 : 3_000
        }

        let report = LongitudinalInsightsCalculator.calculate(
            logs: [], period: .sevenDays, referenceDate: reference, calendar: calendar,
            stepsByDay: counts, stepGoal: 6_000
        )
        let steps = try XCTUnwrap(report.metrics.first { $0.id == "steps" })
        XCTAssertEqual(steps.score, 100)
        XCTAssertEqual(steps.direction, .improving)
        XCTAssertTrue(steps.detail.contains("7 of 7"))
    }

    func testStepCoverageKeepsRecordedZeroAndSkipsMissingDays() throws {
        let reference = date(2026, 9, 29)
        let today = calendar.startOfDay(for: reference)
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let before = try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: today))
        let report = LongitudinalInsightsCalculator.calculate(
            logs: [], period: .thirtyDays, referenceDate: reference, calendar: calendar,
            stepsByDay: [yesterday: 0, before: 8_000]
        )
        let steps = try XCTUnwrap(report.metrics.first { $0.id == "steps" })
        XCTAssertEqual(steps.score, 50)
        XCTAssertEqual(steps.direction, .buildingBaseline)
        XCTAssertTrue(steps.detail.contains("2 of 30"))
    }

    func testExposureTotalsUseConfirmedFoodAnalysis() {
        let reference = date(2026, 9, 29)
        let log = log(daysBefore: 0, reference: reference, sleep: 7, water: 4, food: 80)
        log.foodEntries = [
            FoodEntry(
                text: "Coffee and cake",
                timestamp: reference,
                verdict: .unhealthy,
                assessment: nil,
                roast: nil,
                caffeineCount: 1,
                sugaryItemCount: 1
            )
        ]

        let report = LongitudinalInsightsCalculator.calculate(
            logs: [log],
            period: .sevenDays,
            referenceDate: reference,
            calendar: calendar
        )

        XCTAssertEqual(report.caffeineTotal, 1)
        XCTAssertEqual(report.sugaryItemTotal, 1)
        XCTAssertEqual(report.exposureDays, 1)
    }

    func testSparseMetricDoesNotClaimDirectionFromOverallCoverage() {
        let reference = date(2026, 9, 29)
        let current = (0..<7).map { offset in
            log(daysBefore: offset, reference: reference, sleep: 7, water: 4, food: 90)
        }
        let previous = (7..<14).map { offset in
            log(daysBefore: offset, reference: reference, sleep: 7, water: 4, food: 40)
        }
        current.dropFirst().forEach {
            $0.foodEntries = []
            $0.foodScore = nil
            $0.foodScoreIsCurrent = true
        }
        previous.dropFirst().forEach {
            $0.foodEntries = []
            $0.foodScore = nil
            $0.foodScoreIsCurrent = true
        }

        let report = LongitudinalInsightsCalculator.calculate(
            logs: current + previous,
            period: .sevenDays,
            referenceDate: reference,
            calendar: calendar
        )

        XCTAssertTrue(report.hasComparisonBaseline)
        XCTAssertEqual(report.metrics.first { $0.id == "food" }?.direction, .buildingBaseline)
    }

    func testExerciseUsesTheConfiguredGoalAndCanBeThePriority() {
        let reference = date(2026, 9, 29)
        let logs = (1...7).map { offset in
            let day = log(daysBefore: offset, reference: reference, sleep: 7, water: 4, food: 90)
            day.exerciseEntries = [ExerciseEntry(text: "30-minute run", timestamp: day.date, category: .cardio, durationMinutes: 30)]
            return day
        }

        let report = LongitudinalInsightsCalculator.calculate(
            logs: logs,
            period: .sevenDays,
            referenceDate: reference,
            calendar: calendar,
            movementGoalMinutes: 60
        )

        let exercise = report.metrics.first { $0.id == "exercise" }
        XCTAssertEqual(exercise?.value, "50%")
        XCTAssertEqual(exercise?.direction, .buildingBaseline)
        XCTAssertEqual(report.primaryMetricID, "exercise")
    }

    func testPartialDaysAreExcludedFromComparableFoodScoresAndCoreCompleteness() {
        let reference = date(2026, 9, 29)
        let complete = log(daysBefore: 1, reference: reference, sleep: 7, water: 4, food: 90)
        let partial = log(daysBefore: 0, reference: reference, sleep: 7, water: 4, food: 30)
        partial.foodEntries = [foodEntry(score: 30), foodEntry(score: nil)]
        // A stale cached score must not disguise incomplete coverage.
        partial.foodScore = 100
        partial.foodScoreVersion = 2

        let report = LongitudinalInsightsCalculator.calculate(
            logs: [complete, partial], period: .sevenDays,
            referenceDate: reference, calendar: calendar
        )
        let food = report.metrics.first { $0.id == "food" }
        XCTAssertEqual(food?.score, 90)
        XCTAssertEqual(report.trackedDays, 2)
        XCTAssertEqual(report.completeDays, 1)
        XCTAssertTrue(food?.detail.contains("1 partial day excluded") == true)
        XCTAssertTrue(food?.detail.contains("1 food entry needs review") == true)
    }

    func testAllUnknownDaysRemainLoggedWithoutFoodBaseline() {
        let reference = date(2026, 9, 29)
        let unresolved = log(daysBefore: 0, reference: reference, sleep: 7, water: 4, food: 90)
        unresolved.foodEntries = [foodEntry(score: nil)]
        let report = LongitudinalInsightsCalculator.calculate(
            logs: [unresolved], period: .sevenDays,
            referenceDate: reference, calendar: calendar
        )
        let food = report.metrics.first { $0.id == "food" }
        XCTAssertNil(food?.score)
        XCTAssertEqual(report.completeDays, 0)
        XCTAssertEqual(report.trackedDays, 1)
        XCTAssertTrue(food?.detail.contains("1 food entry needs review") == true)
    }

    func testCorrectedEntryRestoresComparabilityWithoutRefreshingLegacyCache() {
        let reference = date(2026, 9, 29)
        let restored = log(daysBefore: 0, reference: reference, sleep: 7, water: 4, food: 90)
        restored.foodScore = nil
        restored.foodScoreVersion = 2
        restored.foodEntries = [foodEntry(score: 90), foodEntry(score: 30)]
        let report = LongitudinalInsightsCalculator.calculate(
            logs: [restored], period: .sevenDays,
            referenceDate: reference, calendar: calendar
        )
        XCTAssertEqual(report.metrics.first { $0.id == "food" }?.score, 60)
        XCTAssertEqual(report.completeDays, 1)
    }

    private func foodEntry(score: Int?) -> FoodEntry {
        FoodEntry(
            text: "Test food", timestamp: .distantPast,
            verdict: score.map { $0 >= 80 ? FoodVerdict.healthy : FoodVerdict.unhealthy } ?? .unanalyzed,
            assessment: nil, roast: nil, qualityScore: score
        )
    }

    private func log(
        daysBefore: Int,
        reference: Date,
        sleep: Double,
        water: Int,
        food: Int
    ) -> DailyLog {
        let day = calendar.date(byAdding: .day, value: -daysBefore, to: reference)!
        let log = DailyLog(dayKey: day.dayKey, date: day, waterGoalBottles: 4)
        log.sleepHours = sleep
        log.waterBottlesLogged = water
        log.foodEntries = [foodEntry(score: food)]
        log.foodScore = food
        log.foodScoreIsCurrent = true
        return log
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

