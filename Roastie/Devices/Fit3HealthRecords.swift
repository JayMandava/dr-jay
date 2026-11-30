import Foundation

enum Fit3HealthRecords {
    enum Record: Equatable {
        case steps(start: Date, count: Int)
        case sleep(DateInterval)
        case heartRate(time: Date, bpm: Int)
        case bloodOxygen(time: Date, percent: Int)
    }

    private static let epoch: TimeInterval = 631_152_000

    // Service 10 sends known health records in batches; framing is handled by the transport.
    static func decode(_ payload: Data, now: Date) -> [Record]? {
        var cursor = Cursor(Array(payload))
        guard cursor.byte() == 0x82, let _ = cursor.byte(), cursor.byte() == 0xE0,
              cursor.take(2) != nil, let type = cursor.byte() else { return nil }

        var result: [Record] = []
        for _ in 0..<128 {
            guard let continuation = cursor.byte(), continuation <= 1 else { return nil }
            let record: Record?
            switch type {
            case 7:
                record = readStep(&cursor, now: now)
            case 10, 16, 112:
                guard let length = cursor.number(width: 4), length > 0, length <= 4096,
                      let bytes = cursor.take(Int(length)) else { return nil }
                record = readVital(type, bytes: Array(bytes), now: now)
            default:
                return nil
            }
            guard let record else { return nil }
            result.append(record)
            if continuation == 0 { return cursor.finished ? result : nil }
        }
        return nil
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
                guard let length = cursor.number(width: 4), length <= 4096,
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
