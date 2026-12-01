import Foundation

enum Fit3HealthRecords {
    enum Record: Codable, Equatable {
        case steps(start: Date, count: Int)
        case sleep(DateInterval)
        case sleepStage(interval: DateInterval, asleep: Bool)
        case heartRate(time: Date, bpm: Int)
        case water(time: Date, id: Data, servings: Int)
        case stress(time: Date, score: Int)
        case bloodOxygen(time: Date, percent: Int)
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
        case 10, 16, 19, 112:
            guard let length = cursor.number(width: 4), length > 0, length <= 65_536,
                  let bytes = cursor.take(Int(length)) else { return nil }
            return readVital(type, bytes: Array(bytes), now: now)
        default:
            return nil
        }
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
        return .steps(start: start, count: Int(count))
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
