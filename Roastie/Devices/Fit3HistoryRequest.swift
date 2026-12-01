import Foundation

enum Fit3HistoryRequest {
    static let service: UInt8 = 10
    static let deviceService: UInt8 = 1
    static let watchInfo = Data([1, 4, 2, 0, 0, 0, 5, 0, 0x0E])
    static let deviceStatus = Data([2, 1, 0])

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

    static func frameworkResponse(to payload: Data) -> Data? {
        guard CapabilityEvent(payload: payload) == .frameworkRequested else { return nil }
        let fields = Array(payload.dropFirst(2))
        var response: [UInt8] = [0xE2, 6, 0xD0, 2, 0xD1, 0, 0xD2]
        append(7_006_011, width: 4, to: &response)
        response.append(0xD3)
        append(6_040_000, width: 4, to: &response)
        response += fields
        return Data(response)
    }

    // The band uses these string fields as protocol routing labels.
    static func wearableResponse(to payload: Data) -> Data? {
        guard CapabilityEvent(payload: payload) == .wearableRequested else { return nil }
        let header = Array(payload.prefix(5))
        let options: [(UInt8, String)] = [
            (0xC0, "com.samsung.android.app.shealth.RESPONSE_CAPABILITY"),
            (0xC1, "shealth"),
            (0xC2, "wearable"),
            (0xAE, #"{"pedometer":4}"#),
            (0xAF, #"{"wearable_messaging":true,"compression":false,"wm_chunk_size":10000,"sync_duration":30,"blob_compression":false}"#),
            (0xB1, #"{"common_sync":"com.samsung.android.app.shealth.wearable.syncmanager"}"#),
            (0xB3, #"{"pedometer_sync":{"support_wearable_all_step":true},"goal_support":{"pedometer":1,"floor":1,"water":0},"daily_activity":{"support":false},"dashboard_config_sync":{"version":1000,"is_support":false}}"#),
            (0xAC, #"{"os":"ios","country_iso":"","one_ui_version":-1}"#),
            (0xC3, #"{"message_version":5.18,"message_support":true,"message_compression":false,"message_size":10000}"#),
            (0xAD, #"{"support":false,"target_list":""}"#),
        ]
        var response: [UInt8] = [0xE0, UInt8(4 + options.count), 0xE0, header[3], header[4], 0xA1, 4, 0x51, 0xA2]
        append(7_006_011, width: 4, to: &response)
        for (field, value) in options {
            let bytes = Array(value.utf8)
            guard let length = UInt8(exactly: bytes.count) else { return nil }
            response += [field, length] + bytes
        }
        // Samsung's capability manifest lists a dataset ID and a two-byte
        // history duration for each entry. These IDs differ from sync record IDs.
        let sleepDatasets: [UInt8] = [0x06, 0x07, 0x08, 0x37]
        response += [0xB2, UInt8(1 + sleepDatasets.count * 3), UInt8(sleepDatasets.count)]
        for dataset in sleepDatasets {
            response.append(dataset)
            append(7, width: 2, to: &response)
        }
        return Data(response)
    }

    static func storedReceipt(for request: Data) -> Data? {
        let header = Array(request.prefix(5))
        guard header.count == 5, header[0] == 0x82, header[2] == 0xE0 else { return nil }
        return Data([0x42, 2, 0xE0, header[3], header[4], 4, 2, 1, 1])
    }

    static func emptyPhoneDataReply(to request: Data) -> Data? {
        let header = Array(request.prefix(4))
        guard header.count == 4, header[0] == 3, header[1] == 0xE0 else { return nil }
        return Data([0x43, 0xE0, header[2], header[3], 4, 2, 1, 1])
    }

    static func wearableMessageReceipt(for request: Data) -> Data? {
        guard let command = request.first, command & 0x7F == 4 else { return nil }
        return Data([0x44])
    }

    // Match only the fixed DeviceInfo shape exercised by the released Android
    // companion. Type 5 alone is not sufficient, and this is not a data record.
    static func isDeviceInfoEnvelope(_ payload: Data) -> Bool {
        payload.count == 32 && payload.starts(with: [0x82, 2, 0xE0]) &&
            isDeviceInfoField(payload.dropFirst(5))
    }

    static func isDeviceInfoField(_ field: Data) -> Bool {
        guard field.count == 27 else { return false }
        let bytes = Array(field)
        return bytes[0] == 5 && bytes[1] == 25 &&
            zip([2, 4, 7, 10, 15, 20, 25], UInt8(1)...UInt8(7)).allSatisfy { bytes[$0.0] == $0.1 }
    }

    static func isAuxiliaryBatch(_ payload: Data) -> Bool {
        // Three fields means the sequence, one dataset and its DeviceInfo footer.
        // Keep mixed batches on the normal decode path.
        guard payload.count > 33, payload.starts(with: [0x82, 3, 0xE0]),
              let type = payload.dropFirst(5).first,
              isDeviceInfoField(payload.suffix(27)) else { return false }
        switch type {
        case 134, 141, 149: return true // Food goal, floors, health preferences.
        default: return false
        }
    }

    // DeviceInfo defines separate last-sync, start and end timestamps.
    static func read(sequence: UInt16, lastSync: Date? = nil, from start: Date? = nil, through end: Date) -> Data? {
        let epoch = 631_152_000.0
        let endSeconds = end.timeIntervalSince1970 - epoch
        let startSeconds = start.map { $0.timeIntervalSince1970 - epoch } ?? 0
        let cursorSeconds = lastSync.map { $0.timeIntervalSince1970 - epoch } ?? 0
        guard sequence > 0, (0...Double(UInt32.max)).contains(endSeconds),
              (0...endSeconds).contains(startSeconds), (0...endSeconds).contains(cursorSeconds) else { return nil }
        var payload: [UInt8] = [3, 0xE0]
        append(UInt32(sequence), width: 2, to: &payload)
        payload += [5, 25, 1, 0, 2, 0, 0, 3, 4, 51]
        let timestamps = [UInt32(cursorSeconds), UInt32(startSeconds), UInt32(endSeconds)]
        for (offset, timestamp) in timestamps.enumerated() {
            payload.append(UInt8(4 + offset))
            append(timestamp, width: 4, to: &payload)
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
