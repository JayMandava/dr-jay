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

        if let message = transport?.receive(data), message.service == 10, !reportedHealthChannel {
            reportedHealthChannel = true
            logger.notice("Received a valid service 10 message")
        }
    }
}
#endif
