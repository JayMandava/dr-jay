import Foundation

enum Fit3HistoryRequest {
    static let service: UInt8 = 10

    // The band offers this read-only query to discover Health capabilities.
    static let capabilityInquiry = Data([0x34])

    enum CapabilityEvent: Equatable {
        case frameworkRequested, wearableRequested, inquiryAnswered

        init?(payload: Data) {
            let prefix = Array(payload.prefix(8))
            guard let command = prefix.first else { return nil }
            switch command {
            case 0xA2 where payload.count == 8 && prefix[1] == 2 &&
                Set([prefix[2], prefix[5]]) == [0xE0, 0xE1]:
                self = .frameworkRequested
            case 0xA0 where prefix.count >= 5 && prefix[1] > 0 && prefix[2] == 0xE0:
                self = .wearableRequested
            case 0x74, 0xF4:
                self = .inquiryAnswered
            default:
                return nil
            }
        }
    }

    // Service 10 retains the low six command bits in a variable response.
    // Advertise only the record protocol used by the read request.
    static func wearableResponse(to payload: Data) -> Data? {
        guard CapabilityEvent(payload: payload) == .wearableRequested else { return nil }
        let header = Array(payload.prefix(5))
        return Data([0xE0, 2, 0xE0, header[3], header[4], 0xA1, 4, 0x51])
    }

    // Match only the fixed DeviceInfo shape exercised by the released Android
    // companion. Type 5 alone is not sufficient, and this is not a data record.
    static func isDeviceInfoEnvelope(_ payload: Data) -> Bool {
        let bytes = Array(payload.prefix(33))
        return bytes.count == 32 && bytes[0] == 0x82 && bytes[1] == 2 && bytes[2] == 0xE0 &&
            bytes[5] == 5 && bytes[6] == 25 &&
            zip([7, 9, 12, 15, 20, 25, 30], UInt8(1)...UInt8(7)).allSatisfy { bytes[$0.0] == $0.1 }
    }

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
