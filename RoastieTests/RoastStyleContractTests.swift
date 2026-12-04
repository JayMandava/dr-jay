import XCTest
@testable import Roastie

final class RoastStyleContractTests: XCTestCase {
    func testWaterShortfallRejectsContradictionAndMultipleSentences() {
        XCTAssertNil(RoastStyleContract.validated(
            "The water goal was completed with admirable bureaucratic precision.",
            target: .waterIncomplete, intensity: .gentle
        ))
        XCTAssertNil(RoastStyleContract.validated(
            "Hydration took a holiday. The bottle filed a complaint.",
            target: .waterIncomplete, intensity: .gentle
        ))
    }

    func testActivityTargetsAllowTheirOwnTopic() {
        let walking = "The walking shoes appear to be on administrative leave."
        let workout = "The workout log remains remarkably economical with its minutes."
        XCTAssertEqual(RoastStyleContract.validated(walking, target: .stepsUnderGoal, intensity: .gentle), walking)
        XCTAssertEqual(RoastStyleContract.validated(workout, target: .exerciseUnderGoal, intensity: .gentle), workout)
        XCTAssertNil(RoastStyleContract.validated(walking, target: .exerciseUnderGoal, intensity: .gentle))
        XCTAssertNil(RoastStyleContract.validated(workout, target: .overallBad, intensity: .gentle))
    }
}
