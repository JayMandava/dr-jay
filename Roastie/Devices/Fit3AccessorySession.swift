import CoreBluetooth
import Foundation

@MainActor
final class Fit3AccessorySession {
    enum Status: Equatable {
        case idle, syncing, synced, noNewRecords
        case unavailable(String)
    }

    static let service = CBUUID(string: "1A1A")
    private static let incoming = CBUUID(string: "797AE4E9-2E58-4FE8-B48D-B5C79599FB9B")
    private static let outgoing = CBUUID(string: "63E30BAD-4206-4596-839F-E47CBF7A4B5D")

    private let peripheral: CBPeripheral
    private let update: (Status) -> Void
    private let store: ([Fit3HealthRecords.Record]) throws -> Bool
    private let retainUndecoded: (Data) throws -> Void
    private var writer: CBCharacteristic?
    private var transport: Fit3AccessoryTransport?
    private var chunks = Fit3HistoryChunks()
    private var writes: [Data] = []
    private var awaitingWrite = false
    private var ready = false
    private var askedCapabilities = false
    private var isResumingTransport = false
    private var sequence: UInt16?
    private var isSyncing = false
    private var receivedRecords = false
    private var receivedUnsupported = false
    private var followUp: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var transportDeadline: Task<Void, Never>?
    private var chunkDeadline: Task<Void, Never>?
    #if DEBUG
    private var trace: [String] = []
    #endif

    init(peripheral: CBPeripheral, update: @escaping (Status) -> Void,
         store: @escaping ([Fit3HealthRecords.Record]) throws -> Bool,
         retainUndecoded: @escaping (Data) throws -> Void) {
        self.peripheral = peripheral
        self.update = update
        self.store = store
        self.retainUndecoded = retainUndecoded
    }

    func discoverChannels(in service: CBService) {
        peripheral.discoverCharacteristics([Self.incoming, Self.outgoing], for: service)
        sync()
    }

    func discoveredChannels(in service: CBService, error: Error?) {
        guard error == nil,
              let incoming = service.characteristics?.first(where: { $0.uuid == Self.incoming }),
              incoming.properties.contains(.notify),
              let outgoing = service.characteristics?.first(where: { $0.uuid == Self.outgoing }),
              outgoing.properties.contains(.write) || outgoing.properties.contains(.writeWithoutResponse) else {
            finish(.unavailable("Stored readings aren’t available on this connection."))
            return
        }
        writer = outgoing
        if incoming.isNotifying {
            notificationState(incoming, error: nil)
        } else {
            peripheral.setNotifyValue(true, for: incoming)
        }
    }

    func notificationState(_ channel: CBCharacteristic, error: Error?) {
        guard channel.uuid == Self.incoming else { return }
        if error != nil || !channel.isNotifying {
            finish(.unavailable("The band didn’t open its health sync channel."))
            return
        }
        logEvent("accessory notifications enabled")
        transportDeadline?.cancel()
        transportDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.resumeTransport()
        }
    }

    func sync() {
        guard !isSyncing else { return }
        isSyncing = true
        receivedRecords = false
        receivedUnsupported = false
        logEvent("sync started")
        update(.syncing)
        scheduleFinish(after: .seconds(40), status: .unavailable("The band didn’t finish syncing. Try again nearby."))
        if ready {
            requestHistory()
        } else if transport != nil, askedCapabilities {
            send(Fit3HistoryRequest.capabilityInquiry)
        }
    }

    func stop() {
        deadline?.cancel()
        deadline = nil
        followUp?.cancel()
        followUp = nil
        transportDeadline?.cancel()
        transportDeadline = nil
        chunkDeadline?.cancel()
        chunkDeadline = nil
        writes.removeAll()
    }

    func receive(_ channel: CBCharacteristic, error: Error?) {
        guard error == nil, channel.uuid == Self.incoming, let data = channel.value else { return }
        if let capability = Fit3AccessoryTransport.Capability(request: data) {
            transportDeadline?.cancel()
            transport = Fit3AccessoryTransport(maximumFrameSize: capability.maximumFrameSize)
            rememberFrameSize(capability.maximumFrameSize)
            isResumingTransport = false
            chunkDeadline?.cancel()
            chunks = Fit3HistoryChunks()
            ready = false
            askedCapabilities = false
            sequence = nil
            logEvent("accessory channel negotiated")
            if enqueue([capability.response]) {
                send(Fit3HistoryRequest.watchInfo, service: Fit3HistoryRequest.deviceService)
            }
            return
        }
        guard let message = transport?.receive(data) else { return }
        if message.service == Fit3HistoryRequest.deviceService {
            if message.payload.first == 0x41 {
                logEvent("watch info received")
                send(Fit3HistoryRequest.deviceStatus, service: Fit3HistoryRequest.deviceService)
            } else if message.payload.first == 0x42 {
                logEvent("watch status received")
                if isResumingTransport, !askedCapabilities {
                    askedCapabilities = send(Fit3HistoryRequest.capabilityInquiry)
                }
            }
            return
        }
        guard message.service == Fit3HistoryRequest.service else { return }
        if Fit3HistoryChunks.isChunk(message.payload) {
            receiveChunk(message.payload)
        } else {
            if let command = message.payload.first {
                logEvent("health command \(String(command, radix: 16)), \(message.payload.count) bytes")
            }
            handle(message.payload)
        }
    }

    private func receiveChunk(_ chunk: Data) {
        chunkDeadline?.cancel()
        #if DEBUG
        let header = Array(chunk.prefix(12))
        if header.count >= 6, header[1] & 3 != 1 {
            let number = header[2...5].reversed().reduce(0) { ($0 << 8) | Int($1) }
            logEvent("health chunk \(number), flag \(header[1] & 3), \(chunk.count) bytes")
            if number == 0, header.count == 12, header[6] == 0x82, header[8] == 0xE0 {
                logEvent("health transfer began for record type \(header[11])")
            }
        }
        #endif
        guard let transfer = chunks.receive(chunk) else {
            chunkDeadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                guard let self, let receipt = chunks.cancelIncompleteTransfer() else { return }
                logEvent("incomplete health transfer, requested retry")
                send(receipt)
            }
            if isSyncing {
                scheduleFinish(after: .seconds(75), status: .unavailable("The band started sending readings but didn’t finish. Try again nearby."))
            }
            return
        }
        if isSyncing { scheduleFinish(after: .seconds(75), status: resultAfterIdle) }
        if let receipt = transfer.receipt {
            if receipt.dropFirst().first == 8 {
                receivedUnsupported = true
                logEvent("health transfer rejected")
                if isSyncing { scheduleFinish(after: .seconds(35), status: resultAfterIdle) }
            }
            send(receipt)
        }
        if let payload = transfer.payload {
            if let command = payload.first {
                logEvent("assembled health command \(String(command, radix: 16)), \(payload.count) bytes")
            }
            handle(payload)
        }
    }

    private func handle(_ payload: Data) {
        if let reply = Fit3HistoryRequest.frameworkResponse(to: payload) {
            guard send(reply) else { return }
            logEvent("framework capability replied")
            if !askedCapabilities {
                askedCapabilities = true
                scheduleFollowUp(after: .milliseconds(650)) { session in
                    if session.isSyncing, !session.ready { session.send(Fit3HistoryRequest.capabilityInquiry) }
                }
            }
        } else if let reply = Fit3HistoryRequest.wearableResponse(to: payload) {
            guard send(reply) else { return }
            ready = true
            logEvent("wearable capability replied with sleep history manifest")
            if isSyncing {
                scheduleFollowUp(after: .milliseconds(250)) { $0.requestHistory() }
            }
        } else if isResumingTransport, askedCapabilities, !ready,
                  Fit3HistoryRequest.CapabilityEvent(payload: payload) == .inquiryAnswered {
            ready = true
            logEvent("health capabilities confirmed on existing connection")
            requestHistory()
        } else if let sequence, Fit3HistoryRequest.accepted(payload, sequence: sequence) {
            logEvent("history request acknowledged")
            if !receivedRecords { scheduleFinish(after: .seconds(75), status: resultAfterIdle) }
        } else if let reply = Fit3HistoryRequest.emptyPhoneDataReply(to: payload) {
            send(reply)
        } else if let reply = Fit3HistoryRequest.wearableMessageReceipt(for: payload) {
            send(reply)
        } else if let receipt = Fit3HistoryRequest.storedReceipt(for: payload) {
            if Fit3HistoryRequest.isDeviceInfoEnvelope(payload) {
                logEvent("device metadata received")
                send(receipt)
                if isSyncing, !receivedRecords { scheduleFinish(after: .seconds(75), status: resultAfterIdle) }
                return
            }
            if let recordType = payload.dropFirst(5).first { logEvent("stored record type \(recordType)") }
            do {
                guard let records = Fit3HealthRecords.decode(payload, now: .now) else {
                    try retainUndecoded(payload)
                    guard send(receipt) else { return }
                    if Fit3HistoryRequest.isAuxiliaryBatch(payload) {
                        logEvent("auxiliary record retained")
                    } else {
                        receivedUnsupported = true
                        logEvent("undecoded record retained")
                        if isSyncing { scheduleFinish(after: .seconds(35), status: resultAfterIdle) }
                    }
                    return
                }
                let hasRecentReadings = try store(records)
                guard send(receipt) else { return }
                receivedRecords = receivedRecords || hasRecentReadings
                logEvent(hasRecentReadings ? "stored record batch saved" : "record batch outside retention window")
                if isSyncing {
                    scheduleFinish(after: receivedRecords ? .seconds(12) : .seconds(75), status: resultAfterIdle)
                } else if hasRecentReadings {
                    update(.synced)
                }
            } catch {
                AppLogger.report(error, operation: "Save Fit3 history", logger: AppLogger.persistence)
                finish(.unavailable("Dr Jay couldn’t save the band readings. Try again."))
            }
        }
    }

    private func resumeTransport() {
        guard transport == nil, isSyncing, peripheral.state == .connected else { return }
        let key = AppConfig.DefaultsKey.wearableFrameSizes
        let sizes = AppConfig.sharedDefaults.dictionary(forKey: key) ?? [:]
        let remembered = sizes[peripheral.identifier.uuidString] as? Int
        // A retained Bluetooth connection may omit the accessory handshake.
        // Probe it with WatchInfo before sending any health messages.
        let size = remembered.flatMap { (105...512).contains($0) ? $0 : nil } ?? 500
        transport = Fit3AccessoryTransport(maximumFrameSize: size)
        isResumingTransport = true
        logEvent("checking retained accessory connection, frame size \(size)")
        send(Fit3HistoryRequest.watchInfo, service: Fit3HistoryRequest.deviceService)
    }

    private func rememberFrameSize(_ size: Int) {
        let key = AppConfig.DefaultsKey.wearableFrameSizes
        var sizes = AppConfig.sharedDefaults.dictionary(forKey: key) ?? [:]
        sizes[peripheral.identifier.uuidString] = size
        AppConfig.sharedDefaults.set(sizes, forKey: key)
    }

    private func requestHistory() {
        guard isSyncing, sequence == nil else { return }
        let next = UInt16.random(in: 1...UInt16.max)
        let now = Date.now
        let start = now.addingTimeInterval(-7 * 24 * 3600)
        if let request = Fit3HistoryRequest.read(sequence: next, lastSync: start, from: start, through: now), send(request) {
            sequence = next
            logEvent("history requested with seven-day sync cursor")
        }
    }

    private var resultAfterIdle: Status {
        if receivedRecords { return .synced }
        if receivedUnsupported { return .unavailable("The band sent readings Dr Jay couldn’t decode.") }
        return .noNewRecords
    }

    private var writeType: CBCharacteristicWriteType {
        writer?.properties.contains(.write) == true ? .withResponse : .withoutResponse
    }

    @discardableResult
    private func send(_ payload: Data, service: UInt8 = Fit3HistoryRequest.service) -> Bool {
        guard let frames = transport?.encodedFrames(.init(service: service, payload: payload),
                                                     writeLimit: peripheral.maximumWriteValueLength(for: writeType)) else {
            finish(.unavailable("The band’s health sync message could not be sent."))
            return false
        }
        return enqueue(frames)
    }

    @discardableResult
    private func enqueue(_ frames: [Data]) -> Bool {
        guard writes.count + frames.count <= 64,
              frames.allSatisfy({ $0.count <= peripheral.maximumWriteValueLength(for: writeType) }) else {
            finish(.unavailable("The band’s Bluetooth write limit was exceeded. Reconnect and try again."))
            return false
        }
        writes.append(contentsOf: frames)
        drainWrites()
        return true
    }

    func didWrite(_ characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.outgoing, awaitingWrite else { return }
        awaitingWrite = false
        if error != nil {
            writes.removeAll()
            finish(.unavailable("The band rejected a health sync message. Reconnect and try again."))
        } else {
            drainWrites()
        }
    }

    func drainWrites() {
        guard let writer, !awaitingWrite else { return }
        let type = writeType
        while !writes.isEmpty {
            if type == .withoutResponse, !peripheral.canSendWriteWithoutResponse { return }
            awaitingWrite = type == .withResponse
            peripheral.writeValue(writes.removeFirst(), for: writer, type: type)
            if awaitingWrite { return }
        }
    }

    private func scheduleFinish(after delay: Duration, status: Status) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.finish(status)
        }
    }

    private func scheduleFollowUp(after delay: Duration, action: @escaping @MainActor (Fit3AccessorySession) -> Void) {
        followUp?.cancel()
        followUp = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            if let self { action(self) }
        }
    }

    private func finish(_ status: Status) {
        deadline?.cancel()
        deadline = nil
        sequence = nil
        isSyncing = false
        logEvent("sync finished: \(status)")
        update(status)
    }

    private func logEvent(_ event: String) {
        #if DEBUG
        trace.append(event)
        if trace.count > 80 { trace.removeFirst(trace.count - 80) }
        let file = URL.cachesDirectory.appending(path: "Fit3SyncTrace.txt")
        do {
            try trace.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        } catch {
            AppLogger.report(error, operation: "Write Fit3 sync trace", logger: AppLogger.persistence)
        }
        #endif
    }
}
