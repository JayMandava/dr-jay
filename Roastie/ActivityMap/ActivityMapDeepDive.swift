import Foundation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

struct ActivityMapDeepDive: Decodable {
    let what: String
    let why: String
    let how: String

    var sections: [(title: String, text: String)] {
        [("What stands out", what), ("Why it matters", why), ("How to build on it", how)]
            .map { ($0.0, ActivityMap.presentationSentence($0.1)) }
    }

    var isComplete: Bool {
        sections.allSatisfy { !$0.text.isEmpty && $0.text.count <= 1_200 && $0.text.contains(where: \.isLetter) }
    }

    static func decode(_ response: String) throws -> Self {
        guard let first = response.firstIndex(of: "{"), let last = response.lastIndex(of: "}"), first < last else {
            throw ReportError.invalidReport
        }
        return try JSONDecoder().decode(Self.self, from: Data(response[first...last].utf8))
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
        return (Array(context.prefix(3)) + goals + Array(context.dropFirst(3)) + wearables + associations + shifts).joined(separator: "\n")
    }

    static func generate(facts: String, provider: BrainDumpModelProvider) async throws -> Self {
        let instructions = """
        Write a personal wellness review in plain, grammatical English. Use only the supplied aggregate history, with missing records treated as unknown. Cover sleep, water, food, steps, exercise and any relevant additional patterns. In What summarize the profile and cite the strongest numbers. In Why explain the relevance to the person's goal and distinguish observed associations from possible causes. In How give two or three practical next steps tied to those observations. Mention sparse data where it changes the interpretation. Use two or three short sentences per section. Avoid diagnoses, treatment, supplement or medication recommendations, alcohol or nicotine plans, clinical thresholds, and claims about private notes. Do not infer what was done on unlogged days. Use readable names, including “on track.”
        """
        let report: Self
        if provider == .apple {
            #if canImport(FoundationModels)
            guard SystemLanguageModel.default.isAvailable else { throw ReportError.unavailable }
            let response = try await LanguageModelSession(instructions: instructions).respond(to: facts, generating: AppleReport.self)
            report = Self(what: response.content.what, why: response.content.why, how: response.content.how)
            #else
            throw ReportError.unavailable
            #endif
        } else {
            let output = try await GemmaBrainDumpService.shared.interpretActivityMap(
                facts, instructions: instructions + " Return one JSON object with three string keys: what, why, how.",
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
    }
    #endif
}

struct ActivityMapDeepDiveView: View {
    let logs: [DailyLog]
    let settings: AppSettings
    @State private var report: ActivityMapDeepDive?
    @State private var message: String?
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let report {
                    ForEach(report.sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title).font(.headline)
                            Text(section.text).font(.subheadline)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .clinicalCard()
                    }
                } else if let message {
                    Text(message).foregroundStyle(.secondary)
                } else {
                    ProgressView("Reviewing your history…")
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
        .background(DrJayTheme.canvas.ignoresSafeArea())
        .navigationTitle("Advanced Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            report = nil
            message = nil
            do {
                guard let provider = AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel) else {
                    throw ActivityMapDeepDive.ReportError.unavailable
                }
                let now = Date.now
                let analysis = await ActivityMapSession.analysis(logs: logs, settings: settings, now: now)
                try Task.checkCancellation()
                guard !analysis.days.isEmpty || logs.contains(where: { log in
                    !(log.presenceEntries ?? []).isEmpty || !(log.exposureEntries ?? []).isEmpty
                        || !(log.foodEntries ?? []).isEmpty || !(log.exerciseEntries ?? []).isEmpty
                        || !(log.surroundingsFoodIdeas ?? []).isEmpty
                }) else {
                    message = "Log a goal or sync readings to build your report."
                    return
                }
                let facts = ActivityMapDeepDive.facts(logs: logs, settings: settings, analysis: analysis, now: now)
                let result = try await ActivityMapDeepDive.generate(facts: facts, provider: provider)
                try Task.checkCancellation()
                report = result
            } catch {
                guard !Task.isCancelled else { return }
                AppLogger.report(error, operation: "Generate Activity Map deep dive", logger: AppLogger.health)
                message = (error as? ActivityMapDeepDive.ReportError)?.errorDescription
                    ?? "Couldn’t complete the report with the selected Insights model."
            }
        }
    }
}
