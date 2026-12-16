import Foundation

struct Fit3Handoff: Codable, Equatable {
    private(set) var startedAt: Date?
    private(set) var excluded: [DateInterval] = []

    var isActive: Bool { startedAt != nil }

    static var saved: Self {
        guard let data = AppConfig.sharedDefaults.data(forKey: AppConfig.DefaultsKey.wearableHandoff),
              let state = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return state
    }

    mutating func setActive(_ active: Bool, at date: Date) {
        if active {
            guard startedAt == nil else { return }
            // The band sends timestamps with one-second precision.
            startedAt = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        } else if let start = startedAt {
            excluded.append(DateInterval(start: start, end: max(date, start)))
            startedAt = nil
        }
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        AppConfig.sharedDefaults.set(data, forKey: AppConfig.DefaultsKey.wearableHandoff)
    }

    func allows(_ record: Fit3HealthRecords.Record) -> Bool {
        switch record {
        case .workout(let workout): return allows(start: workout.start, end: workout.end)
        case .sleep(let interval), .sleepStage(let interval, _):
            return allows(start: interval.start, end: interval.end)
        case .steps(let start, _, let end): return allows(start: start, end: end ?? start)
        default: return allows(start: record.timestamp, end: record.timestamp)
        }
    }

    func allows(start: Date, end: Date) -> Bool {
        if let startedAt, (start >= startedAt || end > startedAt) { return false }
        return !excluded.contains { interval in
            interval.duration > 0 && start < interval.end && (end > interval.start || start == interval.start)
        }
    }

    func hasExcludedReadings(since cutoff: Date) -> Bool {
        isActive || excluded.contains { $0.end > cutoff }
    }
}

struct Fit3History: Codable, Equatable {
    typealias Record = Fit3HealthRecords.Record
    private static let retentionInterval: TimeInterval = 7 * 24 * 3600

    private(set) var records: [Record] = []
    private(set) var lastSyncedAt: Date?

    @discardableResult
    mutating func merge(_ incoming: [Record], now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        var unique: [Record.Key: Record] = [:]
        for record in records + incoming where record.timestamp >= cutoff {
            unique[record.key] = record
        }
        records = unique.values.sorted { ($0.timestamp, $0.key.kind.rawValue) < ($1.timestamp, $1.key.kind.rawValue) }
        let hasRecentReadings = incoming.contains { $0.timestamp >= cutoff }
        if hasRecentReadings { lastSyncedAt = now }
        return hasRecentReadings
    }

    func steps(on date: Date, calendar: Calendar = .current) -> Int? {
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return dailySteps(in: start..<end, calendar: calendar)[start]
    }

    func dailySteps(in dates: Range<Date>, calendar: Calendar = .current) -> [Date: Int] {
        records.reduce(into: [:]) { totals, record in
            if case .steps(let start, let count, _) = record, dates.contains(start) {
                totals[calendar.startOfDay(for: start), default: 0] += count
            }
        }
    }

    static func archivedSteps(in logs: [DailyLog], calendar: Calendar = .current) -> [Date: Int] {
        logs.reduce(into: [:]) { totals, log in
            guard let steps = log.wearableSummary?.steps else { return }
            totals[calendar.startOfDay(for: log.date)] = steps
        }
    }

    func sleepHours(at date: Date, calendar: Calendar = .current) -> Double? {
        sleepHoursByWakeDay(asOf: date, calendar: calendar)[calendar.startOfDay(for: date)]
    }

    func sleepHoursByWakeDay(asOf now: Date, calendar: Calendar = .current) -> [Date: Double] {
        // The band can report episodes up to 36 hours long. Near the start
        // of the cache, earlier parts of a day's total may have expired.
        let earliestCompleteDay = now.addingTimeInterval(-Self.retentionInterval + 36 * 3600)
        let episodes = records.compactMap { record -> DateInterval? in
            guard case .sleep(let interval) = record, interval.end <= now,
                  calendar.startOfDay(for: interval.end) >= earliestCompleteDay else { return nil }
            return interval
        }
        let stages = records.compactMap { record -> (interval: DateInterval, asleep: Bool)? in
            guard case .sleepStage(let interval, let asleep) = record else { return nil }
            return (interval, asleep)
        }
        let episodesByDay = Dictionary(grouping: episodes) { calendar.startOfDay(for: $0.end) }
        return episodesByDay.compactMapValues { episodes in
            let intervals = asleepIntervals(in: episodes, stages: stages)
            guard let start = intervals.map(\.start).min(), let end = intervals.map(\.end).max(),
                  let hours = Fit3HealthRules.sleepHours(intervals, within: DateInterval(start: start, end: end)),
                  hours <= 24 else { return nil }
            return hours
        }
    }

    private func asleepIntervals(in episodes: [DateInterval],
                                 stages: [(interval: DateInterval, asleep: Bool)]) -> [DateInterval] {
        episodes.flatMap { episode -> [DateInterval] in
            var edge = episode.start
            var asleep: [DateInterval] = []
            for stage in stages where stage.interval.start < episode.end && stage.interval.end > episode.start {
                let start = max(stage.interval.start, episode.start)
                let end = min(stage.interval.end, episode.end)
                guard start == edge else { return [episode] }
                if stage.asleep { asleep.append(DateInterval(start: start, end: end)) }
                edge = end
            }
            return edge == episode.end ? asleep : [episode]
        }
    }

    func heartRate(on date: Date, calendar: Calendar = .current) -> Int? {
        for record in records.reversed() {
            if case .heartRate(let time, let bpm) = record, calendar.isDate(time, inSameDayAs: date) { return bpm }
        }
        return nil
    }

    func latestBloodOxygen(at date: Date) -> (time: Date, percent: Int)? {
        let earliest = date.addingTimeInterval(-Self.retentionInterval)
        for record in records.reversed() {
            if record.timestamp < earliest { break }
            if case .bloodOxygen(let time, let percent) = record, time <= date { return (time, percent) }
        }
        return nil
    }

    func waterServings(on date: Date, calendar: Calendar = .current) -> Int {
        records.reduce(into: 0) { total, record in
            if case .water(let time, _, let servings) = record, calendar.isDate(time, inSameDayAs: date) {
                total += servings
            }
        }
    }

    static func dailySummaries(_ records: [Record], includeWater: Bool, now: Date) -> [Date: WearableDaySummary] {
        let calendar = Calendar.current
        var days: [Date: WearableDaySummary] = [:]
        for record in records where record.timestamp <= now {
            let day = calendar.startOfDay(for: record.timestamp)
            switch record {
            case .steps(let time, let count, _):
                if days[day]?.stepIntervals == nil { days[day, default: WearableDaySummary()].stepIntervals = [:] }
                days[day]?.stepIntervals?[String(Int(time.timeIntervalSince1970))] = count
            case .water(_, let id, let servings) where includeWater:
                if days[day]?.waterEntries == nil { days[day, default: WearableDaySummary()].waterEntries = [:] }
                days[day]?.waterEntries?[id.base64EncodedString()] = servings
            case .heartRate(let time, let value):
                let reading = WearableDaySummary.Reading(time: time, value: value)
                days[day, default: WearableDaySummary()].record(reading, in: \.heartRateSlots, slot: WearableDaySummary.halfHourSlot(at: time))
            case .bloodOxygen(let time, let value):
                let reading = WearableDaySummary.Reading(time: time, value: value)
                days[day, default: WearableDaySummary()].record(reading, in: \.bloodOxygenSlots, slot: WearableDaySummary.halfHourSlot(at: time))
            case .stress(let time, let value):
                let reading = WearableDaySummary.Reading(time: time, value: value)
                days[day, default: WearableDaySummary()].record(reading, in: \.stressSlots, slot: WearableDaySummary.stressSlot(at: time))
            default:
                break
            }
        }
        return days
    }

    var workouts: [Fit3HealthRecords.Workout] {
        records.compactMap { record in
            guard case .workout(let workout) = record else { return nil }
            return workout
        }
    }

    private static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "Fit3", directoryHint: .isDirectory)
    }

    static func load(for band: UUID) throws -> Self {
        var history = try loadSaved(for: band)
        try history.recoverPending(for: band, now: .now)
        return history
    }

    static func loadSaved(for band: UUID) throws -> Self {
        let file = directory.appending(path: band.uuidString + ".json")
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    func save(for band: UUID) throws {
        try Self.write(self, as: band.uuidString + ".json")
    }

    private struct PendingBatch: Codable {
        let receivedAt: Date
        let payload: Data
    }

    private mutating func recoverPending(for band: UUID, now: Date) throws {
        let name = band.uuidString + ".pending.json"
        let file = Self.directory.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let batches = try JSONDecoder().decode([PendingBatch].self, from: Data(contentsOf: file))
        let handoff = Fit3Handoff.saved
        guard !handoff.isActive else { return }
        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        var remaining: [PendingBatch] = []
        var recovered: [Record] = []
        for batch in batches where batch.receivedAt >= cutoff {
            if let records = Fit3HealthRecords.decode(batch.payload, now: now) {
                recovered.append(contentsOf: records.filter(handoff.allows))
            } else {
                remaining.append(batch)
            }
        }
        if !recovered.isEmpty {
            merge(recovered, now: now)
            try save(for: band)
        }
        if remaining.count != batches.count {
            try Self.write(remaining, as: name)
        }
    }

    static func retainUndecoded(_ payload: Data, for band: UUID, now: Date = .now) throws {
        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        // Unknown batches have no reliable timestamps. Avoid keeping them if the band
        // could be returning history from an excluded period.
        guard !Fit3Handoff.saved.hasExcludedReadings(since: cutoff) else { return }
        let name = band.uuidString + ".pending.json"
        let file = directory.appending(path: name)
        var batches: [PendingBatch] = []
        if FileManager.default.fileExists(atPath: file.path) {
            batches = try JSONDecoder().decode([PendingBatch].self, from: Data(contentsOf: file))
        }
        batches.removeAll { $0.receivedAt < cutoff || $0.payload == payload }
        batches.append(PendingBatch(receivedAt: now, payload: payload))
        var bytes = batches.reduce(0) { $0 + $1.payload.count }
        while bytes > 4 * 1024 * 1024 || batches.count > 32 {
            bytes -= batches.removeFirst().payload.count
        }
        try write(batches, as: name)
    }

    private static func write(_ value: some Encodable, as name: String) throws {
        let folder = Self.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var excludedFolder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excludedFolder.setResourceValues(values)
        let file = folder.appending(path: name)
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func erase() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}

private extension Fit3HealthRecords.Record {
    struct Key: Hashable {
        enum Kind: Int { case steps, sleep, stage, heartRate, stress, oxygen, water, workout }
        let kind: Kind
        let time: Date
        var id: Data? = nil
        var workoutID: UUID? = nil
    }

    var key: Key {
        switch self {
        case .steps(let start, _, _): Key(kind: .steps, time: start)
        case .sleep(let interval): Key(kind: .sleep, time: interval.start)
        case .sleepStage(let interval, _): Key(kind: .stage, time: interval.start)
        case .heartRate(let time, _): Key(kind: .heartRate, time: time)
        case .water(_, let id, _): Key(kind: .water, time: .distantPast, id: id)
        case .stress(let time, _): Key(kind: .stress, time: time)
        case .bloodOxygen(let time, _): Key(kind: .oxygen, time: time)
        case .workout(let workout): Key(kind: .workout, time: .distantPast, workoutID: workout.id)
        }
    }

    var timestamp: Date {
        if case .water(let time, _, _) = self { return time }
        if case .workout(let workout) = self { return workout.end }
        return key.time
    }
}
