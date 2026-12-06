import Foundation

struct AdvancedAnalysis: Sendable {
    enum Vital: String, CaseIterable, Sendable {
        case pulse, oxygen, stress

        var label: String {
            switch self {
            case .pulse: "Heart rate"
            case .oxygen: "SpO₂"
            case .stress: "Band stress"
            }
        }

        var unit: String { self == .pulse ? " bpm" : self == .oxygen ? "%" : "" }
        var minimumShift: Double { self == .pulse ? 8 : self == .oxygen ? 2 : 8 }

        func readings(_ summary: WearableDaySummary) -> [Int: WearableDaySummary.Reading] {
            switch self {
            case .pulse: summary.heartRateReadings
            case .oxygen: summary.bloodOxygenReadings
            case .stress: summary.stressReadings
            }
        }
    }

    struct Association: Identifiable, Sendable {
        let goal: ActivityMapGoal
        let vital: Vital
        let met: Double
        let missed: Double
        let metDays: Int
        let missedDays: Int

        var id: String { "\(goal.rawValue)-\(vital.rawValue)" }

        var description: String {
            let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
            let near = met.formatted(format) + vital.unit
            let below = missed.formatted(format) + vital.unit
            let timing = goal == .sleep ? "the same day" : "the following morning"
            return "\(vital.label) had an overnight median of \(near) for \(metDays) days at 90% or more of your \(goal.title.lowercased()) goal and \(below) for \(missedDays) days below that mark. Readings were matched to \(timing)."
        }
    }

    struct Change: Identifiable, Sendable {
        let vital: Vital
        let day: Date
        let higher: Bool
        let slots: Int
        var id: String { "\(day.dayKey)-\(vital.rawValue)" }
        var description: String {
            "\(vital.label) ran \(higher ? "higher" : "lower") than your recent readings at similar times across \(slots) recorded slots."
        }
    }

    struct Day: Sendable {
        let date: Date
        let goals: [ActivityMapGoal: Double]
        let wearable: WearableDaySummary?
    }

    let days: [Day]
    let associations: [Association]
    let changes: [Change]

    static func build(_ days: [Day], now: Date = .now, calendar: Calendar = .current) -> Self {
        let today = calendar.startOfDay(for: now)
        let completed = days.filter { $0.date < today }
        let start = calendar.date(byAdding: .day, value: -30, to: today) ?? today
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let recent = days.filter { $0.date >= start && $0.date <= today }
        let changes = recent.filter { $0.date >= yesterday }.sorted { $0.date > $1.date }.flatMap { day in
            findChanges(for: day, baseline: recent.filter { $0.date < day.date })
        }
        return Self(days: days, associations: findAssociations(completed, calendar: calendar), changes: changes)
    }

    private static func findAssociations(_ days: [Day], calendar: Calendar) -> [Association] {
        let byDate = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
        let aligned = days.compactMap { day -> (Day, [Vital: Double])? in
            guard let wearable = day.wearable else { return nil }
            let observations = Vital.allCases.compactMap { vital -> (Vital, Double)? in
                if vital == .stress {
                    guard let reading = wearable.stressReadings[WearableDaySummary.StressPeriod.night.rawValue],
                          calendar.component(.hour, from: reading.time) < 6 else { return nil }
                    return (vital, Double(reading.value))
                }
                let values = vital.readings(wearable).filter { (0..<12).contains($0.key) }.values.map { Double($0.value) }
                guard values.count >= 2, let middle = median(values) else { return nil }
                return (vital, middle)
            }
            return (day, Dictionary(uniqueKeysWithValues: observations))
        }
        return ActivityMapGoal.allCases.flatMap { goal in
            Vital.allCases.compactMap { vital -> Association? in
                let pairs = aligned.compactMap { day, observations -> (Double, Double)? in
                    let prior = calendar.date(byAdding: .day, value: -1, to: day.date)
                    let goalDay = goal == .sleep ? day : prior.flatMap { byDate[$0] }
                    guard let progress = goalDay?.goals[goal], let value = observations[vital] else { return nil }
                    return (progress, value)
                }
                let met = pairs.filter { $0.0 >= 0.9 }.map { $0.1 }
                let missed = pairs.filter { $0.0 < 0.9 }.map { $0.1 }
                guard met.count >= 5, missed.count >= 5, let high = median(met), let low = median(missed),
                      abs(high - low) >= vital.minimumShift else { return nil }
                return Association(goal: goal, vital: vital, met: high, missed: low, metDays: met.count, missedDays: missed.count)
            }
        }.sorted { ($0.metDays + $0.missedDays, $0.id) > ($1.metDays + $1.missedDays, $1.id) }
    }

    private static func findChanges(for day: Day, baseline: [Day]) -> [Change] {
        guard let wearable = day.wearable else { return [] }
        return Vital.allCases.compactMap { vital in
            let prior = baseline.compactMap(\.wearable).map { vital.readings($0) }
            let shifts = vital.readings(wearable).compactMap { slot, reading -> Int? in
                let values = prior.compactMap { $0[slot] }.map { Double($0.value) }
                guard values.count >= 5, let normal = median(values),
                      let spread = median(values.map { abs($0 - normal) }) else { return nil }
                let shift = Double(reading.value) - normal
                guard abs(shift) >= max(vital.minimumShift, 3 * spread) else { return nil }
                return shift > 0 ? 1 : -1
            }
            let high = shifts.filter { $0 == 1 }.count
            let low = shifts.count - high
            guard max(high, low) >= 2, high != low else { return nil }
            return Change(vital: vital, day: day.date, higher: high > low, slots: max(high, low))
        }
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }
}
