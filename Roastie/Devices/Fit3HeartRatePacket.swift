import Foundation

enum Fit3HeartRatePacket {
    static func beatsPerMinute(from packet: Data) -> Int? {
        let bytes = Array(packet)
        guard bytes.count >= 2 else { return nil }
        let flags = bytes[0]
        guard flags & 0x04 == 0 || flags & 0x02 != 0 else { return nil }
        let isWide = flags & 0x01 != 0
        let valueLength = isWide ? 3 : 2
        let fixedLength = valueLength + (flags & 0x08 != 0 ? 2 : 0)
        guard bytes.count >= fixedLength else { return nil }
        if flags & 0x10 != 0 {
            let remaining = bytes.count - fixedLength
            guard remaining >= 2, remaining.isMultiple(of: 2) else { return nil }
        }
        let bpm = Int(bytes[1]) + (isWide ? Int(bytes[2]) << 8 : 0)
        return bpm > 0 ? bpm : nil
    }

    static func isFit3Name(_ name: String) -> Bool {
        let normalized = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized == "galaxy fit3" || normalized.hasPrefix("galaxy fit3 (")
    }
}
