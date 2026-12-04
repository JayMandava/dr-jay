import XCTest
@testable import Roastie

final class AppSettingsTests: XCTestCase {
    func testNewSettingsUseGentleFoodSafeDefaults() {
        let settings = AppSettings()

        XCTAssertEqual(settings.roastIntensity, .gentle)
        XCTAssertFalse(settings.foodRoastsEnabled)
        XCTAssertEqual(settings.dailyScoreProfile, .balanced)
    }

    func testLegacySettingsDecodeWithoutNewKeys() throws {
        let data = Data(
            """
            {
              "waterGoalBottles": 5,
              "bottleSizeMl": 500,
              "roastIntensity": "spicy",
              "healthKitEnabled": true,
              "onboardingComplete": true
            }
            """.utf8
        )

        let settings = try JSONDecoder().decode(AppSettings.self, from: data)

        XCTAssertEqual(settings.waterGoalBottles, 5)
        XCTAssertEqual(settings.stepGoal, 8_000)
        XCTAssertEqual(settings.movementGoalMinutes, 30)
        XCTAssertEqual(settings.roastIntensity, .spicy)
        XCTAssertFalse(settings.foodRoastsEnabled)
        XCTAssertEqual(settings.dailyScoreProfile, .balanced)
    }

    func testCustomGoalsAndFoodFocusRoundTrip() throws {
        let settings = AppSettings(stepGoal: 10_000, movementGoalMinutes: 45, dailyScoreProfile: .foodFocus)
        let data = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(AppSettings.self, from: data)

        XCTAssertEqual(restored.stepGoal, 10_000)
        XCTAssertEqual(restored.movementGoalMinutes, 45)
        XCTAssertEqual(restored.dailyScoreProfile, .foodFocus)
    }
}
