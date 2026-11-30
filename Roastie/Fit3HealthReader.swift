import Foundation
import HealthKit

struct Fit3HealthSnapshot: Sendable {
    struct Reading: Sendable {
        let value: Double
        let date: Date
    }

    var steps: Int?
    var sleepHours: Double?
    var heartRate: Reading?
    var bloodOxygen: Reading?
    var workouts: Int?
    var incomplete = false

    var hasData: Bool {
        steps != nil || sleepHours != nil || heartRate != nil || bloodOxygen != nil || workouts != nil
    }
}

@MainActor
final class Fit3HealthReader {
    private let store = HKHealthStore()

    private let steps = HKQuantityType(.stepCount)
    private let heartRate = HKQuantityType(.heartRate)
    private let oxygen = HKQuantityType(.oxygenSaturation)
    private let sleep = HKCategoryType(.sleepAnalysis)
    private let workouts = HKWorkoutType.workoutType()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAccess() async throws {
        guard isAvailable else { return }
        try await store.requestAuthorization(toShare: [], read: [steps, heartRate, oxygen, sleep, workouts])
    }

    func snapshot(now: Date = .now, calendar: Calendar = .current) async -> Fit3HealthSnapshot {
        var snapshot = Fit3HealthSnapshot()
        guard isAvailable else { return snapshot }

        let today = calendar.startOfDay(for: now)
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        let yesterday = calendar.date(byAdding: .day, value: -1, to: noon) ?? noon.addingTimeInterval(-86400)
        let night = DateInterval(start: yesterday, end: min(noon, now))

        async let stepResult = capture {
            try await self.stepCount(predicate: self.dayPredicate(start: today, end: now))
        }
        async let sleepResult = capture {
            try await self.sleepHours(in: night, predicate: HKQuery.predicateForSamples(withStart: night.start, end: night.end))
        }
        async let heartResult = capture {
            try await self.latest(self.heartRate, unit: .count().unitDivided(by: .minute()), predicate: self.dayPredicate(start: today, end: now))
        }
        async let oxygenResult = capture {
            try await self.latest(self.oxygen, unit: .percent(), predicate: self.dayPredicate(start: today, end: now))
        }
        async let workoutResult = capture {
            let records = try await self.samples(self.workouts, predicate: self.dayPredicate(start: today, end: now))
            return records.isEmpty ? nil : records.count
        }

        let (step, sleep, heart, oxygen, workout) = await (stepResult, sleepResult, heartResult, oxygenResult, workoutResult)
        snapshot.steps = step.value
        snapshot.sleepHours = sleep.value
        snapshot.heartRate = heart.value
        snapshot.bloodOxygen = oxygen.value
        snapshot.workouts = workout.value
        snapshot.incomplete = step.failed || sleep.failed || heart.failed || oxygen.failed || workout.failed
        return snapshot
    }

    private func dayPredicate(start: Date, end: Date) -> NSPredicate {
        HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate, .strictEndDate])
    }

    private func capture<T: Sendable>(_ read: @MainActor () async throws -> T?) async -> (value: T?, failed: Bool) {
        do {
            return (try await read(), false)
        } catch let error as HKError where error.code == .errorNoData {
            return (nil, false)
        } catch {
            return (nil, true)
        }
    }

    private func bridgePredicate(for type: HKSampleType, predicate: NSPredicate) async throws -> NSPredicate? {
        let sources: Set<HKSource> = try await withCheckedThrowingContinuation { continuation in
            let query = HKSourceQuery(sampleType: type, samplePredicate: predicate) { _, sources, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: sources ?? [])
                }
            }
            store.execute(query)
        }
        let matches = sources.filter { Fit3HealthRules.isBridgeSource($0.name) }
        guard matches.count == 1 else { return nil }
        return NSCompoundPredicate(andPredicateWithSubpredicates: [
            predicate, HKQuery.predicateForObjects(from: matches),
        ])
    }

    private func stepCount(predicate: NSPredicate) async throws -> Int? {
        guard let scoped = try await bridgePredicate(for: steps, predicate: predicate) else { return nil }
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: steps, quantitySamplePredicate: scoped, options: .cumulativeSum) { _, statistics, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    let count = statistics?.sumQuantity()?.doubleValue(for: .count())
                    continuation.resume(returning: count.flatMap { Int(exactly: $0.rounded()) })
                }
            }
            store.execute(query)
        }
    }

    private func latest(_ type: HKQuantityType, unit: HKUnit, predicate: NSPredicate) async throws -> Fit3HealthSnapshot.Reading? {
        let records = try await samples(type, predicate: predicate, limit: 1)
        guard let sample = records.first as? HKQuantitySample else { return nil }
        let value = sample.quantity.doubleValue(for: unit)
        guard value.isFinite, value > 0 else { return nil }
        return .init(value: value, date: sample.endDate)
    }

    private func sleepHours(in night: DateInterval, predicate: NSPredicate) async throws -> Double? {
        let records = try await samples(sleep, predicate: predicate)
        let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                                HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                                HKCategoryValueSleepAnalysis.asleepREM.rawValue]
        let intervals = records.compactMap { sample -> DateInterval? in
            guard let sample = sample as? HKCategorySample,
                  asleep.contains(sample.value), sample.startDate < sample.endDate else { return nil }
            return DateInterval(start: sample.startDate, end: sample.endDate)
        }
        return Fit3HealthRules.sleepHours(intervals, within: night)
    }

    private func samples(_ type: HKSampleType, predicate: NSPredicate, limit: Int = HKObjectQueryNoLimit) async throws -> [HKSample] {
        guard let scoped = try await bridgePredicate(for: type, predicate: predicate) else { return [] }
        return try await withCheckedThrowingContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
            let query = HKSampleQuery(sampleType: type, predicate: scoped, limit: limit, sortDescriptors: [sort]) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples ?? [])
                }
            }
            store.execute(query)
        }
    }
}
