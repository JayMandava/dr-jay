import Foundation
import SwiftData
import ActivityKit
import UserNotifications
import WidgetKit

/// Central orchestrator: owns "what day is it, what's logged, what does the
/// Live Activity/widget/notification content say right now." Called from
/// app launch, scene-phase changes, manual logging actions, notification
/// actions, and the daily background refresh task.
@MainActor
final class DayCoordinator {
    static let shared = DayCoordinator()

    private let context: ModelContext
    private let surroundingsBackupEnabled: Bool
    private var wearablePatternReview: Task<Void, Never>?

    private init() {
        self.context = ModelContext(PersistenceController.modelContainer)
        self.surroundingsBackupEnabled = true
    }

    /// Fixture stores must never overwrite the user’s automatic backup.
    init(context: ModelContext) {
        self.context = context
        self.surroundingsBackupEnabled = false
    }

    @discardableResult
    private func saveContext(operation: String) -> Bool {
        do {
            try context.save()
            PersistenceController.excludeStoreFilesFromBackup()
            return true
        } catch {
            AppLogger.report(error, operation: operation, logger: AppLogger.persistence)
            return false
        }
    }

    // MARK: - Today

    @discardableResult
    func todayLog() -> DailyLog {
        let key = Date().dayKey
        let descriptor = FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dayKey == key })
        do {
            if let existing = try context.fetch(descriptor).first {
                return existing
            }
        } catch {
            AppLogger.report(error, operation: "Fetch today's log", logger: AppLogger.persistence)
        }
        let settings = SharedStore.loadSettings()
        let log = DailyLog(dayKey: key, date: Date().startOfDay, waterGoalBottles: settings.waterGoalBottles)
        context.insert(log)
        saveContext(operation: "Create today's log")
        return log
    }

    /// Water bonus: +1 once today's logged bottles reach the goal. Never a core
    /// score or goal adjustment, and it cannot be claimed without the log to prove it.
    @discardableResult
    public func claimSurroundingsWaterBonus() async -> Bool {
        guard SharedStore.loadSettings().surroundingsAwarenessEnabled else { return false }
        return await claimSurroundings { log, now in
            guard log.waterGoalBottles > 0, log.waterBottlesLogged >= log.waterGoalBottles,
                  log.surroundingsBonusEarnedAt == nil else { return nil }
            log.surroundingsBonusEarnedAt = now
            return { log.surroundingsBonusEarnedAt = nil }
        }
    }

    /// Track up to three ideas followed today. The first earns the Food Ideas bonus.
    @discardableResult
    public func claimSurroundingsFoodPick(idea: String) async -> Bool {
        let idea = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idea.isEmpty, idea.count <= 200 else { return false }
        return await setSurroundingsFoodPick(idea: idea, completed: true, day: Date.now.dayKey)
    }

    func setSurroundingsFoodPick(idea: String, completed: Bool, day: String) async -> Bool {
        guard day == Date.now.dayKey, !idea.isEmpty, idea.count <= 200 else { return false }
        return await claimSurroundings { log, _ in
            let previous = log.surroundingsFoodIdeas
            if !completed {
                guard let previous, previous.contains(idea) else { return nil }
                log.surroundingsFoodIdeas = previous.filter { $0 != idea }
                return { log.surroundingsFoodIdeas = previous }
            }
            guard !(previous ?? []).contains(idea),
                  (previous ?? []).count < SurroundingsSuggestion.foodSlotCount else { return nil }
            log.surroundingsFoodIdeas = (previous ?? []) + [idea]
            return { log.surroundingsFoodIdeas = previous }
        }
    }

    /// `apply` mutates the log and returns how to undo it, or nil to decline.
    /// No suspension occurs before saving, so repeated taps cannot claim twice.
    private func claimSurroundings(_ apply: (DailyLog, Date) -> (() -> Void)?) async -> Bool {
        let settings = SharedStore.loadSettings()
        let now = Date()
        let key = now.dayKey
        let existing: DailyLog?
        do {
            existing = try context.fetch(FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dayKey == key })).first
        } catch {
            AppLogger.report(error, operation: "Fetch surroundings bonus day", logger: AppLogger.persistence)
            return false
        }
        let log = existing ?? DailyLog(dayKey: key, date: now.startOfDay, waterGoalBottles: settings.waterGoalBottles)
        guard let undo = apply(log, now) else { return false }
        if existing == nil { context.insert(log) }
        guard saveContext(operation: "Save surroundings bonus") else {
            undo()
            if existing == nil { context.delete(log) }
            return false
        }
        if surroundingsBackupEnabled { persistBackup() }
        return true
    }

    /// Settings only writes the new goal into `AppSettings` — today's
    /// `DailyLog` was already stamped with whatever goal was active when it
    /// was first created, and every "today" surface (widgets, Live Activity,
    /// TodayView, notifications) reads that stamped value, not the settings
    /// one. Without this, changing the goal in Settings silently didn't show
    /// up anywhere until the next day's log was created from scratch.
    func applyWaterGoalChange(_ goal: Int) async {
        let log = todayLog()
        guard log.waterGoalBottles != goal else { return }
        log.waterGoalBottles = goal
        saveContext(operation: "Save water goal change")

        let settings = SharedStore.loadSettings()
        await pushSnapshot(log: log, settings: settings)
        await syncLiveActivity(log: log)
        persistBackup()
    }

    /// Rebuilds today's food summary when the user enables or disables food
    /// roasting so an old roast never remains visible after opting out.
    func applyFoodFeedbackSettings() async {
        let log = todayLog()
        guard !(log.foodEntries ?? []).isEmpty else { return }
        await refreshFoodScore(for: log, settings: SharedStore.loadSettings())
    }

    /// Call on launch, foreground, and daily background refresh: pulls fresh
    /// sleep from the configured source, recomputes the snapshot, and syncs
    /// the Live Activity.
    func refreshToday() async {
        migrateLegacyFoodCorrectionsIfNeeded()
        let log = todayLog()
        let settings = SharedStore.loadSettings()

        // Reconciles today's already-created log against the current
        // settings goal, in case it changed after today's log was stamped
        // (see `applyWaterGoalChange`) — self-healing on every refresh so a
        // goal change always shows up, even without revisiting Settings.
        if log.waterGoalBottles != settings.waterGoalBottles {
            log.waterGoalBottles = settings.waterGoalBottles
            saveContext(operation: "Reconcile today's water goal")
        }

        // A manual entry or self-report is an explicit choice for today's total. Once made,
        // foreground refreshes leave it alone unless the user explicitly
        // chooses the Health total in today’s history.
        if AppConfig.importsWearableSleep {
            updateWearableSleep(in: log, at: .now)
        } else if settings.healthKitEnabled,
                  HealthKitManager.shared.isAvailable,
                  log.sleepSource != "manual",
                  log.sleepSource != "self-report" {
            do {
                if let hours = try await HealthKitManager.shared.sleepHoursLastNight(),
                   !AppConfig.importsWearableSleep, log.dayKey == Date.now.dayKey,
                   log.sleepSource != "manual", log.sleepSource != "self-report" {
                    log.sleepHours = hours
                    log.sleepSource = "healthkit"
                    saveContext(operation: "Save Health sleep data")
                }
            } catch {
                AppLogger.report(error, operation: "Read Health sleep data", logger: AppLogger.health)
            }
        }

        if !(log.foodEntries ?? []).isEmpty,
           log.foodScoreIsCurrent != true || log.foodScoreVersion != FoodScoreCalculator.version {
            await refreshFoodScore(for: log, settings: settings)
        }

        await pushSnapshot(log: log, settings: settings)
        await syncLiveActivity(log: log)
        persistBackup()
        scheduleWearablePatternReview()
    }

    func refreshWearableSleep() async {
        guard AppConfig.importsWearableSleep else { return }
        let log = todayLog()
        guard updateWearableSleep(in: log, at: .now) else { return }
        await pushSnapshot(log: log, settings: SharedStore.loadSettings())
        await syncLiveActivity(log: log)
        persistBackup()
    }

    @discardableResult
    private func updateWearableSleep(in log: DailyLog, at now: Date) -> Bool {
        guard log.dayKey == now.dayKey,
              canImportWearableSleep(into: log),
              let rawID = AppConfig.sharedDefaults.string(forKey: AppConfig.DefaultsKey.wearableBand),
              let bandID = UUID(uuidString: rawID) else { return false }
        do {
            guard let hours = try Fit3History.loadSaved(for: bandID).sleepHours(at: now),
                  hours.isFinite, hours > 0, hours <= 24,
                  log.sleepHours != hours || log.sleepSource != "wearable" else { return false }
            let previous = (log.sleepHours, log.sleepSource)
            log.sleepHours = hours
            log.sleepSource = "wearable"
            guard saveContext(operation: "Save wearable sleep") else {
                (log.sleepHours, log.sleepSource) = previous
                return false
            }
            NotificationManager.invalidateDailySummary(for: log.dayKey)
            return true
        } catch {
            AppLogger.report(error, operation: "Read Fit3 sleep history", logger: AppLogger.persistence)
            return false
        }
    }

    private func canImportWearableSleep(into log: DailyLog) -> Bool {
        log.sleepSource != "manual" && log.sleepSource != "self-report"
            && (log.sleepSource != "healthkit" || (log.sleepCorrections ?? 0) == 0)
    }

    // MARK: - Logging

    func correctTodayMetric(_ correction: DailyMetricCorrection, dayKey: String) async throws {
        let now = Date()
        guard dayKey == now.dayKey else { throw DailyMetricCorrection.Failure.pastDay }
        let log = todayLog()
        try correction.apply(to: log, now: now) { self.saveContext(operation: "Save daily metric correction") }
        NotificationManager.invalidateDailySummary(for: dayKey)

        let settings = SharedStore.loadSettings()
        let kind = correction.field.checkKind
        let met = kind == .water
            ? GoalCalculator.waterMet(bottlesLogged: log.waterBottlesLogged, goal: log.waterGoalBottles)
            : GoalCalculator.sleepMet(hours: log.sleepHours)
        _ = await generateAndRecord(kind: kind, window: currentWindow(settings: settings), met: met,
                                    log: log, settings: settings, useOnDeviceModel: false)
        await pushSnapshot(log: log, settings: settings)
        await syncLiveActivity(log: log)
        persistBackup()
    }

    /// Persist and refresh check-ins before returning a truthful Siri receipt.
    func logWithSiri(_ action: SiriLogAction) async throws -> SiriLogReceipt {
        let settings = SharedStore.loadSettings()
        guard settings.onboardingComplete else { throw SiriLoggingError.onboardingRequired }
        let log = todayLog()
        let receipt = try SiriLogging.perform(
            action, log: log, onboardingComplete: true,
            window: currentWindow(settings: settings),
            save: { self.saveContext(operation: "Save Siri entry") }
        )
        if receipt.changed {
            await refreshMetricCheckIns(log: log)
            // Best effort only: a background Siri invocation may be suspended.
            // The record and receipt do not depend on this task finishing.
            Task { @MainActor in
                guard log.dayKey == Date().dayKey else { return }
                await self.pushSnapshot(log: log, settings: SharedStore.loadSettings())
                guard log.dayKey == Date().dayKey else { return }
                await self.syncLiveActivity(log: log)
                self.persistBackup()
            }
        }
        return receipt
    }

    func siriWaterStatus() throws -> String {
        SiriLogging.waterStatus(log: try siriLogForToday())
    }

    func siriSleepStatus() throws -> String {
        SiriLogging.sleepStatus(log: try siriLogForToday())
    }

    private func siriLogForToday() throws -> DailyLog? {
        let key = Date().dayKey
        do {
            return try context.fetch(FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dayKey == key })).first
        } catch {
            AppLogger.report(error, operation: "Read Siri status", logger: AppLogger.persistence)
            throw SiriLoggingError.readFailed
        }
    }

    @discardableResult
    func logWaterBottle(useOnDeviceModel: Bool = true, dayKey: String? = nil) async -> Bool {
        guard dayKey == nil || dayKey == Date.now.dayKey else { return false }
        let log = todayLog()
        guard log.waterBottlesLogged < Int.max else { return false }
        let previousCount = log.waterBottlesLogged
        let previousTimestamps = log.waterTimestamps
        log.waterBottlesLogged += 1
        log.waterTimestamps.append(.now)
        guard saveContext(operation: "Log water bottle") else {
            log.waterBottlesLogged = previousCount
            log.waterTimestamps = previousTimestamps
            return false
        }
        let settings = SharedStore.loadSettings()
        let window = currentWindow(settings: settings)
        let met = GoalCalculator.waterMet(bottlesLogged: log.waterBottlesLogged, goal: log.waterGoalBottles)
        _ = await generateAndRecord(kind: .water, window: window, met: met, log: log, settings: settings, useOnDeviceModel: useOnDeviceModel)

        await pushSnapshot(log: log, settings: settings)
        await syncLiveActivity(log: log)
        persistBackup()
        return true
    }

    private func creditWearableWater(_ glasses: Int, to log: DailyLog, now: Date) -> Bool {
        let bottles = glasses / 2
        let additional = bottles - max(0, log.wearableWaterBottlesCredited ?? 0)
        guard additional > 0, log.waterBottlesLogged <= Int.max - additional else { return false }
        log.wearableWaterBottlesCredited = bottles
        log.waterBottlesLogged += additional
        if log.dayKey == now.dayKey {
            log.waterTimestamps.append(contentsOf: repeatElement(now, count: additional))
        }
        return true
    }

    /// Free-form manual sleep entry — logged any time, same as water, not
    /// gated to a check-in window. Additive, like water: each call adds to
    /// today's running total and makes manual data authoritative for the rest
    /// of the day.
    @discardableResult
    func logSleepHours(_ additionalHours: Double, useOnDeviceModel: Bool = true) async -> Bool {
        let log = todayLog()
        let previousHours = log.sleepHours
        let previousSource = log.sleepSource
        let total = (log.sleepHours ?? 0) + additionalHours
        log.sleepHours = total
        log.sleepSource = "manual"
        guard saveContext(operation: "Log manual sleep") else {
            log.sleepHours = previousHours
            log.sleepSource = previousSource
            return false
        }
        let settings = SharedStore.loadSettings()
        let window = currentWindow(settings: settings)
        let met = GoalCalculator.sleepMet(hours: total)
        _ = await generateAndRecord(kind: .sleep, window: window, met: met, log: log, settings: settings, useOnDeviceModel: useOnDeviceModel)

        await pushSnapshot(log: log, settings: settings)
        await syncLiveActivity(log: log)
        persistBackup()
        return true
    }

    /// Saves first, then asks the on-device model to assess the entry. If the
    /// model is unavailable or fails, the food remains safely logged with an
    /// explicit unanalyzed verdict.
    @discardableResult
    func logFood(_ description: String) async -> FoodEntry? {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        migrateLegacyFoodCorrectionsIfNeeded()
        let memories = SharedStore.loadFoodCorrectionMemories()
        let exactMemory = FoodMemoryMatcher.exactMatch(for: text, in: memories)
        let relatedMemories = exactMemory == nil
            ? FoodMemoryMatcher.relatedMatches(for: text, in: memories)
            : []

        let log = todayLog()
        var entry: FoodEntry
        do {
            entry = try FoodEntryPersistence.insert(
                description: text, in: log,
                save: { self.saveContext(operation: "Log food entry") }
            )
        } catch {
            return nil
        }
        persistBackup()

        let originalEntry = entry
        let settings = SharedStore.loadSettings()
        await pushSnapshot(log: log, settings: settings)
        guard let assessment = await FoodAnalyzer.analyze(
            text,
            intensity: settings.roastIntensity,
            roastsEnabled: settings.foodRoastsEnabled,
            exactMemory: exactMemory,
            relatedMemories: relatedMemories
        ) else {
            await refreshFoodScore(for: log, settings: settings)
            await pushSnapshot(log: log, settings: settings)
            return (log.foodEntries ?? []).first { $0.id == entry.id }
        }

        entry.verdict = assessment.verdict
        entry.assessment = assessment.explanation
        entry.roast = assessment.roast
        entry.qualityScore = assessment.qualityScore
        entry.usedCorrectionMemory = exactMemory != nil
        entry.caffeineCount = assessment.caffeineCount
        entry.sugaryItemCount = assessment.sugaryItemCount
        guard let updatedEntries = FoodEntryAssessmentUpdate.applying(
            entry, to: originalEntry, in: log.foodEntries ?? []
        ) else {
            return (log.foodEntries ?? []).first { $0.id == entry.id }
        }
        log.foodEntries = updatedEntries
        saveContext(operation: "Save food assessment")
        persistBackup()
        await refreshFoodScore(for: log, settings: settings)
        await pushSnapshot(log: log, settings: settings)
        return entry
    }

    func updateFoodVerdict(
        entryID: UUID,
        dayKey: String,
        verdict: FoodVerdict
    ) async {
        guard verdict != .unanalyzed,
              let log = log(for: dayKey),
              var entries = log.foodEntries,
              let index = entries.firstIndex(where: { $0.id == entryID }),
              entries[index].verdict != verdict
        else { return }

        entries[index].verdict = verdict
        entries[index].assessment = FoodMemoryStore.manualAssessment
        entries[index].qualityScore = FoodScoreCalculator.defaultScore(for: verdict)
        entries[index].wasManuallyCorrected = true
        entries[index].usedCorrectionMemory = false
        if verdict == .healthy {
            entries[index].roast = nil
        }
        log.foodEntries = entries

        let memories = FoodMemoryStore.upserting(
            food: entries[index].text,
            verdict: verdict,
            at: .now,
            in: SharedStore.loadFoodCorrectionMemories()
        )
        SharedStore.saveFoodCorrectionMemories(memories)
        invalidateFoodScore(for: log)
        saveContext(operation: "Correct food verdict")
        persistBackup()
        let settings = SharedStore.loadSettings()
        await refreshFoodScore(for: log, settings: settings)
        if log.dayKey == Date().dayKey { await pushSnapshot(log: log, settings: settings) }
    }

    func deleteFoodEntry(entryID: UUID, dayKey: String) async {
        guard let log = log(for: dayKey), var entries = log.foodEntries else { return }
        entries.removeAll { $0.id == entryID }
        log.foodEntries = entries
        invalidateFoodScore(for: log)
        saveContext(operation: "Delete food entry")
        persistBackup()
        let settings = SharedStore.loadSettings()
        await refreshFoodScore(for: log, settings: settings)
        if log.dayKey == Date().dayKey { await pushSnapshot(log: log, settings: settings) }
    }

    @discardableResult
    func logExercise(_ description: String) async -> ExerciseEntry? {
        guard let entry = ExerciseAnalyzer.entry(from: description) else { return nil }
        let log = todayLog()
        var entries = log.exerciseEntries ?? []
        entries.append(entry)
        log.exerciseEntries = entries
        saveContext(operation: "Log exercise entry")

        let settings = SharedStore.loadSettings()
        await pushSnapshot(log: log, settings: settings)
        persistBackup()
        return entry
    }

    func importWearableWorkouts(_ incoming: [Fit3HealthRecords.Workout]) async {
        let handoff = Fit3Handoff.saved
        guard !handoff.isActive, AppConfig.importsWearableWorkouts else { return }
        let workouts = incoming.filter { handoff.allows(start: $0.start, end: $0.end) }
        guard let earliest = workouts.map(\.start).min() else { return }
        let settings = SharedStore.loadSettings()
        let calendar = Calendar.current
        let earliestDay = calendar.startOfDay(for: earliest).addingTimeInterval(-172_800)
        let logs: [DailyLog]
        do {
            logs = try context.fetch(FetchDescriptor<DailyLog>(predicate: #Predicate { $0.date >= earliestDay }))
        } catch {
            AppLogger.report(error, operation: "Read workout history for wearable import", logger: AppLogger.persistence)
            return
        }
        var byDay = Dictionary(uniqueKeysWithValues: logs.map { ($0.dayKey, $0) })
        var importedIDs = Set(logs.flatMap { ($0.importedWearableWorkoutIDs ?? []) + ($0.exerciseEntries ?? []).map(\.id) })
        var previous: [(log: DailyLog, entries: [ExerciseEntry]?, ids: [UUID]?)] = []
        var inserted: [DailyLog] = []
        for (dayKey, group) in Dictionary(grouping: workouts, by: { $0.start.dayKey }) {
            let entries = group.filter { importedIDs.insert($0.id).inserted }.map(\.exerciseEntry)
            guard let first = entries.first else { continue }
            let log: DailyLog
            if let existing = byDay[dayKey] {
                log = existing
                previous.append((log, log.exerciseEntries, log.importedWearableWorkoutIDs))
            } else {
                log = DailyLog(dayKey: dayKey, date: calendar.startOfDay(for: first.timestamp),
                               waterGoalBottles: settings.waterGoalBottles)
                context.insert(log)
                byDay[dayKey] = log
                inserted.append(log)
            }
            log.exerciseEntries = ((log.exerciseEntries ?? []) + entries).sorted { $0.timestamp < $1.timestamp }
            log.importedWearableWorkoutIDs = (log.importedWearableWorkoutIDs ?? []) + entries.map(\.id)
        }
        guard !previous.isEmpty || !inserted.isEmpty else { return }
        guard saveContext(operation: "Import wearable workouts") else {
            for item in previous {
                item.log.exerciseEntries = item.entries
                item.log.importedWearableWorkoutIDs = item.ids
            }
            for log in inserted { context.delete(log) }
            return
        }
        persistBackup()
        let todayKey = Date.now.dayKey
        if previous.contains(where: { $0.log.dayKey == todayKey }) || inserted.contains(where: { $0.dayKey == todayKey }),
           let today = byDay[todayKey] {
            NotificationManager.invalidateDailySummary(for: todayKey)
            await pushSnapshot(log: today, settings: settings)
        }
    }

    func deleteExerciseEntry(entryID: UUID, dayKey: String) async {
        guard let log = log(for: dayKey), var entries = log.exerciseEntries else { return }
        entries.removeAll { $0.id == entryID }
        log.exerciseEntries = entries
        saveContext(operation: "Delete exercise entry")

        let settings = SharedStore.loadSettings()
        if dayKey == Date().dayKey {
            await pushSnapshot(log: log, settings: settings)
        }
        persistBackup()
    }

    @discardableResult
    func logPresence(category: PresenceCategory, minutes: Int, date: Date, note: String) -> Bool {
        guard (1...1440).contains(minutes), date <= .now else { return false }
        let key = date.dayKey
        let existing: DailyLog?
        do {
            existing = try context.fetch(FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dayKey == key })).first
        } catch {
            AppLogger.report(error, operation: "Fetch Presence day", logger: AppLogger.persistence)
            return false
        }
        let log = existing ?? DailyLog(dayKey: key, date: date.startOfDay, waterGoalBottles: SharedStore.loadSettings().waterGoalBottles)
        let previous = log.presenceEntries
        let entries = previous ?? []
        let summary = PresenceSummary(entries: entries)
        guard summary.soloMinutes + summary.togetherMinutes + minutes <= 1440 else { return false }
        if existing == nil { context.insert(log) }
        log.presenceEntries = entries + [PresenceEntry(
            category: category, minutes: minutes, timestamp: date,
            note: String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        )]
        guard saveContext(operation: "Log Presence") else {
            log.presenceEntries = previous
            if existing == nil { context.delete(log) }
            return false
        }
        persistBackup()
        Haptics.tap()
        return true
    }

    @discardableResult
    func deletePresenceEntry(entryID: UUID, dayKey: String) -> Bool {
        guard let log = log(for: dayKey), let previous = log.presenceEntries else { return false }
        log.presenceEntries = previous.filter { $0.id != entryID }
        guard saveContext(operation: "Delete Presence entry") else {
            log.presenceEntries = previous
            return false
        }
        persistBackup()
        return true
    }

    @discardableResult
    func saveExposure(_ entry: ExposureEntry, dayKey: String) async -> Bool {
        do {
            let log = try ExposureLogStore.save(entry, dayKey: dayKey, context: context,
                                                waterGoal: SharedStore.loadSettings().waterGoalBottles)
            PersistenceController.excludeStoreFilesFromBackup()
            // Refresh the sensitive backup before any suspension in notification/Health work.
            persistBackup()
            NotificationManager.invalidateDailySummary(for: dayKey)
            if dayKey == Date().dayKey { await pushSnapshot(log: log, settings: SharedStore.loadSettings()) }
            return true
        } catch {
            AppLogger.report(error, operation: "Save exposure entry", logger: AppLogger.persistence)
            return false
        }
    }

    @discardableResult
    func deleteExposure(id: UUID, dayKey: String) async -> Bool {
        do {
            guard let log = try ExposureLogStore.delete(id: id, dayKey: dayKey, context: context) else { return false }
            persistBackup()
            NotificationManager.invalidateDailySummary(for: dayKey)
            if dayKey == Date().dayKey { await pushSnapshot(log: log, settings: SharedStore.loadSettings()) }
            return true
        } catch {
            AppLogger.report(error, operation: "Delete exposure entry", logger: AppLogger.persistence)
            return false
        }
    }

    func forgetFoodCorrectionMemory(id: UUID) {
        var memories = SharedStore.loadFoodCorrectionMemories()
        memories.removeAll { $0.id == id }
        SharedStore.saveFoodCorrectionMemories(memories)
        persistBackup()
    }

    private func invalidateFoodScore(for log: DailyLog) {
        // Keep the recognised entries visible while the new entry is assessed.
        log.foodScore = log.foodScoreAggregate.score
        log.foodScoreSummary = nil
        log.foodScoreIsCurrent = false
        log.foodScoreVersion = nil
    }

    private func refreshFoodScore(for log: DailyLog, settings: AppSettings) async {
        let entries = log.foodEntries ?? []
        guard !entries.isEmpty else {
            log.foodScore = nil
            log.foodScoreSummary = nil
            log.foodScoreIsCurrent = true
            log.foodScoreVersion = FoodScoreCalculator.version
            saveContext(operation: "Clear empty food score")
            persistBackup()
            return
        }

        let assessment = await FoodAnalyzer.scoreDay(
            entries: entries,
            intensity: settings.roastIntensity,
            roastsEnabled: settings.foodRoastsEnabled
        )
        // Another log, correction or deletion may have completed while the
        // optional narrative was being generated. Never cache its stale result.
        guard (log.foodEntries ?? []) == entries else { return }
        log.foodScore = assessment?.score
        log.foodScoreSummary = assessment?.summary
        log.foodScoreIsCurrent = true
        log.foodScoreVersion = FoodScoreCalculator.version
        saveContext(operation: "Save daily food score")
        persistBackup()
    }

    private func log(for dayKey: String) -> DailyLog? {
        let descriptor = FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dayKey == dayKey })
        do {
            return try context.fetch(descriptor).first
        } catch {
            AppLogger.report(error, operation: "Fetch food history day", logger: AppLogger.persistence)
            return nil
        }
    }

    func correctTodaySleepFromHealth(dayKey: String) async throws {
        guard dayKey == Date().dayKey else { throw DailyMetricCorrection.Failure.pastDay }
        guard SharedStore.loadSettings().healthKitEnabled, HealthKitManager.shared.isAvailable,
              let hours = try await HealthKitManager.shared.sleepHoursLastNight() else {
            throw DailyMetricCorrection.Failure.noHealthSleep
        }
        try await correctTodayMetric(.sleep(hours, source: .healthkit), dayKey: dayKey)
    }

    /// Quick Yes/No from a notification action — coarser than `logSleepHours`
    /// but still useful for a fast reply without opening the app.
    @discardableResult
    func recordSleepSelfReport(met: Bool, dayKey: String? = nil, useOnDeviceModel: Bool = true) async -> Bool {
        guard dayKey == nil || dayKey == Date.now.dayKey else { return false }
        let log = todayLog()
        guard log.canEstimateSleepFromSelfReport else { return true }
        let previousHours = log.sleepHours
        let previousSource = log.sleepSource
        log.sleepHours = met ? AppConfig.sleepGoalHours : max(0, AppConfig.sleepGoalHours - 2)
        log.sleepSource = "self-report"
        guard saveContext(operation: "Save sleep self-report") else {
            log.sleepHours = previousHours
            log.sleepSource = previousSource
            return false
        }
        let settings = SharedStore.loadSettings()
        let window = currentWindow(settings: settings)
        _ = await generateAndRecord(kind: .sleep, window: window, met: met, log: log, settings: settings, useOnDeviceModel: useOnDeviceModel)

        await pushSnapshot(log: log, settings: settings)
        await syncLiveActivity(log: log)
        persistBackup()
        return true
    }

    private func generateAndRecord(kind: CheckKind, window: CheckInWindow, met: Bool, log: DailyLog, settings: AppSettings, useOnDeviceModel: Bool = true) async -> NudgeMessage {
        let detail = kind == .sleep
            ? GoalCalculator.sleepDetail(hours: log.sleepHours)
            : GoalCalculator.waterDetail(bottlesLogged: log.waterBottlesLogged, goal: log.waterGoalBottles)
        let value = kind == .sleep ? (log.sleepHours ?? 0) : Double(log.waterBottlesLogged)
        let goal = kind == .sleep ? AppConfig.sleepGoalHours : Double(log.waterGoalBottles)

        let context = NudgeContext(kind: kind, window: window, met: met, detail: detail, value: value, goal: goal, streak: streak(), intensity: settings.roastIntensity)
        await refreshMetricCheckIns(log: log)
        let message = await RoastEngine.generate(context, useOnDeviceModel: useOnDeviceModel)

        log.checkIns.append(CheckInRecord(
            window: window, kind: kind, timestamp: .now, met: met,
            message: message.text, wasGeneratedByModel: message.wasGeneratedByModel
        ))
        saveContext(operation: "Save check-in message")
        return message
    }

    // MARK: - Streak

    func streak() -> Int {
        do {
            return StreakCalculator.calculate(
                logs: try context.fetch(FetchDescriptor<DailyLog>())
            ).current
        } catch {
            AppLogger.report(error, operation: "Calculate streak", logger: AppLogger.persistence)
            return 0
        }
    }

    // MARK: - Reset

    /// Wipes every trace of local app state: all history, the shared
    /// snapshot, settings, pending notifications, and any running Live
    /// Activity. Used by the "Reset App Data" action in Settings.
    func resetAllData() async {
        ActivityMapSession.shared.clear()
        FoodIdeasSession.shared.clear()
        ActionLearningStore.shared.clear()
        ImprovementChecklist.shared.clear()
        AdvancedPreferences.reset()
        wearablePatternReview?.cancel()
        wearablePatternReview = nil
        do {
            let logs = try context.fetch(FetchDescriptor<DailyLog>())
            for log in logs { context.delete(log) }
            try context.save()
        } catch {
            AppLogger.report(error, operation: "Reset stored logs", logger: AppLogger.persistence)
        }

        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.snapshot)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.settings)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.foodCorrectionMemories)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.foodMemoryMigrationVersion)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.activityDayKey)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.wearableEnabled)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.wearableBand)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.wearableFrameSizes)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.wearableWaterImport)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.wearableSleepImport)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.wearableWorkoutImport)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.dailyStepSource)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.surroundingsIdeasDay)
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.pendingEveningReminder)

        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()

        for activity in Activity<RoastieActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }

        do {
            try FileManager.default.removeItem(at: BackupManager.fileURL)
        } catch {
            if (error as NSError).code != NSFileNoSuchFileError {
                AppLogger.report(error, operation: "Remove backup during reset", logger: AppLogger.backup)
            }
        }

        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - Backup / restore

    func prepareImprovementChecklist(now: Date = .now, refresh: Bool = false,
                                     background: GenerationBackgroundTask? = nil) async {
        guard AppConfig.sharedDefaults.bool(forKey: AdvancedPreferences.checklistEnabled) else { return }
        do {
            let logs = try context.fetch(FetchDescriptor<DailyLog>())
            await ImprovementChecklist.shared.ensure(logs: logs, settings: SharedStore.loadSettings(), now: now,
                                                     refresh: refresh, background: background)
        } catch {
            AppLogger.report(error, operation: "Read history for improvement checklist", logger: AppLogger.persistence)
        }
    }

    func archiveWearableReadings(_ records: [Fit3HealthRecords.Record], pastSleep: [Date: Double] = [:],
                                 now: Date = .now) throws {
        let summaries = Fit3History.dailySummaries(
            records, includeWater: AppConfig.sharedDefaults.bool(forKey: AppConfig.DefaultsKey.wearableWaterImport), now: now
        )
        let pastSleep = pastSleep.filter { $0.key < now.startOfDay }
        let dates = Set(summaries.keys).union(pastSleep.keys)
        guard !dates.isEmpty else { return }
        let settings = SharedStore.loadSettings()
        var changed = false
        var todayWithNewWater: DailyLog?
        do {
            for date in dates {
                let key = date.dayKey
                let existing = try context.fetch(FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dayKey == key })).first
                let log = existing ?? DailyLog(dayKey: key, date: date, waterGoalBottles: settings.waterGoalBottles)
                if let summary = summaries[date] {
                    let merged = log.wearableSummary?.merging(summary) ?? summary
                    if log.wearableSummary != merged {
                        log.wearableSummary = merged
                        changed = true
                    }
                    if summary.waterEntries != nil, let glasses = merged.waterGlasses,
                       creditWearableWater(glasses, to: log, now: now) {
                        changed = true
                        if key == now.dayKey { todayWithNewWater = log }
                    }
                }
                if let hours = pastSleep[date], canImportWearableSleep(into: log),
                   log.sleepHours != hours || log.sleepSource != "wearable" {
                    log.sleepHours = hours
                    log.sleepSource = "wearable"
                    changed = true
                }
                if existing == nil { context.insert(log) }
            }
            guard changed else { return }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        PersistenceController.excludeStoreFilesFromBackup()
        if surroundingsBackupEnabled {
            persistBackup()
            scheduleWearablePatternReview()
            if let log = todayWithNewWater {
                Task {
                    await refreshMetricCheckIns(log: log)
                    await pushSnapshot(log: log, settings: SharedStore.loadSettings())
                    await syncLiveActivity(log: log)
                }
            }
        }
    }

    private func scheduleWearablePatternReview() {
        guard surroundingsBackupEnabled, AppConfig.sharedDefaults.bool(forKey: AdvancedPreferences.patternNotifications),
              wearablePatternReview == nil else { return }
        wearablePatternReview = Task {
            defer { wearablePatternReview = nil }
            do {
                try await Task.sleep(for: .seconds(4))
                let now = Date.now
                let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: now.startOfDay) ?? now.startOfDay
                let descriptor = FetchDescriptor<DailyLog>(predicate: #Predicate { $0.date >= cutoff })
                let days: [AdvancedAnalysis.Day] = try context.fetch(descriptor).compactMap { log in
                    guard let wearable = log.wearableSummary else { return nil }
                    return .init(date: log.date.startOfDay, goals: [:], wearable: wearable)
                }
                await WearablePatternNotifications.review(days, now: now)
            } catch is CancellationError {
                return
            } catch {
                AppLogger.report(error, operation: "Review wearable history", logger: AppLogger.health)
            }
        }
    }

    /// Rewrites the on-disk JSON backup from the current SwiftData state.
    /// Called after every mutation so the file is never more than one write
    /// stale — this is what "Export" in Settings shares, and what a future
    /// reinstall's "Import" restores from.
    func writeBackupNow() throws {
        let logs = try context.fetch(FetchDescriptor<DailyLog>())
        try BackupManager.write(
            logs,
            foodCorrectionMemories: SharedStore.loadFoodCorrectionMemories(),
            actionFeedback: ActionLearningStore.shared.export
        )
    }

    private func persistBackup() {
        do {
            try writeBackupNow()
        } catch {
            AppLogger.report(error, operation: "Persist automatic backup", logger: AppLogger.backup)
        }
    }

    /// Promotes corrections made before food memory shipped into the durable
    /// memory store exactly once. The version marker prevents a deliberately
    /// forgotten memory from being recreated from an old history row.
    private func migrateLegacyFoodCorrectionsIfNeeded() {
        let version = AppConfig.sharedDefaults.integer(
            forKey: AppConfig.DefaultsKey.foodMemoryMigrationVersion
        )
        guard version < 1 else { return }

        do {
            let logs = try context.fetch(FetchDescriptor<DailyLog>())
            var entries: [FoodEntry] = []
            for log in logs {
                entries.append(contentsOf: log.foodEntries ?? [])
            }
            let inferred = FoodMemoryStore.inferred(from: entries)
            let merged = FoodMemoryStore.merging(
                existing: SharedStore.loadFoodCorrectionMemories(),
                imported: inferred
            )
            SharedStore.saveFoodCorrectionMemories(merged)
            AppConfig.sharedDefaults.set(
                1,
                forKey: AppConfig.DefaultsKey.foodMemoryMigrationVersion
            )
        } catch {
            AppLogger.report(error, operation: "Migrate legacy food corrections", logger: AppLogger.persistence)
        }
    }

    /// Merges a backup payload into the current store: each imported day
    /// overwrites the matching local day (by `dayKey`) if one exists, or is
    /// inserted fresh otherwise. Existing days not present in the backup are
    /// left untouched.
    @discardableResult
    func importBackup(from url: URL) async throws -> Int {
        let payload = try BackupManager.read(from: url)

        for entry in payload.logs {
            let key = entry.dayKey
            let descriptor = FetchDescriptor<DailyLog>(predicate: #Predicate { $0.dayKey == key })
            let log = try context.fetch(descriptor).first ?? {
                let new = DailyLog(dayKey: entry.dayKey, date: entry.date, waterGoalBottles: entry.waterGoalBottles)
                context.insert(new)
                return new
            }()

            BackupManager.restore(entry, into: log)
        }

        let importedMemories = payload.foodCorrectionMemories
            ?? FoodMemoryStore.inferred(from: payload.logs)
        let mergedMemories = FoodMemoryStore.merging(
            existing: SharedStore.loadFoodCorrectionMemories(),
            imported: importedMemories
        )
        SharedStore.saveFoodCorrectionMemories(mergedMemories)
        // Import has already restored or inferred every available memory.
        // Mark migration complete so an intentionally forgotten v5 memory
        // is not recreated from its historical manually corrected row.
        AppConfig.sharedDefaults.set(
            1,
            forKey: AppConfig.DefaultsKey.foodMemoryMigrationVersion
        )

        try context.save()
        try ActionLearningStore.shared.merge(payload.actionFeedback ?? [])
        await refreshToday()
        return payload.logs.count
    }

    // MARK: - Snapshot / Live Activity plumbing

    private func currentWindow(settings: AppSettings) -> CheckInWindow {
        CheckInWindowResolver.closest(to: .now, settings: settings)
    }

    /// Sleep/water messages are derived straight from today's `checkIns` —
    /// the real, persisted source of truth — rather than round-tripped
    /// through the cached JSON snapshot. That cache is only a read-optimized
    /// mirror for the widget/Live Activity processes; deriving from it was
    /// what let a schema change (or any decode hiccup) silently wipe a
    /// perfectly good message even though the underlying log data was fine.
    ///
    /// The Cleared/Flagged status, though, is recomputed live from
    /// `GoalCalculator` every time — not read off the last check-in's `met`
    /// flag. A check-in's `met` is frozen at the moment it was recorded, so
    /// it goes stale the instant the rule or the goal changes (exactly what
    /// happened when water switched from pace-based to full-goal-based:
    /// every already-logged check-in still said "met" under the old rule).
    /// Status badges should always reflect "given today's numbers and
    /// today's rule, right now" — never a frozen historical verdict.
    private func storeSnapshot(log: DailyLog) {
        guard log.dayKey == Date().dayKey else { return }
        let latestSleepCheckIn = log.checkIns.filter { $0.kind == .sleep }.max { $0.timestamp < $1.timestamp }
        let latestWaterCheckIn = log.checkIns.filter { $0.kind == .water }.max { $0.timestamp < $1.timestamp }

        let sleepMessage = latestSleepCheckIn?.message
            ?? log.sleepHours.map { "\(String(format: "%.1f", $0))h logged." }
            ?? "No sleep logged yet."
        let waterMessage = latestWaterCheckIn?.message
            ?? (log.waterBottlesLogged > 0 ? "\(log.waterBottlesLogged) of \(log.waterGoalBottles) bottles logged." : "No water logged yet.")

        let snapshot = TodaySnapshot(
            dayKey: log.dayKey,
            sleepHours: log.sleepHours,
            sleepGoalMet: log.sleepGoalMet,
            waterBottlesLogged: log.waterBottlesLogged,
            waterGoalBottles: log.waterGoalBottles,
            streak: streak(),
            sleepMessage: sleepMessage,
            sleepWasRoast: !GoalCalculator.sleepMet(hours: log.sleepHours),
            waterMessage: waterMessage,
            waterWasRoast: !GoalCalculator.waterMet(bottlesLogged: log.waterBottlesLogged, goal: log.waterGoalBottles),
            updatedAt: .now
        )
        SharedStore.save(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func refreshMetricCheckIns(log: DailyLog) async {
        guard log.dayKey == Date().dayKey else { return }
        storeSnapshot(log: log)
        await NotificationManager.refreshTodayCheckIns(settings: SharedStore.loadSettings())
    }

    func refreshDailySummary() async {
        await pushSnapshot(log: todayLog(), settings: SharedStore.loadSettings())
    }

    private func pushSnapshot(log: DailyLog, settings: AppSettings) async {
        guard log.dayKey == Date().dayKey else { return }
        storeSnapshot(log: log)
        let source = DailyStepSource.selected
        let steps = await stepsForDailySummary(source: source)
        guard log.dayKey == Date().dayKey, source == DailyStepSource.selected else { return }
        let summaryInput = DailySummaryInput(
            sleepHours: log.sleepHours,
            waterBottlesLogged: log.waterBottlesLogged,
            waterGoalBottles: log.waterGoalBottles,
            foodScore: log.foodScoreAggregate.score,
            steps: steps,
            exerciseMinutes: ExerciseAnalyzer.summary(entries: log.exerciseEntries ?? []).scoredMinutes,
            exerciseEntryCount: (log.exerciseEntries ?? []).count,
            exposures: ExposureSummary(entries: log.exposureEntries ?? []),
            foodCoverage: log.foodScoreAggregate,
            stepGoal: settings.stepGoal,
            movementGoalMinutes: settings.movementGoalMinutes
        )
        await NotificationManager.rescheduleAll(
            settings: settings,
            dailySummaryInput: summaryInput
        )
    }

    private func stepsForDailySummary(source: DailyStepSource) async -> Int? {
        do {
            switch source {
            case .appleHealth:
                return try await HealthKitManager.shared.stepsToday()
            case .wearable:
                let defaults = AppConfig.sharedDefaults
                guard defaults.bool(forKey: AppConfig.DefaultsKey.wearableEnabled),
                      let id = defaults.string(forKey: AppConfig.DefaultsKey.wearableBand),
                      let band = UUID(uuidString: id) else { return nil }
                return try Fit3History.loadSaved(for: band).steps(on: .now)
            }
        } catch {
            AppLogger.report(error, operation: "Read \(source.label) steps for daily summary", logger: AppLogger.health)
            return nil
        }
    }

    private func nextCheckInLabel(settings: AppSettings) -> String {
        let hour = Calendar.current.component(.hour, from: .now)
        let upcoming = CheckInWindow.allCases.first { (settings.checkInHours[$0] ?? $0.defaultHour) > hour }
        return upcoming?.label ?? "Tomorrow morning"
    }

    private func syncLiveActivity(log: DailyLog) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let settings = SharedStore.loadSettings()
        guard let snapshot = SharedStore.loadSnapshot() else { return }

        let state = RoastieActivityAttributes.ContentState(
            snapshot: snapshot,
            nextCheckInLabel: nextCheckInLabel(settings: settings)
        )
        let content = ActivityContent(state: state, staleDate: Calendar.current.date(byAdding: .hour, value: 4, to: .now))

        await Self.applyLiveActivity(dayKey: log.dayKey, content: content)
    }

    /// Isolated away from the MainActor deliberately: `Activity.update`/`.end`
    /// run on their own concurrent executor, and keeping this call nonisolated
    /// avoids "sending main-actor-isolated value" races under strict concurrency.
    private nonisolated static func applyLiveActivity(dayKey: String, content: ActivityContent<RoastieActivityAttributes.ContentState>) async {
        if let activity = Activity<RoastieActivityAttributes>.activities.first(where: { $0.attributes.startedDayKey == dayKey }) {
            await activity.update(content)
            return
        }

        // A stale activity from a previous day, if any, should be ended.
        for activity in Activity<RoastieActivityAttributes>.activities {
            await activity.end(content, dismissalPolicy: .immediate)
        }

        do {
            _ = try Activity<RoastieActivityAttributes>.request(
                attributes: RoastieActivityAttributes(startedDayKey: dayKey),
                content: content,
                pushType: nil
            )
        } catch {
            AppLogger.report(error, operation: "Start Live Activity", logger: AppLogger.activity)
        }
    }
}

