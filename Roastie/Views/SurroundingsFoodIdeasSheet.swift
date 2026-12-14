import SwiftUI
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor @Observable
final class FoodIdeasSession {
    static let shared = FoodIdeasSession()

    struct Result: Codable {
        let day: String
        let usesLocation: Bool
        let ideas: [FoodIdea]
        var isUnread: Bool? = nil
        var provider: BrainDumpModelProvider? = nil

        func matches(day: String, usesLocation: Bool, provider: BrainDumpModelProvider) -> Bool {
            self.day == day && self.usesLocation == usesLocation && self.provider == provider
        }
    }

    private var saved: Result?
    private var usesLocation = false
    private(set) var isGenerating = false
    var hasUnread: Bool { saved?.isUnread == true }
    private(set) var status: String?
    @ObservationIgnored private var jobID: UUID?
    @ObservationIgnored private var activeProvider: BrainDumpModelProvider?
    @ObservationIgnored private var generation: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: GenerationBackgroundTask?

    private init() {
        if let data = try? Data(contentsOf: Self.file),
           let result = try? JSONDecoder().decode(Result.self, from: data),
           result.day == Date.now.dayKey, !result.ideas.isEmpty {
            saved = result
        }
    }

    func ideas(forLocation enabled: Bool, now: Date = .now) -> [FoodIdea]? {
        guard let provider = AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel),
              let saved, saved.matches(day: now.dayKey, usesLocation: enabled, provider: provider) else { return nil }
        return saved.ideas
    }

    func markRead() {
        guard var result = saved, result.isUnread == true else { return }
        result.isUnread = false
        store(result)
    }

    func setLocationEnabled(_ enabled: Bool) {
        if (isGenerating && usesLocation != enabled) || (saved.map { $0.usesLocation != enabled } ?? false) {
            clear()
        }
        usesLocation = enabled
    }

    func start(logs: [DailyLog], settings: AppSettings, weather: SurroundingsWeatherService) {
        guard let provider = AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel) else {
            if let jobID { interrupt(jobID, message: nil) }
            status = "The selected Insights model is unavailable. Check Settings."
            return
        }
        if let jobID {
            guard activeProvider != provider else { return }
            interrupt(jobID, message: nil)
        }
        activeProvider = provider
        let enabled = settings.surroundingsAwarenessEnabled
        let now = Date.now
        let id = UUID()
        usesLocation = enabled
        jobID = id
        isGenerating = true
        status = nil
        if enabled { weather.refresh() }

        backgroundTask = GenerationBackgroundTask(title: "Food Ideas") { [weak self] in
            self?.interrupt(id, message: "Food Ideas was interrupted. Tap to try again.")
        }
        generation = Task { [weak self] in
            guard let self else { return }
            defer { finish(id) }
            do {
                let locationDeadline = ContinuousClock.now + .seconds(2)
                let analysis = await ActivityMapSession.analysis(logs: logs, settings: settings, now: now)
                while enabled && weather.isLoading && ContinuousClock.now < locationDeadline {
                    try await Task.sleep(for: .milliseconds(150))
                }
                let profile = ActionLearningStore.shared.profile(now: now)
                let context = FoodIdea.context(logs: logs, settings: settings, analysis: analysis,
                                               weather: enabled ? weather.snapshot : nil,
                                               learning: profile.guidance(for: .foodIdeas))
                try Task.checkCancellation()
                backgroundTask?.preparedInput()
                let ideas = try await FoodIdea.generate(context: context, provider: provider)
                try Task.checkCancellation()
                guard jobID == id,
                      AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel) == provider else { return }
                guard now.dayKey == Date.now.dayKey else {
                    status = "It’s a new day. Tap to get today’s ideas."
                    return
                }
                let ranked = profile.rank(ideas, for: .foodIdeas) {
                    .init(surface: .foodIdeas, window: now.dayKey, action: $0.meal, goal: nil)
                }
                store(Result(day: now.dayKey, usesLocation: enabled, ideas: ranked, isUnread: true, provider: provider))
                backgroundTask?.finish(success: true)
                isGenerating = false
                await NotificationManager.recordSurroundingsIdeasGenerated()
            } catch is CancellationError {
                if jobID == id { status = "Food Ideas was interrupted. Tap to try again." }
            } catch {
                guard jobID == id,
                      AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel) == provider else { return }
                AppLogger.report(error, operation: "Generate \(GenerationContract.foodIdeas.label) with \(provider.rawValue)", logger: AppLogger.food)
                if let detail = (error as? LocalModelRunError)?.errorDescription
                    ?? (error as? FoodIdea.GenerationError)?.errorDescription {
                    status = detail + " Tap to try again."
                } else {
                    status = "Couldn’t generate food ideas. Tap to try again."
                }
            }
        }
    }

    func clear() {
        if let jobID { interrupt(jobID, message: nil) }
        saved = nil
        status = nil
        do {
            try FileManager.default.removeItem(at: Self.file)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
        } catch {
            AppLogger.report(error, operation: "Delete saved Food Ideas", logger: AppLogger.persistence)
        }
    }

    private func interrupt(_ id: UUID, message: String?) {
        guard jobID == id else { return }
        generation?.cancel()
        if isGenerating { status = message }
        finish(id)
    }

    private func finish(_ id: UUID) {
        guard jobID == id else { return }
        jobID = nil
        activeProvider = nil
        generation = nil
        isGenerating = false
        backgroundTask?.finish(success: false)
        backgroundTask = nil
    }

    private func store(_ result: Result) {
        saved = result
        do {
            try Self.save(result)
        } catch {
            AppLogger.report(error, operation: "Save Food Ideas", logger: AppLogger.persistence)
        }
    }

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "FoodIdeas", directoryHint: .isDirectory)
            .appending(path: "today.json")
    }

    private static func save(_ result: Result) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(result).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

struct FoodIdea: Codable, Sendable {
    let meal: String
    let reason: String

    struct Context {
        let prompt: String
        let loggedMeals: Set<String>
        var retryPrompt: String? = nil
    }

    @MainActor
    static func context(logs: [DailyLog], settings: AppSettings, analysis: AdvancedAnalysis,
                        weather: SurroundingsWeather?, now: Date = .now, learning: String? = nil) -> Context {
        let history = logs.filter { $0.date <= now }
        let meals = history.flatMap { $0.foodEntries ?? [] }
            .filter { $0.timestamp <= now }
            .sorted { $0.timestamp > $1.timestamp }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        let lastMeals = meals.prefix(4).map { entry in
            let timing = entry.timestamp.dayKey == now.dayKey ? "Today" : "Earlier"
            return "- \(timing): \(String(entry.text.prefix(65)))"
        }
        let todayGoals = analysis.days.first { $0.date == today }?.goals ?? [:]
        let todayProgress = ActivityMapGoal.allCases.compactMap { goal in
            todayGoals[goal].map { "\(goal.title) \($0.formatted(.percent.precision(.fractionLength(0))))" }
        }
        let completed = analysis.days.filter { $0.date < today }
        let goals = ActivityMap.insights(for: completed.map(\.goals)).compactMap { insight in
            insight.average.map { "\(insight.goal.title) \($0.formatted(.percent.precision(.fractionLength(0)))) over \(insight.recorded) days" }
        }
        var sections = [
            "Goal focus: \(settings.dailyScoreProfile.label).",
            foodSummary("Today so far", entries: meals.filter { $0.timestamp >= today }),
            foodSummary("Last seven completed days", entries: meals.filter { $0.timestamp >= week && $0.timestamp < today }),
            foodSummary("Earlier history", entries: meals.filter { $0.timestamp < week })
        ]
        if !todayProgress.isEmpty { sections.append("Today’s goal progress: " + todayProgress.joined(separator: ", ")) }
        if !goals.isEmpty { sections.append("Historical goal averages: " + goals.joined(separator: ", ")) }
        if let pattern = analysis.associations.first { sections.append(pattern.description) }
        if let learning { sections.append(learning) }
        if !lastMeals.isEmpty { sections.append("Meal examples for context only:\n" + lastMeals.joined(separator: "\n")) }
        let picked = history.first { $0.dayKey == now.dayKey }?.surroundingsFoodIdeas ?? []
        if !picked.isEmpty { sections.append("Already followed today: \(picked.suffix(4).map { String($0.prefix(75)) }.joined(separator: "; "))") }
        if let weather, let context = SurroundingsSuggestion.make(weather: weather, now: now) {
            let examples = context.foodPointers(in: weather.region, on: now)
            sections.append("Optional local examples:\n" + examples.prefix(2).joined(separator: "\n"))
        }
        let brief = [sections[0], sections[1], sections[2]]
            + todayProgress + lastMeals.prefix(2)
        return Context(prompt: sections.joined(separator: "\n\n"),
                       loggedMeals: Set(meals.map { mealKey($0.text) } + picked.map(mealKey)),
                       retryPrompt: brief.joined(separator: "\n"))
    }

    private static func foodSummary(_ label: String, entries: [FoodEntry]) -> String {
        guard !entries.isEmpty else { return "\(label): no recorded food." }
        let score = FoodScoreCalculator.aggregate(entries: entries)
        let exposures = FoodExposureCalculator.totals(entries: entries)
        let days = Set(entries.map { $0.timestamp.dayKey }).count
        let quality = score.score.map { "mean food quality \($0)/100 (\(score.coverageDescription))" }
            ?? "no assessed entries"
        let drinksAndSnacks = exposures.trackedEntries > 0
            ? "\(exposures.sugaryItemCount) sugary and \(exposures.caffeineCount) caffeinated items from \(exposures.trackedEntries) tagged entries"
            : "no entries with sugar or caffeine tags"
        return "\(label): \(entries.count) recorded entries across \(days) days, \(quality), \(drinksAndSnacks)."
    }

    private static func mealKey(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    @MainActor
    static func generate(context: Context, provider: BrainDumpModelProvider) async throws -> [Self] {
        try await generate(context: context) { prompt in
            try await requestIdeas(prompt: prompt, provider: provider)
        }
    }

    @MainActor
    static func generate(context: Context, request: @MainActor (String) async throws -> [Self]) async throws -> [Self] {
        var first: [Self] = []
        do {
            first = try await request(context.prompt)
        } catch is CancellationError {
            throw CancellationError()
        } catch is GenerationError {
            // Regenerate once when the model returned an unusable format.
        } catch is DecodingError {
            // A malformed JSON reply can be corrected on the second attempt.
        } catch LocalModelRunError.emptyResponse {
            // Try the more compact prompt if the model produced no final text.
        }
        try Task.checkCancellation()

        let usable = distinctIdeas(first, excluding: context.loggedMeals)
        if !usable.isEmpty { return usable }

        let retry = (context.retryPrompt ?? context.prompt)
            + "\nGive one new meal or snack. Use a short name and one reason. Return JSON only."
        let revised = try await request(retry)
        try Task.checkCancellation()
        let ideas = distinctIdeas(revised, excluding: context.loggedMeals)
        guard !ideas.isEmpty else { throw GenerationError.incomplete }
        return ideas
    }

    private static func requestIdeas(prompt: String, provider: BrainDumpModelProvider) async throws -> [Self] {
        let contract = GenerationContract.foodIdeas
        if provider == .apple {
            #if canImport(FoundationModels)
            let response = try await LanguageModelSession(instructions: contract.instructions).respond(
                to: prompt, generating: AppleResponse.self,
                options: GenerationOptions(maximumResponseTokens: contract.maximumResponseTokens)
            )
            return response.content.ideas.map { Self(meal: $0.meal, reason: $0.reason) }
            #else
            throw GenerationError.incomplete
            #endif
        } else {
            let output = try await GemmaBrainDumpService.shared.interpretActivityMap(
                prompt, instructions: contract.textModelInstructions,
                provider: provider, thinking: false, maxOutputTokens: contract.maximumResponseTokens,
                recoverPartialOnTimeout: true
            )
            return try decode(output)
        }
    }

    static func decode(_ output: String) throws -> [Self] {
        for object in ModelJSON.values(in: output, opening: "{", closing: "}") {
            if let response = try? JSONDecoder().decode(Response.self, from: object), !response.ideas.isEmpty {
                return response.ideas
            }
        }

        // A token limit may cut off the envelope after an entire idea was emitted.
        if let start = output.firstMatch(of: /"ideas"\s*:\s*\[/) {
            let tail = String(output[start.range.upperBound...])
            let array = ModelJSON.firstArray(in: "[" + tail)
            let entries = array.flatMap { String(data: $0, encoding: .utf8) } ?? tail
            let recovered = ModelJSON.values(in: entries, opening: "{", closing: "}").compactMap {
                try? JSONDecoder().decode(Self.self, from: $0)
            }
            if !recovered.isEmpty { return recovered }
        }
        throw GenerationError.incomplete
    }

    static func distinctIdeas(_ ideas: [Self], excluding loggedMeals: Set<String> = []) -> [Self] {
        var seen = loggedMeals
        let valid = ideas.compactMap { idea -> Self? in
            let meal = idea.meal.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = ActivityMap.presentationSentence(idea.reason)
            guard meal.count <= 120, reason.count <= 240, meal.contains(where: \.isLetter),
                  reason.contains(where: \.isLetter), seen.insert(mealKey(meal)).inserted else { return nil }
            return Self(meal: meal, reason: reason)
        }
        return Array(valid.prefix(SurroundingsSuggestion.foodSlotCount))
    }

    enum GenerationError: LocalizedError {
        case incomplete

        var errorDescription: String? { "The selected model didn’t return usable food ideas." }
    }

    private struct Response: Decodable {
        let ideas: [FoodIdea]

        private enum CodingKeys: String, CodingKey { case ideas }

        init(from decoder: Decoder) throws {
            let response = try decoder.container(keyedBy: CodingKeys.self)
            var entries = try response.nestedUnkeyedContainer(forKey: .ideas)
            var decoded: [FoodIdea] = []
            while !entries.isAtEnd {
                let entry = try entries.superDecoder()
                if let idea = try? FoodIdea(from: entry) { decoded.append(idea) }
            }
            ideas = decoded
        }
    }

    #if canImport(FoundationModels)
    @Generable
    fileprivate struct AppleResponse {
        @Guide(description: "Up to three distinct meal or snack ideas", .count(1...3))
        var ideas: [AppleIdea]
    }

    @Generable
    fileprivate struct AppleIdea {
        @Guide(description: "A specific short meal or snack with ingredients")
        var meal: String
        @Guide(description: "One short sentence explaining what this change could improve, tied to a recorded pattern or goal focus")
        var reason: String
    }
    #endif
}

struct SurroundingsFoodIdeasSheet: View {
    let ideas: [FoodIdea]
    let foodPicks: [String]
    let day: String
    let onPickFood: (String, Bool) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var saveError = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(ideas, id: \.meal) { idea in
                        ideaRow(idea.meal, reason: idea.reason)
                    }
                    ForEach(foodPicks.filter { pick in !ideas.contains { $0.meal == pick } }, id: \.self) { pick in
                        ideaRow(pick, reason: nil)
                    }
                    ChecklistBonusFooter(earned: !foodPicks.isEmpty)
                    Text("Check ingredients against your diet and allergies.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if saveError {
                        Text("Couldn’t save this idea. Please try again.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .clinicalCard()
                .padding()
            }
            .background(DrJayTheme.canvas.ignoresSafeArea())
            .navigationTitle("Food Ideas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(DrJayTheme.primary)
    }

    private func ideaRow(_ meal: String, reason: String?) -> some View {
        let picked = foodPicks.contains(meal)
        let item = ActionFeedback.Item(surface: .foodIdeas, window: day, action: meal, goal: nil)
        return ActionFeedbackRow(item: item, evidence: reason, checked: picked,
                                 canToggle: !isSaving && (picked || foodPicks.count < SurroundingsSuggestion.foodSlotCount)) {
            isSaving = true
            saveError = false
            Task {
                if await onPickFood(meal, !picked) {
                    ActionLearningStore.shared.setCompleted(!picked, item: item)
                } else {
                    saveError = true
                }
                isSaving = false
            }
        }
    }
}

/// Kept apart from TodayView's long modifier chain, which the type checker struggles with.
struct SurroundingsWaterWatcher: ViewModifier {
    let snapshot: SurroundingsWeather?
    let waterLogged: Int?
    let onSnapshot: (SurroundingsWeather?) -> Void
    let onWaterLogged: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: snapshot) { _, new in onSnapshot(new) }
            .onChange(of: waterLogged) { _, _ in onWaterLogged() }
    }
}
