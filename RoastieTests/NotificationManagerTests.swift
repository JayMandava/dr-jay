import Foundation
import XCTest
@testable import Roastie

final class NotificationManagerTests: XCTestCase {
    func testRefreshedCheckInsReplaceEachWindowWithTheLatestTotals() throws {
        let now = try XCTUnwrap(Calendar.current.date(bySettingHour: 0, minute: 0, second: 0, of: .now))
        let settings = AppSettings()
        var snapshot = TodaySnapshot.placeholder
        snapshot.dayKey = now.dayKey
        snapshot.waterBottlesLogged = 2
        snapshot.sleepHours = 6
        let original = NotificationManager.checkInRequests(settings: settings, days: 1, now: now, snapshot: snapshot)

        snapshot.waterBottlesLogged = 3
        snapshot.sleepHours = 7.5
        let refreshed = NotificationManager.checkInRequests(settings: settings, days: 1, now: now, snapshot: snapshot)

        XCTAssertEqual(refreshed.map(\.identifier), original.map(\.identifier))
        for window in CheckInWindow.allCases {
            let water = try XCTUnwrap(refreshed.first { $0.identifier == "water.\(window.rawValue).\(now.dayKey)" })
            XCTAssertTrue(water.content.body.hasPrefix("3 of 4 bottles logged"))
            let sleep = try XCTUnwrap(refreshed.first { $0.identifier == "sleep.\(window.rawValue).\(now.dayKey)" })
            XCTAssertTrue(sleep.content.body.hasPrefix("Slept 7.5h"))
        }
    }
}
