import Foundation
import SwiftData

enum CheckInWindow: String, Codable, CaseIterable, Identifiable, Sendable {
    case morning, afternoon, night

    var id: String { rawValue }

    var label: String {
        switch self {
        case .morning: "Morning"
        case .afternoon: "Afternoon"
        case .night: "Night"
        }
    }

    var defaultHour: Int {
        switch self {
        case .morning: 9
        case .afternoon: 14
        case .night: 21
        }
    }
}

enum CheckKind: String, Codable, Sendable {
    case sleep, water
}

enum RoastIntensity: String, Codable, CaseIterable, Identifiable, Sendable {
    case gentle, playful, spicy

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gentle: "Gentle"
        case .playful: "Playful"
        case .spicy: "Spicy"
        }
    }
}

enum DailyScoreProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case balanced
    case sleepFocus
    case foodFocus
    case movementFocus

    var id: Self { self }

    var label: String {
        switch self {
        case .balanced: "Balanced"
        case .sleepFocus: "Sleep Focus"
        case .foodFocus: "Food Focus"
        case .movementFocus: "Movement Focus"
        }
    }

    var weights: DailyScoreWeights {
        switch self {
        case .balanced:
            DailyScoreWeights(sleep: 0.30, water: 0.30, food: 0.30, movement: 0.10)
        case .sleepFocus:
            DailyScoreWeights(sleep: 0.45, water: 0.25, food: 0.20, movement: 0.10)
        case .foodFocus:
            DailyScoreWeights(sleep: 0.20, water: 0.25, food: 0.45, movement: 0.10)
        case .movementFocus:
            DailyScoreWeights(sleep: 0.25, water: 0.20, food: 0.20, movement: 0.35)
        }
    }
}

struct DailyScoreWeights: Equatable, Sendable {
    let sleep: Double
    let water: Double
    let food: Double
    let movement: Double
}

struct CheckInRecord: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var window: CheckInWindow
    var kind: CheckKind
    var timestamp: Date
    var met: Bool
    var message: String
    var wasGeneratedByModel: Bool
}

enum FoodVerdict: String, Codable, Hashable, Sendable {
    case healthy
    case unhealthy
    case unanalyzed

    var label: String {
        switch self {
        case .healthy: "Healthy"
        case .unhealthy: "Unhealthy"
        case .unanalyzed: "Couldn’t analyse"
        }
    }
}

struct FoodEntry: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var text: String
    var timestamp: Date
    var verdict: FoodVerdict
    var assessment: String?
    var roast: String?
    /// Per-entry nutrition quality used to build an order-independent daily score.
    /// Optional so entries written before scoring v2 continue to decode.
    var qualityScore: Int? = nil
    /// Optional migration fields keep entries from older stores/backups decodable.
    var wasManuallyCorrected: Bool? = nil
    var usedCorrectionMemory: Bool? = nil
    /// Counts explicit caffeine-forward items in this entry. Nil means the
    /// entry predates exposure tracking or could not be analysed.
    var caffeineCount: Int? = nil
    /// Counts obvious sugary treats or sweetened drinks. Nil means untracked;
    /// ordinary foods with incidental or naturally occurring sugar count zero.
    var sugaryItemCount: Int? = nil
}

enum ExerciseCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case cardio
    case strength
    case mobility
    case sport
    case other

    var label: String {
        switch self {
        case .cardio: "Cardio"
        case .strength: "Strength"
        case .mobility: "Mobility"
        case .sport: "Sport"
        case .other: "Exercise"
        }
    }
}

struct ExerciseEntry: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var text: String
    var timestamp: Date
    var category: ExerciseCategory
    /// Manually entered or measured workout duration.
    var durationMinutes: Int?
    var wearableMetrics: WearableWorkoutMetrics? = nil
}

struct WearableWorkoutMetrics: Codable, Hashable, Sendable {
    let distanceMeters: Double?
    let calories: Double?
    let averageHeartRate: Int?

    var detail: String {
        let distance = distanceMeters.map { "\(($0 / 1_000).formatted(.number.precision(.fractionLength(0...2)))) km" }
        let energy = calories.map { "\($0.formatted(.number.precision(.fractionLength(0)))) kcal" }
        let heartRate = averageHeartRate.map { "\($0) bpm avg" }
        return [distance, energy, heartRate].compactMap { $0 }.joined(separator: " · ")
    }
}

enum FoodScoreBand: String, Codable, Equatable, Sendable {
    case good = "Good"
    case bad = "Bad"
    case ugly = "Ugly"

    static func classify(_ score: Int) -> FoodScoreBand {
        switch score {
        case 80...: .good
        case 60...: .bad
        default: .ugly
        }
    }
}

struct WearableDaySummary: Codable, Equatable, Sendable {
    enum StressPeriod: Int, CaseIterable {
        case morning, afternoon, night

        init(hour: Int) {
            switch hour {
            case 6..<12: self = .morning
            case 12..<18: self = .afternoon
            default: self = .night
            }
        }
    }

    struct Reading: Codable, Equatable, Sendable {
        let time: Date
        let value: Int

        func updated(with incoming: Self?) -> Self {
            guard let incoming, incoming.time >= time else { return self }
            return incoming
        }
    }

    var stepIntervals: [String: Int]?
    var waterEntries: [String: Int]?
    var heartRate: Reading?
    var bloodOxygen: Reading?
    var stress: Reading?
    var heartRateSlots: [Int: Reading]?
    var bloodOxygenSlots: [Int: Reading]?
    var stressSlots: [Int: Reading]?

    var steps: Int? { Self.total(stepIntervals) }
    var waterGlasses: Int? { Self.total(waterEntries) }
    var heartRateReadings: [Int: Reading] { Self.withLegacy(heartRateSlots, reading: heartRate, slot: Self.halfHourSlot) }
    var bloodOxygenReadings: [Int: Reading] { Self.withLegacy(bloodOxygenSlots, reading: bloodOxygen, slot: Self.halfHourSlot) }
    var stressReadings: [Int: Reading] { Self.withLegacy(stressSlots, reading: stress, slot: Self.stressSlot) }

    static func halfHourSlot(at time: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        return (parts.hour ?? 0) * 2 + (parts.minute ?? 0) / 30
    }

    static func stressSlot(at time: Date) -> Int {
        StressPeriod(hour: Calendar.current.component(.hour, from: time)).rawValue
    }

    mutating func record(_ reading: Reading, in slots: WritableKeyPath<Self, [Int: Reading]?>, slot: Int) {
        if self[keyPath: slots] == nil { self[keyPath: slots] = [:] }
        let previous = self[keyPath: slots]?[slot]
        self[keyPath: slots]?[slot] = previous?.updated(with: reading) ?? reading
    }

    func merging(_ incoming: Self) -> Self {
        Self(
            stepIntervals: Self.mergeEntries(stepIntervals, incoming.stepIntervals),
            waterEntries: Self.mergeEntries(waterEntries, incoming.waterEntries),
            heartRateSlots: Self.mergeReadings(heartRateReadings, incoming.heartRateReadings),
            bloodOxygenSlots: Self.mergeReadings(bloodOxygenReadings, incoming.bloodOxygenReadings),
            stressSlots: Self.mergeReadings(stressReadings, incoming.stressReadings)
        )
    }

    private static func withLegacy(_ slots: [Int: Reading]?, reading: Reading?, slot: (Date) -> Int) -> [Int: Reading] {
        var readings = slots ?? [:]
        if let reading {
            let key = slot(reading.time)
            readings[key] = readings[key]?.updated(with: reading) ?? reading
        }
        return readings
    }

    private static func mergeReadings(_ stored: [Int: Reading], _ incoming: [Int: Reading]) -> [Int: Reading]? {
        let merged = stored.merging(incoming) { $0.updated(with: $1) }
        return merged.isEmpty ? nil : merged
    }

    private static func mergeEntries(_ stored: [String: Int]?, _ incoming: [String: Int]?) -> [String: Int]? {
        guard let stored, let incoming else { return stored ?? incoming }
        return stored.merging(incoming) { _, new in new }
    }

    private static func total(_ entries: [String: Int]?) -> Int? {
        entries?.values.reduce(0) { total, value in
            let (sum, overflow) = total.addingReportingOverflow(max(0, value))
            return overflow ? Int.max : sum
        }
    }
}

/// One row per calendar day. Source of truth for history/streaks; lives only
/// in the main app's SwiftData store (widgets/extension read `TodaySnapshot` instead).
@Model
final class DailyLog {
    @Attribute(.unique) var dayKey: String
    var date: Date
    var sleepHours: Double?
    var sleepSource: String // "healthkit" | "wearable" | "manual" | "self-report" | "unknown"
    var waterGoalBottles: Int
    var waterBottlesLogged: Int
    var waterTimestamps: [Date]
    var waterCorrections: Int?
    var wearableWaterBottlesCredited: Int?
    var sleepCorrections: Int?
    var checkIns: [CheckInRecord]
    /// Optional so existing SwiftData stores migrate without needing a value
    /// synthesized for rows written before food tracking existed.
    var foodEntries: [FoodEntry]?
    /// Optional fields keep stores created before food scoring migratable.
    var foodScore: Int?
    var foodScoreSummary: String?
    var foodScoreIsCurrent: Bool?
    var foodScoreVersion: Int?
    /// Optional keeps existing SwiftData stores migratable.
    var exerciseEntries: [ExerciseEntry]?
    var importedWearableWorkoutIDs: [UUID]?
    var wearableSummary: WearableDaySummary?
    /// Optional so pre-Presence stores can migrate without synthesized history.
    var presenceEntries: [PresenceEntry]?
    /// Optional keeps stores from before hidden exposure tracking migratable.
    var exposureEntries: [ExposureEntry]?
    /// Separate optional rewards; never included in core scores or verdicts.
    /// Optional so existing stores migrate without inferred bonus history.
    /// When the water suggestion was finished (the day's bottles reached the goal).
    var surroundingsBonusEarnedAt: Date?
    /// Superseded by `surroundingsFoodIdeas`; unused, kept so existing stores open unchanged.
    var surroundingsFoodPicks: [Int]?
    /// Text of the food ideas followed today (at most 3), so they stay checked
    /// after the weather, and therefore the suggested list, changes.
    var surroundingsFoodIdeas: [String]?

    init(dayKey: String, date: Date, waterGoalBottles: Int) {
        self.dayKey = dayKey
        self.date = date
        self.sleepHours = nil
        self.sleepSource = "unknown"
        self.waterGoalBottles = waterGoalBottles
        self.waterBottlesLogged = 0
        self.waterTimestamps = []
        self.checkIns = []
        self.foodEntries = []
        self.foodScore = nil
        self.foodScoreSummary = nil
        self.foodScoreIsCurrent = true
        self.foodScoreVersion = FoodScoreCalculator.version
        self.exerciseEntries = []
        self.wearableSummary = nil
        self.presenceEntries = []
        self.exposureEntries = []
        self.surroundingsBonusEarnedAt = nil
        self.surroundingsFoodPicks = nil
        self.surroundingsFoodIdeas = nil
    }

    var canEstimateSleepFromSelfReport: Bool {
        sleepSource == "self-report" || (sleepHours == nil && sleepSource != "healthkit")
    }

    /// Coverage and score are derived, not an additional persisted source of truth.
    var foodScoreAggregate: FoodScoreAggregate {
        FoodScoreCalculator.aggregate(entries: foodEntries ?? [])
    }

    var sleepGoalMet: Bool? {
        guard sleepHours != nil else { return nil }
        return GoalCalculator.sleepMet(hours: sleepHours)
    }

    var waterProgress: Double {
        guard waterGoalBottles > 0 else { return 0 }
        return min(1, Double(waterBottlesLogged) / Double(waterGoalBottles))
    }

    var sleepProgress: Double {
        min(1, (sleepHours ?? 0) / AppConfig.sleepGoalHours)
    }
}

/// Cheap cross-process snapshot of "today" — written by the app/coordinator,
/// read by widgets, the Live Activity, App Intents, and notification scheduling.
///
/// Sleep and water each keep their own latest message/verdict, so logging one
/// never overwrites the other's status — both stay visible everywhere
/// (Dynamic Island, widgets, Lock Screen) instead of only whichever was
/// logged most recently.
struct TodaySnapshot: Codable, Sendable {
    var dayKey: String
    var sleepHours: Double?
    var sleepGoalMet: Bool?
    var waterBottlesLogged: Int
    var waterGoalBottles: Int
    var streak: Int
    var sleepMessage: String
    var sleepWasRoast: Bool
    var waterMessage: String
    var waterWasRoast: Bool
    var updatedAt: Date

    var waterProgress: Double {
        guard waterGoalBottles > 0 else { return 0 }
        return min(1, Double(waterBottlesLogged) / Double(waterGoalBottles))
    }

    var sleepProgress: Double {
        min(1, (sleepHours ?? 0) / AppConfig.sleepGoalHours)
    }

    init(dayKey: String, sleepHours: Double?, sleepGoalMet: Bool?, waterBottlesLogged: Int, waterGoalBottles: Int, streak: Int, sleepMessage: String, sleepWasRoast: Bool, waterMessage: String, waterWasRoast: Bool, updatedAt: Date) {
        self.dayKey = dayKey
        self.sleepHours = sleepHours
        self.sleepGoalMet = sleepGoalMet
        self.waterBottlesLogged = waterBottlesLogged
        self.waterGoalBottles = waterGoalBottles
        self.streak = streak
        self.sleepMessage = sleepMessage
        self.sleepWasRoast = sleepWasRoast
        self.waterMessage = waterMessage
        self.waterWasRoast = waterWasRoast
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case dayKey, sleepHours, sleepGoalMet, waterBottlesLogged, waterGoalBottles, streak
        case sleepMessage, sleepWasRoast, waterMessage, waterWasRoast, updatedAt
        // Only ever present in a snapshot written before sleep/water messages
        // were split apart — read here so an old on-disk snapshot decodes
        // into real data instead of silently failing and reverting to
        // "nothing logged yet" on the next launch.
        case legacyMessage = "latestMessage"
        case legacyWasRoast = "latestWasRoast"
    }

    /// Custom decode so adding `sleepMessage`/`waterMessage` didn't brick
    /// whatever snapshot was already sitting in the app group's shared
    /// UserDefaults: a plain `Codable` decode throws on any missing key,
    /// which would silently discard the whole snapshot (including
    /// `sleepHours`/`waterBottlesLogged`, which are still there) rather than
    /// just the two genuinely-new fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dayKey = try c.decode(String.self, forKey: .dayKey)
        sleepHours = try c.decodeIfPresent(Double.self, forKey: .sleepHours)
        sleepGoalMet = try c.decodeIfPresent(Bool.self, forKey: .sleepGoalMet)
        waterBottlesLogged = try c.decode(Int.self, forKey: .waterBottlesLogged)
        waterGoalBottles = try c.decode(Int.self, forKey: .waterGoalBottles)
        streak = try c.decode(Int.self, forKey: .streak)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)

        let legacyMessage = try c.decodeIfPresent(String.self, forKey: .legacyMessage)
        let legacyWasRoast = try c.decodeIfPresent(Bool.self, forKey: .legacyWasRoast) ?? false

        sleepMessage = try c.decodeIfPresent(String.self, forKey: .sleepMessage)
            ?? legacyMessage
            ?? sleepHours.map { "\(String(format: "%.1f", $0))h logged." }
            ?? "No sleep logged yet."
        sleepWasRoast = try c.decodeIfPresent(Bool.self, forKey: .sleepWasRoast) ?? legacyWasRoast

        waterMessage = try c.decodeIfPresent(String.self, forKey: .waterMessage)
            ?? legacyMessage
            ?? (waterBottlesLogged > 0 ? "\(waterBottlesLogged) of \(waterGoalBottles) bottles logged." : "No water logged yet.")
        waterWasRoast = try c.decodeIfPresent(Bool.self, forKey: .waterWasRoast) ?? legacyWasRoast
    }

    /// Written out explicitly (rather than relying on synthesis) since the
    /// legacy-only `CodingKeys` cases used for decode aren't backed by a
    /// stored property.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(dayKey, forKey: .dayKey)
        try c.encodeIfPresent(sleepHours, forKey: .sleepHours)
        try c.encodeIfPresent(sleepGoalMet, forKey: .sleepGoalMet)
        try c.encode(waterBottlesLogged, forKey: .waterBottlesLogged)
        try c.encode(waterGoalBottles, forKey: .waterGoalBottles)
        try c.encode(streak, forKey: .streak)
        try c.encode(sleepMessage, forKey: .sleepMessage)
        try c.encode(sleepWasRoast, forKey: .sleepWasRoast)
        try c.encode(waterMessage, forKey: .waterMessage)
        try c.encode(waterWasRoast, forKey: .waterWasRoast)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    static let placeholder = TodaySnapshot(
        dayKey: Date().dayKey,
        sleepHours: 6.5,
        sleepGoalMet: true,
        waterBottlesLogged: 2,
        waterGoalBottles: 4,
        streak: 3,
        sleepMessage: "6.5 hours. Fine, I suppose.",
        sleepWasRoast: false,
        waterMessage: "Two bottles down. Acceptable.",
        waterWasRoast: false,
        updatedAt: .now
    )
}

struct AppSettings: Codable, Sendable {
    var waterGoalBottles: Int
    var bottleSizeMl: Int
    var stepGoal: Int
    var movementGoalMinutes: Int
    var checkInHours: [CheckInWindow: Int]
    var roastIntensity: RoastIntensity
    var foodRoastsEnabled: Bool
    var dailyScoreProfile: DailyScoreProfile
    var surroundingsAwarenessEnabled: Bool
    var healthKitEnabled: Bool
    var onboardingComplete: Bool

    init(
        waterGoalBottles: Int = 4,
        bottleSizeMl: Int = 750,
        stepGoal: Int = AppConfig.defaultStepGoal,
        movementGoalMinutes: Int = AppConfig.defaultMovementGoalMinutes,
        checkInHours: [CheckInWindow: Int] = [
            .morning: CheckInWindow.morning.defaultHour,
            .afternoon: CheckInWindow.afternoon.defaultHour,
            .night: CheckInWindow.night.defaultHour,
        ],
        roastIntensity: RoastIntensity = .gentle,
        foodRoastsEnabled: Bool = false,
        dailyScoreProfile: DailyScoreProfile = .balanced,
        surroundingsAwarenessEnabled: Bool = false,
        healthKitEnabled: Bool = false,
        onboardingComplete: Bool = false
    ) {
        self.waterGoalBottles = waterGoalBottles
        self.bottleSizeMl = bottleSizeMl
        self.stepGoal = stepGoal
        self.movementGoalMinutes = movementGoalMinutes
        self.checkInHours = checkInHours
        self.roastIntensity = roastIntensity
        self.foodRoastsEnabled = foodRoastsEnabled
        self.dailyScoreProfile = dailyScoreProfile
        self.surroundingsAwarenessEnabled = surroundingsAwarenessEnabled
        self.healthKitEnabled = healthKitEnabled
        self.onboardingComplete = onboardingComplete
    }

    private enum CodingKeys: String, CodingKey {
        case waterGoalBottles, bottleSizeMl, checkInHours, roastIntensity
        case stepGoal, movementGoalMinutes
        case foodRoastsEnabled, dailyScoreProfile, healthKitEnabled, onboardingComplete
        case surroundingsAwarenessEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            waterGoalBottles: try container.decodeIfPresent(Int.self, forKey: .waterGoalBottles) ?? 4,
            bottleSizeMl: try container.decodeIfPresent(Int.self, forKey: .bottleSizeMl) ?? 750,
            stepGoal: try container.decodeIfPresent(Int.self, forKey: .stepGoal) ?? AppConfig.defaultStepGoal,
            movementGoalMinutes: try container.decodeIfPresent(Int.self, forKey: .movementGoalMinutes) ?? AppConfig.defaultMovementGoalMinutes,
            checkInHours: try container.decodeIfPresent([CheckInWindow: Int].self, forKey: .checkInHours) ?? [
                .morning: CheckInWindow.morning.defaultHour,
                .afternoon: CheckInWindow.afternoon.defaultHour,
                .night: CheckInWindow.night.defaultHour,
            ],
            roastIntensity: try container.decodeIfPresent(RoastIntensity.self, forKey: .roastIntensity) ?? .gentle,
            foodRoastsEnabled: try container.decodeIfPresent(Bool.self, forKey: .foodRoastsEnabled) ?? false,
            dailyScoreProfile: try container.decodeIfPresent(DailyScoreProfile.self, forKey: .dailyScoreProfile) ?? .balanced,
            surroundingsAwarenessEnabled: try container.decodeIfPresent(Bool.self, forKey: .surroundingsAwarenessEnabled) ?? false,
            healthKitEnabled: try container.decodeIfPresent(Bool.self, forKey: .healthKitEnabled) ?? false,
            onboardingComplete: try container.decodeIfPresent(Bool.self, forKey: .onboardingComplete) ?? false
        )
    }
}

