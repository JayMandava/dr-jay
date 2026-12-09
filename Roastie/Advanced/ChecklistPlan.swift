import Foundation

struct ChecklistPlan {
    let goals: [ActivityMapGoal]
    let catalog: [ImprovementChecklist.Item]
    let context: String

    static let version = 1
    static let maximumItems = 5
    static let rankingRule = """
    Rank up to ten proposed actions for this checklist window. Prefer actions that fit the goal focus, recorded needs, and past feedback. Use wearable comparisons as context only. Return IDs without explanations.
    """

    static func make(
        days: [AdvancedAnalysis.Day], foodEntries: [FoodEntry] = [], settings: AppSettings, now: Date,
        learning: ActionLearningProfile, previous: [ImprovementChecklist.Item] = [],
        checked: [ImprovementChecklist.Item] = [],
        associations: [AdvancedAnalysis.Association] = [], changes: [AdvancedAnalysis.Change] = [],
        calendar: Calendar = .current
    ) -> Self {
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        let current = days.first { $0.date == today }?.goals ?? [:]
        let recent = days.filter { $0.date >= week && $0.date < today }
        let taggedSugarDays = Set(foodEntries.compactMap { entry -> Date? in
            guard entry.timestamp >= week, entry.timestamp <= now, (entry.sugaryItemCount ?? 0) > 0 else { return nil }
            return calendar.startOfDay(for: entry.timestamp)
        }).count
        let end = calendar.date(byAdding: .day, value: 1, to: ImprovementChecklist.start(for: now, calendar: calendar))
        let until = end?.formatted(.dateTime.weekday(.wide).hour().minute()) ?? "next local noon"
        let hour = calendar.component(.hour, from: now)
        let weights = settings.dailyScoreProfile.weights
        let priorities: [(goal: ActivityMapGoal, score: Double, allowSecond: Bool, choices: [ImprovementChecklist.Item])] =
            ActivityMapGoal.allCases.compactMap { goal in
                let progress = current[goal].flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
                // Sleep is already recorded for the day; its routine advice
                // comes from a pattern across completed days.
                let target = goal == .food ? 0.9 : 1
                if goal != .sleep, let progress, progress >= target { return nil }
                let values = recent.compactMap { $0.goals[goal] }.filter(\.isFinite)
                let below = values.filter { $0 < 0.9 }.count
                let recurring = values.count >= 3 && below >= 2 && below * 2 >= values.count
                if goal == .sleep {
                    guard recurring else { return nil }
                } else {
                    guard progress != nil || recurring else { return nil }
                }

                let weight = switch goal {
                case .sleep: weights.sleep
                case .water: weights.water
                case .food: weights.food
                case .steps, .exercise: weights.movement / 2
                }
                let historical = recurring ? Double(below) / Double(values.count) : 0
                let score = weight * (historical + (progress.map { 1 - $0 } ?? 0))
                let reason = evidence(goal, progress: progress, below: below, sampleCount: values.count,
                                      settings: settings)
                let raw = actions(goal, evidence: reason, settings: settings, progress: progress,
                                  hour: hour, taggedSugarDays: taggedSugarDays, endsToday: end.map { calendar.isDate($0, inSameDayAs: now) } ?? false)
                let available = raw.filter { choice in !checked.contains { $0.id == choice.id } }
                let ranked = learning.rank(available, for: .checklist) { $0.feedback(in: "selection") }
                let fresh = ranked.filter { choice in !previous.contains { $0.id == choice.id } }
                let allowSecond = recurring && Set(ranked.compactMap(\.strategy)).count >= 2
                    && !checked.contains { $0.goal == goal }
                let needed = allowSecond ? 2 : 1
                let choices = fresh.count >= needed ? fresh : ranked
                return choices.isEmpty ? nil : (goal, score, allowSecond, choices)
            }.sorted {
                if $0.score == $1.score { return $0.goal.rawValue < $1.goal.rawValue }
                return $0.score > $1.score
            }

        // Choose across goals first. A second action needs its own strategy.
        // Leave spare slots empty when the evidence does not support them.
        var slots: [ActivityMapGoal] = []
        let capacity = max(0, maximumItems - checked.count)
        for entry in priorities where slots.count < capacity {
            slots.append(entry.goal)
        }
        for entry in priorities where slots.count < capacity && entry.allowSecond {
            slots.append(entry.goal)
        }

        let matchingAssociations = associations.filter { slots.contains($0.goal) }.prefix(2)
        let profile = ["Goal focus: \(settings.dailyScoreProfile.label).", "Checklist ends: \(until).",
                       learning.guidance(for: .checklist)].compactMap { $0 }
        let longTerm = ActivityMapGoal.allCases.filter(slots.contains).compactMap { goal -> String? in
            let earlier = days.filter { $0.date < week }.compactMap { $0.goals[goal] }.filter(\.isFinite)
            guard earlier.count >= 3 else { return nil }
            let below = earlier.filter { $0 < 0.9 }.count
            return "Earlier history: \(goal.title) was below 90% of the goal on \(below) of \(earlier.count) logged days."
        }
        let context = (profile + matchingAssociations.map(\.description)
                       + changes.prefix(1).map(\.description) + longTerm).joined(separator: "\n")
        let catalog = priorities.filter { slots.contains($0.goal) }.flatMap(\.choices)
        return Self(goals: slots, catalog: catalog, context: context)
    }

    private static func evidence(
        _ goal: ActivityMapGoal, progress: Double?, below: Int,
        sampleCount: Int, settings: AppSettings
    ) -> String {
        if let progress, goal != .sleep {
            return switch goal {
            case .steps:
                "\(Int((progress * Double(settings.stepGoal)).rounded()).formatted()) of \(settings.stepGoal.formatted()) steps logged so far today."
            case .water:
                "\(Int((progress * Double(settings.waterGoalBottles)).rounded())) of \(settings.waterGoalBottles) bottles logged so far today."
            case .exercise:
                "\(Int((progress * Double(settings.movementGoalMinutes)).rounded())) of \(settings.movementGoalMinutes) movement minutes logged so far today."
            case .food:
                "Today’s logged food quality score is \(Int((progress * 100).rounded())) out of 100."
            case .sleep:
                ""
            }
        }
        return "\(goal.title) was below 90% of the goal on \(below) of \(sampleCount) logged days in the last seven completed days."
    }

    private static func actions(
        _ goal: ActivityMapGoal, evidence: String, settings: AppSettings,
        progress: Double?, hour: Int, taggedSugarDays: Int, endsToday: Bool
    ) -> [ImprovementChecklist.Item] {
        func item(_ recipe: String, _ category: String, _ action: String, _ doneWhen: String) -> ImprovementChecklist.Item {
            .init(id: "\(goal.rawValue)-\(recipe)", goal: goal, action: action,
                  evidence: evidence, strategy: category, doneWhen: doneWhen)
        }
        let evening = hour >= 21 || hour < 5
        switch goal {
        case .sleep:
            if endsToday {
                return [item("plan-wind-down", "planning ahead",
                             "Before noon, set a reminder for the time you want to wind down tonight.",
                             "The reminder is set.")]
            }
            return [
                item("prepare-wind-down", "planning ahead",
                     "Before you start winding down tonight, put your charger out of reach of the bed.",
                     "The charger is out of reach."),
                item("quiet-period", "planning ahead",
                     "When you get ready for bed, enable a 20-minute quiet period on your phone.",
                     "The quiet period is on.")
            ]
        case .water:
            return [
                item("bottle-at-meal", "planning ahead",
                     "Before your next meal, set your \(settings.bottleSizeMl) mL bottle where you’ll see it.",
                     "Your bottle is beside your meal."),
                item("review-water-log", "logging and checking",
                     evening ? "Before bed, check whether the water log missed any bottles you already finished."
                         : "At your next break, check whether the water log missed any bottles you already finished.",
                     "You reviewed the water log and added any missing bottles.")
            ]
        case .food:
            let addIn = item("add-vegetable", "vegetable add-ins",
                             "When you plan your next meal, choose one vegetable or piece of fruit to add.",
                             "You chose one add-in for the meal.")
            guard taggedSugarDays >= 2 else { return [addIn] }
            let swap = ImprovementChecklist.Item(
                id: "food-swap-sweet-item", goal: .food,
                action: "At your next snack or drink break, try fruit or an unsweetened drink if you’d normally have something sweet.",
                evidence: "Sugary items were recorded on \(taggedSugarDays) days over the past week.",
                strategy: "food swaps", doneWhen: "You made one snack or drink swap."
            )
            return [swap, addIn]
        case .steps:
            if evening {
                return [item("set-out-shoes", "planning ahead", "Before bed, set out the shoes you’ll use for your next short walk.",
                             "The shoes are where you’ll start the walk.")]
            }
            let steps = progress.map { max(1, min(500, Int((Double(settings.stepGoal) * (1 - $0)).rounded()))) }
            return [
                item("walking-break", "walking breaks",
                     steps.map { "At your next break, add up to \($0.formatted()) steps on a familiar route, if it fits." }
                        ?? "At your next break, take a five-minute walk on a familiar route, if it fits.",
                     "You took the walking break."),
                item("plan-route", "planning ahead",
                     "When you check your schedule next, pick a familiar route and a time for a short walk.",
                     "You picked a route and a time.")
            ]
        case .exercise:
            if evening {
                return [item("set-out-gear", "planning ahead", "Before bed, put out what you’ll use for your next planned activity.",
                             "The gear is ready to use.")]
            }
            let minutes = progress.map {
                max(1, min(8, Int((Double(settings.movementGoalMinutes) * (1 - $0)).rounded())))
            } ?? 5
            return [
                item("movement-break", "movement breaks",
                     "At your next free break, spend \(minutes) minutes doing an activity you already enjoy, if it fits.",
                     "You took the movement break."),
                item("plan-movement", "planning ahead",
                     "When you check your schedule next, choose a start time for an activity you already enjoy.",
                     "You picked a start time.")
            ]
        }
    }
}
