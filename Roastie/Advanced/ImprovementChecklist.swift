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
        for key in [insightsModel, checklistModel, checklistEnabled, patternNotifications, lastPatternNotification] {
            AppConfig.sharedDefaults.removeObject(forKey: key)
        }
    }
}

enum AdvancedModel {
    static func rank(_ ids: [String], context: String, provider: BrainDumpModelProvider) async throws -> [String] {
        let instructions = "Rank the supplied IDs by relevance to the user's goals and recorded evidence. Return only a JSON array of ID strings, without prose. Use only supplied IDs."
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
            reply = try await GemmaBrainDumpService.shared.interpretActivityMap(prompt, instructions: instructions, provider: provider)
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
    }

    struct Window: Codable, Sendable {
        let items: [Item]
        var checked: Set<String> = []
        var source: String = "Local analysis"
    }

    static let shared = ImprovementChecklist()
    private(set) var windows: [String: Window]
    @ObservationIgnored private var generating: Set<String> = []
    @ObservationIgnored private var revision = UUID()

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "ImprovementChecklist", directoryHint: .isDirectory)
            .appending(path: "history.json")
    }

    private init() {
        windows = (try? JSONDecoder().decode([String: Window].self, from: Data(contentsOf: Self.file))) ?? [:]
    }

    nonisolated static func start(for date: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: date)
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
        if date >= noon { return noon }
        return calendar.date(byAdding: .day, value: -1, to: noon) ?? noon
    }

    func ensure(logs: [DailyLog], settings: AppSettings, now: Date) async {
        let start = Self.start(for: now)
        let key = start.dayKey
        guard windows[key] == nil, generating.insert(key).inserted else { return }
        defer { generating.remove(key) }
        let generation = revision
        let provider = AdvancedPreferences.provider(for: AdvancedPreferences.checklistModel)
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
        let rotation = Calendar.current.ordinality(of: .day, in: .era, for: start) ?? 0
        let catalog = Self.catalog
        let goals: [ActivityMapGoal]
        if let priority {
            let focus: [ActivityMapGoal] = priority == .exercise ? [.steps, .exercise, .steps] : [priority, priority, priority]
            let remainder = sortedGoals.filter { !focus.contains($0) }
            goals = focus + remainder.prefix(2)
        } else {
            goals = sortedGoals
        }
        func choose(_ ranking: [String]) -> [Item] {
            var selected: [Item] = []
            for goal in goals {
                let seen = Set(selected.map(\.id))
                let candidates = catalog.filter { $0.goal == goal && !seen.contains($0.id) }
                if let first = ranking.lazy.compactMap({ id in candidates.first { $0.id == id } }).first {
                    selected.append(first)
                } else if !candidates.isEmpty {
                    selected.append(candidates[rotation % candidates.count])
                }
            }
            return selected
        }
        save(Window(items: choose([])), for: key)
        guard let provider else { return }
        let history = observations.map { "\($0.0.rawValue): \($0.2) recorded days, weighted goal gap \($0.1.formatted())" }
        let context = (["Profile: \(settings.dailyScoreProfile.label)"] + history
                       + analysis.associations.prefix(3).map(\.description)
                       + analysis.changes.prefix(2).map(\.description)
                       + catalog.map { "\($0.id): \($0.action)" }).joined(separator: "\n")
        do {
            let ranking = try await AdvancedModel.rank(catalog.map(\.id), context: context, provider: provider)
            guard !Task.isCancelled, revision == generation, windows[key]?.checked.isEmpty == true,
                  ranking.contains(where: { id in catalog.contains { $0.id == id } }) else { return }
            save(Window(items: choose(ranking), source: provider.label), for: key)
        } catch {
            if !Task.isCancelled { AppLogger.report(error, operation: "Rank improvement actions", logger: AppLogger.health) }
        }
    }

    func toggle(_ item: Item, in key: String) {
        guard var window = windows[key], window.items.contains(where: { $0.id == item.id }) else { return }
        if window.checked.remove(item.id) == nil { window.checked.insert(item.id) }
        save(window, for: key)
    }

    func clear() {
        revision = UUID()
        windows = [:]
        do {
            if FileManager.default.fileExists(atPath: Self.file.path) { try FileManager.default.removeItem(at: Self.file) }
        } catch {
            AppLogger.report(error, operation: "Reset improvement history", logger: AppLogger.persistence)
        }
    }

    private func save(_ window: Window, for key: String) {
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
        } catch {
            AppLogger.report(error, operation: "Save improvement checklist", logger: AppLogger.persistence)
        }
    }

    private static let actions: [(ActivityMapGoal, String)] = [
        (.sleep, "Pick a time to begin winding down tonight."),
        (.sleep, "Set a reminder to put your phone away before bed."),
        (.sleep, "Lay out what you need tomorrow before your bedtime routine."),
        (.water, "Set a water bottle where you’ll see it this afternoon."),
        (.water, "Refill your bottle before your next meal."),
        (.water, "Log the next glass you drink so today’s record is up to date."),
        (.food, "Plan one vegetable or fruit to include with your next meal."),
        (.food, "Choose what you’ll have at your next meal before you get hungry."),
        (.food, "Log your next meal while it’s still fresh in your mind."),
        (.steps, "Choose one short errand you could do on foot."),
        (.steps, "Take a short walk when you have an opening in your day."),
        (.steps, "Pick a familiar route for your next walk."),
        (.exercise, "Set aside time for a movement break you already enjoy."),
        (.exercise, "Lay out what you need for your next workout."),
        (.exercise, "Log a workout you completed so it counts toward Movement.")
    ]

    private static let catalog = actions.enumerated().map { index, entry in
        Item(id: "\(entry.0.rawValue)-\(index)", goal: entry.0, action: entry.1)
    }
}
