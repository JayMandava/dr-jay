import Foundation

/// A portable, human-readable JSON backup of every logged day — rewritten
/// automatically in the background on every log/check-in so it's never stale.
/// This is the safety net for a free-provisioning install expiring after 7
/// days: export it (Settings → share sheet) before that happens, then import
/// it back in after reinstalling to restore history instead of losing it.
/// Reinstalling from Xcode with the same bundle ID normally preserves app
/// data on its own — this exists for the cases that doesn't cover: a clean
/// reinstall, a new device, or just wanting your history in a plain file.
enum BackupManager {
    private static let fileName = "dr-jay-backup.json"
    private static let currentVersion = 16

    enum BackupError: LocalizedError {
        case unsupportedVersion(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedVersion(let version):
                "This backup uses unsupported format version \(version)."
            }
        }
    }

    struct DailyLogExport: Codable, Equatable {
        var dayKey: String
        var date: Date
        var sleepHours: Double?
        var sleepSource: String
        var waterGoalBottles: Int
        var waterBottlesLogged: Int
        var waterTimestamps: [Date]
        var checkIns: [CheckInRecord]
        /// Optional keeps version-1 backups decodable; they simply contain no
        /// food history.
        var foodEntries: [FoodEntry]?
        var foodScore: Int?
        var foodScoreSummary: String?
        var foodScoreIsCurrent: Bool?
        var foodScoreVersion: Int?
        /// Optional keeps versions 1–6 decodable.
        var exerciseEntries: [ExerciseEntry]?
        /// Missing in versions 1–7; no Presence history is inferred.
        var presenceEntries: [PresenceEntry]? = nil
        var exposureEntries: [ExposureEntry]? = nil
        /// Missing in versions 1–9; no surroundings bonus is inferred.
        var surroundingsBonusEarnedAt: Date? = nil
        /// Missing before version 12 (version 11 stored slot numbers, which are dropped); no food picks are inferred.
        var surroundingsFoodIdeas: [String]? = nil
        var waterCorrections: Int? = nil
        var sleepCorrections: Int? = nil
        var wearableWaterBottlesCredited: Int? = nil
        var importedWearableWorkoutIDs: [UUID]? = nil
        var wearableSummary: WearableDaySummary? = nil
    }

    struct BackupPayload: Codable, Equatable {
        var version: Int
        var exportedAt: Date
        var logs: [DailyLogExport]
        /// Optional keeps version 1–4 backups decodable. For those versions,
        /// memories can be inferred from manually corrected food entries.
        var foodCorrectionMemories: [FoodCorrectionMemory]?
        var actionFeedback: [ActionFeedback]? = nil
    }

    static var fileURL: URL {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appending(path: fileName)
    }

    /// Rewrites the backup file from the current set of logs. Cheap enough
    /// for a personal app's data volume to just do a full rewrite each time.
    static func write(
        _ logs: [DailyLog],
        foodCorrectionMemories: [FoodCorrectionMemory] = [],
        actionFeedback: [ActionFeedback] = [],
        to url: URL = fileURL
    ) throws {
        let payload = BackupPayload(
            version: currentVersion,
            exportedAt: .now,
            logs: logs.map {
                DailyLogExport(
                    dayKey: $0.dayKey,
                    date: $0.date,
                    sleepHours: $0.sleepHours,
                    sleepSource: $0.sleepSource,
                    waterGoalBottles: $0.waterGoalBottles,
                    waterBottlesLogged: $0.waterBottlesLogged,
                    waterTimestamps: $0.waterTimestamps,
                    checkIns: $0.checkIns,
                    foodEntries: $0.foodEntries,
                    foodScore: $0.foodScore,
                    foodScoreSummary: $0.foodScoreSummary,
                    foodScoreIsCurrent: $0.foodScoreIsCurrent,
                    foodScoreVersion: $0.foodScoreVersion,
                    exerciseEntries: $0.exerciseEntries,
                    presenceEntries: $0.presenceEntries,
                    exposureEntries: $0.exposureEntries,
                    surroundingsBonusEarnedAt: $0.surroundingsBonusEarnedAt,
                    surroundingsFoodIdeas: $0.surroundingsFoodIdeas,
                    waterCorrections: $0.waterCorrections,
                    sleepCorrections: $0.sleepCorrections,
                    wearableWaterBottlesCredited: $0.wearableWaterBottlesCredited,
                    importedWearableWorkoutIDs: $0.importedWearableWorkoutIDs,
                    wearableSummary: $0.wearableSummary
                )
            },
            foodCorrectionMemories: foodCorrectionMemories,
            actionFeedback: actionFeedback
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        try data.write(to: url, options: .atomic)
        // Export is an explicit user action; automatic app backups must not
        // silently send this health history to iCloud.
        var backupURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try backupURL.setResourceValues(values)
    }

    static func read(from url: URL) throws -> BackupPayload {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(BackupPayload.self, from: data)
        guard payload.version <= currentVersion else {
            throw BackupError.unsupportedVersion(payload.version)
        }
        return payload
    }

    static func restore(_ entry: DailyLogExport, into log: DailyLog) {
        log.date = entry.date
        log.sleepHours = entry.sleepHours
        log.sleepSource = entry.sleepSource
        log.waterGoalBottles = entry.waterGoalBottles
        log.waterBottlesLogged = entry.waterBottlesLogged
        log.waterTimestamps = entry.waterTimestamps
        log.waterCorrections = max(log.waterCorrections ?? 0, entry.waterCorrections ?? 0)
        log.sleepCorrections = max(log.sleepCorrections ?? 0, entry.sleepCorrections ?? 0)
        log.wearableWaterBottlesCredited = entry.wearableWaterBottlesCredited
        log.checkIns = entry.checkIns
        log.foodEntries = entry.foodEntries ?? []
        log.foodScore = entry.foodScore
        log.foodScoreSummary = entry.foodScoreSummary
        log.foodScoreIsCurrent = entry.foodScoreIsCurrent ?? false
        log.foodScoreVersion = entry.foodScoreVersion
        log.exerciseEntries = entry.exerciseEntries ?? []
        let importedWorkoutIDs = (log.importedWearableWorkoutIDs ?? []) + (entry.importedWearableWorkoutIDs ?? [])
        log.importedWearableWorkoutIDs = importedWorkoutIDs.isEmpty
            ? nil : Set(importedWorkoutIDs).sorted { $0.uuidString < $1.uuidString }
        if let summary = entry.wearableSummary {
            log.wearableSummary = log.wearableSummary?.merging(summary) ?? summary
        }
        log.presenceEntries = entry.presenceEntries ?? []
        log.exposureEntries = entry.exposureEntries ?? []
        log.surroundingsBonusEarnedAt = entry.surroundingsBonusEarnedAt
        var ideas: [String] = []
        for idea in (entry.surroundingsFoodIdeas ?? []).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        where !idea.isEmpty && idea.count <= 200 && !ideas.contains(idea) {
            ideas.append(idea)
        }
        log.surroundingsFoodIdeas = ideas.isEmpty ? nil : Array(ideas.prefix(SurroundingsSuggestion.foodSlotCount))
    }
}
