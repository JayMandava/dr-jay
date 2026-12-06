import Foundation
import UserNotifications

/// Schedules a rolling week of goal check-ins and exact-time
/// 10 p.m. summaries. Local notifications cannot be modified by a notification
/// service extension at delivery time, so each request is personalized from
/// the latest shared snapshot when it is scheduled. `DayCoordinator` calls
/// this again whenever that snapshot changes.
enum NotificationManager {

    @MainActor private static var isRescheduling = false
    @MainActor private static var pendingSchedule: (settings: AppSettings, input: DailySummaryInput?, dayKey: String)?

    static func dailySummaryIdentifier(for dayKey: String) -> String {
        "daily.summary.\(dayKey)"
    }

    enum EveningReminder: String, CaseIterable {
        case surroundings = "evening.surroundings"
        case checklist = "evening.checklist"

        static let openRequested = Notification.Name("openEveningReminderRequested")

        func identifier(for day: String) -> String { "\(rawValue).\(day)" }

        func request(generatedToday: Bool, now: Date, calendar: Calendar = .current) -> UNNotificationRequest? {
            guard generatedToday,
                  let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now),
                  evening > now else { return nil }
            let content = UNMutableNotificationContent()
            switch self {
            case .surroundings:
                content.title = "Revisit your Food Ideas"
                content.body = "Open today’s ideas and pick one that fits your evening."
            case .checklist:
                content.title = "Revisit your Improvement Checklist"
                content.body = "Check today’s recommendations and choose one step you can take this evening."
            }
            content.sound = .default
            content.userInfo = [AppConfig.UserInfoKey.destination: rawValue]
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: evening),
                repeats: false
            )
            return UNNotificationRequest(identifier: identifier(for: now.dayKey), content: content, trigger: trigger)
        }
    }

    @MainActor
    static func recordSurroundingsIdeasGenerated(now: Date = .now) async {
        let defaults = AppConfig.sharedDefaults
        defaults.set(now.dayKey, forKey: AppConfig.DefaultsKey.surroundingsIdeasDay)
        await syncEveningReminder(.surroundings)
    }

    @MainActor
    static func syncEveningReminder(_ reminder: EveningReminder) async {
        let now = Date.now
        let day = now.dayKey
        let defaults = AppConfig.sharedDefaults
        let eligible: Bool
        switch reminder {
        case .surroundings:
            eligible = SharedStore.loadSettings().surroundingsAwarenessEnabled
                && defaults.string(forKey: AppConfig.DefaultsKey.surroundingsIdeasDay) == day
        case .checklist:
            eligible = defaults.bool(forKey: AdvancedPreferences.checklistEnabled)
                && ImprovementChecklist.shared.windows[day]?.isGenerated == true
        }
        let center = UNUserNotificationCenter.current()
        guard let request = reminder.request(generatedToday: eligible, now: now) else {
            center.removePendingNotificationRequests(withIdentifiers: [reminder.identifier(for: day)])
            return
        }
        do {
            try await center.add(request)
        } catch {
            AppLogger.report(error, operation: "Schedule evening reminder", logger: AppLogger.notifications)
        }
    }

    static func checkInDayKey(content: UNNotificationContent, identifier: String, kind: CheckKind) -> String? {
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == kind.rawValue, CheckInWindow(rawValue: String(parts[1])) != nil else { return nil }
        let date = String(parts[2])
        if let supplied = content.userInfo[AppConfig.UserInfoKey.dayKey] as? String, supplied != date { return nil }
        return date
    }

    /// Invalidate only this day's stale score after a ledger mutation. Removing
    /// pending delivery also closes the gap before asynchronous rescheduling.
    static func invalidateDailySummary(
        for dayKey: String,
        removePending: ([String]) -> Void = {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: $0)
        },
        removeDelivered: ([String]) -> Void = {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0)
        }
    ) {
        let identifiers = [dailySummaryIdentifier(for: dayKey)]
        removePending(identifiers)
        removeDelivered(identifiers)
    }

    static func registerCategories() {
        let sleepYes = UNNotificationAction(identifier: AppConfig.NotificationAction.sleepYes, title: "Yes, within range", options: [])
        let sleepNo = UNNotificationAction(identifier: AppConfig.NotificationAction.sleepNo, title: "No", options: [])
        let sleepCategory = UNNotificationCategory(
            identifier: AppConfig.NotificationCategory.sleepCheck,
            actions: [sleepYes, sleepNo],
            intentIdentifiers: [],
            options: []
        )

        let waterLog = UNNotificationAction(identifier: AppConfig.NotificationAction.waterLog, title: "Log a bottle", options: [])
        let waterLater = UNNotificationAction(identifier: AppConfig.NotificationAction.waterLater, title: "Not yet", options: [])
        let waterCategory = UNNotificationCategory(
            identifier: AppConfig.NotificationCategory.waterCheck,
            actions: [waterLog, waterLater],
            intentIdentifiers: [],
            options: []
        )

        UNUserNotificationCenter.current().setNotificationCategories([sleepCategory, waterCategory])
    }

    static func requestAuthorization() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            AppLogger.report(error, operation: "Request notification authorization", logger: AppLogger.notifications)
            return false
        }
    }

    /// Cancels and reschedules all daily notifications, plus the backup-expiry
    /// reminder, against the current settings. Safe to call
    /// any time settings change — `removeAllPendingNotificationRequests`
    /// wipes everything first, so every scheduled thing has to be re-added
    /// here or it silently stops firing.
    @MainActor
    static func rescheduleAll(
        settings: AppSettings,
        dailySummaryInput: DailySummaryInput? = nil
    ) async {
        // Logging/Health updates can overlap at suspension points. Finish one
        // rebuild at a time, then apply the newest settings and snapshot last.
        pendingSchedule = (settings, dailySummaryInput, Date.now.dayKey)
        guard !isRescheduling else { return }
        isRescheduling = true
        defer { isRescheduling = false }
        while let next = pendingSchedule {
            pendingSchedule = nil
            await rebuild(settings: next.settings, dailySummaryInput: next.input, dayKey: next.dayKey)
        }
    }

    @MainActor
    static func refreshTodayCheckIns(settings: AppSettings) async {
        await scheduleCheckIns(settings: settings, days: 1)
    }

    @MainActor
    private static func rebuild(settings: AppSettings, dailySummaryInput: DailySummaryInput?, dayKey: String) async {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        await scheduleCheckIns(settings: settings, days: 7, summary: dayKey == Date.now.dayKey ? dailySummaryInput : nil)
        await scheduleDailySummaries(input: dayKey == Date.now.dayKey ? dailySummaryInput : nil, settings: settings)
        await scheduleBackupReminder()
        for reminder in EveningReminder.allCases {
            await syncEveningReminder(reminder)
        }
    }

    @MainActor
    private static func scheduleCheckIns(settings: AppSettings, days: Int, summary: DailySummaryInput? = nil) async {
        let now = Date()
        let requests = checkInRequests(settings: settings, days: days, now: now, snapshot: SharedStore.loadSnapshot(), summary: summary)
        let center = UNUserNotificationCenter.current()
        let scheduled = Set(requests.map(\.identifier))
        let skipped = CheckInWindow.allCases.flatMap { window in
            [CheckKind.sleep, .water].map { "\($0.rawValue).\(window.rawValue).\(now.dayKey)" }
        }.filter { !scheduled.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: skipped)
        // Submit the whole snapshot before suspending, so a newer log can
        // replace these IDs without an older rebuild re-adding stale content.
        await withCheckedContinuation { continuation in
            let submissions = DispatchGroup()
            for request in requests {
                submissions.enter()
                center.add(request) { [identifier = request.identifier] error in
                    if let error {
                        AppLogger.report(error, operation: "Schedule check-in \(identifier)", logger: AppLogger.notifications)
                    }
                    submissions.leave()
                }
            }
            submissions.notify(queue: .main) { continuation.resume() }
        }
    }

    static func checkInRequests(
        settings: AppSettings, days: Int, now: Date, snapshot: TodaySnapshot?, summary: DailySummaryInput? = nil
    ) -> [UNNotificationRequest] {
        let calendar = Calendar.current
        let today = snapshot.flatMap {
            $0.dayKey == now.dayKey ? $0 : nil
        }
        var requests: [UNNotificationRequest] = []

        // Never repeat today's progress on a future day.
        for dayOffset in 0..<days {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: now) else { continue }
            for window in CheckInWindow.allCases {
                var components = calendar.dateComponents([.year, .month, .day], from: day)
                components.hour = settings.checkInHours[window] ?? window.defaultHour
                components.minute = 0
                guard let fireDate = calendar.date(from: components), fireDate > now else { continue }
                let snapshot = dayOffset == 0 ? today : nil
                let kinds: [CheckKind] = window == .night ? [.water] : [.sleep, .water]
                for kind in kinds where !goalMet(kind, snapshot: snapshot) {
                    requests.append(checkInRequest(
                        kind: kind,
                        window: window,
                        components: components,
                        dayKey: day.dayKey,
                        category: kind == .sleep ? AppConfig.NotificationCategory.sleepCheck : AppConfig.NotificationCategory.waterCheck,
                        settings: settings,
                        snapshot: snapshot
                    ))
                }
                if window == .night, dayOffset == 0, let summary, let message = movementMessage(summary) {
                    let content = UNMutableNotificationContent()
                    content.title = "Movement check"
                    content.body = message
                    content.sound = .default
                    requests.append(UNNotificationRequest(
                        identifier: "movement.night.\(day.dayKey)", content: content,
                        trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                    ))
                }
            }
        }

        return requests
    }

    private static func goalMet(_ kind: CheckKind, snapshot: TodaySnapshot?) -> Bool {
        guard let snapshot else { return false }
        return switch kind {
        case .sleep: GoalCalculator.sleepMet(hours: snapshot.sleepHours)
        case .water: GoalCalculator.waterMet(bottlesLogged: snapshot.waterBottlesLogged, goal: snapshot.waterGoalBottles)
        }
    }

    private static func movementMessage(_ input: DailySummaryInput) -> String? {
        let stepGoal = max(1, input.stepGoal)
        let exerciseGoal = max(1, input.movementGoalMinutes)
        let steps = input.steps.flatMap { $0 < stepGoal ? $0 : nil }
        let minutes = input.exerciseMinutes.flatMap { $0 < exerciseGoal ? $0 : nil }
        if let steps, Double(steps) / Double(stepGoal) <= (minutes.map { Double($0) / Double(exerciseGoal) } ?? 1) {
            return "\(steps.formatted()) of \(stepGoal.formatted()) steps. Check your progress in Dr Jay."
        }
        if let minutes {
            return "\(minutes) of \(exerciseGoal) exercise minutes. Log any remaining activity in Dr Jay."
        }
        return nil
    }

    static func reportPreview(input: DailySummaryInput, settings: AppSettings) -> String {
        guard input.exposures.isEmpty else { return "Your daily report is ready. Open Dr Jay to read it." }
        let report = DailySummaryCalculator.calculate(input, intensity: settings.roastIntensity,
                                                     profile: settings.dailyScoreProfile,
                                                     foodRoastsEnabled: settings.foodRoastsEnabled)
        return "\(report.score)/100 · \(report.band.rawValue). \(report.focus.action)"
    }

    /// A personalized report is scheduled for today when it has not passed.
    /// Generic fallbacks cover the next six evenings if iOS does not relaunch
    /// the app; any foreground or Health update rebuilds the rolling schedule
    /// with fresh values. This avoids repeating yesterday's metrics forever.
    private static func scheduleDailySummaries(
        input: DailySummaryInput?,
        settings: AppSettings
    ) async {
        let calendar = Calendar.current
        let now = Date()

        for dayOffset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: now) else { continue }
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = 22
            components.minute = 0
            guard let fireDate = calendar.date(from: components), fireDate > now else { continue }

            let content = UNMutableNotificationContent()
            content.title = "Dr Jay’s daily report"
            if dayOffset == 0, let input {
                content.body = reportPreview(input: input, settings: settings)
            } else {
                content.body = "Rounds are over. Open Dr Jay for today’s live report."
            }
            content.sound = .default
            content.interruptionLevel = .active
            content.userInfo = [
                AppConfig.UserInfoKey.destination: AppConfig.NotificationDestination.dailyReport,
            ]

            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(
                identifier: dailySummaryIdentifier(for: day.dayKey),
                content: content,
                trigger: trigger
            )
            do {
                try await UNUserNotificationCenter.current().add(request)
            } catch {
                AppLogger.report(error, operation: "Schedule daily summary", logger: AppLogger.notifications)
            }
        }
    }

    /// Fires once, a day before an actual development signing profile expires.
    /// Distribution builds and missing profiles do not schedule this reminder.
    /// Harmless to call repeatedly — same identifier, same target date each
    /// time, and a past date is simply skipped.
    private static func scheduleBackupReminder() async {
        guard let expiry = AppConfig.provisioningExpiryDate else { return }
        guard let reminderDay = Calendar.current.date(byAdding: .day, value: -1, to: expiry) else { return }

        var components = Calendar.current.dateComponents([.year, .month, .day], from: reminderDay)
        components.hour = 10
        components.minute = 0

        guard let fireDate = Calendar.current.date(from: components), fireDate > .now else { return }

        let content = UNMutableNotificationContent()
        content.title = "Backup reminder"
        content.body = "Your install expires tomorrow. Export a backup in Settings → Data so you don't lose your history."
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: "backup.expiry.reminder", content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            AppLogger.report(error, operation: "Schedule backup reminder", logger: AppLogger.notifications)
        }
    }

    private static func checkInRequest(
        kind: CheckKind,
        window: CheckInWindow,
        components: DateComponents,
        dayKey: String,
        category: String,
        settings: AppSettings,
        snapshot: TodaySnapshot?
    ) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "\(window.label) check — \(kind == .sleep ? "Sleep" : "Water")"
        content.body = statusBody(kind: kind, window: window, settings: settings, snapshot: snapshot)
        content.categoryIdentifier = category
        content.userInfo = [
            AppConfig.UserInfoKey.kind: kind.rawValue,
            AppConfig.UserInfoKey.window: window.rawValue,
            AppConfig.UserInfoKey.dayKey: dayKey,
        ]
        content.interruptionLevel = .active
        content.sound = .default

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)

        let identifier = "\(kind.rawValue).\(window.rawValue).\(dayKey)"
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }

    static func statusBody(kind: CheckKind, window: CheckInWindow, settings: AppSettings, snapshot: TodaySnapshot?) -> String {
        guard let snapshot else {
            return kind == .sleep
                ? "Time for your sleep check. Open Dr Jay for today's status."
                : "Time for your water check. Open Dr Jay for today's status."
        }
        let detail: String
        let met: Bool
        let target: RoastTarget
        switch kind {
        case .sleep:
            guard let hours = snapshot.sleepHours else {
                return "No sleep logged yet. Open Dr Jay to check in."
            }
            detail = GoalCalculator.sleepDetail(hours: hours)
            met = GoalCalculator.sleepMet(hours: hours)
            target = hours > AppConfig.sleepGoalMaxHours ? .sleepOver : (met ? .sleepMet : .sleepUnder)
        case .water:
            detail = GoalCalculator.waterDetail(bottlesLogged: snapshot.waterBottlesLogged, goal: snapshot.waterGoalBottles)
            met = GoalCalculator.waterMet(bottlesLogged: snapshot.waterBottlesLogged, goal: snapshot.waterGoalBottles)
            if window != .night, !met { return "\(capitalized(detail)). Your water goal is still in progress." }
            target = met ? .waterMet : .waterIncomplete
        }
        // Alternate the approved punchlines across windows without model
        // latency or reusing a stale check-in's verdict/message.
        let first = RoastStyleContract.fallback(target: target, intensity: settings.roastIntensity)
        let roast = RoastStyleContract.fallback(
            target: target,
            intensity: settings.roastIntensity,
            excluding: window == .afternoon ? first : nil
        )
        return "\(capitalized(detail)) — \(met ? "Cleared." : "Flagged.") \(roast)"
    }

    private static func capitalized(_ value: String) -> String {
        value.prefix(1).uppercased() + value.dropFirst()
    }
}
