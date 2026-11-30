import Foundation

enum Fit3HealthRules {
    static func isBridgeSource(_ name: String) -> Bool {
        name.filter { !$0.isWhitespace }.lowercased() == "fit3bridge"
    }

    static func sleepHours(_ intervals: [DateInterval], within window: DateInterval) -> Double? {
        let clipped = intervals.compactMap { interval -> DateInterval? in
            let start = max(interval.start, window.start)
            let end = min(interval.end, window.end)
            return start < end ? DateInterval(start: start, end: end) : nil
        }.sorted { $0.start < $1.start }

        var end = window.start
        var seconds: TimeInterval = 0
        for interval in clipped where interval.end > end {
            seconds += interval.end.timeIntervalSince(max(end, interval.start))
            end = interval.end
        }
        return seconds > 0 ? seconds / 3600 : nil
    }
}
