import XCTest
@testable import Roastie

final class Fit3HealthRulesTests: XCTestCase {
    func testRecognizesBothBridgeDisplayNames() {
        XCTAssertTrue(Fit3HealthRules.isBridgeSource("Fit3Bridge"))
        XCTAssertTrue(Fit3HealthRules.isBridgeSource("Fit3 Bridge"))
    }

    func testDoesNotAttributeOtherSourcesToTheBand() {
        for name in ["iPhone", "Apple Watch", "Samsung Health", "Fit3 Bridge Demo", ""] {
            XCTAssertFalse(Fit3HealthRules.isBridgeSource(name))
        }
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

    private func interval(_ start: Double, _ end: Double) -> DateInterval {
        DateInterval(start: Date(timeIntervalSince1970: start * 3600),
                     end: Date(timeIntervalSince1970: end * 3600))
    }
}
