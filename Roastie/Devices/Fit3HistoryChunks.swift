import Foundation

// Service 10 may split a stored batch again, independently of Bluetooth frame fragmentation.
struct Fit3HistoryChunks {
    private enum Segment: UInt8 {
        case first = 0, middle = 1, last = 2
    }

    private let headerLength = 6
    private let maximumSegments = 256
    private let maximumBytes = 1_048_576
    private var nextIndex: Int?
    private var buffer = Data()

    static func isChunk(_ data: Data) -> Bool {
        data.first.map { $0 & 0x3F == 0x3F } ?? false
    }

    mutating func receive(_ data: Data) -> Data? {
        guard Self.isChunk(data) else { return nil }
        let header = Array(data.prefix(headerLength))
        guard data.count > headerLength, let segment = Segment(rawValue: header[1] & 3) else {
            reset()
            return nil
        }
        let index = header[2...5].reversed().reduce(0) { ($0 << 8) | Int($1) }
        if segment == .first, index == 0 {
            reset()
            nextIndex = 0
        }
        guard index == nextIndex, (segment == .first) == (index == 0),
              index < maximumSegments, data.count - headerLength <= maximumBytes - buffer.count else {
            reset()
            return nil
        }
        buffer.append(contentsOf: data.dropFirst(headerLength))
        if segment == .last {
            let result = buffer
            reset()
            return result
        }
        nextIndex = index + 1
        return nil
    }

    private mutating func reset() {
        buffer = Data()
        nextIndex = nil
    }
}
