import UIKit
import AppIntents
import UserNotifications
import BackgroundTasks

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        AppConfig.recordInstallDateIfNeeded()
        RoastieShortcuts.updateAppShortcutParameters()
        UNUserNotificationCenter.current().delegate = self
        NotificationManager.registerCategories()

        Task { @MainActor in
            HealthKitManager.shared.startObservingSteps {
                NotificationCenter.default.post(name: .healthStepCountDidChange, object: nil)
                await DayCoordinator.shared.refreshToday()
            }
        }

        BGTaskScheduler.shared.register(forTaskWithIdentifier: AppConfig.dailyRefreshTaskID, using: nil) { task in
            self.handleDailyRefresh(task: task as! BGProcessingTask)
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: AppConfig.improvementRefreshTaskID, using: nil) { task in
            self.handleImprovementRefresh(task: task)
        }

        GenerationBackgroundTask.register()
        return true
    }

    func scheduleDailyRefresh() {
        let request = BGProcessingTaskRequest(identifier: AppConfig.dailyRefreshTaskID)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        request.earliestBeginDate = Calendar.current.date(bySettingHour: 5, minute: 0, second: 0, of: .now.addingTimeInterval(86400))
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            AppLogger.report(error, operation: "Schedule daily background refresh", logger: AppLogger.background)
        }
    }

    @MainActor
    static func scheduleImprovementRefresh() {
        let scheduler = BGTaskScheduler.shared
        guard AppConfig.sharedDefaults.bool(forKey: AdvancedPreferences.checklistEnabled) else {
            scheduler.cancel(taskRequestWithIdentifier: AppConfig.improvementRefreshTaskID)
            return
        }
        let request = BGProcessingTaskRequest(identifier: AppConfig.improvementRefreshTaskID)
        request.earliestBeginDate = Calendar.current.date(byAdding: .day, value: 1, to: ImprovementChecklist.start(for: .now))
        do {
            try scheduler.submit(request)
        } catch {
            AppLogger.report(error, operation: "Schedule improvement checklist", logger: AppLogger.background)
        }
    }

    private func handleImprovementRefresh(task: BGTask) {
        let refresh = Task { @MainActor in
            Self.scheduleImprovementRefresh()
            await DayCoordinator.shared.prepareImprovementChecklist()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { refresh.cancel() }
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BrainDumpModelManager.shared.handleBackgroundEvents(identifier: identifier, completionHandler: completionHandler)
    }

    private func handleDailyRefresh(task: BGProcessingTask) {
        scheduleDailyRefresh() // chain the next one

        let refresh = Task {
            await DayCoordinator.shared.refreshToday()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            refresh.cancel()
        }
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let actionIdentifier = response.actionIdentifier
        let notificationIdentifier = response.notification.request.identifier
        let content = response.notification.request.content
        if actionIdentifier == UNNotificationDefaultActionIdentifier,
           let destination = content.userInfo[AppConfig.UserInfoKey.destination] as? String,
           let reminder = NotificationManager.EveningReminder(rawValue: destination) {
            AppConfig.sharedDefaults.set(reminder.rawValue, forKey: AppConfig.DefaultsKey.pendingEveningReminder)
            completionHandler()
            Task { @MainActor in
                NotificationCenter.default.post(name: NotificationManager.EveningReminder.openRequested, object: nil)
            }
            return
        }
        if actionIdentifier == UNNotificationDefaultActionIdentifier,
           content.userInfo[AppConfig.UserInfoKey.destination] as? String == "activityMap" {
            completionHandler()
            Task { @MainActor in
                AppConfig.sharedDefaults.set(true, forKey: WearablePatternNotifications.pendingOpen)
                NotificationCenter.default.post(name: WearablePatternNotifications.openActivityMap, object: nil)
            }
            return
        }
        let opensDailyReport = actionIdentifier == UNNotificationDefaultActionIdentifier
            && content.userInfo[AppConfig.UserInfoKey.destination] as? String
                == AppConfig.NotificationDestination.dailyReport

        if opensDailyReport {
            AppConfig.sharedDefaults.set(true, forKey: AppConfig.DefaultsKey.pendingDailyReportPresentation)
            completionHandler()
            Task { @MainActor in
                NotificationCenter.default.post(name: .openDailyReportRequested, object: nil)
            }
            return
        }

        switch actionIdentifier {
        case AppConfig.NotificationAction.waterLater,
             UNNotificationDismissActionIdentifier,
             UNNotificationDefaultActionIdentifier:
            // Scene activation already refreshes Today; returning immediately
            // keeps UIKit's notification completion out of the app's long
            // HealthKit, persistence, and scheduling refresh path.
            completionHandler()

        case AppConfig.NotificationAction.sleepYes, AppConfig.NotificationAction.sleepNo, AppConfig.NotificationAction.waterLog:
            let kind: CheckKind = actionIdentifier == AppConfig.NotificationAction.waterLog ? .water : .sleep
            let dayKey = NotificationManager.checkInDayKey(content: content, identifier: notificationIdentifier, kind: kind)
            Task { @MainActor in
                defer { completionHandler() }
                let center = UNUserNotificationCenter.current()
                guard let dayKey, dayKey == Date.now.dayKey else {
                    center.removeDeliveredNotifications(withIdentifiers: [notificationIdentifier])
                    return
                }
                let saved: Bool
                switch kind {
                case .sleep:
                    let met = actionIdentifier == AppConfig.NotificationAction.sleepYes
                    saved = await DayCoordinator.shared.recordSleepSelfReport(met: met, dayKey: dayKey, useOnDeviceModel: false)
                case .water:
                    saved = await DayCoordinator.shared.logWaterBottle(useOnDeviceModel: false, dayKey: dayKey)
                }
                if saved { center.removeDeliveredNotifications(withIdentifiers: [notificationIdentifier]) }
            }
        default:
            completionHandler()
        }
    }
}

