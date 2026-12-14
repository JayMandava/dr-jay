import Foundation
import LiteRTLM
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor
enum AdvancedPreferences {
    static let insightsModel = "advanced.insightsModel"
    static let checklistModel = "advanced.checklistModel"
    static let checklistEnabled = "advanced.checklistEnabled"
    static let checklistRefreshUsage = "advanced.successfulChecklistRefreshUsage"
    static let wearablePlaceNotes = "advanced.wearablePlaceNotes"
    static let patternNotifications = "advanced.patternNotifications"
    static let lastPatternNotification = "advanced.lastPatternNotification"

    static var availableProviders: [BrainDumpModelProvider] {
        BrainDumpModelManager.shared.availableProviders.filter { provider in
            #if canImport(FoundationModels)
            provider != .apple || SystemLanguageModel.default.isAvailable
            #else
            provider != .apple
            #endif
        }
    }

    static func provider(for key: String) -> BrainDumpModelProvider? {
        resolveProvider(AppConfig.sharedDefaults.string(forKey: key) ?? "",
                        default: BrainDumpModelManager.shared.selectedProvider, available: availableProviders)
    }

    static func resolveProvider(_ stored: String, default fallback: BrainDumpModelProvider,
                                available: [BrainDumpModelProvider]) -> BrainDumpModelProvider? {
        let selected = stored.isEmpty ? fallback : BrainDumpModelProvider(rawValue: stored)
        return selected.flatMap { available.contains($0) ? $0 : nil }
    }

    static func reset() {
        for key in [insightsModel, checklistModel, checklistEnabled, checklistRefreshUsage, patternNotifications, lastPatternNotification, wearablePlaceNotes] {
            AppConfig.sharedDefaults.removeObject(forKey: key)
        }
    }
}

enum AdvancedModel {
    static func rank(_ ids: [String], context: String, provider: BrainDumpModelProvider,
                     selectionRule: String = "Rank the supplied IDs by relevance.", thinking: Bool? = nil,
                     maxOutputTokens: Int = 384, recoverPartialOnTimeout: Bool = false,
                     constrainChecklistOutput: Bool = false) async throws -> [String] {
        let contract = GenerationContract.ranking(rule: selectionRule, maximumResponseTokens: maxOutputTokens)
        let prompt = "Available IDs: \(ids.joined(separator: ", ")).\n\(context)"
        if provider == .apple {
            #if canImport(FoundationModels)
            guard SystemLanguageModel.default.isAvailable else { return [] }
            let response = try await LanguageModelSession(instructions: contract.instructions).respond(
                to: prompt, generating: Ranking.self,
                options: GenerationOptions(maximumResponseTokens: contract.maximumResponseTokens)
            )
            return validatedRanking(response.content.ids, allowed: ids)
            #else
            return []
            #endif
        }
        let reply = try await GemmaBrainDumpService.shared.interpretActivityMap(
            prompt, instructions: contract.textModelInstructions, provider: provider,
            thinking: thinking, maxOutputTokens: contract.maximumResponseTokens,
            recoverPartialOnTimeout: recoverPartialOnTimeout,
            responsePattern: constrainChecklistOutput ? checklistPattern(ids) : nil
        )
        return decodeRanking(reply, allowed: ids)
    }

    static func checklistPattern(_ ids: [String]) -> String? {
        guard !ids.isEmpty, ids.allSatisfy({ $0.wholeMatch(of: /A[1-9][0-9]*/) != nil }) else { return nil }
        let options = ids.map { "\"\($0)\"" }.joined(separator: "|")
        let choice = "(\(options))"
        let whitespace = #"[ \t\n]*"#
        return #"\["# + whitespace + choice
            + "(\(whitespace),\(whitespace)\(choice)){0,\(min(ids.count, ChecklistPlan.maximumItems) - 1)}"
            + whitespace + #"]"#
    }

    static func decodeRanking(_ reply: String, allowed: [String]) -> [String] {
        for array in ModelJSON.values(in: reply, opening: "[", closing: "]") {
            guard let decoded = try? JSONDecoder().decode([String].self, from: array) else { continue }
            let ranked = validatedRanking(decoded, allowed: allowed)
            if !ranked.isEmpty { return ranked }
        }
        // Checklist aliases may arrive as a plain list or Markdown ranking.
        func isAlias(_ id: String) -> Bool {
            id.first == "A" && !id.dropFirst().isEmpty && id.dropFirst().allSatisfy(\.isNumber)
        }
        guard allowed.allSatisfy(isAlias) else { return [] }
        let tokens = reply.split { $0.isWhitespace || $0 == "," }.map {
            String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        if tokens.allSatisfy(isAlias) { return validatedRanking(tokens, allowed: allowed) }

        let lines = reply.split(whereSeparator: \.isNewline)
        let ranked = lines.compactMap { line -> String? in
            guard let entry = line.firstMatch(of: /^\s*(?:[0-9]+[.)]|[-*•])\s+[*`"]{0,3}(A[0-9]+)\b/) else { return nil }
            return String(entry.1)
        }
        if !ranked.isEmpty { return validatedRanking(ranked, allowed: allowed) }

        // Recover complete string values from a JSON array cut off at the token limit.
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["), !trimmed.contains("]") else { return [] }
        guard let prefix = trimmed.firstMatch(of: /^\[\s*"A[0-9]+"(?:\s*,\s*"A[0-9]+")*/) else { return [] }
        let partial = prefix.0.matches(of: /"(A[0-9]+)"/).map { String($0.1) }
        return validatedRanking(partial, allowed: allowed)
    }

    private static func validatedRanking(_ ranking: [String], allowed: [String]) -> [String] {
        var remaining = Set(allowed)
        return ranking.filter { remaining.remove($0) != nil }
    }

    #if canImport(FoundationModels)
    @Generable
    fileprivate struct Ranking {
        @Guide(description: "Supplied IDs in rank order. Use only IDs supplied in the prompt.")
        var ids: [String]
    }
    #endif
}

@MainActor @Observable
final class ImprovementChecklist {
    struct Item: Codable, Identifiable, Sendable {
        let id: String
        let goal: ActivityMapGoal
        let action: String
        var evidence: String? = nil
        var strategy: String? = nil
        var doneWhen: String? = nil

        func feedback(in window: String) -> ActionFeedback.Item {
            .init(surface: .checklist, window: window, action: action, goal: goal.rawValue, strategy: strategy)
        }
    }

    struct Window: Codable, Sendable {
        let items: [Item]
        var checked: Set<String> = []
        var source: String = "Local analysis"
        var retainedBonus: Bool? = nil
        var personalized: Bool? = nil
        var contractVersion: Int? = nil

        var isGenerated: Bool { personalized == true }
        var bonusEarned: Bool { retainedBonus == true || !checked.isEmpty }
        var checkedItems: [Item] { items.filter { checked.contains($0.id) } }
    }

    struct RefreshUsage: Codable, Sendable {
        static let limit = 2
        var day = ""
        var count = 0

        func remaining(on day: String) -> Int {
            day == self.day ? max(0, Self.limit - count) : Self.limit
        }

        mutating func consume(on day: String) -> Bool {
            let remaining = remaining(on: day)
            guard remaining > 0 else { return false }
            self.day = day
            count = Self.limit - remaining + 1
            return true
        }
    }

    static let shared = ImprovementChecklist()
    private(set) var windows: [String: Window]
    private(set) var generating: Set<String> = []
    private(set) var failures: [String: String] = [:]
    private(set) var refreshUsage: RefreshUsage
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var manualRefresh: Task<Void, Never>?

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "ImprovementChecklist", directoryHint: .isDirectory)
            .appending(path: "history.json")
    }

    private init() {
        windows = (try? JSONDecoder().decode([String: Window].self, from: Data(contentsOf: Self.file))) ?? [:]
        refreshUsage = AppConfig.sharedDefaults.data(forKey: AdvancedPreferences.checklistRefreshUsage)
            .flatMap { try? JSONDecoder().decode(RefreshUsage.self, from: $0) } ?? RefreshUsage()
    }

    nonisolated static func start(for date: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: date)
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
        if date >= noon { return noon }
        return calendar.date(byAdding: .day, value: -1, to: noon) ?? noon
    }

    func requestRefresh(now: Date) {
        let key = Self.start(for: now).dayKey
        guard manualRefresh == nil, !generating.contains(key),
              refreshUsage.remaining(on: now.dayKey) > 0 else { return }
        let remaining = refreshUsage.remaining(on: now.dayKey)
        let background = GenerationBackgroundTask(title: "Improvement Checklist") { [weak self] in
            guard let self else { return }
            manualRefresh?.cancel()
            failures[key] = "The checklist refresh was interrupted. Tap Refresh to try again."
        }
        manualRefresh = Task {
            defer { manualRefresh = nil }
            await DayCoordinator.shared.prepareImprovementChecklist(now: now, refresh: true, background: background)
            background.finish(success: refreshUsage.remaining(on: now.dayKey) < remaining)
        }
    }

    func ensure(logs: [DailyLog], settings: AppSettings, now: Date, refresh: Bool = false,
                background: GenerationBackgroundTask? = nil) async {
        let start = Self.start(for: now)
        let key = start.dayKey
        guard (refresh || windows[key]?.contractVersion != ChecklistPlan.version),
              generating.insert(key).inserted else { return }
        defer { generating.remove(key) }
        failures.removeValue(forKey: key)
        let generation = revision
        guard let provider = AdvancedPreferences.provider(for: AdvancedPreferences.checklistModel) else {
            failures[key] = "The selected model is unavailable. Choose an installed model in Settings."
            return
        }
        if refresh {
            guard refreshUsage.remaining(on: now.dayKey) > 0 else { return }
        }
        let analysis = await ActivityMapSession.analysis(logs: logs, settings: settings, now: now)
        guard !Task.isCancelled, revision == generation else { return }
        let priorWindow = windows[key]
        let learning = ActionLearningStore.shared.profile(now: now)
        let plan = ChecklistPlan.make(
            days: analysis.days, foodEntries: logs.flatMap { $0.foodEntries ?? [] },
            settings: settings, now: now, learning: learning,
            previous: refresh ? priorWindow?.items ?? [] : [], checked: priorWindow?.checkedItems ?? [],
            associations: analysis.associations, changes: analysis.changes
        )
        guard !plan.goals.isEmpty else {
            failures[key] = "No new actions fit this checklist window yet."
            return
        }
        background?.preparedInput()
        do {
            let selection = try await Self.choose(goals: plan.goals, catalog: plan.catalog,
                                                  context: plan.context, provider: provider)
            guard !Task.isCancelled, revision == generation,
                  AppConfig.sharedDefaults.bool(forKey: AdvancedPreferences.checklistEnabled),
                  Self.start(for: .now).dayKey == key else { return }
            guard AdvancedPreferences.provider(for: AdvancedPreferences.checklistModel) == provider else {
                failures[key] = "Checklist model changed. Tap Refresh to use the new model."
                return
            }
            guard let selection else {
                failures[key] = "The selected model didn’t return usable checklist actions. Try refreshing again."
                return
            }
            // Read check-offs again in case the user completed something during generation.
            let prior = windows[key]
            let checked = prior?.checkedItems ?? []
            let checkedIDs = Set(checked.map(\.id))
            let newItems = selection.filter { !checkedIDs.contains($0.id) }
            let items = Array((checked + newItems).prefix(ChecklistPlan.maximumItems))
            var saved = Window(items: items, source: provider.label, personalized: true,
                               contractVersion: ChecklistPlan.version)
            let unchanged = items.filter { candidate in
                prior?.items.contains(where: { $0.id == candidate.id && $0.action == candidate.action }) == true
            }
            let unchangedIDs = Set(unchanged.map(\.id))
            let recovered = items.filter {
                !unchangedIDs.contains($0.id) && ActionLearningStore.shared.isCompleted($0.feedback(in: key))
            }
            saved.checked = (prior?.checked.intersection(unchangedIDs) ?? []).union(recovered.map(\.id))
            saved.retainedBonus = prior?.bonusEarned == true && saved.checked.isEmpty
            if save(saved, for: key) {
                if refresh {
                    var updated = refreshUsage
                    if updated.consume(on: now.dayKey), let data = try? JSONEncoder().encode(updated) {
                        AppConfig.sharedDefaults.set(data, forKey: AdvancedPreferences.checklistRefreshUsage)
                        refreshUsage = updated
                    }
                }
                await NotificationManager.syncEveningReminder(.checklist)
            } else {
                failures[key] = "Couldn’t save the new checklist."
            }
        } catch {
            if !Task.isCancelled, revision == generation {
                failures[key] = (error as? LocalModelRunError)?.errorDescription
                    ?? "Couldn’t run the selected model. Try again or choose another model in Settings."
                AppLogger.report(error, operation: "Rank improvement actions (v\(ChecklistPlan.version)) with \(provider.rawValue)", logger: AppLogger.health)
            }
        }
    }

    static func choose(goals: [ActivityMapGoal], catalog: [Item], context: String,
                       provider: BrainDumpModelProvider) async throws -> [Item]? {
        let numbered = catalog.enumerated().map { index, item in ("A\(index + 1)", item) }
        var describedGoals: Set<ActivityMapGoal> = []
        let lines = numbered.map { alias, item in
            let recorded = describedGoals.insert(item.goal).inserted ? item.evidence : nil
            return ["\(alias) (\(item.goal.title)): \(item.action)", recorded]
                .compactMap { $0 }.joined(separator: " ")
        }
        let prompt = ([context, "Proposed actions:"] + lines + [#"Reply like ["A1"]."#]).joined(separator: "\n")
        let ids = numbered.map(\.0)
        let aliases = Dictionary(uniqueKeysWithValues: numbered.map { ($0.0, $0.1.id) })
        let ranking: [String]
        do {
            ranking = try await AdvancedModel.rank(
                ids, context: prompt, provider: provider,
                selectionRule: ChecklistPlan.rankingRule, thinking: false, maxOutputTokens: 48,
                recoverPartialOnTimeout: true, constrainChecklistOutput: true
            )
        } catch LocalModelRunError.emptyResponse {
            ranking = []
        } catch LocalModelRunError.timedOut {
            ranking = []
        } catch let error as LiteRTLMError {
            try Task.checkCancellation()
            AppLogger.report(error, operation: "Constrain checklist ranking with \(provider.rawValue)", logger: AppLogger.health)
            ranking = []
        }
        if !ranking.isEmpty { return completeSelection(ranking.compactMap { aliases[$0] }, for: goals, catalog: catalog) }

        try Task.checkCancellation()
        let brief = ([context.components(separatedBy: "\n").first ?? ""] + lines).joined(separator: "\n")
        let retry = try await AdvancedModel.rank(
            ids, context: brief, provider: provider,
            selectionRule: "Select up to three useful checklist actions. Output IDs only.",
            thinking: false, maxOutputTokens: 64, recoverPartialOnTimeout: true
        )
        return completeSelection(retry.compactMap { aliases[$0] }, for: goals, catalog: catalog)
    }

    static func completeSelection(_ selected: [String], for goals: [ActivityMapGoal], catalog: [Item]) -> [Item]? {
        let permitted = Set(catalog.map(\.id))
        let eligible = selected.filter(permitted.contains)
        guard !eligible.isEmpty else { return nil }
        return items(from: eligible + catalog.map(\.id), for: goals, catalog: catalog)
    }

    static func items(from ranking: [String], for goals: [ActivityMapGoal], catalog: [Item]) -> [Item]? {
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        var available = ranking.compactMap { byID[$0] }
        var selected: [Item] = []
        for goal in goals {
            let pickedStrategies = Set(selected.filter { $0.goal == goal }.compactMap(\.strategy))
            guard let item = available.first(where: {
                $0.goal == goal && ($0.strategy.map { !pickedStrategies.contains($0) } ?? true)
            }) else { return nil }
            selected.append(item)
            available.removeAll { $0.id == item.id }
        }
        return selected
    }

    func toggle(_ item: Item, in key: String) {
        guard var window = windows[key], window.isGenerated,
              window.items.contains(where: { $0.id == item.id && $0.action == item.action }) else { return }
        if window.checked.remove(item.id) == nil { window.checked.insert(item.id) }
        if save(window, for: key) {
            ActionLearningStore.shared.setCompleted(window.checked.contains(item.id), item: item.feedback(in: key))
        }
    }

    func clear() {
        manualRefresh?.cancel()
        revision = UUID()
        windows = [:]
        failures = [:]
        refreshUsage = RefreshUsage()
        do {
            if FileManager.default.fileExists(atPath: Self.file.path) { try FileManager.default.removeItem(at: Self.file) }
        } catch {
            AppLogger.report(error, operation: "Reset improvement history", logger: AppLogger.persistence)
        }
    }

    @discardableResult
    private func save(_ window: Window, for key: String) -> Bool {
        var updated = windows
        updated[key] = window
        do {
            var folder = Self.file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try folder.setResourceValues(attributes)
            try JSONEncoder().encode(updated).write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            windows = updated
            return true
        } catch {
            AppLogger.report(error, operation: "Save improvement checklist", logger: AppLogger.persistence)
            return false
        }
    }

    static func candidates(today: [ActivityMapGoal: Double], recent: [AdvancedAnalysis.Day], settings: AppSettings) -> [Item] {
        return ActivityMapGoal.allCases.flatMap { goal -> [Item] in
            let observations = recent.compactMap { $0.goals[goal] }
            let below = observations.filter { $0 < 0.9 }.count
            let evidence: String
            if let progress = today[goal] {
                let current = progress.formatted(.percent.precision(.fractionLength(0)))
                evidence = "\(goal.title) is at \(current) of the goal today."
            } else if !observations.isEmpty {
                evidence = "\(goal.title) was below 90% of the goal on \(below) of \(observations.count) recent logged days."
            } else {
                evidence = "No recent \(goal.title.lowercased()) log to compare."
            }

            let actions: [String]
            let progress = today[goal]
            switch goal {
            case .sleep:
                let shortfall = observations.isEmpty ? false : below * 2 >= observations.count && below > 0
                actions = [
                    shortfall ? "Set tonight’s wind-down reminder 20 minutes earlier." : "Pick a wind-down time that fits tomorrow’s wake-up.",
                    "Set a phone quiet period for the last 20 minutes before bed.",
                    progress == nil ? "Log last night’s sleep when you have the total." : "Put your charger outside reach before you get into bed.",
                    "Move one evening task to tomorrow so it won’t run into bedtime."
                ]
            case .water:
                let bottles = max(1, settings.waterGoalBottles)
                if progress == 1 {
                    actions = [
                        "Wash and set out your \(settings.bottleSizeMl) mL bottle for tomorrow.",
                        "Refill your bottle before leaving home tomorrow.",
                        "Check today’s water log for a missed or duplicate bottle.",
                        "Decide where you’ll keep your bottle at tomorrow’s first meal."
                    ]
                } else {
                    actions = [
                        "Set your \(settings.bottleSizeMl) mL bottle beside your next meal.",
                        "Refill your bottle before your next work or study block.",
                        "Record the next bottle you finish toward your \(bottles)-bottle goal.",
                        "Check the water log before dinner and add any bottles you already finished."
                    ]
                }
            case .food:
                actions = [
                    progress.map { $0 < 0.9 } == true
                        ? "Pick one fruit or vegetable to add to your next meal."
                        : "Log what you ate at your next meal while you still remember it.",
                    "Decide on one part of your next meal before you order or cook.",
                    "Check whether today’s food log is missing a meal or snack.",
                    "Choose a meal you enjoyed recently and note one part you’d repeat."
                ]
            case .steps:
                if let progress, progress > 0, progress < 1 {
                    let next = max(1, min(500, Int((Double(settings.stepGoal) * (1 - progress)).rounded())))
                    actions = [
                        "Use a short familiar walk to add \(next.formatted()) steps if it fits today.",
                        "Take the walkable part of one nearby errand and check your step count afterward.",
                        "Split a short walk into two breaks and see how much of the step gap they cover.",
                        "Pick where you’ll take a walking break before your next long seated block."
                    ]
                } else {
                    actions = [
                        "Check your step count after your next walk to confirm it was recorded.",
                        "Pick one walkable errand for the next time you go out.",
                        "Choose a short familiar route for tomorrow and set aside time for it.",
                        "Set a reminder to take a walking break before the next long seated block."
                    ]
                }
            case .exercise:
                if let progress, progress < 1 {
                    let minutes = max(1, min(10, Int((Double(settings.movementGoalMinutes) * (1 - progress)).rounded())))
                    actions = [
                        "Set aside \(minutes) minutes for movement you already enjoy, if it fits today.",
                        "Log the duration of any workout you already completed today.",
                        "Choose a time for your next movement break before the day fills up.",
                        "Lay out what you need for the next activity you planned."
                    ]
                } else {
                    actions = [
                        "Check that the duration was recorded for your most recent workout.",
                        "Choose a time for your next planned activity.",
                        "Put the gear for your next planned activity where you’ll see it.",
                        "Pick an enjoyable movement break for the next day you’re free."
                    ]
                }
            }
            return actions.enumerated().map { offset, action in
                Item(id: "\(goal.rawValue)-personal-\(offset)", goal: goal, action: action, evidence: evidence)
            }
        }
    }
}
