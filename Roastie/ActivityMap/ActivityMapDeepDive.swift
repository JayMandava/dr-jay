import Foundation
import SwiftUI
import Charts
#if canImport(FoundationModels)
import FoundationModels
#endif

struct ActivityMapDeepDive: Decodable {
    let what: String
    let why: String
    let how: String
    var priorities: [String]? = nil

    var sections: [(title: String, text: String)] {
        [("What stands out", what), ("Why it matters", why), ("How to build on it", how)]
            .map { ($0.0, ActivityMap.presentationSentence($0.1)) }
    }

    var isComplete: Bool {
        sections.allSatisfy { !$0.text.isEmpty && $0.text.count <= 1_200 && $0.text.contains(where: \.isLetter) }
    }

    static func decode(_ response: String) throws -> Self {
        guard let data = ModelJSON.firstObject(in: response) else { throw ReportError.invalidReport }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    @MainActor
    static func facts(logs: [DailyLog], settings: AppSettings, analysis: AdvancedAnalysis, now: Date = .now) -> String {
        let calendar = Calendar.current
        let start = now.startOfDay
        let completed = analysis.days.filter { $0.date < start }
        let recentStart = calendar.date(byAdding: .day, value: -7, to: start) ?? start
        let recent = completed.filter { $0.date >= recentStart }
        let history = ActivityMap.insights(for: completed.map(\.goals))
        let recentHistory = ActivityMap.insights(for: recent.map(\.goals))
        let goals = zip(history, recentHistory).map { total, week in
            let all = total.average.map {
                "\($0.formatted(.percent.precision(.fractionLength(0)))) mean, \(total.nearGoal)/\(total.recorded) days at 90%+"
            } ?? "no comparable logs"
            let lastWeek = week.average.map {
                "\($0.formatted(.percent.precision(.fractionLength(0)))) mean over \(week.recorded) days"
            } ?? "no comparable logs"
            return "\(total.goal.title): \(all); last seven completed days: \(lastWeek)."
        }
        let stored = logs.filter { $0.date <= now }
        let food = FoodExposureCalculator.totals(entries: stored.flatMap { $0.foodEntries ?? [] })
        let workouts = stored.flatMap { $0.exerciseEntries ?? [] }
        let exercise = ExerciseAnalyzer.summary(entries: workouts)
        let presence = PresenceSummary(entries: stored.flatMap { $0.presenceEntries ?? [] })
        let exposures = ExposureSummary(entries: stored.flatMap { $0.exposureEntries ?? [] })
        let foodIdeas = stored.reduce(0) { $0 + ($1.surroundingsFoodIdeas ?? []).count }
        let waterBonuses = stored.filter { $0.surroundingsBonusEarnedAt != nil }.count
        let checklist = ImprovementChecklist.shared.windows.values
        let generatedChecklists = checklist.filter(\.isGenerated).count
        let completedChecklists = checklist.filter(\.bonusEarned).count
        let streak = StreakCalculator.calculate(logs: stored, referenceDate: now, calendar: calendar)
        let samples = analysis.days.compactMap(\.wearable)
        let wearables = AdvancedAnalysis.Vital.allCases.map { vital in
            let days = samples.map { vital.readings($0).count }.filter { $0 > 0 }
            return "\(vital.label) readings: \(days.reduce(0, +)) across \(days.count) days."
        }
        let syncedWater = samples.compactMap(\.waterGlasses).count
        let syncedSteps = samples.compactMap(\.steps).count
        let associations = analysis.associations.prefix(3).map(\.description)
        let shifts = analysis.changes.prefix(2).map(\.description)
        let context = [
            "Profile: \(settings.dailyScoreProfile.label). Step source: \(DailyStepSource.selected.label). Today can be partial.",
            "Coverage: \(completed.filter { !$0.goals.isEmpty }.count) completed days with goals, \(samples.count) days with device data.",
            "Goals: \(settings.stepGoal) steps, \(settings.movementGoalMinutes) exercise minutes, \(settings.waterGoalBottles) bottles of \(settings.bottleSizeMl) mL.",
            "Food: \(food.totalEntries) entries; \(food.trackedEntries) include exposure tags. Tagged totals: \(food.caffeineCount) caffeinated and \(food.sugaryItemCount) sugary items.",
            "Exercise: \(exercise.entryCount) sessions, \(exercise.scoredEntryCount) timed, \(exercise.totalMinutes) recorded minutes; \(workouts.filter { $0.wearableMetrics != nil }.count) imported sessions.",
            "Presence: \(presence.soloMinutes) minutes solo, \(presence.togetherMinutes) together; counts reflect only voluntarily logged time.",
            exposures.isEmpty ? "No alcohol or cigarette entries were recorded." : "Logged exposure totals: \(exposures.alcoholUnits) UK alcohol units and \(exposures.cigarettes) cigarettes. Unlogged days are unknown.",
            "Follow-through: \(foodIdeas) Food Ideas followed, \(waterBonuses) surroundings water bonuses, \(completedChecklists) checklist bonuses from \(generatedChecklists) generated checklists.",
            "Sleep and water streak: \(streak.current) current, \(streak.longest) longest.",
            "Band coverage: \(syncedSteps) days of steps, \(syncedWater) days of water entries."
        ]
        return (Array(context.prefix(3)) + goals + Array(context.dropFirst(3)) + wearables + associations + shifts
                + ActionLearningStore.shared.profile(now: now).evidence).joined(separator: "\n")
    }

    static func generate(facts: String, provider: BrainDumpModelProvider) async throws -> Self {
        let instructions = """
        Write a personal wellness review in plain English using only the supplied history. In What summarize the profile and cite the strongest logged numbers. Make its first sentence a concise standalone finding. In Why explain what the observations could mean for the person's goals and distinguish associations from causes. In How suggest two or three practical next steps based on the same observations. Mention sparse data when it matters. Choose up to three action priority IDs from sleep, water, food, steps, exercise. Put the strongest priority first and use only priorities supported by recorded data. Use two or three short sentences per section. Avoid diagnoses, treatment, supplement or medication recommendations, alcohol or nicotine plans, clinical thresholds, and claims about private notes. Do not infer what was done on unlogged days. Treat feedback and check-offs as reported preferences and actions, never as health outcomes. Use readable names, including “on track.”
        """
        let report: Self
        if provider == .apple {
            #if canImport(FoundationModels)
            guard SystemLanguageModel.default.isAvailable else { throw ReportError.unavailable }
            let response = try await LanguageModelSession(instructions: instructions).respond(to: facts, generating: AppleReport.self)
            report = Self(what: response.content.what, why: response.content.why, how: response.content.how,
                          priorities: response.content.priorities)
            #else
            throw ReportError.unavailable
            #endif
        } else {
            let output = try await GemmaBrainDumpService.shared.interpretActivityMap(
                facts, instructions: instructions + " Return a JSON object with string keys what, why, how and a string array priorities.",
                provider: provider, thinking: false, maxOutputTokens: 600
            )
            report = try decode(output)
        }
        guard report.isComplete else { throw ReportError.invalidReport }
        return report
    }

    enum ReportError: LocalizedError {
        case unavailable, invalidReport

        var errorDescription: String? {
            switch self {
            case .unavailable: "The selected model is unavailable. Choose an installed Insights model in Settings."
            case .invalidReport: "The model didn’t return a complete report. Try again."
            }
        }
    }

    #if canImport(FoundationModels)
    @Generable
    fileprivate struct AppleReport {
        @Guide(description: "What stands out across the recorded goals and other available data")
        var what: String
        @Guide(description: "Why the observed patterns matter, with limits and no causal claim")
        var why: String
        @Guide(description: "How to act on the findings with two or three practical wellness steps")
        var how: String
        @Guide(description: "Up to three prioritized goal IDs from sleep, water, food, steps, exercise")
        var priorities: [String]
    }
    #endif
}

struct ActivityMapDeepDiveView: View {
    let logs: [DailyLog]
    let settings: AppSettings
    var onGoalAction: ((ActivityMapGoal) -> Void)?
    @State private var report: ActivityMapDeepDive?
    @State private var analysis: AdvancedAnalysis?
    @State private var actions: [ImprovementChecklist.Item] = []
    @State private var message: String?
    @State private var attempt = 0
    @State private var selectedGoal: ActivityMapGoal = .sleep
    @State private var selectedDay: Date?
    @State private var period = 7
    @State private var reportDate = Date.now

    private let trendsID = "analysis.trends"

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let analysis {
                        if let report {
                            if let first = actions.first {
                                actionCard(first, title: "Start here", reader: reader, analysis: analysis)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text("What stands out").font(.headline)
                                Text(ActivityMap.presentationSentence(report.what)).font(.subheadline)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        trendCard(analysis).id(trendsID)
                        if let report {
                            let otherActions = Array(actions.dropFirst())
                            if !otherActions.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Other next steps").font(.headline)
                                    ForEach(otherActions) { item in
                                        actionCard(item, title: item.goal.title, reader: reader, analysis: analysis)
                                    }
                                }
                            }
                            reportDetails(report)
                        }
                    }
                    if let message {
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if report == nil {
                        ProgressView("Writing your analysis…")
                    }

                    if report != nil || message != nil {
                        Button(report == nil ? "Try Again" : "Regenerate Report", systemImage: "arrow.clockwise") {
                            attempt += 1
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
        }
        .background(DrJayTheme.canvas.ignoresSafeArea())
        .navigationTitle("Advanced Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            var worker: Task<Bool, Never>?
            let background = GenerationBackgroundTask(title: "Advanced Analysis") { worker?.cancel() }
            let run = Task { await generate(background: background) }
            worker = run
            let success = await withTaskCancellationHandler {
                await run.value
            } onCancel: {
                run.cancel()
            }
            background.finish(success: success)
        }
    }

    private func reportDetails(_ report: ActivityMapDeepDive) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(report.sections.dropFirst()), id: \.title) { section in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(section.title).font(.subheadline.weight(.semibold))
                        Text(section.text).font(.subheadline)
                    }
                }
            }
            .padding(.top, 12)
        } label: {
            Label("Why it matters and how to build on it", systemImage: "text.alignleft")
                .font(.headline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
    }

    private func actionCard(_ item: ImprovementChecklist.Item, title: String,
                            reader: ScrollViewProxy, analysis: AdvancedAnalysis) -> some View {
        let first = title == "Start here"
        let hasTrend = analysis.days.contains { $0.goals[item.goal] != nil && $0.date < reportDate.startOfDay }
        return VStack(alignment: .leading, spacing: 9) {
            Label(first ? "Start here · \(item.goal.title)" : title, systemImage: symbol(for: item.goal))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DrJayTheme.primary)
            Text(item.action)
                .font(first ? .title3.weight(.semibold) : .body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            if let evidence = item.evidence {
                Text(evidence)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if (item.goal != .steps || !hasTrend), let onGoalAction {
                Button(actionTitle(for: item.goal), systemImage: "arrow.right") { onGoalAction(item.goal) }
                    .buttonStyle(.borderedProminent)
            }
            if hasTrend {
                Button("See \(item.goal.title.lowercased()) trend", systemImage: "chart.bar.xaxis") {
                    selectedGoal = item.goal
                    selectedDay = nil
                    withAnimation { reader.scrollTo(trendsID, anchor: .top) }
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard(fill: first ? DrJayTheme.primary.opacity(0.09) : DrJayTheme.surface)
    }

    private func trendCard(_ analysis: AdvancedAnalysis) -> some View {
        let trend = ActivityMapGoalTrend(goal: selectedGoal, days: analysis.days, period: period, now: reportDate)
        return VStack(alignment: .leading, spacing: 12) {
            Label("Goal trends", systemImage: "chart.bar.xaxis")
                .font(.headline)
            Picker("Time range", selection: $period) {
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented)
            .onChange(of: period) { selectedDay = nil }

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(ActivityMapGoal.allCases, id: \.self) { goal in
                        Button {
                            selectedGoal = goal
                            selectedDay = nil
                        } label: {
                            Label(goal.title, systemImage: symbol(for: goal))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(selectedGoal == goal ? DrJayTheme.primary.opacity(0.14) : Color.clear, in: Capsule())
                                .overlay(Capsule().strokeBorder(DrJayTheme.outline.opacity(selectedGoal == goal ? 0.5 : 0.2)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedGoal == goal ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)

            if let average = trend.average {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(average.formatted(.percent.precision(.fractionLength(0))))
                        .font(.largeTitle.weight(.bold).monospacedDigit())
                    Text("Average goal progress")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text("\(trend.samples.count) of \(period) days logged")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Chart {
                    RuleMark(y: .value("Near goal", 0.9))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                    ForEach(trend.samples) { sample in
                        BarMark(x: .value("Day", sample.date, unit: .day), y: .value("Goal progress", sample.progress))
                            .cornerRadius(4)
                            .foregroundStyle(DrJayTheme.primary.opacity(sample.date == selectedDay?.startOfDay ? 1 : 0.65))
                            .accessibilityLabel(sample.date.formatted(date: .abbreviated, time: .omitted))
                            .accessibilityValue(sample.progress.formatted(.percent.precision(.fractionLength(0))))
                    }
                }
                .chartXScale(domain: trend.start...trend.end)
                .chartYScale(domain: 0...1)
                .chartYAxis {
                    AxisMarks(values: [0.0, 0.5, 1.0]) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let fraction = value.as(Double.self) {
                                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: period == 7 ? 2 : 7)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
                .chartXSelection(value: $selectedDay)
                .frame(height: 144)
                Text("Dashed line marks 90% of your goal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let date = selectedDay?.startOfDay, date >= trend.start, date < trend.end {
                    LabeledContent(date.formatted(date: .abbreviated, time: .omitted),
                                   value: trend.samples.first { $0.date == date }?.progress.formatted(.percent.precision(.fractionLength(0)))
                                       ?? "No reading")
                        .font(.caption)
                }

                if let previous = trend.previousAverage {
                    LabeledContent("Previous \(period) days",
                                   value: "\(previous.formatted(.percent.precision(.fractionLength(0)))) · \(trend.previousCount) days logged")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let difference = trend.differenceInPoints {
                    let amount = abs(difference)
                    let direction = difference >= 0 ? "Up" : "Down"
                    Text(difference == 0 ? "Average unchanged" : "\(direction) \(amount) percentage \(amount == 1 ? "point" : "points")")
                        .font(.caption.weight(.semibold))
                }
            } else {
                Text("No \(selectedGoal.title.lowercased()) readings in the last \(period) completed days.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
    }

    private func priorities(_ report: ActivityMapDeepDive, analysis: AdvancedAnalysis) -> [ImprovementChecklist.Item] {
        let completed = analysis.days.filter { $0.date < reportDate.startOfDay }.sorted { $0.date > $1.date }
        let today = analysis.days.first { $0.date == reportDate.startOfDay }?.goals ?? [:]
        let candidates = ImprovementChecklist.candidates(today: today, recent: Array(completed.prefix(7)), settings: settings)
        let evidence = ActivityMap.insights(for: analysis.days.map(\.goals))
        let observed = evidence.filter { $0.recorded > 0 }
            .sorted { ($0.average ?? 1, $0.goal.rawValue) < ($1.average ?? 1, $1.goal.rawValue) }
            .map(\.goal)
        let model = (report.priorities ?? []).compactMap(ActivityMapGoal.init(rawValue:))
        var seen: Set<ActivityMapGoal> = []
        return (model + observed).filter { observed.contains($0) && seen.insert($0).inserted }.prefix(3).compactMap { goal in
            candidates.first { $0.goal == goal }
        }
    }

    private func actionTitle(for goal: ActivityMapGoal) -> String {
        switch goal {
        case .sleep: "Log sleep"
        case .water: "Open water log"
        case .food: "Log food"
        case .steps: "Open today’s steps"
        case .exercise: "Log exercise"
        }
    }

    private func symbol(for goal: ActivityMapGoal) -> String {
        switch goal {
        case .sleep: "moon"
        case .water: "drop"
        case .food: "fork.knife"
        case .steps: "figure.walk"
        case .exercise: "figure.run"
        }
    }

    private func generate(background: GenerationBackgroundTask) async -> Bool {
        report = nil
        actions = []
        analysis = nil
        message = nil
        selectedDay = nil
        do {
            let now = Date.now
            let input = await ActivityMapSession.analysis(logs: logs, settings: settings, now: now)
            try Task.checkCancellation()
            guard !input.days.isEmpty || logs.contains(where: { log in
                !(log.presenceEntries ?? []).isEmpty || !(log.exposureEntries ?? []).isEmpty
                    || !(log.foodEntries ?? []).isEmpty || !(log.exerciseEntries ?? []).isEmpty
                    || !(log.surroundingsFoodIdeas ?? []).isEmpty
            }) else {
                message = "Log a goal or sync readings to build your report."
                return false
            }

            reportDate = now
            analysis = input
            if let first = ActivityMap.insights(for: input.days.map(\.goals)).first(where: { $0.recorded > 0 }) {
                selectedGoal = first.goal
            }

            guard let provider = AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel) else {
                throw ActivityMapDeepDive.ReportError.unavailable
            }
            let facts = ActivityMapDeepDive.facts(logs: logs, settings: settings, analysis: input, now: now)
            background.preparedInput()
            let result = try await ActivityMapDeepDive.generate(facts: facts, provider: provider)
            try Task.checkCancellation()
            actions = priorities(result, analysis: input)
            if let first = actions.first { selectedGoal = first.goal }
            report = result
            return true
        } catch {
            if Task.isCancelled {
                message = "The analysis was interrupted. Try again."
                return false
            }
            AppLogger.report(error, operation: "Generate Activity Map deep dive", logger: AppLogger.health)
            message = (error as? ActivityMapDeepDive.ReportError)?.errorDescription
                ?? (error as? LocalModelRunError)?.errorDescription
                ?? "Couldn’t complete the report with the selected Insights model."
            return false
        }
    }
}

struct ActivityMapGoalTrend {
    struct Sample: Identifiable {
        let date: Date
        let progress: Double
        var id: Date { date }
    }

    let start: Date
    let end: Date
    let samples: [Sample]
    private let previous: [Sample]

    var average: Double? { Self.mean(samples) }
    var previousAverage: Double? { Self.mean(previous) }
    var previousCount: Int { previous.count }
    var differenceInPoints: Int? {
        guard samples.count >= 3, previousCount >= 3, let average, let previousAverage else { return nil }
        return Int(((average - previousAverage) * 100).rounded())
    }

    init(goal: ActivityMapGoal, days: [AdvancedAnalysis.Day], period: Int, now: Date, calendar: Calendar = .current) {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -period, to: end) ?? end
        let priorStart = calendar.date(byAdding: .day, value: -period, to: start) ?? start
        let readings = days.compactMap { day -> Sample? in
            guard (priorStart..<end).contains(day.date), let value = day.goals[goal], value.isFinite else { return nil }
            return Sample(date: day.date, progress: max(0, min(1, value)))
        }
        self.start = start
        self.end = end
        samples = readings.filter { $0.date >= start }.sorted { $0.date < $1.date }
        previous = readings.filter { $0.date < start }
    }

    private static func mean(_ samples: [Sample]) -> Double? {
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0) { $0 + $1.progress } / Double(samples.count)
    }
}
