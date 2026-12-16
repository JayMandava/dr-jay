import Foundation

enum Fit3HealthRecords {
    struct Workout: Codable, Equatable {
        let id: UUID
        let start: Date
        let end: Date
        let type: UInt32
        let durationSeconds: Double
        let distanceMeters: Double?
        let calories: Double?
        let averageHeartRate: Int?

        var exerciseEntry: ExerciseEntry {
            // Samsung Health predefined exercise types. An unlisted type
            // keeps its measured duration under the generic workout label.
            let activity: (String, ExerciseCategory) = switch type {
            case 1001: ("Walking", .cardio)
            case 1002: ("Running", .cardio)
            case 4004: ("Football", .sport)
            case 6002: ("Tennis", .sport)
            case 6003: ("Badminton", .sport)
            case 9001: ("Pilates", .mobility)
            case 9002: ("Yoga", .mobility)
            case 10001: ("Stretching", .mobility)
            case 10004: ("Push-ups", .strength)
            case 10012: ("Squats", .strength)
            case 11007: ("Cycling", .cardio)
            case 13001: ("Hiking", .cardio)
            case 14001: ("Swimming", .cardio)
            case 15002: ("Weight machine", .strength)
            case 15003: ("Exercise bike", .cardio)
            case 15004: ("Rowing", .cardio)
            case 15005: ("Treadmill", .cardio)
            case 15006: ("Elliptical", .cardio)
            default: ("Wearable workout", .other)
            }
            let wholeMinutes = Int(durationSeconds / 60)
            return ExerciseEntry(id: id, text: activity.0, timestamp: start, category: activity.1,
                                 durationMinutes: wholeMinutes > 0 ? wholeMinutes : nil,
                                 wearableMetrics: WearableWorkoutMetrics(distanceMeters: distanceMeters,
                                                                          calories: calories,
                                                                          averageHeartRate: averageHeartRate))
        }
    }

    enum Record: Codable, Equatable {
        case steps(start: Date, count: Int, end: Date? = nil)
        case sleep(DateInterval)
        case sleepStage(interval: DateInterval, asleep: Bool)
        case heartRate(time: Date, bpm: Int)
        case water(time: Date, id: Data, servings: Int)
        case stress(time: Date, score: Int)
        case bloodOxygen(time: Date, percent: Int)
        case workout(Workout)
    }

    private static let epoch: TimeInterval = 631_152_000

    // Service 10 sends known health records in batches; framing is handled by the transport.
    static func decode(_ payload: Data, now: Date) -> [Record]? {
        var cursor = Cursor(Array(payload))
        guard cursor.byte() == 0x82, cursor.byte() != nil, cursor.byte() == 0xE0,
              cursor.take(2) != nil else { return nil }

        var result: [Record] = []
        while !cursor.finished {
            if cursor.remaining == 27,
               Fit3HistoryRequest.isDeviceInfoField(Data(cursor.bytes[cursor.offset...])) { break }
            guard let type = cursor.byte() else { return nil }
            var more: UInt8 = 1
            while more == 1 {
                guard let continuation = cursor.byte(), continuation <= 1,
                      let record = readRecord(type, from: &cursor, now: now) else { return nil }
                result.append(record)
                more = continuation
            }
        }
        return result.isEmpty ? nil : result
    }

    private static func readRecord(_ type: UInt8, from cursor: inout Cursor, now: Date) -> Record? {
        switch type {
        case 7: return readStep(&cursor, now: now)
        case 14: return readWater(&cursor, now: now)
        case 17: return readSleepStage(&cursor, now: now)
        case 128:
            guard let length = cursor.number(width: 4), length > 0,
                  let bytes = cursor.take(Int(length)) else { return nil }
            return (readWorkout(bytes, now: now, sensingWidth: 10) ??
                    readWorkout(bytes, now: now, sensingWidth: 4)).map(Record.workout)
        case 10, 16, 19, 112:
            guard let length = cursor.number(width: 4), length > 0, length <= 65_536,
                  let bytes = cursor.take(Int(length)) else { return nil }
            return readVital(type, bytes: Array(bytes), now: now)
        default:
            return nil
        }
    }

    // The length-prefixed workout record contains summary fields and optional
    // samples. Skip samples and routes using their declared field lengths.
    private static func readWorkout(_ bytes: ArraySlice<UInt8>, now: Date, sensingWidth: Int) -> Workout? {
        var cursor = Cursor(Array(bytes))
        var fields: [UInt8: UInt32] = [:]
        var seen = Set<UInt8>()
        var identifier: UUID?

        while !cursor.finished {
            guard let tag = cursor.byte(), seen.insert(tag).inserted else { return nil }
            switch tag {
            case 0x75:
                guard let raw = cursor.take(16) else { return nil }
                let hex = raw.map { String(format: "%02x", $0) }.joined()
                let parts = [hex.prefix(8), hex.dropFirst(8).prefix(4), hex.dropFirst(12).prefix(4),
                             hex.dropFirst(16).prefix(4), hex.suffix(12)]
                identifier = UUID(uuidString: parts.joined(separator: "-"))
            case 1, 2, 3, 5, 0x97, 0x99, 0x11...0x14, 0x16...0x2C, 0x34...0x39, 0x3B, 0x3C, 0x41:
                guard let value = cursor.number(width: 4) else { return nil }
                fields[tag] = value
            case 0x10, 0x15, 0x2D...0x33, 0x3A, 0x3D...0x40, 0x44:
                guard let length = cursor.number(width: 4), cursor.take(Int(length)) != nil else { return nil }
            case 0x43:
                guard cursor.take(sensingWidth) != nil else { return nil }
            default:
                return nil
            }
        }

        guard let identifier, let startStamp = fields[1], let endStamp = fields[2],
              let start = date(startStamp, now: now), let end = date(endStamp, now: now),
              let type = fields[0x14], let milliseconds = fields[0x12], milliseconds > 0 else { return nil }
        let elapsed = end.timeIntervalSince(start)
        let duration = Double(milliseconds) / 1_000
        guard elapsed > 0, duration <= 86_400, duration <= elapsed + 2 else { return nil }

        func measurement(_ tag: UInt8, range: ClosedRange<Double>) -> Double? {
            guard let bits = fields[tag] else { return nil }
            let value = Double(Float(bitPattern: bits))
            return range.contains(value) ? value : nil
        }

        return Workout(
            id: identifier, start: start, end: end, type: type, durationSeconds: duration,
            distanceMeters: measurement(0x13, range: 0.001...1_000_000),
            calories: measurement(0x11, range: 0.001...20_000),
            averageHeartRate: measurement(0x26, range: 25...250).map { Int($0.rounded()) }
        )
    }

    // The Fit3 plugin's water record has six tagged fields and no length prefix.
    private static func readWater(_ cursor: inout Cursor, now: Date) -> Record? {
        var values: [UInt8: UInt32] = [:]
        var id: Data?
        for _ in 0..<6 {
            guard let field = cursor.byte() else { return nil }
            switch field {
            case 0x75:
                guard id == nil, let bytes = cursor.take(16) else { return nil }
                id = Data(bytes)
            case 1, 3, 5, 0xA1, 0xA2:
                guard values[field] == nil, let value = cursor.number(width: 4) else { return nil }
                values[field] = value
            default:
                return nil
            }
        }
        guard let id, let stamp = values[1], let time = date(stamp, now: now),
              let amount = values[0xA1].map(Float.init(bitPattern:)),
              let unit = values[0xA2].map(Float.init(bitPattern:)),
              unit.isFinite, unit > 0 else { return nil }
        let servings = amount / unit
        guard (0...200).contains(servings), abs(servings - servings.rounded()) < 0.01 else { return nil }
        return .water(time: time, id: id, servings: Int(servings.rounded()))
    }

    private static func readSleepStage(_ cursor: inout Cursor, now: Date) -> Record? {
        var fields: [UInt8: UInt32] = [:]
        var seen = Set<UInt8>()
        for _ in 0..<8 {
            guard let id = cursor.byte(), seen.insert(id).inserted else { return nil }
            switch id {
            case 1, 2, 3, 5, 82, 151, 153:
                guard let value = cursor.number(width: 4) else { return nil }
                fields[id] = value
            case 85:
                guard cursor.take(16) != nil else { return nil }
            default:
                return nil
            }
        }
        guard let startStamp = fields[1], let start = date(startStamp, now: now),
              let endStamp = fields[2], let end = date(endStamp, now: now),
              start < end, end.timeIntervalSince(start) <= 36 * 3600,
              let stage = fields[82], (40_001...40_004).contains(stage) else { return nil }
        return .sleepStage(interval: DateInterval(start: start, end: end), asleep: stage != 40_001)
    }

    private static func readStep(_ cursor: inout Cursor, now: Date) -> Record? {
        let order: [UInt8] = [5, 1, 2, 3, 16, 17, 18, 19, 20, 21, 22, 23]
        var fields: [UInt8: UInt32] = [:]
        for key in order {
            guard cursor.byte() == key, let value = cursor.number(width: key == 23 ? 1 : 4) else { return nil }
            fields[key] = value
        }
        guard let stamp = fields[1], let count = fields[16], count <= 100_000,
              fields[20, default: .max] <= count, fields[21, default: .max] <= count,
              let start = date(stamp, now: now) else { return nil }
        let end = fields[2].flatMap { date($0, now: now) }.flatMap { $0 > start ? $0 : nil }
        return .steps(start: start, count: Int(count), end: end)
    }

    private static func readVital(_ type: UInt8, bytes: [UInt8], now: Date) -> Record? {
        let layout: [UInt8: Int]
        switch type {
        case 10: layout = [32: 1, 33: 1, 34: 1, 35: 1, 36: -1, 37: 2]
        case 16: layout = [28: 2, 29: 2, 30: 2, 31: 2, 32: 2, 33: 2, 34: 2, 35: 2, 36: 2, 37: 2,
                           40: 4, 80: 4, 81: 1, 82: 16, 83: 1, 86: 1, 117: 16]
        case 19: layout = [96: 1, 97: 4, 98: -1, 102: 1, 103: 1]
        case 112: layout = [117: 16, 169: 1, 170: 1, 171: 1, 172: 1, 173: 2, 174: 4, 175: -1]
        default: return nil
        }
        let timestampFields: Set<UInt8> = [1, 2, 3, 5, 151, 153]
        var cursor = Cursor(bytes)
        var seen = Set<UInt8>()
        var values: [UInt8: UInt32] = [:]
        while !cursor.finished {
            guard let key = cursor.byte(), seen.insert(key).inserted,
                  let width = timestampFields.contains(key) ? 4 : layout[key] else { return nil }
            if width < 0 {
                guard let length = cursor.number(width: 4), length <= 65_536,
                      cursor.take(Int(length)) != nil else { return nil }
            } else if width <= 4 {
                guard let number = cursor.number(width: width) else { return nil }
                values[key] = number
            } else {
                guard cursor.take(width) != nil else { return nil }
            }
        }

        let start = values[1].flatMap { date($0, now: now) }
        let end = values[2].flatMap { date($0, now: now) }
        switch type {
        case 16:
            guard let start, let end, end > start, end.timeIntervalSince(start) <= 36 * 3600 else { return nil }
            return .sleep(DateInterval(start: start, end: end))
        case 10:
            guard let time = end ?? start, let bpm = values[32], (25...250).contains(bpm) else { return nil }
            return .heartRate(time: time, bpm: Int(bpm))
        case 19:
            guard let time = end ?? start, let score = values[96], score <= 100 else { return nil }
            return .stress(time: time, score: Int(score))
        case 112:
            guard let time = end ?? start, let percent = values[169], (50...100).contains(percent) else { return nil }
            return .bloodOxygen(time: time, percent: Int(percent))
        default:
            return nil
        }
    }

    private static func date(_ stamp: UInt32, now: Date) -> Date? {
        let value = Date(timeIntervalSince1970: epoch + TimeInterval(stamp))
        return value <= now.addingTimeInterval(300) ? value : nil
    }

    private struct Cursor {
        let bytes: [UInt8]
        var offset = 0
        var remaining: Int { bytes.count - offset }
        var finished: Bool { offset == bytes.count }

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func byte() -> UInt8? { take(1)?.first }

        mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard count <= bytes.count - offset else { return nil }
            let start = offset
            offset += count
            return bytes[start..<offset]
        }

        mutating func number(width: Int) -> UInt32? {
            take(width)?.enumerated().reduce(0) { value, entry in
                value | (UInt32(entry.element) << (entry.offset * 8))
            }
        }
    }
}
