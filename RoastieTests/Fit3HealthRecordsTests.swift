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
