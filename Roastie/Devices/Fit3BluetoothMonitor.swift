import CoreBluetooth
import Foundation
import Observation

@MainActor @Observable
final class Fit3BluetoothMonitor: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    enum Phase: Equatable {
        case idle, preparing, scanning, ready, connecting, listening
        case unavailable(String)
    }

    struct Candidate: Identifiable {
        let id: UUID
        let name: String
    }

    struct Reading {
        let bpm: Int
        let receivedAt: Date
    }

    private(set) var phase: Phase = .idle
    private(set) var candidates: [Candidate] = []
    private(set) var reading: Reading?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var discovered: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var selected: CBPeripheral?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private let heartRate = CBUUID(string: "180D")
    @ObservationIgnored private let measurement = CBUUID(string: "2A37")

    func scan() {
        stop()
        phase = .preparing
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionShowPowerAlertKey: false,
        ])
    }

    func connect(to id: UUID) {
        guard let central, let band = discovered[id], phase == .scanning || phase == .ready else { return }
        central.stopScan()
        selected = band
        band.delegate = self
        phase = .connecting
        central.connect(band)
        expire(after: .seconds(15)) { monitor in
            monitor.fail("Couldn’t connect to the band. Keep it nearby and try again.")
        }
    }

    func stop() {
        deadline?.cancel()
        deadline = nil
        central?.stopScanIfPoweredOn()
        if let selected, central?.state == .poweredOn {
            central?.cancelPeripheralConnection(selected)
        }
        selected?.delegate = nil
        selected = nil
        central?.delegate = nil
        central = nil
        discovered.removeAll()
        candidates.removeAll()
        reading = nil
        phase = .idle
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        switch central.state {
        case .poweredOn:
            guard phase == .preparing else { return }
            phase = .scanning
            for band in central.retrieveConnectedPeripherals(withServices: [heartRate]) {
                addCandidate(band, named: band.name)
            }
            central.scanForPeripherals(withServices: nil)
            expire(after: .seconds(12)) { monitor in
                monitor.central?.stopScanIfPoweredOn()
                monitor.phase = .ready
            }
        case .unauthorized:
            fail("Allow Bluetooth for Dr Jay in iPhone Settings to scan.")
        case .poweredOff:
            fail("Turn on Bluetooth and scan again.")
        case .unsupported:
            fail("Bluetooth Low Energy isn’t available on this device.")
        case .resetting:
            fail("Bluetooth is restarting. Try again in a moment.")
        case .unknown:
            break
        @unknown default:
            fail("Bluetooth is unavailable.")
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        guard self.central === central, phase == .scanning else { return }
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = [advertised, peripheral.name].compactMap { $0 }.first(where: Fit3HeartRatePacket.isFit3Name)
        addCandidate(peripheral, named: name)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central, selected === peripheral, phase == .connecting else { return }
        peripheral.discoverServices([heartRate])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, selected === peripheral else { return }
        fail("The band didn’t accept the Bluetooth connection.")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, selected === peripheral else { return }
        fail("The band disconnected. Scan again when it’s nearby.")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard selected === peripheral, phase == .connecting else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == heartRate }) else {
            fail("The band didn’t expose its live heart-rate service.")
            return
        }
        peripheral.discoverCharacteristics([measurement], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard selected === peripheral, phase == .connecting, service.uuid == heartRate else { return }
        guard error == nil, let characteristic = service.characteristics?.first(where: { $0.uuid == measurement }),
              characteristic.properties.contains(.notify) else {
            fail("Live heart-rate readings aren’t available from this band.")
            return
        }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, characteristic.uuid == measurement else { return }
        guard error == nil, characteristic.isNotifying else {
            fail("The band didn’t start sending heart-rate readings.")
            return
        }
        deadline?.cancel()
        deadline = nil
        phase = .listening
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, characteristic.uuid == measurement, phase == .listening else { return }
        guard error == nil, let data = characteristic.value,
              let bpm = Fit3HeartRatePacket.beatsPerMinute(from: data) else {
            reading = nil
            return
        }
        reading = Reading(bpm: bpm, receivedAt: .now)
    }

    private func addCandidate(_ peripheral: CBPeripheral, named name: String?) {
        guard let name, Fit3HeartRatePacket.isFit3Name(name), discovered[peripheral.identifier] == nil else { return }
        discovered[peripheral.identifier] = peripheral
        candidates.append(Candidate(id: peripheral.identifier, name: name))
    }

    private func expire(after duration: Duration, _ action: @escaping @MainActor (Fit3BluetoothMonitor) -> Void) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            if let self { action(self) }
        }
    }

    private func fail(_ reason: String) {
        stop()
        phase = .unavailable(reason)
    }
}

@MainActor
private extension CBCentralManager {
    func stopScanIfPoweredOn() {
        if state == .poweredOn, isScanning { stopScan() }
    }
}
