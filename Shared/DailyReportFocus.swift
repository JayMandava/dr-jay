import Foundation

enum DailyReportFocus: Equatable, Sendable {
    case incomplete, food, sleepUnder, sleepOver, water, steps, exercise, stepsUnavailable, exerciseUnlogged, complete

    var label: String {
        switch self {
        case .incomplete: "Incomplete log"
        case .food: "Food"
        case .sleepUnder, .sleepOver: "Sleep"
        case .water: "Water"
        case .steps, .stepsUnavailable: "Steps"
        case .exercise, .exerciseUnlogged: "Exercise"
        case .complete: "Goals complete"
        }
    }

    var action: String {
        switch self {
        case .incomplete: "Review the missing sleep or food entries in your daily log."
        case .food: "Improve the next meal instead of trying to rescue the whole day."
        case .sleepUnder: "Protect a sleep window of at least 6 hours tonight."
        case .sleepOver: "Keep tonight’s sleep within the 6–9 hour range."
        case .water: "Check your remaining bottles and plan when to log them."
        case .steps: "Plan time for a walk to make progress toward your step goal."
        case .exercise: "Plan and log exercise minutes toward your movement goal."
        case .stepsUnavailable: "Check that your step source is connected and synced."
        case .exerciseUnlogged: "Include the duration when you log exercise so it counts toward your goal."
        case .complete: "Repeat the routine that worked today."
        }
    }

    func roastTarget(foodScore: Int?, foodRoastsEnabled: Bool) -> RoastTarget? {
        switch self {
        case .incomplete: .missingData
        case .food:
            if foodRoastsEnabled, let foodScore {
                switch FoodScoreBand.classify(foodScore) {
                case .good: .foodGood
                case .bad: .foodBad
                case .ugly: .foodUgly
                }
            } else { nil }
        case .sleepUnder: .sleepUnder
        case .sleepOver: .sleepOver
        case .water: .waterIncomplete
        case .steps: .stepsUnderGoal
        case .exercise: .exerciseUnderGoal
        case .stepsUnavailable, .exerciseUnlogged: nil
        case .complete: .allGood
        }
    }

    var neutralCommentary: String {
        switch self {
        case .stepsUnavailable: "Step data was unavailable when this report was calculated."
        case .exerciseUnlogged: "No exercise duration was logged."
        default: "The report has room for improvement."
        }
    }
}
