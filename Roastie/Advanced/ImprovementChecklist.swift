import Foundation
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
    static let patternNotifications = "advanced.patternNotifications"
    static let lastPatternNotification = "advanced.lastPatternNotification"

    static func provider(for key: String) -> BrainDumpModelProvider? {
        let models = BrainDumpModelManager.shared
        let available = models.availableProviders
        if let stored = AppConfig.sharedDefaults.string(forKey: key),
           let override = BrainDumpModelProvider(rawValue: stored),
           available.contains(override) {
            return override
        }
        return available.contains(models.selectedProvider) ? models.selectedProvider : nil
    }

    static func reset() {
        for key in [insightsModel, checklistModel, checklistEnabled, checklistRefreshUsage, patternNotifications, lastPatternNotification] {
            AppConfig.sharedDefaults.removeObject(forKey: key)
        }
    }
}

enum AdvancedModel {
    static func rank(_ ids: [String], context: String, provider: BrainDumpModelProvider,
                     selectionRule: String = "Rank the supplied IDs by relevance.", thinking: Bool? = nil) async throws -> [String] {
        let instructions = "\(selectionRule) Use the recorded evidence and supplied IDs. Return only a JSON array of ID strings, without prose."
        let prompt = "Available IDs: \(ids.joined(separator: ", ")).\n\(context)"
        let reply: String
        if provider == .apple {
            #if canImport(FoundationModels)
            guard SystemLanguageModel.default.isAvailable else { return [] }
            let response = try await LanguageModelSession(instructions: instructions).respond(to: prompt, generating: Ranking.self)
            return response.content.ids
            #else
            return []
            #endif
        } else {
            reply = try await GemmaBrainDumpService.shared.interpretActivityMap(prompt, instructions: instructions,
                                                                                provider: provider, thinking: thinking)
        }
        guard let first = reply.firstIndex(of: "["), let last = reply.lastIndex(of: "]"), first < last else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(reply[first...last].utf8))) ?? []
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
    }

    struct Window: Codable, Sendable {
        let items: [Item]
        var checked: Set<String> = []
        var source: String = "Local analysis"
        var retainedBonus: Bool? = nil
        var personalized: Bool? = nil

        var isGenerated: Bool { personalized == true }
        var bonusEarned: Bool { retainedBonus == true || !checked.isEmpty }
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

    func ensure(logs: [DailyLog], settings: AppSettings, now: Date, refresh: Bool = false) async {
        let start = Self.start(for: now)
        let key = start.dayKey
        guard (refresh || windows[key]?.isGenerated != true), generating.insert(key).inserted else { return }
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
        let weights = settings.dailyScoreProfile.weights
        let priority: ActivityMapGoal? = switch settings.dailyScoreProfile {
        case .balanced: nil
        case .foodFocus: .food
        case .sleepFocus: .sleep
        case .movementFocus: .exercise
        }
        let recent = analysis.days.filter { $0.date < now.startOfDay }.sorted { $0.date > $1.date }
        let observations = ActivityMapGoal.allCases.map { goal in
            let observed = recent.compactMap { $0.goals[goal] }
            let lastWeek = recent.prefix(7).compactMap { $0.goals[goal] }
            let shortfall = observed.isEmpty ? 0.4 : observed.map { 1 - $0 }.reduce(0, +) / Double(observed.count)
            let recentGap = lastWeek.isEmpty ? shortfall : lastWeek.map { 1 - $0 }.reduce(0, +) / Double(lastWeek.count)
            let weight = switch goal {
            case .sleep: weights.sleep
            case .water: weights.water
            case .food: weights.food
            case .steps, .exercise: weights.movement / 2
            }
            return (goal, (shortfall + recentGap) * weight, observed.count)
        }
        let paired = Set(analysis.associations.map(\.goal))
        let sortedGoals = observations.sorted {
            let left = $0.1 + (paired.contains($0.0) ? 0.02 : 0)
            let right = $1.1 + (paired.contains($1.0) ? 0.02 : 0)
            return left == right ? $0.0.rawValue < $1.0.rawValue : left > right
        }.map(\.0)
        let goals: [ActivityMapGoal]
        if let priority {
            let focus: [ActivityMapGoal] = priority == .exercise ? [.steps, .exercise, .steps] : [priority, priority, priority]
            let remainder = sortedGoals.filter { !focus.contains($0) }
            goals = focus + remainder.prefix(2)
        } else {
            goals = sortedGoals
        }
        let current = analysis.days.first { $0.date == now.startOfDay }?.goals ?? [:]
        let fullCatalog = Self.candidates(today: current, recent: Array(recent.prefix(7)), settings: settings)
        let previousIDs = Set(windows[key].flatMap { $0.isGenerated ? $0.items.map(\.id) : nil } ?? [])
        let catalog = ActivityMapGoal.allCases.flatMap { goal -> [Item] in
            guard goals.contains(goal) else { return [] }
            let options = fullCatalog.filter { $0.goal == goal }
            let unused = options.filter { !previousIDs.contains($0.id) }
            let slots = goals.filter { $0 == goal }.count
            if unused.count >= slots { return unused }
            if !unused.isEmpty, options.count > slots,
               let replaced = options.first(where: { previousIDs.contains($0.id) }) {
                return options.filter { $0.id != replaced.id }
            }
            return options
        }
        let history = observations.map { "\($0.0.rawValue): \($0.2) recorded days, weighted goal gap \($0.1.formatted())" }
        let context = (["Profile: \(settings.dailyScoreProfile.label)"] + history
                       + analysis.associations.prefix(2).map(\.description)
                       + analysis.changes.prefix(1).map(\.description)).joined(separator: "\n")
        do {
            let items = try await Self.choose(goals: goals, catalog: catalog, context: context, provider: provider)
            guard !Task.isCancelled, revision == generation,
                  AppConfig.sharedDefaults.bool(forKey: AdvancedPreferences.checklistEnabled),
                  Self.start(for: .now).dayKey == key else { return }
            guard let items else {
                failures[key] = "The selected model didn’t return a complete checklist. Try refreshing again."
                return
            }
            let prior = windows[key]
            var saved = Window(items: items, source: provider.label, personalized: true)
            let unchanged = items.filter { candidate in
                prior?.items.contains(where: { $0.id == candidate.id && $0.action == candidate.action }) == true
            }
            saved.checked = prior?.checked.intersection(unchanged.map(\.id)) ?? []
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
                failures[key] = "Couldn’t run the selected model. Try again or choose another model in Settings."
                AppLogger.report(error, operation: "Rank improvement actions", logger: AppLogger.health)
            }
        }
    }

    static func choose(goals: [ActivityMapGoal], catalog: [Item], context: String,
                       provider: BrainDumpModelProvider) async throws -> [Item]? {
        let numbered = catalog.enumerated().map { index, item in ("A\(index + 1)", item) }
        let groups = ActivityMapGoal.allCases.filter { goals.contains($0) }.map { goal in
            let options = numbered.filter { $0.1.goal == goal }
            let lines = options.map { "\($0.0): \($0.1.action)" }.joined(separator: "\n")
            let evidence = options.first?.1.evidence ?? ""
            return "\(goal.rawValue) — choose \(goals.filter { $0 == goal }.count). \(evidence)\n\(lines)"
        }
        let prompt = ([context] + groups).joined(separator: "\n")
        let ranking = try await AdvancedModel.rank(
            numbered.map(\.0), context: prompt, provider: provider,
            selectionRule: "Choose exactly \(goals.count) distinct IDs. Take the requested number from each goal group.",
            thinking: false
        )
        let aliases = Dictionary(uniqueKeysWithValues: numbered.map { ($0.0, $0.1.id) })
        return items(from: ranking.compactMap { aliases[$0] }, for: goals, catalog: catalog)
    }

    static func items(from ranking: [String], for goals: [ActivityMapGoal], catalog: [Item]) -> [Item]? {
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        var available = ranking.compactMap { byID[$0] }
        var selected: [Item] = []
        for goal in goals {
            guard let item = available.first(where: { $0.goal == goal }) else { return nil }
            selected.append(item)
            available.removeAll { $0.id == item.id }
        }
        return selected
    }

    func toggle(_ item: Item, in key: String) {
        guard var window = windows[key], window.isGenerated,
              window.items.contains(where: { $0.id == item.id }) else { return }
        if window.checked.remove(item.id) == nil { window.checked.insert(item.id) }
        save(window, for: key)
    }

    func clear() {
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
