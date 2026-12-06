import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor @Observable
final class ActivityMapSession {
    static let shared = ActivityMapSession()

    private(set) var saved: ActivityMap?
    private(set) var isGenerating = false
    private(set) var status: String?
    @ObservationIgnored private var generation: Task<Void, Never>?

    static func analysis(logs: [DailyLog], settings: AppSettings, now: Date = .now) async -> AdvancedAnalysis {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let source = DailyStepSource.selected
        let start = logs.map(\.date).min()?.startOfDay ?? today
        let archived = Fit3History.archivedSteps(in: logs, calendar: calendar)
        let recent = await stepCounts(source: source, start: start, now: now)
        var steps = source == .wearable ? recent.merging(archived) { _, saved in saved } : recent
        var days: [AdvancedAnalysis.Day] = []
        for log in logs where log.date <= now {
            let date = calendar.startOfDay(for: log.date)
            var goals = day(for: log, settings: settings, calendar: calendar)?.progress ?? [:]
            if log.waterBottlesLogged == 0 && !log.checkIns.contains(where: { $0.kind == .water }) {
                goals.removeValue(forKey: .water)
            }
            if let count = steps.removeValue(forKey: date) {
                goals[.steps] = min(1, Double(max(0, count)) / Double(max(1, settings.stepGoal)))
            }
            if !goals.isEmpty || log.wearableSummary != nil {
                days.append(.init(date: date, goals: goals, wearable: log.wearableSummary))
            }
        }
        for (date, count) in steps where date <= today {
            days.append(.init(date: date, goals: [.steps: min(1, Double(max(0, count)) / Double(max(1, settings.stepGoal)))],
                              wearable: nil))
        }
        let snapshot = days
        return await Task.detached(priority: .utility) {
            AdvancedAnalysis.build(snapshot, now: now, calendar: calendar)
        }.value
    }

    func open(logs: [DailyLog], settings: AppSettings) {
        guard saved == nil, !isGenerating else { return }
        if let data = try? Data(contentsOf: Self.file),
           let map = try? JSONDecoder().decode(ActivityMap.self, from: data) {
            saved = map
        } else {
            generate(logs: logs, settings: settings)
        }
    }

    func generate(logs: [DailyLog], settings: AppSettings) {
        guard !isGenerating else { return }
        let selected = AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel)
        let calendar = Calendar.current
        let now = Date.now
        let days = logs.filter { $0.date <= now }.compactMap { Self.day(for: $0, settings: settings, calendar: calendar) }
        let start = logs.filter { $0.date <= now }.map(\.date).min().map { calendar.startOfDay(for: $0) }
            ?? calendar.startOfDay(for: AppConfig.installDate ?? now)
        let source = DailyStepSource.selected
        let archivedSteps = source == .wearable
            ? Fit3History.archivedSteps(in: logs, calendar: calendar).filter { $0.key <= now }
            : [:]
        let stepGoal = max(1, settings.stepGoal)
        status = nil
        isGenerating = true
        generation = Task {
            defer {
                if !Task.isCancelled {
                    isGenerating = false
                    generation = nil
                }
            }
            let recentSteps = await Self.stepCounts(source: source, start: start, now: now)
            let counts = recentSteps.merging(archivedSteps) { _, archived in archived }
            guard !Task.isCancelled else { return }
            var merged = Dictionary(days.map { ($0.date, $0.progress) }, uniquingKeysWith: { _, newer in newer })
            for (date, count) in counts {
                merged[date, default: [:]][.steps] = min(1, Double(max(0, count)) / Double(stepGoal))
            }
            let samples = merged.map { ActivityMapDay(date: $0.key, progress: $0.value) }
            guard !samples.isEmpty else {
                status = "Log a goal or sync steps to build an Activity Map."
                return
            }
            let points = await Task.detached(priority: .userInitiated) { ActivityMap.project(samples) }.value
            guard !Task.isCancelled else { return }
            let note = await Self.interpret(points: points, provider: selected)
            guard !Task.isCancelled else { return }
            let map = ActivityMap(points: points, generatedAt: .now, note: note)
            do {
                try Self.save(map)
                saved = map
            } catch {
                AppLogger.report(error, operation: "Save Activity Map", logger: AppLogger.persistence)
                status = "The new map couldn’t be saved. Please try again."
            }
        }
    }

    func clear() {
        generation?.cancel()
        generation = nil
        saved = nil
        isGenerating = false
        status = nil
        do {
            try FileManager.default.removeItem(at: Self.file)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            // Nothing was saved yet.
        } catch {
            AppLogger.report(error, operation: "Delete Activity Map", logger: AppLogger.persistence)
        }
    }

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "ActivityMap", directoryHint: .isDirectory)
            .appending(path: "map.json")
    }

    private static func save(_ map: ActivityMap) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        try JSONEncoder().encode(map).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func day(for log: DailyLog, settings: AppSettings, calendar: Calendar) -> ActivityMapDay? {
        var values: [ActivityMapGoal: Double] = [:]
        if let hours = log.sleepHours, hours.isFinite {
            if hours > AppConfig.sleepGoalMaxHours {
                values[.sleep] = max(0, 1 - (hours - AppConfig.sleepGoalMaxHours) * 0.2)
            } else {
                values[.sleep] = min(1, max(0, hours) / AppConfig.sleepGoalHours)
            }
        }
        let food = log.foodScoreAggregate
        if food.isComplete, let score = food.score { values[.food] = Double(score) / 100 }
        let minutes = ExerciseAnalyzer.summary(entries: log.exerciseEntries ?? []).scoredMinutes
        if let score = ExerciseAnalyzer.score(minutes: minutes, goalMinutes: settings.movementGoalMinutes) {
            values[.exercise] = score / 100
        }
        guard !values.isEmpty || log.waterBottlesLogged > 0 || !log.checkIns.isEmpty else { return nil }
        values[.water] = min(1, Double(max(0, log.waterBottlesLogged)) / Double(max(1, log.waterGoalBottles)))
        return ActivityMapDay(date: calendar.startOfDay(for: log.date), progress: values)
    }

    private static func stepCounts(source: DailyStepSource, start: Date, now: Date) async -> [Date: Int] {
        do {
            switch source {
            case .appleHealth:
                guard start < now else { return [:] }
                return try await HealthKitManager.shared.dailySteps(in: start..<now)
            case .wearable:
                let defaults = AppConfig.sharedDefaults
                guard defaults.bool(forKey: AppConfig.DefaultsKey.wearableEnabled),
                      let band = defaults.string(forKey: AppConfig.DefaultsKey.wearableBand).flatMap(UUID.init(uuidString:)) else { return [:] }
                return try await Task.detached(priority: .userInitiated) {
                    let start = now.addingTimeInterval(-7 * 86_400)
                    return try Fit3History.loadSaved(for: band).dailySteps(in: start..<now)
                }.value
            }
        } catch {
            AppLogger.report(error, operation: "Read steps for Activity Map", logger: AppLogger.health)
            return [:]
        }
    }

    private static func interpret(points: [ActivityMap.Point], provider: BrainDumpModelProvider?) async -> ActivityMap.Note {
        let groups = Dictionary(grouping: points, by: \.group)
        let focus = ActivityMapGroup.allCases.max { groups[$0, default: []].count < groups[$1, default: []].count } ?? .onTrack
        let count = groups[focus, default: []].count
        let fallback = ActivityMap.Note(focus: focus, text: "\(focus.title) was the most common pattern across \(count) recorded \(count == 1 ? "day" : "days").",
                                        source: "Local analysis", elapsedSeconds: nil)
        guard let provider, points.count >= 3 else { return fallback }
        #if canImport(FoundationModels)
        if provider == .apple && !SystemLanguageModel.default.isAvailable { return fallback }
        #else
        if provider == .apple { return fallback }
        #endif
        let prompt = ActivityMapGroup.allCases.compactMap { group -> String? in
            guard let points = groups[group] else { return nil }
            let coverage = ActivityMapGoal.allCases.compactMap { goal -> String? in
                let values = points.compactMap { $0.day.progress[goal] }
                guard !values.isEmpty else { return nil }
                let average = Int((100 * values.reduce(0, +) / Double(values.count)).rounded())
                return "\(goal.rawValue) average \(average)% across \(values.count) readings"
            }.joined(separator: ", ")
            return "\(group.rawValue): \(points.count) days; \(coverage)"
        }.joined(separator: "\n")
        let start = Date.now
        do {
            let response = try await interpretGroups(prompt, provider: provider)
            let text = response.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let group = ActivityMapGroup(rawValue: response.focus), groups[group] != nil,
                  (10...240).contains(text.count), !text.contains(where: \.isNumber),
                  text.rangeOfCharacter(from: .newlines) == nil else { return fallback }
            return ActivityMap.Note(focus: group, text: text, source: provider.label,
                                    elapsedSeconds: Date.now.timeIntervalSince(start))
        } catch {
            if !Task.isCancelled { AppLogger.report(error, operation: "Interpret Activity Map", logger: AppLogger.food) }
            return fallback
        }
    }

    private struct ModelResponse: Decodable {
        let focus: String
        let summary: String
    }

    private static let instructions = """
        Compare these aggregates of recorded daily goals. Choose one existing group to highlight and explain its pattern in one short sentence. Start the sentence with a capital letter and end it with a period. Use only the supplied group statistics. Unknown goals have fewer readings. Avoid numbers, causes, advice, diagnoses, and claims about unrecorded days. Write in plain language.
        """

    private static func interpretGroups(_ prompt: String, provider: BrainDumpModelProvider) async throws -> ModelResponse {
        if provider == .apple {
            #if canImport(FoundationModels)
            let session = LanguageModelSession(instructions: instructions)
            let response = try await session.respond(to: prompt, generating: AppleResponse.self)
            return ModelResponse(focus: response.content.focus, summary: response.content.summary)
            #else
            throw CancellationError()
            #endif
        }
        let output = try await GemmaBrainDumpService.shared.interpretActivityMap(
            prompt, instructions: instructions + " Return only a JSON object with string keys focus and summary. Focus must be an exact group identifier.",
            provider: provider
        )
        let json = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = json.hasPrefix("```json") && json.hasSuffix("```") ? String(json.dropFirst(7).dropLast(3)) : json
        return try JSONDecoder().decode(ModelResponse.self, from: Data(body.utf8))
    }

    #if canImport(FoundationModels)
    @Generable
    fileprivate struct AppleResponse {
        @Guide(description: "An exact group identifier from the input")
        var focus: String
        @Guide(description: "One short, factual observation using the aggregates, without numbers or advice")
        var summary: String
    }
    #endif
}
