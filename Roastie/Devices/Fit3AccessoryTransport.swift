import Foundation

// Galaxy Fit3 Bluetooth framing, independent of Core Bluetooth and health records.
// Reference: https://github.com/GokulArumugam/Fit3Bridge/blob/main/docs/PROTOCOL.md
struct Fit3AccessoryTransport {
    struct Capability: Equatable {
        let maximumFrameSize: Int
        let response: Data

        init?(request: Data) {
            let bytes = Array(request)
            guard bytes.count == 105, bytes[0] == 104, bytes[1] == 0x14 else { return nil }
            let maximumFrameSize = Int(bytes[44]) << 8 | Int(bytes[45])
            guard (105...512).contains(maximumFrameSize) else { return nil }
            self.maximumFrameSize = maximumFrameSize
            var response = bytes
            response[1] = 0x15
            self.response = Data(response)
        }
    }

    struct Message: Equatable {
        let service: UInt8
        let payload: Data
    }

    private struct Partial {
        let service: UInt8
        let stream: UInt8
        var nextSequence: UInt8
        var payload: Data
    }

    let maximumFrameSize: Int
    private var partial: Partial?

    init(maximumFrameSize: Int) {
        self.maximumFrameSize = maximumFrameSize
    }

    mutating func receive(_ frame: Data) -> Message? {
        guard let body = validatedBody(frame), body[0] & 0xC0 == 0 else {
            partial = nil
            return nil
        }

        let kind = (body[0] >> 1) & 3
        let stream = body[1] & 0xE0
        let sequence = body[1] & 0x0F
        if kind == 0 || kind == 1 {
            partial = nil
            guard body.count > 4, body[2] == body[3] else { return nil }
            let payload = Data(body.dropFirst(4))
            if kind == 0 { return Message(service: body[2], payload: payload) }
            guard sequence < 15 else { return nil }
            partial = Partial(service: body[2], stream: stream, nextSequence: sequence + 1, payload: payload)
            return nil
        }

        guard var current = partial, stream == current.stream, sequence == current.nextSequence,
              body.count > 2, current.payload.count + body.count - 2 <= 4_096 else {
            partial = nil
            return nil
        }
        current.payload.append(contentsOf: body.dropFirst(2))
        partial = nil
        if kind == 3 { return Message(service: current.service, payload: current.payload) }
        guard sequence < 15 else { return nil }
        current.nextSequence += 1
        partial = current
        return nil
    }

    func singleFrame(_ message: Message) -> Data? {
        guard let frames = encodedFrames(message, writeLimit: maximumFrameSize), frames.count == 1 else { return nil }
        return frames[0]
    }

    func encodedFrames(_ message: Message, writeLimit: Int) -> [Data]? {
        guard (15...512).contains(maximumFrameSize), writeLimit > 0, (1...31).contains(message.service),
              !message.payload.isEmpty, message.payload.count <= 4_096 else { return nil }

        let prefixSize = maximumFrameSize < 256 ? 2 : 4
        let bodyBudget = min(writeLimit, maximumFrameSize) - prefixSize - 2
        let firstCapacity = bodyBudget - 4
        guard firstCapacity > 0 else { return nil }
        let firstHeader: [UInt8] = [message.service, message.service]
        if message.payload.count <= firstCapacity {
            return [encode(body: [0, 0x40] + firstHeader + message.payload)]
        }

        let continuationCapacity = bodyBudget - 2
        var frames = [encode(body: [2, 0] + firstHeader + message.payload.prefix(firstCapacity))]
        var remaining = message.payload.dropFirst(firstCapacity)
        while !remaining.isEmpty {
            guard frames.count < 16 else { return nil }
            let next = remaining.prefix(continuationCapacity)
            remaining = remaining.dropFirst(next.count)
            let header: [UInt8] = [remaining.isEmpty ? 6 : 4, UInt8(frames.count)]
            frames.append(encode(body: header + next))
        }
        return frames
    }

    private func encode(body: [UInt8]) -> Data {
        let size = UInt16(body.count)
        var prefix: [UInt8]
        if maximumFrameSize < 256 {
            prefix = [UInt8(size), UInt8(size)]
        } else {
            prefix = Self.bytes(of: size)
            prefix += Self.bytes(of: Self.checksum(prefix))
        }
        return Data(prefix + body + Self.bytes(of: Self.checksum(body)))
    }

    private static func bytes(of value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]
    }

    private func validatedBody(_ frame: Data) -> [UInt8]? {
        let bytes = Array(frame)
        let short = maximumFrameSize < 256
        let prefixSize = short ? 2 : 4
        guard bytes.count >= prefixSize + 4, bytes.count <= maximumFrameSize else { return nil }
        let bodySize: Int
        if short {
            guard bytes[0] == bytes[1] else { return nil }
            bodySize = Int(bytes[0])
        } else {
            guard Self.checksum(bytes.prefix(2)) == bigEndian(bytes[2], bytes[3]) else { return nil }
            bodySize = Int(bigEndian(bytes[0], bytes[1]))
        }
        guard bytes.count == prefixSize + bodySize + 2 else { return nil }
        let body = bytes[prefixSize..<(bytes.count - 2)]
        guard Self.checksum(body) == bigEndian(bytes[bytes.count - 2], bytes[bytes.count - 1]) else { return nil }
        return Array(body)
    }

    private func bigEndian(_ first: UInt8, _ second: UInt8) -> UInt16 {
        (UInt16(first) << 8) | UInt16(second)
    }

    static func checksum(_ bytes: some Sequence<UInt8>) -> UInt16 {
        bytes.reduce(0) { checksum, byte in
            var next = checksum ^ UInt16(byte)
            for _ in 0..<8 {
                next = next.isMultiple(of: 2) ? next >> 1 : (next >> 1) ^ 0xA001
            }
            return next
        }
    }
}
