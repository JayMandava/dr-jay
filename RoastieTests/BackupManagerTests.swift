import XCTest
@testable import Roastie

final class BackupManagerTests: XCTestCase {
    func testSuggestionFeedbackRoundTripsWithoutDuplicatingEvents() throws {
        let item = ActionFeedback.Item(surface: .checklist, window: "2026-12-07", action: "Take a walking break", goal: "steps")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var record = ActionFeedback(item: item)
        record.record(.liked, now: now)
        record.record(.completed, now: now)
        record.record(.unchecked, now: now)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try BackupManager.write([], actionFeedback: [record], to: url)
        let restored = try XCTUnwrap(BackupManager.read(from: url).actionFeedback)
        XCTAssertEqual(ActionFeedback.merged([record], with: restored), [record])
        XCTAssertEqual(restored.first?.rating, .liked)
        XCTAssertEqual(restored.first?.completion, false)
    }

    func testBackupRoundTripAndRestorePreserveHistory() throws {
        let source = DailyLog(dayKey: "2026-09-23", date: TestSupport.date(23), waterGoalBottles: 5)
        source.surroundingsBonusEarnedAt = TestSupport.date(23, hour: 14)
        source.surroundingsFoodIdeas = ["Dal and rice", "Add a banana as a cool snack."]
        source.waterCorrections = 2
        source.sleepCorrections = 1
        source.sleepHours = 7.5
        source.sleepSource = "manual"
        source.waterBottlesLogged = 3
        source.waterTimestamps = [TestSupport.date(23, hour: 9)]
        source.wearableSummary = .init(
            stepIntervals: ["1790154000": 2400],
            waterEntries: ["fixture": 1],
            heartRateSlots: [18: .init(time: TestSupport.date(23, hour: 9), value: 68)],
            bloodOxygenSlots: [18: .init(time: TestSupport.date(23, hour: 9), value: 98)],
            stressSlots: [0: .init(time: TestSupport.date(23, hour: 9), value: 23)]
        )
        source.checkIns = [CheckInRecord(
            window: .morning,
            kind: .sleep,
            timestamp: TestSupport.date(23, hour: 9),
            met: true,
            message: "Cleared",
            wasGeneratedByModel: false
        )]
        source.foodEntries = [FoodEntry(
            text: "Vegetable dosa",
            timestamp: TestSupport.date(23, hour: 10),
            verdict: .healthy,
            assessment: "Balanced meal.",
            roast: nil,
            qualityScore: 92,
            caffeineCount: 1,
            sugaryItemCount: 0
        )]
        source.foodScore = 88
        source.foodScoreSummary = "The vegetables have staged a competent intervention."
        source.foodScoreIsCurrent = true
        source.foodScoreVersion = FoodScoreCalculator.version
        source.exerciseEntries = [ExerciseEntry(
            text: "30-minute run",
            timestamp: TestSupport.date(23, hour: 18),
            category: .cardio,
            durationMinutes: 30
        )]
        let memory = FoodCorrectionMemory(
            normalizedText: "vegetable dosa",
            displayText: "Vegetable dosa",
            verdict: .healthy,
            correctedAt: TestSupport.date(23, hour: 10),
            confirmationCount: 1
        )

        let url = FileManager.default.temporaryDirectory
            .appending(path: "roastie-backup-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        try BackupManager.write([source], foodCorrectionMemories: [memory], to: url)
        let payload = try BackupManager.read(from: url)
        let entry = try XCTUnwrap(payload.logs.first)
        let restored = DailyLog(dayKey: entry.dayKey, date: .distantPast, waterGoalBottles: 1)
        BackupManager.restore(entry, into: restored)

        XCTAssertEqual(payload.version, 16)
        XCTAssertEqual(restored.surroundingsBonusEarnedAt, source.surroundingsBonusEarnedAt)
        XCTAssertEqual(restored.surroundingsFoodIdeas, ["Dal and rice", "Add a banana as a cool snack."])
        XCTAssertEqual(restored.waterCorrections, 2)
        XCTAssertEqual(restored.sleepCorrections, 1)
        XCTAssertEqual(restored.date, source.date)
        XCTAssertEqual(restored.sleepHours, source.sleepHours)
        XCTAssertEqual(restored.sleepSource, "manual")
        XCTAssertEqual(restored.waterGoalBottles, 5)
        XCTAssertEqual(restored.waterBottlesLogged, 3)
        XCTAssertEqual(restored.waterTimestamps, source.waterTimestamps)
        XCTAssertEqual(restored.checkIns, source.checkIns)
        XCTAssertEqual(restored.foodEntries, source.foodEntries)
        XCTAssertEqual(restored.foodScore, 88)
        XCTAssertEqual(restored.foodScoreSummary, source.foodScoreSummary)
        XCTAssertEqual(restored.foodScoreIsCurrent, true)
        XCTAssertEqual(restored.foodScoreVersion, FoodScoreCalculator.version)
        XCTAssertEqual(restored.exerciseEntries, source.exerciseEntries)
        XCTAssertEqual(restored.wearableSummary, source.wearableSummary)
        XCTAssertEqual(payload.foodCorrectionMemories, [memory])
    }

    func testLegacyNilScoreBackupRecomputesPartialCoverageFromEntries() throws {
        let source = DailyLog(dayKey: "2026-09-23", date: TestSupport.date(23), waterGoalBottles: 4)
        source.foodEntries = [
            FoodEntry(text: "Known", timestamp: .distantPast, verdict: .healthy,
                      assessment: nil, roast: nil),
            FoodEntry(text: "Unresolved", timestamp: .distantPast, verdict: .unanalyzed,
                      assessment: nil, roast: nil)
        ]
        source.foodScore = nil
        source.foodScoreIsCurrent = true
        source.foodScoreVersion = 2
        let url = FileManager.default.temporaryDirectory.appending(path: "partial-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try BackupManager.write([source], to: url)
        let saved = try XCTUnwrap(BackupManager.read(from: url).logs.first)
        let restored = DailyLog(dayKey: saved.dayKey, date: .distantPast, waterGoalBottles: 1)
        BackupManager.restore(saved, into: restored)
        XCTAssertEqual(restored.foodEntries, source.foodEntries)
        XCTAssertEqual(restored.foodScoreAggregate.score, 90)
        XCTAssertTrue(restored.foodScoreAggregate.isPartial)
        XCTAssertEqual(restored.foodScoreAggregate.assessedEntryCount, 1)
        XCTAssertEqual(restored.foodScoreAggregate.totalEntryCount, 2)
        XCTAssertEqual(restored.foodScoreAggregate.unresolvedEntryIDs, [source.foodEntries![1].id])
    }

    func testVersionOneBackupDefaultsToNoFoodEntries() throws {
        let json = """
        {
          "version": 1,
          "exportedAt": "2026-09-23T12:00:00Z",
          "logs": [{
            "dayKey": "2026-09-23",
            "date": "2026-09-23T00:00:00Z",
            "sleepHours": 7,
            "sleepSource": "manual",
            "waterGoalBottles": 4,
            "waterBottlesLogged": 4,
            "waterTimestamps": [],
            "checkIns": []
          }]
        }
        """
        let url = FileManager.default.temporaryDirectory
            .appending(path: "roastie-v1-backup-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(json.utf8).write(to: url)

        let payload = try BackupManager.read(from: url)
        let entry = try XCTUnwrap(payload.logs.first)
        let restored = DailyLog(dayKey: entry.dayKey, date: .distantPast, waterGoalBottles: 1)
        let savedWearable = WearableDaySummary(stepIntervals: ["1790154000": 2400])
        restored.wearableSummary = savedWearable
        BackupManager.restore(entry, into: restored)

        XCTAssertNil(restored.surroundingsBonusEarnedAt)
        XCTAssertEqual(restored.wearableSummary, savedWearable)
        XCTAssertNil(restored.surroundingsFoodIdeas)
        XCTAssertEqual(restored.foodEntries, [])
        XCTAssertNil(restored.foodScore)
        XCTAssertNil(restored.foodScoreSummary)
        XCTAssertEqual(restored.foodScoreIsCurrent, false)
        XCTAssertNil(restored.foodScoreVersion)
        XCTAssertEqual(restored.exerciseEntries, [])
        XCTAssertNil(payload.foodCorrectionMemories)
    }

    func testVersionNineBackupMissingBonusRestoresWithoutInventingReward() throws {
        let source = DailyLog(dayKey: "2026-09-23", date: TestSupport.date(23), waterGoalBottles: 4)
        let url = FileManager.default.temporaryDirectory.appending(path: "legacy-bonus-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try BackupManager.write([source], to: url)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["version"] = 9
        var logs = try XCTUnwrap(json["logs"] as? [[String: Any]])
        logs[0].removeValue(forKey: "surroundingsBonusEarnedAt")
        json["logs"] = logs
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let payload = try BackupManager.read(from: url)
        let entry = try XCTUnwrap(payload.logs.first)
        XCTAssertNil(entry.surroundingsBonusEarnedAt)
        let restored = DailyLog(dayKey: entry.dayKey, date: .distantPast, waterGoalBottles: 1)
        restored.surroundingsBonusEarnedAt = TestSupport.date(23, hour: 14)
        BackupManager.restore(entry, into: restored)
        XCTAssertNil(restored.surroundingsBonusEarnedAt)
    }

    func testRestoreKeepsOnlyValidDistinctCappedFoodIdeas() throws {
        var entry = BackupManager.DailyLogExport(
            dayKey: "2026-09-23", date: TestSupport.date(23), sleepHours: nil, sleepSource: "unknown",
            waterGoalBottles: 4, waterBottlesLogged: 0, waterTimestamps: [], checkIns: []
        )
        entry.surroundingsFoodIdeas = ["B", " B ", "", "A", "C", "D"]
        let restored = DailyLog(dayKey: entry.dayKey, date: .distantPast, waterGoalBottles: 1)
        BackupManager.restore(entry, into: restored)
        XCTAssertEqual(restored.surroundingsFoodIdeas, ["B", "A", "C"])
        entry.surroundingsFoodIdeas = ["  "]
        BackupManager.restore(entry, into: restored)
        XCTAssertNil(restored.surroundingsFoodIdeas)
    }

    func testVersionFourBackupInfersManualCorrectionMemory() throws {
        let json = """
        {
          "version": 4,
          "exportedAt": "2026-09-23T12:00:00Z",
          "logs": [{
            "dayKey": "2026-09-23",
            "date": "2026-09-23T00:00:00Z",
            "sleepSource": "unknown",
            "waterGoalBottles": 4,
            "waterBottlesLogged": 0,
            "waterTimestamps": [],
            "checkIns": [],
            "foodEntries": [{
              "id": "7D81F9C9-DBD4-42AF-972E-C33C11B94D88",
              "text": "Paneer tikka",
              "timestamp": "2026-09-23T10:00:00Z",
              "verdict": "healthy",
              "assessment": "Marked manually."
            }]
          }]
        }
        """
        let url = FileManager.default.temporaryDirectory
            .appending(path: "roastie-v4-backup-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(json.utf8).write(to: url)

        let payload = try BackupManager.read(from: url)
        let inferred = FoodMemoryStore.inferred(from: payload.logs)

        XCTAssertNil(payload.foodCorrectionMemories)
        XCTAssertEqual(inferred.count, 1)
        XCTAssertEqual(inferred.first?.normalizedText, "paneer tikka")
        XCTAssertEqual(inferred.first?.verdict, .healthy)
    }
}

