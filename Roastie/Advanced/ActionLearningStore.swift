import Foundation
import Observation

@MainActor @Observable
final class ActionLearningStore {
    static let shared = ActionLearningStore()

    private var records: [String: ActionFeedback]
    @ObservationIgnored private var backupTask: Task<Void, Never>?

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "ActionLearning", directoryHint: .isDirectory)
            .appending(path: "feedback.json")
    }

    private init() {
        let decoded = (try? JSONDecoder().decode([ActionFeedback].self, from: Data(contentsOf: Self.file))) ?? []
        records = Dictionary(uniqueKeysWithValues: ActionFeedback.merged([], with: decoded).map { ($0.item.id, $0) })
    }

    var export: [ActionFeedback] { records.values.sorted { $0.item.id < $1.item.id } }

    func profile(now: Date = .now) -> ActionLearningProfile {
        let cutoff = now.addingTimeInterval(-90 * 86_400).timeIntervalSince1970
        return ActionLearningProfile(records: export.filter { ($0.events.first?.timestamp ?? 0) >= cutoff })
    }

    func rating(for item: ActionFeedback.Item) -> ActionFeedback.Rating? { records[item.id]?.rating }

    func isCompleted(_ item: ActionFeedback.Item) -> Bool { records[item.id]?.completion == true }

    func observe(_ item: ActionFeedback.Item) {
        update(item) { $0.record(.shown, now: $1) }
    }

    func rate(_ item: ActionFeedback.Item, as rating: ActionFeedback.Rating) {
        update(item) { record, now in
            let kind: ActionFeedback.Event.Kind = record.rating == rating ? .ratingCleared
                : rating == .liked ? .liked : .disliked
            record.record(kind, now: now)
        }
    }

    func setCompleted(_ completed: Bool, item: ActionFeedback.Item) {
        update(item) { $0.record(completed ? .completed : .unchecked, now: $1) }
    }

    func merge(_ imported: [ActionFeedback]) throws {
        guard !imported.isEmpty else { return }
        let merged = ActionFeedback.merged(export, with: imported)
        try save(Dictionary(uniqueKeysWithValues: merged.map { ($0.item.id, $0) }))
    }

    @discardableResult
    func clear() -> Bool {
        backupTask?.cancel()
        backupTask = nil
        do {
            try save([:])
            return true
        } catch {
            AppLogger.report(error, operation: "Clear suggestion feedback", logger: AppLogger.persistence)
            return false
        }
    }

    private func update(_ item: ActionFeedback.Item, apply: (inout ActionFeedback, Date) -> Void) {
        let previous = records[item.id]
        var record = previous ?? ActionFeedback(item: item)
        apply(&record, .now)
        guard record != previous else { return }
        var updated = records
        updated[item.id] = record
        do {
            try save(updated)
            backupTask?.cancel()
            backupTask = Task {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                do { try DayCoordinator.shared.writeBackupNow() } catch {
                    AppLogger.report(error, operation: "Back up suggestion feedback", logger: AppLogger.backup)
                }
            }
        } catch {
            AppLogger.report(error, operation: "Save suggestion feedback", logger: AppLogger.persistence)
        }
    }

    private func save(_ updated: [String: ActionFeedback]) throws {
        var folder = Self.file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(updated.values.sorted { $0.item.id < $1.item.id })
            .write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        records = updated
    }
}
