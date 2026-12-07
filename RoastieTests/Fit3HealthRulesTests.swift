import XCTest
@testable import Roastie

final class Fit3HealthRulesTests: XCTestCase {
    func testStepIntervalsFromRepeatedSyncAreCountedOnce() {
        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        var history = Fit3History()
        let first = Fit3HealthRecords.Record.steps(start: start, count: 42)
        history.merge([first], now: now)
        history.merge([first, .steps(start: now, count: 20)], now: now)
        XCTAssertEqual(history.steps(on: now), start == now ? 20 : 62)
    }

    func testSleepClipsToNightAndMergesDuplicateAndOverlappingSamples() throws {
        let night = interval(0, 10)
        let readings = [interval(7, 11), interval(-1, 2), interval(1, 3), interval(1, 3), interval(8, 9)]
        XCTAssertEqual(try XCTUnwrap(Fit3HealthRules.sleepHours(readings, within: night)), 6, accuracy: 0.001)
    }

    func testAbsentOrOutOfWindowSleepIsNotZero() {
        let night = interval(0, 10)
        XCTAssertNil(Fit3HealthRules.sleepHours([], within: night))
        XCTAssertNil(Fit3HealthRules.sleepHours([interval(-4, 0), interval(10, 11)], within: night))
    }

    func testBandSleepAddsAfternoonNapToWakeDayWithoutDoubleCounting() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        func hours(_ start: Double, _ end: Double) -> DateInterval {
            DateInterval(start: today.addingTimeInterval(start * 3600), end: today.addingTimeInterval(end * 3600))
        }

        let overnight: Fit3HealthRecords.Record = .sleep(hours(-2, 6))
        let yesterdayNap: Fit3HealthRecords.Record = .sleep(hours(-10, -9))
        let now = hours(0, 16).end
        var history = Fit3History()
        history.merge([overnight, yesterdayNap], now: now)
        XCTAssertEqual(history.sleepHours(at: hours(0, 9).end, calendar: calendar), 8)

        let nap: Fit3HealthRecords.Record = .sleep(hours(14, 15))
        history.merge([nap, overnight, .sleep(hours(14.5, 15)), .sleep(hours(23, 30))], now: now)
        XCTAssertEqual(history.sleepHours(at: now, calendar: calendar), 9)
        XCTAssertEqual(history.sleepHoursByWakeDay(asOf: now, calendar: calendar)[hours(-24, 0).start], 1)
    }

    func testBandSleepKeepsAwakeStagesOutOfNapTotal() throws {
        let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        func minutes(_ from: Int, _ through: Int) -> DateInterval {
            DateInterval(start: start.addingTimeInterval(Double(from * 60)), end: start.addingTimeInterval(Double(through * 60)))
        }
        let now = minutes(0, 1000).end
        var history = Fit3History()
        history.merge([.sleep(minutes(840, 900)),
                       .sleepStage(interval: minutes(840, 870), asleep: true),
                       .sleepStage(interval: minutes(870, 885), asleep: false),
                       .sleepStage(interval: minutes(885, 900), asleep: true)], now: now)
        XCTAssertEqual(history.sleepHours(at: now), 0.75)
    }

    private func interval(_ start: Double, _ end: Double) -> DateInterval {
        DateInterval(start: Date(timeIntervalSince1970: start * 3600),
                     end: Date(timeIntervalSince1970: end * 3600))
    }
}
