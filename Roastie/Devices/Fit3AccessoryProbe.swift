#if DEBUG
import CoreBluetooth
import Foundation
import OSLog

/// Development-only check for the accessory transport on the owner's already selected band.
@MainActor
final class Fit3AccessoryProbe {
    static let service = CBUUID(string: "1A1A")
    private static let incoming = CBUUID(string: "797AE4E9-2E58-4FE8-B48D-B5C79599FB9B")
    private static let outgoing = CBUUID(string: "63E30BAD-4206-4596-839F-E47CBF7A4B5D")

    private let logger = Logger(subsystem: "dev.jeyanth.roastie", category: "Fit3AccessoryProbe")
    private var writer: CBCharacteristic?
    private var transport: Fit3AccessoryTransport?
    private var reportedHealthChannel = false
    private var reportedSteps = false
    private var reportedDeviceInfo = false
    private var commands = Set<UInt8>()
    private var recordTypes = Set<UInt8>()
    private var historyChunks = Fit3HistoryChunks()
    private var historySequence: UInt16?
    private var askedCapabilities = false
    private var repliedToWearable = false

    private let arguments = ProcessInfo.processInfo.arguments

    func discover(_ peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service])
    }

    func discoveredService(_ peripheral: CBPeripheral, error: Error?) {
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            logger.notice("Accessory service unavailable")
            return
        }
        peripheral.discoverCharacteristics([Self.incoming, Self.outgoing], for: service)
    }

    func discoveredCharacteristics(_ peripheral: CBPeripheral, service: CBService, error: Error?) {
        guard error == nil,
              let incoming = service.characteristics?.first(where: { $0.uuid == Self.incoming }),
              incoming.properties.contains(.notify),
              let outgoing = service.characteristics?.first(where: { $0.uuid == Self.outgoing }),
              outgoing.properties.contains(.write) || outgoing.properties.contains(.writeWithoutResponse) else {
            logger.notice("Accessory channels unavailable")
            return
        }
        writer = outgoing
        peripheral.setNotifyValue(true, for: incoming)
    }

    func received(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == Self.incoming, let data = characteristic.value else { return }
        if transport == nil {
            guard let capability = Fit3AccessoryTransport.Capability(request: data), let writer else { return }
            let type: CBCharacteristicWriteType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
            guard peripheral.maximumWriteValueLength(for: type) >= capability.response.count,
                  type == .withResponse || peripheral.canSendWriteWithoutResponse else {
                logger.notice("Accessory capability response could not be sent")
                return
            }
            transport = Fit3AccessoryTransport(maximumFrameSize: capability.maximumFrameSize)
            peripheral.writeValue(capability.response, for: writer, type: type)
            logger.notice("Accessory capability response submitted")
            return
        }

        guard let message = transport?.receive(data), message.service == Fit3HistoryRequest.service else { return }
        if !reportedHealthChannel {
            reportedHealthChannel = true
            logger.notice("Received a valid service 10 message")
        }

        if let header = message.payload.first, commands.insert(header).inserted {
            logger.notice("Health message header \(Int(header), privacy: .public)")
        }

        if Fit3HistoryChunks.isChunk(message.payload) {
            if let batch = historyChunks.receive(message.payload) {
                reportSteps(in: batch)
            }
        } else {
            reportSteps(in: message.payload)
        }

        if let historySequence, Fit3HistoryRequest.accepted(message.payload, sequence: historySequence) {
            logger.notice("Band accepted the stored health read")
        }
        if arguments.contains("--probe-fit3-health-capabilities") || arguments.contains("--probe-fit3-negotiated-history") {
            observeCapability(message.payload, on: peripheral)
            return
        }

        // Baseline alone, without treating acceptance as completion.
        if historySequence == nil, arguments.contains("--probe-fit3-history") {
            requestHistory(peripheral)
        }
    }

    private func observeCapability(_ data: Data, on peripheral: CBPeripheral) {
        guard let event = Fit3HistoryRequest.CapabilityEvent(payload: data) else { return }
        switch event {
        case .frameworkRequested:
            guard !askedCapabilities else { return }
            logger.notice("Band requested Health framework capabilities")
            if send(Fit3HistoryRequest.capabilityInquiry, to: peripheral) {
                askedCapabilities = true
                logger.notice("Requested Health capabilities from band")
            }
        case .wearableRequested:
            logger.notice("Band requested wearable capabilities")
            guard arguments.contains("--probe-fit3-negotiated-history"), askedCapabilities, !repliedToWearable,
                  let response = Fit3HistoryRequest.wearableResponse(to: data),
                  send(response, to: peripheral) else { return }
            repliedToWearable = true
            logger.notice("Submitted minimal wearable capability reply")
            Task { [weak self, weak peripheral] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, let peripheral, peripheral.state == .connected else { return }
                requestHistory(peripheral)
            }
        case .inquiryAnswered:
            if askedCapabilities { logger.notice("Band answered Health capability inquiry") }
        }
    }

    private func reportSteps(in payload: Data) {
        let header = Array(payload.prefix(6))
        guard header.count == 6, header[0] == 0x82, header[2] == 0xE0 else { return }
        if recordTypes.insert(header[5]).inserted {
            logger.notice("Health record type \(Int(header[5]), privacy: .public)")
        }
        if !reportedDeviceInfo, Fit3HistoryRequest.isDeviceInfoEnvelope(payload) {
            reportedDeviceInfo = true
            logger.notice("Received device metadata, not a health batch")
            return
        }
        guard !reportedSteps,
              let records = Fit3HealthRecords.decode(payload, now: .now),
              records.contains(where: { if case .steps = $0 { true } else { false } }) else { return }
        reportedSteps = true
        logger.notice("Received and decoded a stored step interval batch")
    }

    private func requestHistory(_ peripheral: CBPeripheral) {
        let sequence = UInt16.random(in: 1...UInt16.max)
        guard let payload = Fit3HistoryRequest.read(sequence: sequence, through: .now),
              send(payload, to: peripheral) else { return }
        historySequence = sequence
        logger.notice("Requested stored health data from the band")
    }

    private func send(_ payload: Data, to peripheral: CBPeripheral) -> Bool {
        guard let writer, let transport,
              let frame = transport.singleFrame(.init(service: Fit3HistoryRequest.service, payload: payload)) else {
            return false
        }
        let type: CBCharacteristicWriteType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
        guard peripheral.maximumWriteValueLength(for: type) >= frame.count,
              type == .withResponse || peripheral.canSendWriteWithoutResponse else { return false }
        peripheral.writeValue(frame, for: writer, type: type)
        return true
    }
}
#endif
