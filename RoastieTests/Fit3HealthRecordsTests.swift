import SwiftData
import XCTest
@testable import Roastie

final class Fit3HealthRecordsTests: XCTestCase {
    private let epoch: TimeInterval = 631_152_000
    private let stamp: UInt32 = 1_100_000_000

    func testKnownStepsAndSleepRecords() {
        let stepFields: [(UInt8, UInt32)] = [(5, 0), (1, stamp), (2, stamp + 60), (3, 0), (16, 57), (17, 0),
                                            (18, 0), (19, 0), (20, 0), (21, 57), (22, 30_000)]
        let steps = Data([0x82, 2, 0xE0, 1, 0, 7, 0] + stepFields.flatMap { [$0.0] + le($0.1) } + [23, 0])
        let now = date(stamp + 30_000)
        XCTAssertEqual(Fit3HealthRecords.decode(steps, now: now), [.steps(start: date(stamp), count: 57, end: date(stamp + 60))])
        let sleep = packet(16, fields: [1] + le(stamp) + [2] + le(stamp + 28_800))
        XCTAssertEqual(Fit3HealthRecords.decode(sleep, now: now),
                       [.sleep(DateInterval(start: date(stamp), end: date(stamp + 28_800)))])
    }

    func testHandoffExcludesBackfilledBandReadingsWithEarlierAndLaterReadingsIntact() throws {
        let start = date(stamp)
        let end = date(stamp + 600)
        var handoff = Fit3Handoff()
        handoff.setActive(true, at: start)
        XCTAssertTrue(handoff.isActive)
        XCTAssertFalse(handoff.allows(.heartRate(time: start, bpm: 140)))
        XCTAssertTrue(handoff.allows(.heartRate(time: date(stamp - 1), bpm: 70)))

        handoff.setActive(false, at: end)
        let restored = try JSONDecoder().decode(Fit3Handoff.self, from: JSONEncoder().encode(handoff))
        XCTAssertFalse(restored.isActive)
        XCTAssertFalse(restored.allows(.heartRate(time: start, bpm: 140)))
        XCTAssertFalse(restored.allows(.bloodOxygen(time: date(stamp + 60), percent: 97)))
        XCTAssertFalse(restored.allows(.stress(time: date(stamp + 60), score: 42)))
        XCTAssertFalse(restored.allows(.water(time: date(stamp + 60), id: Data([1]), servings: 1)))
        XCTAssertTrue(restored.allows(.heartRate(time: end, bpm: 72)))
        XCTAssertTrue(restored.hasExcludedReadings(since: start))
        XCTAssertFalse(restored.hasExcludedReadings(since: end))
    }

    func testHandoffRejectsIntervalsThatOverlapEitherBoundary() {
        let start = date(stamp)
        let end = date(stamp + 600)
        let before = date(stamp - 60)
        let after = date(stamp + 660)
        var handoff = Fit3Handoff()
        handoff.setActive(true, at: start)
        handoff.setActive(false, at: end)

        let crossing = DateInterval(start: before, end: after)
        let workout = Fit3HealthRecords.Workout(id: UUID(), start: before, end: after, type: 1001,
                                               durationSeconds: crossing.duration, distanceMeters: nil,
                                               calories: nil, averageHeartRate: nil)
        XCTAssertFalse(handoff.allows(.workout(workout)))
        XCTAssertFalse(handoff.allows(.sleep(crossing)))
        XCTAssertFalse(handoff.allows(.sleepStage(interval: crossing, asleep: true)))
        XCTAssertFalse(handoff.allows(.steps(start: before, count: 100, end: after)))
        XCTAssertTrue(handoff.allows(.steps(start: before, count: 20, end: start)))
        XCTAssertTrue(handoff.allows(.steps(start: end, count: 30, end: after)))
    }

    func testLegacyCachedStepsWithoutAnEndTimeStillDecode() throws {
        let saved = Data(#"{"steps":{"start":0,"count":57}}"#.utf8)
        let step = try JSONDecoder().decode(Fit3HealthRecords.Record.self, from: saved)
        XCTAssertEqual(step, .steps(start: Date(timeIntervalSinceReferenceDate: 0), count: 57))
    }

    func testTimestampedHeartRateAndBloodOxygen() {
        let now = date(stamp)
        XCTAssertEqual(Fit3HealthRecords.decode(packet(10, fields: [2] + le(stamp) + [32, 79]), now: now),
                       [.heartRate(time: now, bpm: 79)])
        XCTAssertEqual(Fit3HealthRecords.decode(packet(112, fields: [2] + le(stamp) + [169, 97]), now: now),
                       [.bloodOxygen(time: now, percent: 97)])
        XCTAssertEqual(Fit3HealthRecords.decode(packet(19, fields: [2] + le(stamp) + [96, 42]), now: now),
                       [.stress(time: now, score: 42)])
    }

    func testLatestBloodOxygenSurvivesDayRolloverAndOtherSyncs() {
        let measuredAt = date(stamp)
        let tomorrow = measuredAt.addingTimeInterval(86_400)
        var history = Fit3History()
        history.merge([.bloodOxygen(time: measuredAt.addingTimeInterval(-60), percent: 96),
                       .bloodOxygen(time: measuredAt, percent: 98)], now: measuredAt)
        history.merge([.heartRate(time: tomorrow, bpm: 75)], now: tomorrow)

        XCTAssertEqual(history.latestBloodOxygen(at: tomorrow)?.percent, 98)
        XCTAssertEqual(history.latestBloodOxygen(at: tomorrow)?.time, measuredAt)
        XCTAssertNil(history.latestBloodOxygen(at: measuredAt.addingTimeInterval(8 * 86_400)))
    }

    func testDailyStepsCombineSamplesAndLeaveMissingDaysUnreported() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.startOfDay(for: date(stamp))
        let next = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: next))
        var history = Fit3History()
        history.merge([.steps(start: start, count: 200), .steps(start: start.addingTimeInterval(60), count: 300),
                       .steps(start: end, count: 700)], now: end)

        XCTAssertEqual(history.dailySteps(in: start..<end, calendar: calendar), [start: 500])
        XCTAssertEqual(history.steps(on: start, calendar: calendar), 500)
        XCTAssertNil(history.steps(on: next, calendar: calendar))
    }

    func testSleepStageRetainsAwakeIntervals() {
        let fields: [(UInt8, UInt32)] = [(1, stamp), (2, stamp + 600), (3, 0), (5, 0),
                                         (82, 40_001), (151, 0), (153, 0)]
        let stage = Data([0x82, 2, 0xE0, 1, 0, 17, 0] +
                         fields.flatMap { [$0.0] + le($0.1) } + [85] + Array(repeating: 0, count: 16))
        let end = date(stamp + 600)
        XCTAssertEqual(Fit3HealthRecords.decode(stage, now: end),
                       [.sleepStage(interval: DateInterval(start: date(stamp), end: end), asleep: false)])
        XCTAssertNil(Fit3HealthRecords.decode(stage.dropLast(), now: end))
    }

    func testVitalBatchWithDeviceInfoFooter() {
        let now = date(stamp)
        let reading = packet(112, fields: [2] + le(stamp) + [169, 97])
        var footer = Data([5, 25, 1, 0, 2, 0, 0, 3, 4, 51])
        for field: UInt8 in [4, 5, 6] { footer.append(contentsOf: [field] + le(0)) }
        footer.append(contentsOf: [7, 1])
        XCTAssertEqual(Fit3HealthRecords.decode(reading + footer, now: now), [.bloodOxygen(time: now, percent: 97)])
        XCTAssertNil(Fit3HealthRecords.decode(reading + footer.dropLast(), now: now))
    }

    func testWorkoutUsesMeasuredDurationAndStableIdentifier() throws {
        let id = UUID(uuidString: "01020304-0506-0708-090A-0B0C0D0E0F10")!
        var fields = [UInt8(0x75)] + Array(UInt8(1)...UInt8(16))
        let values: [(UInt8, UInt32)] = [
            (1, stamp), (2, stamp + 660), (0x12, 600_000), (0x14, 1001),
            (0x13, Float(800).bitPattern), (0x11, Float(42).bitPattern), (0x26, Float(118).bitPattern)
        ]
        for (tag, value) in values { fields += [tag] + le(value) }
        fields += [0x43] + Array(repeating: 0, count: 10)
        fields += [0x2D] + le(4) + [0, 1, 2, 3]
        let bytes = packet(128, fields: fields)
        let now = date(stamp + 700)
        let records = try XCTUnwrap(Fit3HealthRecords.decode(bytes, now: now))
        var history = Fit3History()
        history.merge(records, now: now)
        history.merge(records, now: now)

        XCTAssertEqual(history.workouts.count, 1)
        let entry = try XCTUnwrap(history.workouts.first).exerciseEntry
        XCTAssertEqual(entry.id, id)
        XCTAssertEqual(entry.text, "Walking")
        XCTAssertEqual(entry.durationMinutes, 10)
        XCTAssertEqual(entry.wearableMetrics?.distanceMeters, 800)
        XCTAssertEqual(entry.wearableMetrics?.calories, 42)
        XCTAssertEqual(entry.wearableMetrics?.averageHeartRate, 118)
        XCTAssertNil(Fit3HealthRecords.decode(bytes.dropLast(), now: now))
    }

    func testTwoWaterRecordsAndTheirReplayCountAsOneBottle() throws {
        let now = date(stamp)
        let records = [UInt8(1), 2].flatMap { id -> [UInt8] in
            var fields: [UInt8] = [14, 0, 0x75]
            fields += Array(repeating: id, count: 16)
            let glass = Float(250).bitPattern
            for (tag, value): (UInt8, UInt32) in [(1, stamp), (3, 0), (5, stamp), (0xA1, glass), (0xA2, glass)] {
                fields += [tag] + le(value)
            }
            return fields
        }
        let packet = Data([0x82, 4, 0xE0, 1, 0] + records)
        let readings = try XCTUnwrap(Fit3HealthRecords.decode(packet, now: now))
        var history = Fit3History()
        history.merge(readings, now: now)
        history.merge(readings, now: now)
        XCTAssertEqual(history.waterServings(on: now), 2)
    }

    func testDailyHistoryMergesPartialSyncAndReplay() throws {
        let now = Calendar.current.startOfDay(for: date(stamp)).addingTimeInterval(12 * 3600 + 60)
        let earlier = now.addingTimeInterval(-60)
        let day = now.startOfDay
        let earlierRecords: [Fit3HealthRecords.Record] = [
            .steps(start: earlier, count: 100),
            .water(time: earlier, id: Data([1]), servings: 1),
            .heartRate(time: earlier, bpm: 68)
        ]
        let laterRecords: [Fit3HealthRecords.Record] = [
            .steps(start: now, count: 200),
            .water(time: now, id: Data([2]), servings: 1),
            .heartRate(time: now, bpm: 72),
            .bloodOxygen(time: now, percent: 98)
        ]
        let first = try XCTUnwrap(Fit3History.dailySummaries(earlierRecords, includeWater: true, now: now)[day])
        let second = try XCTUnwrap(Fit3History.dailySummaries(laterRecords, includeWater: true, now: now)[day])
        let merged = first.merging(second).merging(first)
        XCTAssertEqual(merged.steps, 300)
        XCTAssertEqual(merged.waterGlasses, 2)
        XCTAssertEqual(merged.heartRateReadings.values.map(\.value), [72])
        XCTAssertEqual(merged.bloodOxygenReadings.values.map(\.value), [98])
        XCTAssertNil(Fit3History.dailySummaries(earlierRecords, includeWater: false, now: now)[day]?.waterGlasses)
    }

    func testVitalsKeepSeparateHalfHoursAndStressPeriods() throws {
        let day = date(stamp).startOfDay
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        }
        let records: [Fit3HealthRecords.Record] = [
            .heartRate(time: at(10, 27), bpm: 71),
            .heartRate(time: at(10, 5), bpm: 67),
            .bloodOxygen(time: at(10, 8), percent: 98),
            .bloodOxygen(time: at(10, 38), percent: 97),
            .stress(time: at(8), score: 20),
            .stress(time: at(13), score: 24),
            .stress(time: at(20), score: 26)
        ]
        let fresh = try XCTUnwrap(Fit3History.dailySummaries(records, includeWater: false, now: at(23))[day])
        let prior = WearableDaySummary(heartRate: .init(time: at(10, 32), value: 73))
        let merged = fresh.merging(prior)
        XCTAssertEqual(merged.heartRateReadings.mapValues(\.value), [20: 71, 21: 73])
        XCTAssertEqual(merged.bloodOxygenReadings.mapValues(\.value), [20: 98, 21: 97])
        XCTAssertEqual(merged.stressReadings.mapValues(\.value), [0: 20, 1: 24, 2: 26])
    }

    @MainActor
    func testSyncArchivesHistoricalDaysInDailyLog() throws {
        let container = try ModelContainer(for: DailyLog.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let coordinator = DayCoordinator(context: ModelContext(container))
        let earlier = Date.now.addingTimeInterval(-8 * 86_400)
        let records: [Fit3HealthRecords.Record] = [
            .steps(start: earlier, count: 150),
            .bloodOxygen(time: earlier, percent: 97)
        ]
        try coordinator.archiveWearableReadings(records)
        try coordinator.archiveWearableReadings(records)
        let logs = try ModelContext(container).fetch(FetchDescriptor<DailyLog>())
        let day = try XCTUnwrap(logs.first)
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(day.dayKey, earlier.dayKey)
        XCTAssertEqual(Fit3History.archivedSteps(in: logs)[earlier.startOfDay], 150)
        XCTAssertEqual(day.wearableSummary?.bloodOxygenReadings.values.map(\.value), [97])
        XCTAssertEqual(day.waterBottlesLogged, 0)
    }

    @MainActor
    func testLateBandSleepArchivesWakeDayAndPreservesManualSleep() throws {
        let container = try ModelContainer(for: DailyLog.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let coordinator = DayCoordinator(context: context)
        let now = Date.now
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: now.startOfDay))
        let earlier = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: yesterday))
        let manual = DailyLog(dayKey: earlier.dayKey, date: earlier, waterGoalBottles: 4)
        manual.sleepHours = 6
        manual.sleepSource = "manual"
        context.insert(manual)
        try context.save()

        try coordinator.archiveWearableReadings([], pastSleep: [yesterday: 8.5, earlier: 7, now.startOfDay: 1], now: now)
        let logs = try context.fetch(FetchDescriptor<DailyLog>())
        XCTAssertEqual(logs.count, 2)
        XCTAssertEqual(logs.first { $0.dayKey == yesterday.dayKey }?.sleepHours, 8.5)
        XCTAssertEqual(logs.first { $0.dayKey == yesterday.dayKey }?.sleepSource, "wearable")
        XCTAssertEqual(manual.sleepHours, 6)
        XCTAssertEqual(manual.sleepSource, "manual")
    }

    @MainActor
    func testLateWearableBatchArchivesAllReadingsAndCreditsWaterOnce() throws {
        let defaults = AppConfig.sharedDefaults
        let key = AppConfig.DefaultsKey.wearableWaterImport
        let previous = defaults.object(forKey: key)
        defer { defaults.set(previous, forKey: key) }
        defaults.set(false, forKey: key)

        let container = try ModelContainer(for: DailyLog.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let coordinator = DayCoordinator(context: context)
        let now = Date.now
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: now.startOfDay))
        let late = yesterday.addingTimeInterval(21 * 3600)
        let log = DailyLog(dayKey: yesterday.dayKey, date: yesterday, waterGoalBottles: 4)
        log.waterBottlesLogged = 3
        context.insert(log)
        try context.save()

        let first: [Fit3HealthRecords.Record] = [
            .steps(start: late, count: 120),
            .heartRate(time: late, bpm: 68),
            .bloodOxygen(time: late, percent: 98),
            .stress(time: late, score: 25),
            .water(time: late, id: Data([1]), servings: 1)
        ]
        try coordinator.archiveWearableReadings(first, now: now)
        XCTAssertNil(log.wearableSummary?.waterGlasses)
        defaults.set(true, forKey: key)
        try coordinator.archiveWearableReadings(first, now: now)
        XCTAssertEqual(log.waterBottlesLogged, 3)

        let second: [Fit3HealthRecords.Record] = [.water(time: late.addingTimeInterval(600), id: Data([2]), servings: 1)]
        try coordinator.archiveWearableReadings(second, now: now)
        try coordinator.archiveWearableReadings(first + second, now: now)
        XCTAssertEqual(log.waterBottlesLogged, 4)
        XCTAssertEqual(log.wearableWaterBottlesCredited, 1)
        XCTAssertEqual(log.wearableSummary?.waterGlasses, 2)
        XCTAssertEqual(log.wearableSummary?.steps, 120)
        XCTAssertEqual(log.wearableSummary?.heartRateReadings.values.first?.value, 68)
        XCTAssertEqual(log.wearableSummary?.bloodOxygenReadings.values.first?.value, 98)
        XCTAssertEqual(log.wearableSummary?.stressReadings.values.first?.value, 25)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyLog>()), 1)
    }

    func testRejectsUnknownFieldsTruncationDuplicateFieldsAndFutureDates() {
        let now = date(stamp)
        let payload = packet(112, fields: [2] + le(stamp) + [169, 97])
        for size in 0..<payload.count {
            XCTAssertNil(Fit3HealthRecords.decode(Data(payload.prefix(size)), now: now))
        }
        XCTAssertNil(Fit3HealthRecords.decode(packet(112, fields: [2] + le(stamp) + [169, 97, 169, 85]), now: now))
        XCTAssertNil(Fit3HealthRecords.decode(packet(112, fields: [2] + le(stamp + 301) + [169, 97]), now: now))
        XCTAssertNil(Fit3HealthRecords.decode(packet(112, fields: [2] + le(stamp) + [200, 97]), now: now))
        XCTAssertNil(Fit3HealthRecords.decode(payload + Data([0]), now: now))
    }

    private func date(_ seconds: UInt32) -> Date { Date(timeIntervalSince1970: epoch + TimeInterval(seconds)) }

    private func packet(_ type: UInt8, fields: [UInt8]) -> Data {
        Data([0x82, 2, 0xE0, 1, 0, type, 0] + le(UInt32(fields.count)) + fields)
    }

    private func le(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
}
