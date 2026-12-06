import SwiftUI
import SwiftData

struct HistoryView: View {
    @Query(sort: \DailyLog.date, order: .reverse) private var logs: [DailyLog]
    @State private var settings = SharedStore.loadSettings()
    @State private var presenceDeleteFailed = false
    @State private var expandedDays: Set<String>
    @State private var checklist = ImprovementChecklist.shared

    init(expandToday: Bool = false) {
        _expandedDays = State(initialValue: expandToday ? [Date().dayKey] : [])
    }

    private var streakStats: StreakStats { StreakCalculator.calculate(logs: logs) }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    InsightsView(
                        intensity: settings.roastIntensity,
                        foodRoastsEnabled: settings.foodRoastsEnabled,
                        stepGoal: settings.stepGoal,
                        movementGoalMinutes: settings.movementGoalMinutes
                    )
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Dr Jay Insights")
                                .font(.headline)
                            Text("Patterns and priorities over 7 or 30 days")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "chart.xyaxis.line")
                            .foregroundStyle(DrJayTheme.primary)
                    }
                }
            }

            Section("Sleep & Water Streaks") {
                HStack(spacing: 0) {
                    metric(value: streakStats.current, label: "Current")
                    Divider()
                    metric(value: streakStats.longest, label: "Longest")
                    Divider()
                    metric(value: streakStats.perfectDays, label: "Goal days")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section("Daily history") {
                ForEach(logs) { log in
                    let foodEntries = (log.foodEntries ?? []).sorted { $0.timestamp < $1.timestamp }
                    let exerciseEntries = (log.exerciseEntries ?? []).sorted { $0.timestamp < $1.timestamp }
                    let presenceEntries = (log.presenceEntries ?? []).sorted { $0.timestamp < $1.timestamp }
                    let isToday = log.dayKey == Date().dayKey
                    if !isToday && foodEntries.isEmpty && exerciseEntries.isEmpty && presenceEntries.isEmpty && log.wearableSummary == nil {
                        daySummary(log)
                    } else {
                        DisclosureGroup(isExpanded: expansion(for: log.dayKey)) {
                            if !foodEntries.isEmpty {
                                Text("Food")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(foodEntries) { entry in
                                FoodEntryRow(
                                    entry: entry,
                                    onMarkHealthy: {
                                        updateFood(entry, in: log, verdict: .healthy)
                                    },
                                    onMarkUnhealthy: {
                                        updateFood(entry, in: log, verdict: .unhealthy)
                                    },
                                    onDelete: {
                                        Task {
                                            await DayCoordinator.shared.deleteFoodEntry(
                                                entryID: entry.id,
                                                dayKey: log.dayKey
                                            )
                                        }
                                    }
                                )
                                .padding(.vertical, 4)
                            }

                            if isToday {
                                metricCorrections(for: log)
                            }

                            if let summary = log.wearableSummary {
                                wearableReadings(summary)
                            }

                            if !exerciseEntries.isEmpty {
                                Text("Exercise")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(exerciseEntries) { entry in
                                ExerciseEntryRow(entry: entry) {
                                    Task {
                                        await DayCoordinator.shared.deleteExerciseEntry(
                                            entryID: entry.id,
                                            dayKey: log.dayKey
                                        )
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            if !presenceEntries.isEmpty {
                                Text("Presence")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(presenceEntries) { entry in
                                PresenceEntryRow(entry: entry) {
                                    presenceDeleteFailed = !DayCoordinator.shared.deletePresenceEntry(
                                        entryID: entry.id, dayKey: log.dayKey
                                    )
                                }
                                .padding(.vertical, 4)
                            }
                        } label: {
                            daySummary(
                                log,
                                foodCount: foodEntries.count,
                                exerciseCount: exerciseEntries.count
                            )
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(DrJayTheme.canvas)
        .navigationTitle("History")
        .tint(DrJayTheme.primary)
        .alert("Couldn’t delete Presence entry", isPresented: $presenceDeleteFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your entry has been kept. Please try again.")
        }
    }

    private func expansion(for key: String) -> Binding<Bool> {
        Binding(
            get: { expandedDays.contains(key) },
            set: { expanded in
                if expanded { expandedDays.insert(key) } else { expandedDays.remove(key) }
            }
        )
    }

    private func metricCorrections(for log: DailyLog) -> some View {
        ForEach(DailyMetricCorrection.Field.allCases) { field in
            DailyMetricHistoryRow(field: field, log: log, healthKitEnabled: settings.healthKitEnabled)
                .padding(.vertical, 4)
        }
    }

    private func wearableReadings(_ summary: WearableDaySummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Galaxy Fit3")
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            if let steps = summary.steps {
                LabeledContent("Steps", value: steps.formatted())
            }
            if let glasses = summary.waterGlasses {
                LabeledContent("Water", value: glasses == 1 ? "1 glass" : "\(glasses.formatted()) glasses")
            }
            wearableSeries("Heart rate", readings: summary.heartRateReadings) { "\($0.formatted()) bpm" }
            wearableSeries("SpO₂", readings: summary.bloodOxygenReadings) { (Double($0) / 100).formatted(.percent) }
            let stress = summary.stressReadings
            if !stress.isEmpty {
                DisclosureGroup("Stress · \(stress.count)/3") {
                    ForEach(WearableDaySummary.StressPeriod.allCases, id: \.self) { period in
                        if let reading = stress[period.rawValue] {
                            let label = switch period {
                            case .morning: "Morning"
                            case .afternoon: "Afternoon"
                            case .night: "Night"
                            }
                            wearableReading(label, value: reading.value.formatted(), time: reading.time)
                        }
                    }
                }
            }
        }
        .font(.caption)
        .padding(.vertical, 4)
    }

    private func wearableSeries(_ title: String, readings: [Int: WearableDaySummary.Reading],
                                format: @escaping (Int) -> String) -> some View {
        DisclosureGroup("\(title) · \(readings.count)/48") {
            ForEach(readings.values.sorted { $0.time < $1.time }, id: \.time) { reading in
                LabeledContent {
                    Text(format(reading.value))
                } label: {
                    Text(reading.time, format: .dateTime.hour().minute())
                }
            }
        }
        .disabled(readings.isEmpty)
    }

    private func wearableReading(_ title: String, value: String, time: Date) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                Text(time, format: .dateTime.hour().minute())
            }
        }
    }

    private func metric(value: Int, label: String) -> some View {
        VStack(spacing: 4) {
            Text("\(value)")
                .font(.title2.bold())
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func daySummary(
        _ log: DailyLog,
        foodCount: Int = 0,
        exerciseCount: Int = 0
    ) -> some View {
        let hasGoalLog = log.sleepHours != nil || log.waterBottlesLogged > 0 || !log.checkIns.isEmpty
        let onlyWearable = log.wearableSummary != nil && !hasGoalLog
            && foodCount == 0 && exerciseCount == 0 && (log.presenceEntries ?? []).isEmpty
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(log.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.subheadline.weight(.semibold))
                Text(onlyWearable ? "Galaxy Fit3 readings" : "\(GoalCalculator.sleepDetail(hours: log.sleepHours)) · \(GoalCalculator.waterDetail(bottlesLogged: log.waterBottlesLogged, goal: log.waterGoalBottles))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if foodCount > 0 {
                    Text(foodSummary(log, count: foodCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if exerciseCount > 0 {
                    Text(exerciseSummary(log, count: exerciseCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                let presence = PresenceSummary(entries: log.presenceEntries ?? [])
                if !presence.isEmpty {
                    Text(presence.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if checklist.windows[log.dayKey]?.checked.isEmpty == false {
                    Label("Checklist bonus +1", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(DrJayTheme.primary)
                }
            }
            Spacer()
            if !onlyWearable { statusIcon(log) }
        }
    }

    private func updateFood(_ entry: FoodEntry, in log: DailyLog, verdict: FoodVerdict) {
        Task {
            await DayCoordinator.shared.updateFoodVerdict(
                entryID: entry.id,
                dayKey: log.dayKey,
                verdict: verdict
            )
        }
    }

    private func foodSummary(_ log: DailyLog, count: Int) -> String {
        let entryCount = "\(count) food entr\(count == 1 ? "y" : "ies")"
        let aggregate = log.foodScoreAggregate
        guard let score = aggregate.score else {
            return "\(entryCount) · Needs review · \(aggregate.coverageDescription)"
        }
        let label = aggregate.isPartial ? "Partial estimate" : "Food score"
        return "\(entryCount) · \(label) \(score) · \(aggregate.coverageDescription)"
    }

    private func exerciseSummary(_ log: DailyLog, count: Int) -> String {
        let summary = ExerciseAnalyzer.summary(entries: log.exerciseEntries ?? [])
        let sessions = "\(count) exercise session\(count == 1 ? "" : "s")"
        guard let minutes = summary.scoredMinutes else { return "\(sessions) · Duration —" }
        return "\(sessions) · \(minutes) min"
    }

    private func statusIcon(_ log: DailyLog) -> some View {
        let bothMet = log.sleepGoalMet == true && log.waterProgress >= 1
        return Image(systemName: bothMet ? "checkmark.circle.fill" : "flame.fill")
            .foregroundStyle(bothMet ? DrJayTheme.primary : DrJayTheme.roast)
            .accessibilityLabel(bothMet ? "Sleep and water goals met" : "Sleep or water goal incomplete")
    }
}

