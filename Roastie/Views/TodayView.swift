import SwiftUI
import SwiftData
import UIKit

struct TodayView: View {
    @Binding var settings: AppSettings
    @Binding var appearance: AppAppearance
    @Binding var theme: AppTheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Query(sort: \DailyLog.date, order: .reverse) private var logs: [DailyLog]
    @State private var surroundingsWeather = SurroundingsWeatherService()
    @State private var foodIdeas = FoodIdeasSession.shared
    @State private var foodIdeasToast: FoodIdeasToast?

    private struct FoodIdeasToast: Identifiable {
        let id = UUID()
        let message: String
    }
    /// Bottles still to log when weather was last checked; in memory only.
    @State private var waterRemainingAtCheck: Int?
    @State private var showSettings = false
    @State private var showFoodIdeas = false
    @State private var showSleepSheet = false
    @State private var showFoodSheet = false
    @State private var showExerciseSheet = false
    @State private var showPresenceSheet = false
    @State private var showBrainDump = false
    @State private var showActivityMap = false
    @State private var pendingAnalysisAction: ActivityMapGoal?
    @State private var scrollDestination: String?
    @State private var isLoggingWater = false
    @State private var loggedFoodResult: FoodEntry?
    @State private var foodFeedback: FoodFeedback?
    @State private var healthStepCount: Int?
    @State private var isLoadingSteps = false
    @State private var stepLoadFinished = false
    @State private var showDailyReport = false
    @State private var reportResult: DailySummaryResult?
    @State private var reportCommentary: ReportCommentary?
    @State private var isGeneratingReport = false
    @State private var commentaryModels = BrainDumpModelManager.shared
    @State private var fit3Monitor = Fit3BluetoothMonitor()
    @AppStorage(AppConfig.DefaultsKey.wearableEnabled, store: AppConfig.sharedDefaults) private var wearableEnabled = false
    @AppStorage(AppConfig.DefaultsKey.wearableBand, store: AppConfig.sharedDefaults) private var rememberedBand = ""
    @AppStorage(AppConfig.DefaultsKey.dailyStepSource, store: AppConfig.sharedDefaults) private var stepSource = DailyStepSource.appleHealth
    @AppStorage(AdvancedPreferences.checklistEnabled, store: AppConfig.sharedDefaults) private var checklistEnabled = false
    @State private var improvementChecklist = ImprovementChecklist.shared

    private var today: DailyLog? { logs.first { $0.dayKey == Date().dayKey } }

    private var stepCount: Int? {
        switch stepSource {
        case .appleHealth:
            return healthStepCount
        case .wearable:
            guard wearableEnabled, let band = UUID(uuidString: rememberedBand),
                  fit3Monitor.historyBand == band else { return nil }
            return fit3Monitor.history.steps(on: .now)
        }
    }

    private var stepStatus: String? {
        switch stepSource {
        case .appleHealth:
            return isLoadingSteps || !stepLoadFinished ? "Reading steps…" : nil
        case .wearable:
            return wearableEnabled && fit3Monitor.syncStatus == .syncing ? "Reading steps…" : nil
        }
    }

    private var surroundingsHydration: SurroundingsHydration {
        SurroundingsHydration(
            goalBottles: today?.waterGoalBottles ?? settings.waterGoalBottles,
            bottlesLogged: today?.waterBottlesLogged ?? 0,
            bottleSizeMl: settings.bottleSizeMl
        )
    }

    /// The water bonus needs the bottles that were left at the check to be logged afterwards.
    private func claimWaterBonusIfFinished() {
        guard settings.surroundingsAwarenessEnabled, (waterRemainingAtCheck ?? 0) > 0,
              surroundingsWeather.snapshot?.isUsable(at: .now) == true,
              let today, today.surroundingsBonusEarnedAt == nil,
              today.waterGoalBottles > 0, today.waterBottlesLogged >= today.waterGoalBottles
        else { return }
        Task { await DayCoordinator.shared.claimSurroundingsWaterBonus() }
    }
    private var streakStats: StreakStats { StreakCalculator.calculate(logs: logs) }
    private var foodExposureTotals: FoodExposureTotals {
        FoodExposureCalculator.totals(entries: today?.foodEntries ?? [])
    }
    private var exerciseSummary: ExerciseSummary {
        ExerciseAnalyzer.summary(entries: today?.exerciseEntries ?? [])
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 20) {
                    goalRings
                        .padding(.top, 8)
                        .id("daily-goal-rings")

                    GlassEffectContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            Button {
                                Haptics.tap()
                                showSleepSheet = true
                            } label: {
                                Label("Log Sleep", systemImage: "moon.zzz.fill")
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .tint(DrJayTheme.sleep)

                            Button {
                                Haptics.tap()
                                isLoggingWater = true
                                Task {
                                    await DayCoordinator.shared.logWaterBottle()
                                    isLoggingWater = false
                                }
                            } label: {
                                Label(isLoggingWater ? "Logging…" : "Log Bottle", systemImage: "drop.fill")
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .tint(DrJayTheme.water)
                            .disabled(isLoggingWater)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .id("daily-goal-logging")

                    if let latest = today?.checkIns.last {
                        LatestMessageCard(record: latest)
                        if let earlier = today?.checkIns.dropLast(), !earlier.isEmpty {
                            DisclosureGroup("Earlier check-ins") {
                                CheckInTimeline(checkIns: earlier.sorted { $0.timestamp > $1.timestamp })
                                    .padding(.top, 8)
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(16)
                            .clinicalCard()
                        }
                    }

                    FoodScoreCard(
                        aggregate: today?.foodScoreAggregate ?? FoodScoreCalculator.aggregate(entries: []),
                        summary: today?.foodScoreSummary,
                        isCurrent: today?.foodScoreIsCurrent == true,
                        hasEntries: !(today?.foodEntries ?? []).isEmpty,
                        roastsEnabled: settings.foodRoastsEnabled,
                        onLogFood: {
                            Haptics.tap()
                            showFoodSheet = true
                        }
                    )

                    HStack {
                        CounterTileView(
                            value: exposureValue(foodExposureTotals.caffeineCount),
                            color: DrJayTheme.muted,
                            icon: "cup.and.saucer.fill",
                            title: "Caffeine",
                            subtitle: exposureSubtitle
                        )
                        CounterTileView(
                            value: exposureValue(foodExposureTotals.sugaryItemCount),
                            color: DrJayTheme.roast,
                            icon: "birthday.cake.fill",
                            title: "Sugary items",
                            subtitle: exposureSubtitle
                        )
                    }

                    Button {
                        Haptics.tap()
                        showExerciseSheet = true
                    } label: {
                        Label("Log Exercise", systemImage: "figure.run")
                            .font(.subheadline.weight(.semibold))
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .tint(DrJayTheme.primary)

                    Fit3VitalsCard(monitor: fit3Monitor, enabled: wearableEnabled)

                    PresenceCard(summary: PresenceSummary(entries: today?.presenceEntries ?? [])) {
                        Haptics.tap()
                        showPresenceSheet = true
                    }

                    let toolLayout = dynamicType.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                    toolLayout {
                        TodayToolCard(title: "Brain Dump", subtitle: "Nothing is saved", icon: "brain.head.profile") {
                            Haptics.tap()
                            showBrainDump = true
                        }
                        TodayToolCard(title: "Activity Map", subtitle: "Explore your history", icon: "point.3.connected.trianglepath.dotted") {
                            Haptics.tap()
                            showActivityMap = true
                        }
                    }

                    if checklistEnabled {
                        ImprovementChecklistCard()
                            .id(NotificationManager.EveningReminder.checklist.rawValue)
                    }

                    Button {
                        Haptics.tap()
                        showDailyReport = true
                        Task { await generateDailyReport() }
                    } label: {
                        Label("Generate Today’s Report", systemImage: "chart.bar.doc.horizontal")
                            .font(.subheadline.weight(.semibold))
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(DrJayTheme.primary)
                }
                .scrollTargetLayout()
                .padding()
            }
            .scrollPosition(id: $scrollDestination, anchor: .top)
            .background(DrJayTheme.canvas.ignoresSafeArea())
            .overlay(alignment: .bottom) {
                if let foodIdeasToast {
                    Text(foodIdeasToast.message)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal)
                        .padding(.bottom, 12)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .task(id: foodIdeasToast?.id) {
                guard foodIdeasToast != nil else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                foodIdeasToast = nil
            }
            .onChange(of: foodIdeas.status) { _, status in
                if let status { showFoodIdeasToast(status) }
            }
            .navigationTitle("Dr Jay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    let count = streakStats.current
                    HStack(spacing: 8) {
                        Text("Dr Jay").font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Label(count.formatted(), systemImage: "flame.fill")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DrJayTheme.roast)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(DrJayTheme.roast.opacity(0.10), in: Capsule())
                            .accessibilityLabel("Current streak")
                            .accessibilityValue("\(count) days")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        HistoryView()
                    } label: {
                        todayToolbarIcon("calendar")
                    }
                    .accessibilityLabel("History")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.tap()
                        openFoodIdeas()
                    } label: {
                        todayToolbarIcon("fork.knife")
                            .overlay(alignment: .topTrailing) {
                                if hasUnreadFoodIdeas {
                                    Circle()
                                        .fill(DrJayTheme.primary)
                                        .frame(width: 7, height: 7)
                                        .offset(x: 5, y: -4)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                    .accessibilityLabel("Food Ideas")
                    .accessibilityValue(hasUnreadFoodIdeas ? "New suggestions" : "")
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        todayToolbarIcon("gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .tint(DrJayTheme.primary)
            .sheet(isPresented: $showSettings) {
                SettingsView(
                    settings: $settings, appearance: $appearance, theme: $theme,
                    stepSource: $stepSource, fit3Monitor: fit3Monitor
                )
            }
            .sheet(isPresented: $showFoodIdeas) {
                if let ideas = foodIdeas.ideas(forLocation: settings.surroundingsAwarenessEnabled) {
                    let day = Date.now.dayKey
                    SurroundingsFoodIdeasSheet(
                        ideas: ideas,
                        foodPicks: today?.surroundingsFoodIdeas ?? [],
                        day: day,
                        onPickFood: { meal, completed in
                            await DayCoordinator.shared.setSurroundingsFoodPick(idea: meal, completed: completed, day: day)
                        }
                    )
                }
            }
            .sheet(isPresented: $showSleepSheet) {
                LogSleepSheet(
                    currentTotal: today?.sleepHours,
                    healthKitEnabled: settings.healthKitEnabled,
                    onSave: { hours in
                        Task { await DayCoordinator.shared.logSleepHours(hours) }
                    }
                )
            }
            .sheet(isPresented: $showFoodSheet, onDismiss: presentFoodFeedback) {
                LogFoodSheet(
                    onSave: { description in
                        await DayCoordinator.shared.logFood(description)
                    },
                    onLogged: { entry in
                        loggedFoodResult = entry
                    }
                )
            }
            .sheet(isPresented: $showExerciseSheet) {
                LogExerciseSheet { description in
                    await DayCoordinator.shared.logExercise(description)
                }
            }
            .sheet(isPresented: $showActivityMap, onDismiss: openPendingAnalysisAction) {
                ActivityMapSheet(logs: logs, settings: settings) { goal in
                    pendingAnalysisAction = goal
                    showActivityMap = false
                }
            }
            .fullScreenCover(isPresented: $showBrainDump) {
                BrainDumpView()
            }
            .sheet(isPresented: $showPresenceSheet) {
                LogPresenceSheet()
            }
            .sheet(isPresented: $showDailyReport) {
                DailyReportSheet(
                    result: reportResult,
                    commentary: reportCommentary,
                    presence: PresenceSummary(entries: today?.presenceEntries ?? []),
                    checklistBonus: improvementChecklist.windows[Date.now.dayKey]?.bonusEarned == true,
                    isGenerating: isGeneratingReport,
                    onRegenerate: {
                        Task { await generateDailyReport() }
                    }
                )
            }
            .alert(item: $foodFeedback) { feedback in
                Alert(
                    title: Text(feedback.title),
                    message: Text(feedback.message),
                    dismissButton: .default(Text("Noted"))
                )
            }
            .onChange(of: settings.surroundingsAwarenessEnabled, initial: true) { _, enabled in
                surroundingsWeather.setEnabled(enabled)
                foodIdeas.setLocationEnabled(enabled)
            }
            .modifier(SurroundingsWaterWatcher(
                snapshot: surroundingsWeather.snapshot,
                waterLogged: today?.waterBottlesLogged,
                onSnapshot: { waterRemainingAtCheck = $0 == nil ? nil : surroundingsHydration.remainingBottles },
                onWaterLogged: claimWaterBonusIfFinished
            ))
            .task {
                resumeWearableConnection()
                await DayCoordinator.shared.refreshToday()
                await refreshSteps()
                presentPendingDailyReportIfNeeded()
                openPendingActivityMap()
                openPendingEveningReminder()
            }
            .refreshable {
                if wearableEnabled { fit3Monitor.syncHistory() }
                await DayCoordinator.shared.refreshToday()
                await refreshSteps()
            }
            .task(id: wearableEnabled && scenePhase == .active) {
                guard wearableEnabled, scenePhase == .active else { return }
                while !Task.isCancelled {
                    fit3Monitor.refreshHistoryIfNeeded()
                    do { try await Task.sleep(for: .seconds(Fit3BluetoothMonitor.historyRefreshInterval)) }
                    catch { return }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                resumeWearableConnection()
                Task {
                    await refreshSteps()
                    presentPendingDailyReportIfNeeded()
                    openPendingActivityMap()
                    openPendingEveningReminder()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: WearablePatternNotifications.openActivityMap)) { _ in
                openPendingActivityMap()
            }
            .onReceive(NotificationCenter.default.publisher(for: NotificationManager.EveningReminder.openRequested)) { _ in
                openPendingEveningReminder()
            }
            .onChange(of: wearableEnabled) { _, enabled in
                if enabled { resumeWearableConnection() } else { fit3Monitor.stop() }
                if stepSource == .wearable { Task { await DayCoordinator.shared.refreshDailySummary() } }
            }
            .onChange(of: rememberedBand) {
                if stepSource == .wearable { Task { await DayCoordinator.shared.refreshDailySummary() } }
                if AppConfig.importsWearableSleep { Task { await DayCoordinator.shared.refreshWearableSleep() } }
            }
            .onChange(of: stepSource) {
                Task {
                    await refreshSteps()
                    await DayCoordinator.shared.refreshDailySummary()
                }
            }
            .onChange(of: fit3Monitor.connectedID) { _, id in
                if wearableEnabled, let id { rememberedBand = id.uuidString }
            }
            .task(id: wearableReconnectDelay) {
                guard let delay = wearableReconnectDelay else { return }
                do { try await Task.sleep(for: delay) } catch { return }
                resumeWearableConnection()
            }
            .onReceive(NotificationCenter.default.publisher(for: .healthStepCountDidChange)) { _ in
                Task { await refreshSteps() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .openDailyReportRequested)) { _ in
                presentPendingDailyReportIfNeeded()
            }
        }
    }

    private var goalRings: some View {
        let steps = stepCount
        let minutes = exerciseSummary.totalMinutes
        let bottles = today?.waterBottlesLogged ?? 0
        let waterMl = Decimal(max(0, bottles)) * Decimal(max(0, settings.bottleSizeMl))
        return VStack(spacing: 24) {
            HStack(alignment: .top, spacing: 16) {
                RingView(
                    progress: today?.sleepProgress ?? 0,
                    color: DrJayTheme.sleep, center: .icon("moon.zzz.fill"), title: "Sleep", subtitle: sleepSubtitle
                )
                RingView(
                    progress: today?.waterProgress ?? 0,
                    color: DrJayTheme.water, center: .text("\(waterMl.formatted()) mL"), title: "Water",
                    subtitle: GoalCalculator.waterDetail(
                        bottlesLogged: bottles,
                        goal: today?.waterGoalBottles ?? settings.waterGoalBottles
                    )
                )
            }
            HStack(alignment: .top, spacing: 16) {
                RingView(
                    progress: Double(steps ?? 0) / Double(max(1, settings.stepGoal)),
                    color: DrJayTheme.muted, center: .icon("figure.walk"), title: "Steps",
                    subtitle: steps.map { "\($0.formatted()) / \(settings.stepGoal.formatted())" }
                        ?? stepStatus ?? "Goal \(settings.stepGoal.formatted()) steps"
                )
                RingView(
                    progress: Double(minutes) / Double(max(1, settings.movementGoalMinutes)),
                    color: DrJayTheme.primary, center: .icon("figure.run"), title: "Exercise",
                    subtitle: "\(minutes) / \(settings.movementGoalMinutes) min"
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 24)
        .clinicalCard()
    }

    private var wearableReconnectDelay: Duration? {
        guard wearableEnabled, scenePhase == .active, UUID(uuidString: rememberedBand) != nil else { return nil }
        return fit3Monitor.phase.reconnectDelay
    }

    private func resumeWearableConnection() {
        guard wearableEnabled, scenePhase == .active, fit3Monitor.phase.restartsOnForeground else { return }
        fit3Monitor.scan(preferredID: UUID(uuidString: rememberedBand))
    }

    private var dailySummary: DailySummaryResult {
        DailySummaryCalculator.calculate(
            dailySummaryInput,
            intensity: settings.roastIntensity,
            profile: settings.dailyScoreProfile,
            foodRoastsEnabled: settings.foodRoastsEnabled
        )
    }

    private var dailySummaryInput: DailySummaryInput {
        DailySummaryInput(
            sleepHours: today?.sleepHours,
            waterBottlesLogged: today?.waterBottlesLogged ?? 0,
            waterGoalBottles: today?.waterGoalBottles ?? settings.waterGoalBottles,
            foodScore: today?.foodScoreAggregate.score,
            steps: stepCount,
            exerciseMinutes: exerciseSummary.scoredMinutes,
            exerciseEntryCount: exerciseSummary.entryCount,
            exposures: ExposureSummary(entries: today?.exposureEntries ?? []),
            foodCoverage: today?.foodScoreAggregate,
            stepGoal: settings.stepGoal,
            movementGoalMinutes: settings.movementGoalMinutes
        )
    }

    private func generateDailyReport() async {
        guard !isGeneratingReport else { return }
        isGeneratingReport = true
        let previousRoast = reportCommentary?.roast
        reportCommentary = nil

        await refreshSteps()
        let input = dailySummaryInput
        let result = DailySummaryCalculator.calculate(
            input,
            intensity: settings.roastIntensity,
            profile: settings.dailyScoreProfile,
            foodRoastsEnabled: settings.foodRoastsEnabled
        )
        reportResult = result
        let commentary = await DailyReportGenerator.generate(
            input: input,
            result: result,
            intensity: settings.roastIntensity,
            provider: commentaryModels.selectedProvider,
            previousRoast: previousRoast
        )
        // Food can be logged/corrected while model commentary is suspended.
        // Keep current deterministic data instead of presenting stale completeness.
        guard input == dailySummaryInput else {
            reportResult = dailySummary
            isGeneratingReport = false
            return
        }
        reportCommentary = commentary
        isGeneratingReport = false
    }

    private func presentPendingDailyReportIfNeeded() {
        let defaults = AppConfig.sharedDefaults
        guard defaults.bool(forKey: AppConfig.DefaultsKey.pendingDailyReportPresentation) else { return }
        defaults.removeObject(forKey: AppConfig.DefaultsKey.pendingDailyReportPresentation)
        showDailyReport = true
        Task { await generateDailyReport() }
    }

    private func openPendingActivityMap() {
        let defaults = AppConfig.sharedDefaults
        guard defaults.bool(forKey: WearablePatternNotifications.pendingOpen) else { return }
        defaults.removeObject(forKey: WearablePatternNotifications.pendingOpen)
        showActivityMap = true
    }

    private func openPendingEveningReminder() {
        let defaults = AppConfig.sharedDefaults
        guard let destination = defaults.string(forKey: AppConfig.DefaultsKey.pendingEveningReminder),
              let reminder = NotificationManager.EveningReminder(rawValue: destination) else { return }
        defaults.removeObject(forKey: AppConfig.DefaultsKey.pendingEveningReminder)
        switch reminder {
        case .surroundings:
            showReadyFoodIdeas()
        case .checklist:
            guard checklistEnabled else { return }
            withAnimation { scrollDestination = reminder.rawValue }
        }
    }

    private var hasUnreadFoodIdeas: Bool {
        foodIdeas.hasUnread && foodIdeas.ideas(forLocation: settings.surroundingsAwarenessEnabled) != nil
    }

    private func openFoodIdeas() {
        guard !showReadyFoodIdeas() else { return }
        foodIdeas.start(logs: logs, settings: settings, weather: surroundingsWeather)
        if foodIdeas.isGenerating {
            showFoodIdeasToast("Finding ideas for your next meal…")
        } else if let status = foodIdeas.status {
            showFoodIdeasToast(status)
        }
    }

    private func showFoodIdeasToast(_ message: String) {
        foodIdeasToast = FoodIdeasToast(message: message)
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    @discardableResult
    private func showReadyFoodIdeas() -> Bool {
        guard foodIdeas.ideas(forLocation: settings.surroundingsAwarenessEnabled) != nil else { return false }
        foodIdeasToast = nil
        foodIdeas.markRead()
        showFoodIdeas = true
        return true
    }

    private func todayToolbarIcon(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary)
    }

    private func openPendingAnalysisAction() {
        guard let goal = pendingAnalysisAction else { return }
        pendingAnalysisAction = nil
        switch goal {
        case .sleep: showSleepSheet = true
        case .food: showFoodSheet = true
        case .exercise: showExerciseSheet = true
        case .water:
            withAnimation { scrollDestination = "daily-goal-logging" }
        case .steps:
            withAnimation { scrollDestination = "daily-goal-rings" }
        }
    }

    private func refreshSteps() async {
        guard stepSource == .appleHealth else { return }
        guard HealthKitManager.shared.isAvailable else {
            healthStepCount = nil
            stepLoadFinished = true
            return
        }
        isLoadingSteps = true
        defer {
            isLoadingSteps = false
            stepLoadFinished = true
        }
        do {
            healthStepCount = try await HealthKitManager.shared.stepsToday()
        } catch {
            AppLogger.report(error, operation: "Read steps for Today", logger: AppLogger.health)
            healthStepCount = nil
        }
    }

    private var sleepSubtitle: String {
        GoalCalculator.sleepDetail(hours: today?.sleepHours)
    }

    private func exposureValue(_ count: Int) -> String {
        guard foodExposureTotals.trackedEntries > 0 else {
            return foodExposureTotals.totalEntries == 0 ? "0" : "—"
        }
        return foodExposureTotals.hasUntrackedEntries ? "\(count)+" : "\(count)"
    }

    private var exposureSubtitle: String {
        guard foodExposureTotals.totalEntries > 0 else { return "today" }
        return foodExposureTotals.hasUntrackedEntries ? "confirmed today" : "today"
    }

    private func presentFoodFeedback() {
        guard let entry = loggedFoodResult else { return }
        loggedFoodResult = nil

        switch entry.verdict {
        case .unhealthy:
            guard settings.foodRoastsEnabled else { return }
            foodFeedback = FoodFeedback(
                title: "Dr Jay’s diagnosis",
                message: entry.roast ?? "The chart says unhealthy. Even without commentary, the evidence is unflattering."
            )
        case .unanalyzed:
            foodFeedback = FoodFeedback(
                title: "Food logged",
                message: "This entry is safely logged but couldn’t be analysed. It is excluded from the food estimate; other assessed entries still count. You can review and classify it in History."
            )
        case .healthy:
            break
        }
    }
}

private struct DailyReportSheet: View {
    let result: DailySummaryResult?
    let commentary: ReportCommentary?
    let presence: PresenceSummary
    let checklistBonus: Bool
    let isGenerating: Bool
    let onRegenerate: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let result {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(result.score)/100")
                                    .font(.system(size: 48, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                Spacer()
                                Text(result.band.rawValue.uppercased())
                                    .font(.caption.weight(.bold))
                                    .tracking(0.7)
                                    .foregroundStyle(result.band.tint)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(result.band.tint.opacity(0.14), in: Capsule())
                            }
                            Text(result.isComplete ? "Complete report" : "Provisional report")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(result.isComplete ? DrJayTheme.primary : DrJayTheme.roast)
                            Text(result.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if checklistBonus {
                                Label("Checklist bonus +1 · Total \(min(100, result.score + 1))/100", systemImage: "checkmark.circle")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DrJayTheme.primary)
                            }
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Calculation")
                                    .font(.headline)
                                Spacer()
                                Text(result.profile.label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(result.weightBreakdown, id: \.metric) { item in
                                WeightRow(item: item)
                            }
                            Text("Steps and exercise minutes each earn up to half of Movement. A goal with no data earns zero points.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(16)
                        .clinicalCard()
                    }

                    if !presence.isEmpty {
                        PresenceCard(summary: presence, title: "Presence · optional context")
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Dr Jay")
                            .font(.caption2.weight(.semibold))
                            .tracking(0.5)
                            .textCase(.uppercase)
                            .foregroundStyle(.secondary)

                        if isGenerating {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Reviewing the chart…")
                                    .foregroundStyle(.secondary)
                            }
                        } else if let commentary {
                            ReportCommentaryRows(commentary: commentary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .clinicalCard(fill: DrJayTheme.sunnyLime.opacity(0.20), outline: DrJayTheme.roast.opacity(0.19))

                    Button(action: onRegenerate) {
                        Label("Generate Again", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(DrJayTheme.primary)
                    .disabled(isGenerating)
                }
                .padding()
            }
            .background(DrJayTheme.canvas.ignoresSafeArea())
            .navigationTitle("Today’s Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.fraction(0.92)])
    }

}

private struct WeightRow: View {
    let item: DailyScoreWeightBreakdown

    var body: some View {
        HStack {
            Label(item.metric.label, systemImage: icon)
                .foregroundStyle(color)
            Spacer()
            Text(weightText)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(item.effectiveWeight == nil ? .secondary : .primary)
        }
    }

    private var weightText: String {
        guard let effective = item.effectiveWeight else { return "Unavailable" }
        let configured = item.configuredWeight.formatted(.percent.precision(.fractionLength(0)))
        let applied = effective.formatted(.percent.precision(.fractionLength(0)))
        return configured == applied ? applied : "\(configured) → \(applied)"
    }

    private var icon: String {
        switch item.metric {
        case .food: "fork.knife"
        case .sleep: "moon.zzz.fill"
        case .water: "drop.fill"
        case .movement: "figure.run"
        }
    }

    private var color: Color {
        switch item.metric {
        case .food: DrJayTheme.primary
        case .sleep: DrJayTheme.sleep
        case .water: DrJayTheme.water
        case .movement: DrJayTheme.muted
        }
    }
}

private struct FoodFeedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

private struct FoodScoreCard: View {
    let aggregate: FoodScoreAggregate
    private var score: Int? { aggregate.score }
    let summary: String?
    let isCurrent: Bool
    let hasEntries: Bool
    let roastsEnabled: Bool
    let onLogFood: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Food today", systemImage: "fork.knife")
                    .font(.headline)

                Spacer()

                Button(action: onLogFood) {
                    Label("Log Food", systemImage: "fork.knife")
                        .font(.subheadline.weight(.semibold))
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.bordered)
                .tint(DrJayTheme.primary)
            }

            if hasEntries {
                if let score {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(score)")
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text("/100")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)

                        Spacer()

                        Text(FoodScoreBand.classify(score).rawValue.uppercased())
                            .font(.caption.weight(.bold))
                            .tracking(0.7)
                            .foregroundStyle(scoreColor(score))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(scoreColor(score).opacity(0.14), in: Capsule())
                    }
                } else {
                    HStack(spacing: 8) {
                        if !isCurrent {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isCurrent ? "Logged · Needs review" : "Assessing food…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(aggregate.isPartial
                    ? "Partial estimate · \(aggregate.coverageDescription)"
                    : aggregate.coverageDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let presentedSummary {
                    Divider()

                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(score.map { scoreColor($0) } ?? Color.secondary)
                            .frame(width: 3)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Dr Jay")
                                .font(.caption2.weight(.semibold))
                                .tracking(0.5)
                                .textCase(.uppercase)
                                .foregroundStyle(.secondary)
                            Text(presentedSummary)
                                .font(.system(.subheadline, design: .serif))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Label(
                    roastsEnabled
                        ? "On-device estimate · Correct entries in History"
                        : "On-device estimate · Food roasting is off",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Text("Log what you eat for a private, on-device estimate.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
    }

    private func scoreColor(_ score: Int) -> Color {
        switch FoodScoreBand.classify(score) {
        case .good: DrJayTheme.primary
        case .bad: DrJayTheme.roast
        case .ugly: DrJayTheme.ugly
        }
    }

    private var presentedSummary: String? {
        guard aggregate.isComplete, isCurrent, let summary else { return nil }
        var result = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return nil }

        for band in ["Good", "Bad", "Ugly"] {
            for separator in [":", " —", " –", " -", "."] {
                let prefix = band + separator
                if result.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil {
                    result = String(result.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return result.isEmpty ? nil : result
                }
            }
        }
        return result
    }
}

/// Uses the same inset severity stripe as food commentary so Dr Jay's notes
/// have one consistent visual grammar.
private struct LatestMessageCard: View {
    let record: CheckInRecord

    private var accentColor: Color { record.met ? DrJayTheme.primary : DrJayTheme.roast }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accentColor)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Dr Jay")
                        .font(.caption2.weight(.semibold))
                        .tracking(0.4)
                        .textCase(.uppercase)

                    Spacer()

                    Label(
                        "\(record.window.label) · \(record.kind == .sleep ? "Sleep" : "Water")",
                        systemImage: record.kind == .sleep ? "moon.zzz.fill" : "drop.fill"
                    )
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.secondary.opacity(0.09), in: Capsule())
                }
                .foregroundStyle(.secondary)

                Text(record.message)
                    .font(.system(.body, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
    }
}

private struct CheckInTimeline: View {
    let checkIns: [CheckInRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(checkIns) { record in
                HStack(spacing: 10) {
                    Image(systemName: record.kind == .sleep ? "moon.zzz.fill" : "drop.fill")
                        .foregroundStyle(record.kind == .sleep ? DrJayTheme.sleep : DrJayTheme.water)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(record.window.label) · \(record.met ? "Cleared" : "Flagged")")
                            .font(.caption.weight(.semibold))
                        Text(record.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

