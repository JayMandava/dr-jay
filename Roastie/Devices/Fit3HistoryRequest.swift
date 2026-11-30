import Foundation

enum Fit3HistoryRequest {
    static let service: UInt8 = 10

    // Service 10's read request takes a cursor and a calendar-independent upper timestamp.
    // A zero cursor requests the records the owner’s paired band elects to send.
    // Protocol reference: yuriyurin/Fit3-App, Fit3HealthCodec requestData().
    static func read(sequence: UInt16, through date: Date) -> Data? {
        let seconds = date.timeIntervalSince1970 - 631_152_000
        guard sequence > 0, (0...Double(UInt32.max)).contains(seconds) else { return nil }
        var payload: [UInt8] = [3, 0xE0]
        append(UInt32(sequence), width: 2, to: &payload)
        payload += [5, 25, 1, 0, 2, 0, 0, 3, 4, 51]
        for field: UInt8 in [4, 5, 6] {
            payload.append(field)
            append(field == 6 ? UInt32(seconds) : 0, width: 4, to: &payload)
        }
        payload += [7, 1]
        return Data(payload)
    }

    static func accepted(_ response: Data, sequence: UInt16) -> Bool {
        let bytes = Array(response)
        return sequence > 0 && bytes.count >= 8 &&
            bytes[0] == 0x43 && bytes[1] == 0xE0 &&
            bytes[2] == UInt8(truncatingIfNeeded: sequence) && bytes[3] == UInt8(sequence >> 8) &&
            bytes[4..<8].elementsEqual([4, 2, 1, 1])
    }

    private static func append(_ value: UInt32, width: Int, to bytes: inout [UInt8]) {
        for shift in 0..<width {
            bytes.append(UInt8(truncatingIfNeeded: value >> (8 * shift)))
        }
    }
}
