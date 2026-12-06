import XCTest
@testable import Roastie

final class ActivityMapTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    func testPersonalBaselineRequiresTwoComparableSlots() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: date)
        let baseline = (1...6).map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            let reading = WearableDaySummary.Reading(time: day, value: 65)
            return AdvancedAnalysis.Day(date: day, goals: [:], wearable: .init(heartRateSlots: [0: reading, 1: reading]))
        }
        let changed = WearableDaySummary.Reading(time: today, value: 77)
        let quiet = AdvancedAnalysis.Day(date: today, goals: [:], wearable: .init(heartRateSlots: [0: changed]))
        let repeated = AdvancedAnalysis.Day(date: today, goals: [:], wearable: .init(heartRateSlots: [0: changed, 1: changed]))
        XCTAssertTrue(AdvancedAnalysis.build(baseline + [quiet], now: today).changes.isEmpty)
        XCTAssertEqual(AdvancedAnalysis.build(baseline + [repeated], now: today).changes.first?.slots, 2)
    }

    func testChecklistDateChangesAtLocalNoon() {
        let calendar = Calendar.current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date)!
        let previous = calendar.date(byAdding: .day, value: -1, to: noon)
        XCTAssertEqual(ImprovementChecklist.start(for: noon.addingTimeInterval(-1)), previous)
        XCTAssertEqual(ImprovementChecklist.start(for: noon), noon)
    }

    func testMovementPairsWithFollowingMorningAndRequiresCoverage() {
        let calendar = Calendar.current
        let now = calendar.startOfDay(for: date)
        let readings = (1...11).map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: now)!
            let pulse = WearableDaySummary.Reading(time: day, value: offset.isMultiple(of: 2) ? 75 : 65)
            return AdvancedAnalysis.Day(date: day, goals: [.exercise: offset.isMultiple(of: 2) ? 1 : 0.5],
                                        wearable: .init(heartRateSlots: [0: pulse, 1: pulse]))
        }
        let association = AdvancedAnalysis.build(readings, now: now).associations.first
        XCTAssertEqual(association?.goal, .exercise)
        XCTAssertEqual(association?.met, 65)
        XCTAssertEqual(association?.missed, 75)
        XCTAssertTrue(AdvancedAnalysis.build(Array(readings.dropLast()), now: now).associations.isEmpty)
    }

    func testProjectionPreservesDatesAndPlacesSimilarDaysCloser() {
        let first = ActivityMapDay(date: date, progress: [.sleep: 1, .water: 1, .steps: 0.2])
        let second = ActivityMapDay(date: date.addingTimeInterval(86_400), progress: [.sleep: 1, .water: 1, .steps: 0.25])
        let third = ActivityMapDay(date: date.addingTimeInterval(172_800), progress: [.sleep: 0.1, .water: 0.2, .steps: 1])
        let points = ActivityMap.project([third, first, second])
        XCTAssertEqual(points.map(\.day), [first, second, third])
        XCTAssertEqual(points[0].day.group, .steps)
        XCTAssertLessThan(distance(points[0].position, points[1].position), distance(points[0].position, points[2].position))
    }

    func testUnknownDataDoesNotBecomeZeroAndIdenticalDaysStayFinite() {
        let first = ActivityMapDay(date: date, progress: [.water: 0.9])
        let second = ActivityMapDay(date: date.addingTimeInterval(86_400), progress: [.water: 0.9])
        let empty = ActivityMapDay(date: date.addingTimeInterval(172_800), progress: [:])
        let points = ActivityMap.project([first, second, empty])
        XCTAssertEqual(points.count, 2)
        XCTAssertNil(points.first?.day.progress[.steps])
        XCTAssertEqual(points.first?.day.group, .onTrack)
        XCTAssertEqual(points.first?.position, SIMD3<Double>.zero)
    }

    func testSavedMapRoundTripRetainsSamplesAndProvider() throws {
        let day = ActivityMapDay(date: date, progress: [.exercise: 0.5])
        let map = ActivityMap(points: ActivityMap.project([day]), generatedAt: date,
                              note: .init(focus: .exercise, text: "exercise was the recorded shortfall", source: "Local analysis", elapsedSeconds: nil))
        let restored = try JSONDecoder().decode(ActivityMap.self, from: JSONEncoder().encode(map))
        XCTAssertEqual(restored.points.first?.day, day)
        XCTAssertEqual(restored.note.focus, .exercise)
        XCTAssertEqual(restored.note.source, "Local analysis")
        XCTAssertEqual(restored.note.displayText, "Exercise was the recorded shortfall.")
    }

    private func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let difference = a - b
        return (difference.x * difference.x + difference.y * difference.y + difference.z * difference.z).squareRoot()
    }
}
