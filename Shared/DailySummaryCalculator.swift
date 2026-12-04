import Foundation

struct DailySummaryInput: Equatable, Sendable {
    let sleepHours: Double?
    let waterBottlesLogged: Int
    let waterGoalBottles: Int
    let foodScore: Int?
    let steps: Int?
    let exerciseMinutes: Int?
    let exerciseEntryCount: Int
    var exposures: ExposureSummary = ExposureSummary()
    var foodCoverage: FoodScoreAggregate? = nil
    var stepGoal = AppConfig.defaultStepGoal
    var movementGoalMinutes = AppConfig.defaultMovementGoalMinutes
}

struct DailySummaryResult: Equatable, Sendable {
    let score: Int
    let band: DailySummaryBand
    let isComplete: Bool
    let detail: String
    let roast: String
    let profile: DailyScoreProfile
    let weightBreakdown: [DailyScoreWeightBreakdown]
}

enum DailyScoreMetric: String, CaseIterable, Hashable, Sendable {
    case food
    case sleep
    case water
    case movement

    var label: String { rawValue.capitalized }
}

struct DailyScoreWeightBreakdown: Equatable, Sendable {
    let metric: DailyScoreMetric
    let configuredWeight: Double
    let effectiveWeight: Double?
}

enum DailySummaryBand: String, CaseIterable, Equatable, Sendable {
    case good = "Good"
    case bad = "Bad"
    case ugly = "Ugly"

    var scoreRange: ClosedRange<Int> {
        switch self {
        case .good: 80...100
        case .bad: 60...79
        case .ugly: 0...59
        }
    }

    static func classify(_ score: Int) -> Self {
        allCases.first { score >= $0.scoreRange.lowerBound } ?? .ugly
    }
}

enum DailySummaryCalculator {
    static func calculate(
        _ input: DailySummaryInput,
        intensity: RoastIntensity = .gentle,
        profile: DailyScoreProfile = .balanced,
        foodRoastsEnabled: Bool = true
    ) -> DailySummaryResult {
        let weights = profile.weights
        var weightedScores: [(metric: DailyScoreMetric, score: Double, weight: Double)] = []

        if let hours = input.sleepHours {
            weightedScores.append((.sleep, sleepScore(hours), weights.sleep))
        }

        let waterGoal = max(1, input.waterGoalBottles)
        let waterScore = min(1, Double(max(0, input.waterBottlesLogged)) / Double(waterGoal)) * 100
        weightedScores.append((.water, waterScore, weights.water))

        if let foodScore = input.foodScore {
            weightedScores.append((.food, Double(foodScore.clamped(to: 0...100)), weights.food))
        }

        let stepScore = min(1, Double(max(0, input.steps ?? 0)) / Double(max(1, input.stepGoal))) * 100
        let exerciseScore = ExerciseAnalyzer.score(minutes: input.exerciseMinutes, goalMinutes: input.movementGoalMinutes) ?? 0
        weightedScores.append((.movement, (stepScore + exerciseScore) / 2, weights.movement))

        let totalWeight = weightedScores.reduce(0) { $0 + $1.weight }
        let baseScore = Int((weightedScores.reduce(0) { $0 + $1.score * $1.weight } / totalWeight).rounded())
        let score = max(0, min(100, baseScore) - input.exposures.penalty)
        let band = DailySummaryBand.classify(score)
        let complete = input.sleepHours != nil && input.foodScore != nil
            && (input.foodCoverage?.isComplete ?? true)
        let configuredWeights: [DailyScoreMetric: Double] = [
            .food: weights.food,
            .sleep: weights.sleep,
            .water: weights.water,
            .movement: weights.movement,
        ]
        let availableMetrics = Set(weightedScores.map(\.metric))
        let breakdown = DailyScoreMetric.allCases.map { metric in
            DailyScoreWeightBreakdown(
                metric: metric,
                configuredWeight: configuredWeights[metric] ?? 0,
                effectiveWeight: availableMetrics.contains(metric)
                    ? (configuredWeights[metric] ?? 0) / totalWeight
                    : nil
            )
        }

        return DailySummaryResult(
            score: score,
            band: band,
            isComplete: complete,
            detail: detail(for: input),
            roast: roast(
                for: input,
                band: band,
                complete: complete,
                intensity: intensity,
                foodRoastsEnabled: foodRoastsEnabled
            ),
            profile: profile,
            weightBreakdown: breakdown
        )
    }

    private static func sleepScore(_ hours: Double) -> Double {
        if hours < AppConfig.sleepGoalHours {
            return max(0, hours / AppConfig.sleepGoalHours * 100)
        }
        if hours <= AppConfig.sleepGoalMaxHours {
            return 100
        }
        return max(0, 100 - (hours - AppConfig.sleepGoalMaxHours) * 20)
    }

    private static func detail(for input: DailySummaryInput) -> String {
        let sleep = input.sleepHours.map { String(format: "Sleep %.1fh", $0) } ?? "Sleep —"
        let water = "Water \(max(0, input.waterBottlesLogged))/\(max(1, input.waterGoalBottles))"
        var food = input.foodScore.map { "Food \($0.clamped(to: 0...100))" } ?? "Food —"
        if let coverage = input.foodCoverage, !coverage.isComplete, coverage.totalEntryCount > 0 {
            food += " (\(coverage.isPartial ? "partial estimate; " : "")\(coverage.coverageDescription))"
        }
        let steps = input.steps.map { "Steps \($0.formatted())" } ?? "Steps —"
        let exercise: String
        if let minutes = input.exerciseMinutes {
            exercise = "Exercise \(minutes)m"
        } else if input.exerciseEntryCount > 0 {
            exercise = "Exercise logged without duration"
        } else {
            exercise = "Exercise 0m"
        }
        return [sleep, water, food, steps, exercise, input.exposures.isEmpty ? nil : input.exposures.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private static func roast(
        for input: DailySummaryInput,
        band: DailySummaryBand,
        complete: Bool,
        intensity: RoastIntensity,
        foodRoastsEnabled: Bool
    ) -> String {
        if !input.exposures.isEmpty {
            return "\(band.rawValue). \(input.exposures.roast)"
        }
        let target = roastTarget(
            for: input,
            band: band,
            complete: complete,
            foodRoastsEnabled: foodRoastsEnabled
        )
        return "\(band.rawValue). \(RoastStyleContract.fallback(target: target, intensity: intensity))"
    }

    private static func roastTarget(
        for input: DailySummaryInput,
        band: DailySummaryBand,
        complete: Bool,
        foodRoastsEnabled: Bool
    ) -> RoastTarget {
        guard complete else { return .missingData }
        if foodRoastsEnabled {
            if let food = input.foodScore, food < 60 { return .foodUgly }
            if let food = input.foodScore, food < 80 { return .foodBad }
        }
        if let sleep = input.sleepHours, sleep < AppConfig.sleepGoalHours { return .sleepUnder }
        if let sleep = input.sleepHours, sleep > AppConfig.sleepGoalMaxHours { return .sleepOver }
        if input.waterBottlesLogged < max(1, input.waterGoalBottles) { return .waterIncomplete }
        return switch band {
        case .good: .allGood
        case .bad: .overallBad
        case .ugly: .overallUgly
        }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

