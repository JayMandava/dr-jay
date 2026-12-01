import XCTest
@testable import Roastie

final class DailyMetricCorrectionTests: XCTestCase {
    @MainActor
    func testTwoSuccessfulEditsPerFieldAndPastDaysAreReadOnly() throws {
        let now = Date()
        let day = DailyLog(dayKey: now.dayKey, date: now, waterGoalBottles: 4)
        try DailyMetricCorrection.water(3).apply(to: day, now: now) { true }
        try DailyMetricCorrection.water(2).apply(to: day, now: now) { true }
        XCTAssertThrowsError(try DailyMetricCorrection.water(1).apply(to: day, now: now) { true })
        XCTAssertEqual(day.waterBottlesLogged, 2)
        XCTAssertEqual(DailyMetricCorrection.Field.water.remaining(in: day), 0)

        try DailyMetricCorrection.sleep(7.5).apply(to: day, now: now) { true }
        try DailyMetricCorrection.sleep(6, source: .healthkit).apply(to: day, now: now) { true }
        XCTAssertThrowsError(try DailyMetricCorrection.sleep(8).apply(to: day, now: now) { true })
        XCTAssertEqual(day.sleepHours, 6)
        XCTAssertEqual(day.sleepSource, "healthkit")
        XCTAssertEqual(DailyMetricCorrection.Field.sleep.remaining(in: day), 0)

        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let historical = DailyLog(dayKey: yesterday.dayKey, date: yesterday, waterGoalBottles: 4)
        XCTAssertThrowsError(try DailyMetricCorrection.water(3).apply(to: historical, now: now) { true })
        XCTAssertEqual(historical.waterBottlesLogged, 0)
    }

    @MainActor
    func testUnchangedInvalidAndFailedEditsDoNotUseQuota() throws {
        let now = Date()
        let day = DailyLog(dayKey: now.dayKey, date: now, waterGoalBottles: 4)
        day.waterBottlesLogged = 1
        day.waterTimestamps = [now]
        XCTAssertThrowsError(try DailyMetricCorrection.water(1).apply(to: day, now: now) { true })
        XCTAssertThrowsError(try DailyMetricCorrection.water(0).apply(to: day, now: now) { false })
        XCTAssertEqual(day.waterBottlesLogged, 1)
        XCTAssertEqual(day.waterTimestamps, [now])
        XCTAssertEqual(DailyMetricCorrection.Field.water.remaining(in: day), 2)
        XCTAssertThrowsError(try DailyMetricCorrection.sleep(25).apply(to: day, now: now) { true })
        XCTAssertEqual(DailyMetricCorrection.Field.sleep.remaining(in: day), 2)
    }
}
