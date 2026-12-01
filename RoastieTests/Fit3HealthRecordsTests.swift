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
