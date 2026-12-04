import XCTest
@testable import Roastie

final class DailySummaryCalculatorTests: XCTestCase {
    func testCompleteDayUsesDocumentedWeights() {
        let result = DailySummaryCalculator.calculate(input(
            sleep: 7,
            water: 3,
            goal: 4,
            food: 80,
            steps: 4_000
        ))

        XCTAssertEqual(result.score, 79)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(result.profile, .balanced)
    }

    func testMovementKeepsItsWeightWithoutStepsOrExercise() {
        let withoutSteps = DailySummaryCalculator.calculate(input(
            sleep: 7,
            water: 4,
            goal: 4,
            food: 80,
            steps: nil
        ))
        let withFullSteps = DailySummaryCalculator.calculate(input(
            sleep: 7,
            water: 4,
            goal: 4,
            food: 80,
            steps: 8_000
        ))

        XCTAssertEqual(withoutSteps.score, 84)
        XCTAssertEqual(withFullSteps.score, 89)
        let movement = withoutSteps.weightBreakdown.first { $0.metric == .movement }
        XCTAssertEqual(movement?.effectiveWeight ?? 0, 0.10, accuracy: 0.001)
        let food = withoutSteps.weightBreakdown.first { $0.metric == .food }
        XCTAssertEqual(food?.effectiveWeight ?? 0, 0.30, accuracy: 0.001)
    }

    func testStepsAloneCanAddAtMostFivePointsOnBalanced() {
        let noSteps = DailySummaryCalculator.calculate(input(
            sleep: 7,
            water: 4,
            goal: 4,
            food: 100,
            steps: 0
        ))
        let fullSteps = DailySummaryCalculator.calculate(input(
            sleep: 7,
            water: 4,
            goal: 4,
            food: 100,
            steps: 8_000
        ))

        XCTAssertEqual(fullSteps.score - noSteps.score, 5)
    }

    func testExerciseAloneEarnsHalfOfMovement() {
        let result = DailySummaryCalculator.calculate(input(
            sleep: 7,
            water: 4,
            goal: 4,
            food: 100,
            steps: nil,
            exerciseMinutes: 30,
            exerciseEntries: 1
        ))

        XCTAssertEqual(result.score, 95)
        XCTAssertTrue(result.detail.contains("Exercise 30m"))
    }

    func testExerciseAndStepsEachEarnHalfOfMovement() {
        let stepsOnly = DailySummaryCalculator.calculate(input(
            sleep: 7, water: 4, goal: 4, food: 100, steps: 8_000
        ))
        let both = DailySummaryCalculator.calculate(input(
            sleep: 7,
            water: 4,
            goal: 4,
            food: 100,
            steps: 8_000,
            exerciseMinutes: 30,
            exerciseEntries: 1
        ))

        XCTAssertEqual(stepsOnly.score, 95)
        XCTAssertEqual(both.score, 100)
    }

    func testMovementAveragesThePercentagesOfTheCustomGoals() {
        var day = input(sleep: 7, water: 4, goal: 4, food: 100, steps: 8_000, exerciseMinutes: 30)
        day.stepGoal = 16_000
        day.movementGoalMinutes = 120
        XCTAssertEqual(DailySummaryCalculator.calculate(day).score, 94)

        day.movementGoalMinutes = 50
        XCTAssertEqual(DailySummaryCalculator.calculate(day).score, 96)
    }

    func testMissingCoreMetricMakesReportIncomplete() {
        let result = DailySummaryCalculator.calculate(input(
            sleep: nil,
            water: 4,
            goal: 4,
            food: nil,
            steps: 8_000
        ))

        XCTAssertFalse(result.isComplete)
        XCTAssertTrue(result.detail.contains("Sleep —"))
        XCTAssertTrue(result.detail.contains("Food —"))
    }

    func testSleepRangeBoundariesReceiveFullCredit() {
        let lower = DailySummaryCalculator.calculate(input(sleep: 6, water: 0, goal: 4, food: nil, steps: nil))
        let upper = DailySummaryCalculator.calculate(input(sleep: 9, water: 0, goal: 4, food: nil, steps: nil))

        XCTAssertEqual(lower.score, upper.score)
    }

    func testOverallBandBoundariesUseGoodBadUgly() {
        XCTAssertEqual(DailySummaryBand.classify(100), .good)
        XCTAssertEqual(DailySummaryBand.classify(80), .good)
        XCTAssertEqual(DailySummaryBand.classify(79), .bad)
        XCTAssertEqual(DailySummaryBand.classify(60), .bad)
        XCTAssertEqual(DailySummaryBand.classify(59), .ugly)
        XCTAssertEqual(DailySummaryBand.classify(0), .ugly)
    }

    func testMovementFocusUsesDocumentedWeights() {
        let noMovement = DailySummaryCalculator.calculate(
            input(sleep: 7, water: 4, goal: 4, food: 100, steps: 0),
            profile: .movementFocus
        )
        let fullMovement = DailySummaryCalculator.calculate(
            input(sleep: 7, water: 4, goal: 4, food: 100, steps: 8_000, exerciseMinutes: 30),
            profile: .movementFocus
        )

        XCTAssertEqual(noMovement.score, 65)
        XCTAssertEqual(fullMovement.score, 100)
    }

    func testFoodFocusGivesFoodFortyFivePercent() {
        let day = input(sleep: 7, water: 4, goal: 4, food: 20, steps: 8_000, exerciseMinutes: 30)
        let result = DailySummaryCalculator.calculate(day, profile: .foodFocus)

        XCTAssertEqual(result.score, 64)
        XCTAssertEqual(result.weightBreakdown.first { $0.metric == .food }?.configuredWeight, 0.45)
    }

    func testHighestWeightedShortfallDeterminesTheFocus() {
        let day = input(sleep: 7, water: 3, goal: 4, food: 80, steps: 0, exerciseMinutes: 30, exerciseEntries: 1)

        XCTAssertEqual(DailySummaryCalculator.calculate(day, profile: .balanced).focus, .water)
        let movement = DailySummaryCalculator.calculate(day, profile: .movementFocus)
        XCTAssertEqual(movement.focus, .steps)
        XCTAssertEqual(movement.roastTarget, .stepsUnderGoal)
    }

    func testUnavailableStepsGetAConnectionCheckWithoutARoast() {
        let day = input(sleep: 7, water: 4, goal: 4, food: 100, steps: nil, exerciseMinutes: 30, exerciseEntries: 1)
        let report = DailySummaryCalculator.calculate(day, profile: .movementFocus)

        XCTAssertEqual(report.focus, .stepsUnavailable)
        XCTAssertNil(report.roastTarget)
        XCTAssertTrue(report.focus.action.contains("synced"))
    }

    func testExerciseCanBeTheReportFocus() {
        let day = input(sleep: 7, water: 4, goal: 4, food: 100, steps: 8_000, exerciseMinutes: 10, exerciseEntries: 1)
        let report = DailySummaryCalculator.calculate(day)

        XCTAssertEqual(report.focus, .exercise)
        XCTAssertEqual(report.roastTarget, .exerciseUnderGoal)
    }

    func testFoodRoastOptOutUsesMetricNeutralFallback() {
        let result = DailySummaryCalculator.calculate(
            input(sleep: 7, water: 4, goal: 4, food: 20, steps: 8_000),
            intensity: .playful,
            foodRoastsEnabled: false
        )

        XCTAssertFalse(result.roast.localizedCaseInsensitiveContains("food"))
        XCTAssertFalse(result.roast.localizedCaseInsensitiveContains("meal"))
        XCTAssertFalse(result.roast.localizedCaseInsensitiveContains("plate"))
    }

    func testPartialFoodContributesWithoutMarkingOverallComplete() {
        var value = input(sleep: 7, water: 4, goal: 4, food: 60, steps: 8_000)
        value.foodCoverage = FoodScoreAggregate(
            score: 60, assessedEntryCount: 2, totalEntryCount: 3,
            unresolvedEntryIDs: [UUID()]
        )
        let result = DailySummaryCalculator.calculate(value)
        XCTAssertEqual(result.score, 83)
        XCTAssertFalse(result.isComplete)
        XCTAssertTrue(result.detail.contains("partial estimate"))
        XCTAssertTrue(result.detail.contains("2 of 3 entries assessed"))
        XCTAssertEqual(result.weightBreakdown.first { $0.metric == .food }?.effectiveWeight ?? 0,
                       0.30, accuracy: 0.001)
    }

    func testUnresolvedOnlyFoodIsUnavailableNotZero() {
        var value = input(sleep: 7, water: 4, goal: 4, food: nil, steps: 8_000)
        value.foodCoverage = FoodScoreAggregate(
            score: nil, assessedEntryCount: 0, totalEntryCount: 1,
            unresolvedEntryIDs: [UUID()]
        )
        let result = DailySummaryCalculator.calculate(value)
        XCTAssertFalse(result.isComplete)
        XCTAssertNil(result.weightBreakdown.first { $0.metric == .food }?.effectiveWeight)
        XCTAssertTrue(result.detail.contains("0 of 1 entries assessed"))
    }

    private func input(
        sleep: Double?,
        water: Int,
        goal: Int,
        food: Int?,
        steps: Int?,
        exerciseMinutes: Int? = nil,
        exerciseEntries: Int = 0
    ) -> DailySummaryInput {
        DailySummaryInput(
            sleepHours: sleep,
            waterBottlesLogged: water,
            waterGoalBottles: goal,
            foodScore: food,
            steps: steps,
            exerciseMinutes: exerciseMinutes,
            exerciseEntryCount: exerciseEntries
        )
    }
}

