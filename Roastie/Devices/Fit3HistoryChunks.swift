import Foundation

// Service 10 may split a stored batch again, independently of Bluetooth frame fragmentation.
struct Fit3HistoryChunks {
    struct Transfer: Equatable {
        var payload: Data?
        var receipt: Data?
    }

    private enum Segment: UInt8 {
        case first = 0, middle = 1, last = 2
    }

    private let headerLength = 6
    private let maximumSegments = 4096
    private let maximumBytes = 1_048_576
    private var nextIndex: Int?
    private var buffer = Data()

    static func isChunk(_ data: Data) -> Bool {
        data.first.map { $0 & 0x3F == 0x3F } ?? false
    }

    mutating func cancelIncompleteTransfer() -> Data? {
        guard let nextIndex else { return nil }
        reset()
        return receipt(nextIndex, accepted: false)
    }

    mutating func receive(_ data: Data) -> Transfer? {
        guard Self.isChunk(data) else { return nil }
        let header = Array(data.prefix(headerLength))
        guard data.count > headerLength, let segment = Segment(rawValue: header[1] & 3) else {
            reset()
            return Transfer(receipt: receipt(0, accepted: false))
        }
        let index = header[2...5].reversed().reduce(0) { ($0 << 8) | Int($1) }
        if segment == .first, index == 0 {
            reset()
            nextIndex = 0
        }
        guard index == nextIndex, (segment == .first) == (index == 0),
              index < maximumSegments, data.count - headerLength <= maximumBytes - buffer.count else {
            reset()
            return Transfer(receipt: receipt(index, accepted: false))
        }
        buffer.append(contentsOf: data.dropFirst(headerLength))
        if segment == .last {
            let result = buffer
            reset()
            return Transfer(payload: result, receipt: receipt(index + 1, accepted: true))
        }
        nextIndex = index + 1
        return nil
    }

    private func receipt(_ count: Int, accepted: Bool) -> Data {
        var bytes: [UInt8] = [0x3E, accepted ? 0x09 : 0x08]
        for shift in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: count >> (8 * shift))) }
        return Data(bytes)
    }

    private mutating func reset() {
        buffer = Data()
        nextIndex = nil
    }
}
