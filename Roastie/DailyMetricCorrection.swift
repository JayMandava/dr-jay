import Foundation

enum DailyMetricCorrection {
    case water(Int), sleep(Double, source: SleepSource = .manual)

    enum SleepSource: String { case manual, healthkit }

    enum Field: String, CaseIterable, Identifiable {
        case water, sleep
        var id: Self { self }
        var title: String { rawValue.capitalized }
        var checkKind: CheckKind { self == .water ? .water : .sleep }

        @MainActor
        func remaining(in log: DailyLog) -> Int {
            let used = self == .water ? log.waterCorrections : log.sleepCorrections
            return DailyMetricCorrection.limit - min(max(used ?? 0, 0), DailyMetricCorrection.limit)
        }
    }

    enum Failure: LocalizedError {
        case pastDay, limitReached, invalidTotal, unchanged, saveFailed, noHealthSleep

        var errorDescription: String? {
            switch self {
            case .pastDay: "You can only edit today’s water and sleep."
            case .limitReached: "You’ve used both edits for this field today."
            case .invalidTotal: "Enter a valid total."
            case .unchanged: "Enter a different total to make a correction."
            case .saveFailed: "Dr Jay couldn’t save the correction. Please try again."
            case .noHealthSleep: "No sleep data is currently available in Health."
            }
        }
    }

    static let limit = 2

    var field: Field {
        switch self {
        case .water: .water
        case .sleep: .sleep
        }
    }

    @MainActor
    func apply(to log: DailyLog, now: Date, save: () -> Bool) throws {
        guard log.dayKey == now.dayKey else { throw Failure.pastDay }
        let remaining = field.remaining(in: log)
        guard remaining > 0 else { throw Failure.limitReached }
        let used = Self.limit - remaining + 1
        switch self {
        case .water(let total):
            guard total >= 0 else { throw Failure.invalidTotal }
            guard total != log.waterBottlesLogged else { throw Failure.unchanged }
            let previous = (log.waterBottlesLogged, log.waterTimestamps, log.waterCorrections, log.surroundingsBonusEarnedAt)
            log.waterBottlesLogged = total
            if total < log.waterTimestamps.count { log.waterTimestamps = Array(log.waterTimestamps.prefix(total)) }
            if total < log.waterGoalBottles { log.surroundingsBonusEarnedAt = nil }
            log.waterCorrections = used
            guard save() else {
                (log.waterBottlesLogged, log.waterTimestamps, log.waterCorrections, log.surroundingsBonusEarnedAt) = previous
                throw Failure.saveFailed
            }
        case .sleep(let hours, let source):
            guard hours.isFinite, (0...24).contains(hours) else { throw Failure.invalidTotal }
            let switchesToHealth = source == .healthkit && log.sleepSource != source.rawValue
            guard hours != log.sleepHours || switchesToHealth else { throw Failure.unchanged }
            let previous = (log.sleepHours, log.sleepSource, log.sleepCorrections)
            log.sleepHours = hours
            log.sleepSource = source.rawValue
            log.sleepCorrections = used
            guard save() else {
                (log.sleepHours, log.sleepSource, log.sleepCorrections) = previous
                throw Failure.saveFailed
            }
        }
    }
}
