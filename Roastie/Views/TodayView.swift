import SwiftUI
import SwiftData

struct TodayView: View {
    @Binding var settings: AppSettings
    @Binding var appearance: AppAppearance
    @Binding var theme: AppTheme
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \DailyLog.date, order: .reverse) private var logs: [DailyLog]
    @State private var surroundingsWeather = SurroundingsWeatherService()
    /// Bottles still to log when weather was last checked; in memory only.
    @State private var waterRemainingAtCheck: Int?
    @State private var showSettings = false
    @State private var showSleepSheet = false
    @State private var showFoodSheet = false
    @State private var showExerciseSheet = false
    @State private var showPresenceSheet = false
    @State private var showBrainDump = false
    @State private var isLoggingWater = false
    @State private var loggedFoodResult: FoodEntry?
    @State private var foodFeedback: FoodFeedback?
    @State private var healthStepCount: Int?
    @State private var isLoadingSteps = false
    @State private var stepLoadFinished = false
    @State private var showDailyReport = false
    @State private var reportResult: DailySummaryResult?
    @State private var reportCommentary: String?
    @State private var isGeneratingReport = false
    @State private var commentaryModels = BrainDumpModelManager.shared
    @State private var fit3Monitor = Fit3BluetoothMonitor()
    @AppStorage(AppConfig.DefaultsKey.wearableEnabled, store: AppConfig.sharedDefaults) private var wearableEnabled = false
    @AppStorage(AppConfig.DefaultsKey.wearableBand, store: AppConfig.sharedDefaults) private var rememberedBand = ""
    @AppStorage(AppConfig.DefaultsKey.dailyStepSource, store: AppConfig.sharedDefaults) private var stepSource = DailyStepSource.appleHealth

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
                VStack(spacing: 20) {
                    HStack {
                        RingView(
                            progress: today?.sleepProgress ?? 0,
                            color: DrJayTheme.sleep,
                            icon: "moon.zzz.fill",
                            title: "Sleep",
                            subtitle: sleepSubtitle
                        )
                        RingView(
                            progress: today?.waterProgress ?? 0,
                            color: DrJayTheme.water,
                            icon: "drop.fill",
                            title: "Water",
                            subtitle: GoalCalculator.waterDetail(bottlesLogged: today?.waterBottlesLogged ?? 0, goal: today?.waterGoalBottles ?? settings.waterGoalBottles)
                        )
                    }
                    .padding(.top, 8)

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

                    if let latest = today?.checkIns.last {
                        LatestMessageCard(record: latest)
                            .id(latest.id)
                            .transition(.asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity),
                                removal: .opacity
                            ))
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

                    if settings.surroundingsAwarenessEnabled {
                        SurroundingsCard(
                            weather: surroundingsWeather.snapshot,
                            isLoading: surroundingsWeather.isLoading,
                            statusMessage: surroundingsWeather.statusMessage,
                            waterBonusEarnedAt: today?.surroundingsBonusEarnedAt,
                            waterPending: (waterRemainingAtCheck ?? 0) > 0 && today?.surroundingsBonusEarnedAt == nil,
                            foodPicks: today?.surroundingsFoodIdeas ?? [],
                            hydration: surroundingsHydration,
                            onRefresh: { surroundingsWeather.refresh() },
                            onPickFood: { await DayCoordinator.shared.claimSurroundingsFoodPick(idea: $0) }
                        )
                    }

                    StepCountCard(
                        stepCount: stepCount,
                        source: stepSource,
                        isLoading: stepSource == .appleHealth
                            ? isLoadingSteps || !stepLoadFinished
                            : fit3Monitor.syncStatus == .syncing
                    )

                    if wearableEnabled { Fit3TodayCards(monitor: fit3Monitor) }

                    ExerciseTodayCard(summary: exerciseSummary) {
                        Haptics.tap()
                        showExerciseSheet = true
                    }

                    PresenceCard(summary: PresenceSummary(entries: today?.presenceEntries ?? [])) {
                        Haptics.tap()
                        showPresenceSheet = true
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

                    BrainDumpCard {
                        Haptics.tap()
                        showBrainDump = true
                    }

                    if Calendar.current.component(.hour, from: .now) >= 22 {
                        DailySummaryCard(result: dailySummary)
                    }

                    HStack {
                        Label(currentStreakLabel, systemImage: "flame.fill")
                            .foregroundStyle(DrJayTheme.roast)
                        Spacer()
                        Text("Best \(streakStats.longest)")
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(16)
                    .clinicalCard()

                    if let today, !today.checkIns.isEmpty {
                        CheckInTimeline(checkIns: today.checkIns.sorted { $0.timestamp > $1.timestamp })
                    }
                }
                .padding()
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: today?.checkIns.last?.id)
            }
            .background(DrJayTheme.canvas.ignoresSafeArea())
            .navigationTitle("Dr Jay")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        HistoryView()
                    } label: {
                        Image(systemName: "calendar")
                    }
                    .accessibilityLabel("History")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .tint(DrJayTheme.primary)
            .sheet(isPresented: $showSettings) {
                SettingsView(settings: $settings, appearance: $appearance, theme: $theme, fit3Monitor: fit3Monitor)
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
            }
            .refreshable {
                await DayCoordinator.shared.refreshToday()
                await refreshSteps()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                resumeWearableConnection()
                Task {
                    await refreshSteps()
                    presentPendingDailyReportIfNeeded()
                }
            }
            .onChange(of: wearableEnabled) { _, enabled in
                if enabled { resumeWearableConnection() } else { fit3Monitor.stop() }
                if stepSource == .wearable { Task { await DayCoordinator.shared.refreshDailySummary() } }
            }
            .onChange(of: rememberedBand) {
                if stepSource == .wearable { Task { await DayCoordinator.shared.refreshDailySummary() } }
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
            foodCoverage: today?.foodScoreAggregate
        )
    }

    private func generateDailyReport() async {
        guard !isGeneratingReport else { return }
        isGeneratingReport = true
        let previousCommentary = reportCommentary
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
            foodRoastsEnabled: settings.foodRoastsEnabled,
            provider: commentaryModels.selectedProvider,
            previousCommentary: previousCommentary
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

    private func refreshSteps() async {
        guard stepSource == .appleHealth else { return }
        guard HealthKitManager.shared.isAvailable else {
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

    private var currentStreakLabel: String {
        streakStats.current > 0
            ? "\(streakStats.current)-day streak"
            : "Start a streak today"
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

private struct StepCountCard: View {
    let stepCount: Int?
    let source: DailyStepSource
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "figure.walk")
                .font(.title2.weight(.semibold))
                .foregroundStyle(DrJayTheme.primary)
                .frame(width: 42, height: 42)
                .background(DrJayTheme.capri.opacity(0.34), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text("Steps today")
                    .font(.headline)
                if let stepCount {
                    Text(stepCount.formatted())
                        .font(.title2.bold().monospacedDigit())
                } else if isLoading {
                    Text(source == .appleHealth ? "Reading Health…" : "Syncing wearable…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No readable step data")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(source.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
    }
}

private struct DailyReportSheet: View {
    let result: DailySummaryResult?
    let commentary: String?
    let presence: PresenceSummary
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
                                    .foregroundStyle(bandColor(result.band))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(bandColor(result.band).opacity(0.14), in: Capsule())
                            }
                            Text(result.isComplete ? "Complete report" : "Provisional report")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(result.isComplete ? DrJayTheme.primary : DrJayTheme.roast)
                            Text(result.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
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
                            Text("Available metrics are rebalanced to 100%. Movement uses whichever scores higher, steps from your selected source or logged exercise.")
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
                            Text(commentary)
                                .font(.system(.body, design: .serif))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(DrJayTheme.sunnyLime.opacity(0.20), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(DrJayTheme.roast.opacity(0.24), lineWidth: 0.5)
                    }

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

    private func bandColor(_ band: DailySummaryBand) -> Color {
        switch band {
        case .good: DrJayTheme.primary
        case .bad: DrJayTheme.roast
        case .ugly: DrJayTheme.ugly
        }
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

private struct DailySummaryCard: View {
    let result: DailySummaryResult

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Daily report", systemImage: "chart.bar.doc.horizontal")
                    .font(.headline)
                Spacer()
                Text("\(result.score)/100")
                    .font(.title3.bold().monospacedDigit())
            }

            if !result.isComplete {
                Text("PROVISIONAL")
                    .font(.caption2.bold())
                    .tracking(0.7)
                    .foregroundStyle(DrJayTheme.roast)
            }

            Text(result.detail)
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            Text("Dr Jay")
                .font(.caption2.weight(.semibold))
                .tracking(0.5)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
            Text(result.roast)
                .font(.system(.subheadline, design: .serif))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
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
            Text("Chart")
                .font(.headline)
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

