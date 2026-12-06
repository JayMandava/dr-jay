import Foundation
import UserNotifications
import XCTest
@testable import Roastie

final class NotificationManagerTests: XCTestCase {
    func testEveningRemindersOnlyScheduleOneOccurrenceOnTheGenerationDay() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(bySettingHour: 15, minute: 0, second: 0, of: .now))
        let evening = try XCTUnwrap(calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now))
        var identifiers = Set<String>()
        for reminder in NotificationManager.EveningReminder.allCases {
            XCTAssertNil(reminder.request(generatedToday: false, now: now, calendar: calendar))
            XCTAssertNil(reminder.request(generatedToday: true, now: evening, calendar: calendar))
            XCTAssertNil(reminder.request(generatedToday: true, now: evening.addingTimeInterval(60), calendar: calendar))
            let request = try XCTUnwrap(reminder.request(generatedToday: true, now: now, calendar: calendar))
            let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
            XCTAssertEqual(trigger.dateComponents.hour, 18)
            XCTAssertEqual(trigger.dateComponents.minute, 0)
            XCTAssertEqual(trigger.dateComponents.day, calendar.component(.day, from: now))
            XCTAssertFalse(trigger.repeats)
            XCTAssertTrue(identifiers.insert(request.identifier).inserted)
            XCTAssertEqual(request.identifier, reminder.request(generatedToday: true, now: now, calendar: calendar)?.identifier)
            XCTAssertEqual(request.content.userInfo[AppConfig.UserInfoKey.destination] as? String, reminder.rawValue)
        }
    }

    func testRefreshedCheckInsReplaceEachWindowWithTheLatestTotals() throws {
        let now = try XCTUnwrap(Calendar.current.date(bySettingHour: 0, minute: 0, second: 0, of: .now))
        let settings = AppSettings()
        var snapshot = TodaySnapshot.placeholder
        snapshot.dayKey = now.dayKey
        snapshot.waterBottlesLogged = 2
        snapshot.sleepHours = 5
        let original = NotificationManager.checkInRequests(settings: settings, days: 1, now: now, snapshot: snapshot)

        snapshot.waterBottlesLogged = 3
        snapshot.sleepHours = 5.5
        let refreshed = NotificationManager.checkInRequests(settings: settings, days: 1, now: now, snapshot: snapshot)

        XCTAssertEqual(refreshed.map(\.identifier), original.map(\.identifier))
        for window in CheckInWindow.allCases {
            let water = try XCTUnwrap(refreshed.first { $0.identifier == "water.\(window.rawValue).\(now.dayKey)" })
            XCTAssertTrue(water.content.body.hasPrefix("3 of 4 bottles logged"))
            let sleep = refreshed.first { $0.identifier == "sleep.\(window.rawValue).\(now.dayKey)" }
            if window == .night {
                XCTAssertNil(sleep)
            } else {
                XCTAssertTrue(try XCTUnwrap(sleep).content.body.hasPrefix("Slept 5.5h"))
                XCTAssertFalse(water.content.body.contains("Flagged"))
            }
        }
    }

    func testCompletedGoalsAreQuietAndMovementUsesTodaysReliableReading() throws {
        let now = Calendar.current.startOfDay(for: .now)
        var snapshot = TodaySnapshot.placeholder
        snapshot.dayKey = now.dayKey
        snapshot.waterBottlesLogged = snapshot.waterGoalBottles
        snapshot.sleepHours = 7
        let requests = NotificationManager.checkInRequests(
            settings: AppSettings(), days: 2, now: now, snapshot: snapshot, summary: input()
        )
        let todays = requests.filter { $0.identifier.hasSuffix(now.dayKey) }
        XCTAssertEqual(todays.map(\.identifier), ["movement.night.\(now.dayKey)"])
        XCTAssertTrue(try XCTUnwrap(todays.first).content.body.contains("steps"))
        XCTAssertEqual(requests.filter { $0.identifier.hasPrefix("movement.") }.count, 1)
        XCTAssertTrue(NotificationManager.checkInRequests(settings: AppSettings(), days: 1, now: now,
                                                          snapshot: snapshot).isEmpty)
    }

    func testReportPreviewUsesTheSharedFocusAndKeepsExposureDetailsPrivate() {
        let settings = AppSettings(dailyScoreProfile: .movementFocus)
        let preview = NotificationManager.reportPreview(input: input(), settings: settings)
        XCTAssertTrue(preview.contains(DailyReportFocus.steps.action))
        let privatePreview = NotificationManager.reportPreview(input: input(exposures: .init(alcoholUnits: 2, cigarettes: 1)),
                                                               settings: settings)
        XCTAssertEqual(privatePreview, "Your daily report is ready. Open Dr Jay to read it.")
    }

    func testQuickActionDayComesFromItsIdentifierAndMatchesThePayload() {
        let content = UNMutableNotificationContent()
        let identifier = "water.morning.2026-12-03"
        XCTAssertEqual(NotificationManager.checkInDayKey(content: content, identifier: identifier, kind: .water), "2026-12-03")
        content.userInfo[AppConfig.UserInfoKey.dayKey] = "2026-12-04"
        XCTAssertNil(NotificationManager.checkInDayKey(content: content, identifier: identifier, kind: .water))
        XCTAssertNil(NotificationManager.checkInDayKey(content: content, identifier: identifier, kind: .sleep))
    }

    private func input(exposures: ExposureSummary = .init()) -> DailySummaryInput {
        DailySummaryInput(sleepHours: 7, waterBottlesLogged: 4, waterGoalBottles: 4, foodScore: 100,
                          steps: 3_000, exerciseMinutes: 30, exerciseEntryCount: 1, exposures: exposures)
    }
}
