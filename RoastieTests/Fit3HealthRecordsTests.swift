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
        XCTAssertEqual(Fit3HealthRecords.decode(steps, now: now), [.steps(start: date(stamp), count: 57)])
        let sleep = packet(16, fields: [1] + le(stamp) + [2] + le(stamp + 28_800))
        XCTAssertEqual(Fit3HealthRecords.decode(sleep, now: now),
                       [.sleep(DateInterval(start: date(stamp), end: date(stamp + 28_800)))])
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
