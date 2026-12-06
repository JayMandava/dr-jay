import Foundation
import simd

enum ActivityMapGoal: String, CaseIterable, Codable, Sendable {
    case sleep, water, food, steps, exercise

    var title: String { rawValue.capitalized }
}

enum ActivityMapGroup: String, CaseIterable, Codable, Sendable {
    case onTrack, sleep, water, food, steps, exercise

    var title: String {
        self == .onTrack ? "On track" : "\(rawValue.capitalized) shortfall"
    }
}

struct ActivityMapDay: Codable, Equatable, Identifiable, Sendable {
    let date: Date
    let progress: [ActivityMapGoal: Double]
    var id: Date { date }

    var group: ActivityMapGroup {
        let weakest = ActivityMapGoal.allCases.compactMap { goal in
            progress[goal].map { (goal, $0) }
        }.min { $0.1 < $1.1 }
        guard let weakest, weakest.1 < 0.8 else { return .onTrack }
        return ActivityMapGroup(rawValue: weakest.0.rawValue) ?? .onTrack
    }
}

struct ActivityMap: Codable, Sendable {
    struct Point: Codable, Sendable, Identifiable {
        let day: ActivityMapDay
        let group: ActivityMapGroup
        let position: SIMD3<Double>
        var id: Date { day.id }
    }

    struct Note: Codable, Sendable {
        let focus: ActivityMapGroup
        let text: String
        let source: String
        let elapsedSeconds: Double?

        var displayText: String {
            ActivityMap.presentationSentence(text)
        }
    }

    struct GoalInsight: Identifiable, Equatable, Sendable {
        let goal: ActivityMapGoal
        let recorded: Int
        let nearGoal: Int
        let average: Double?
        var id: ActivityMapGoal { goal }

        var detail: String {
            guard let average else { return "No comparable logs yet." }
            let progress = average.formatted(.percent.precision(.fractionLength(0)))
            let days = recorded == 1 ? "recorded day" : "recorded days"
            return "\(progress) average · Near goal on \(nearGoal) of \(recorded) \(days)"
        }
    }

    static func insights(for days: [[ActivityMapGoal: Double]]) -> [GoalInsight] {
        ActivityMapGoal.allCases.map { goal in
            let values = days.compactMap { $0[goal] }.filter(\.isFinite)
            return GoalInsight(goal: goal, recorded: values.count, nearGoal: values.filter { $0 >= 0.9 }.count,
                               average: values.isEmpty ? nil : values.reduce(0, +) / Double(values.count))
        }
    }

    static func presentationSentence(_ text: String) -> String {
        let sentence = text.replacingOccurrences(of: #"\bon[_-]?track\b"#, with: "on track",
                                                  options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = sentence.firstIndex(where: \.isLetter) else { return sentence }
        let end = sentence.index(after: first)
        let punctuation = sentence.last.map { ".!?…".contains($0) } == true ? "" : "."
        return sentence[..<first] + sentence[first].uppercased() + sentence[end...] + punctuation
    }

    let points: [Point]
    let generatedAt: Date
    let note: Note

    static func project(_ days: [ActivityMapDay]) -> [Point] {
        let days = days.filter { !$0.progress.isEmpty }.sorted { $0.date < $1.date }
        let goals = ActivityMapGoal.allCases
        let means = goals.map { goal in
            let values = days.compactMap { $0.progress[goal] }
            return values.reduce(0, +) / Double(max(1, values.count))
        }
        // Center observed values and impute unknowns to the recorded mean.
        // This keeps unknown goals from producing artificial shortfalls.
        let rows = days.map { day in
            zip(goals, means).map { goal, mean in (day.progress[goal] ?? mean) - mean }
        }
        let indices = means.indices
        let covariance = indices.map { a in
            indices.map { b in rows.reduce(0) { $0 + $1[a] * $1[b] } }
        }
        let axes = principalAxes(covariance)
        let projected = rows.map { row in SIMD3(dot(row, axes[0]), dot(row, axes[1]), dot(row, axes[2])) }
        let scale = max(0.25, projected.map { simd_length($0) }.max() ?? 0)
        return zip(days, projected).map { Point(day: $0, group: $0.group, position: $1 / scale) }
    }

    private static func principalAxes(_ covariance: [[Double]]) -> [[Double]] {
        var axes: [[Double]] = []
        let seeds = covariance.indices.sorted { covariance[$0][$0] > covariance[$1][$1] }
        for _ in 0..<3 {
            let candidates = seeds.map { seed -> (vector: [Double], variance: Double) in
                var vector = covariance.indices.map { $0 == seed ? 1.0 : 0.0 }
                for _ in 0..<24 {
                    var next = covariance.map { dot($0, vector) }
                    for axis in axes {
                        let offset = dot(next, axis)
                        next = zip(next, axis).map { $0 - offset * $1 }
                    }
                    let length = sqrt(dot(next, next))
                    if length < 1e-10 { return (Array(repeating: 0, count: covariance.count), 0) }
                    vector = next.map { $0 / length }
                }
                return (vector, dot(vector, covariance.map { dot($0, vector) }))
            }
            axes.append(candidates.max { $0.variance < $1.variance }?.vector ?? [])
        }
        return axes
    }

    private static func dot(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}
