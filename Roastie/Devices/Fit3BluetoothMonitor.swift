import CoreBluetooth
import Foundation
import Observation

@MainActor @Observable
final class Fit3BluetoothMonitor: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    enum Phase: Equatable {
        case idle, preparing, scanning, ready, connecting, listening
        case unavailable(String, recovery: Recovery)

        var restartsOnForeground: Bool {
            switch self {
            case .idle, .unavailable(_, recovery: .automatic), .unavailable(_, recovery: .settings):
                true
            default:
                false
            }
        }

        var reconnectDelay: Duration? {
            if case .unavailable(_, recovery: .automatic) = self { .seconds(10) } else { nil }
        }
    }

    enum Recovery: Equatable {
        case automatic, settings, system, manual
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
    private(set) var connectedID: UUID?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var discovered: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var selected: CBPeripheral?
    @ObservationIgnored private var preferredID: UUID?
    @ObservationIgnored private var restorePending = false
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private let heartRate = CBUUID(string: "180D")
    @ObservationIgnored private let measurement = CBUUID(string: "2A37")

    #if DEBUG
    @ObservationIgnored private var accessoryProbe: Fit3AccessoryProbe?
    #endif

    func scan(preferredID: UUID? = nil) {
        stop()
        phase = .preparing
        self.preferredID = preferredID
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionShowPowerAlertKey: false,
            CBCentralManagerOptionRestoreIdentifierKey: "dev.jeyanth.roastie.fit3",
        ])
    }

    func connect(to id: UUID) {
        guard central != nil, let band = discovered[id], phase == .scanning || phase == .ready else { return }
        beginConnection(band, waitingForReturn: id == preferredID)
    }

    private func beginConnection(_ band: CBPeripheral, waitingForReturn: Bool) {
        guard let central else { return }
        deadline?.cancel()
        deadline = nil
        #if DEBUG
        accessoryProbe = nil
        #endif
        central.stopScanIfPoweredOn()
        selected = band
        band.delegate = self
        reading = nil
        connectedID = nil
        phase = .connecting
        if band.state == .connected {
            discoverHeartRate(on: band)
        } else if band.state != .connecting {
            central.connect(band)
        }
        if !waitingForReturn {
            expire(after: .seconds(15)) { monitor in
                monitor.fail("Couldn’t connect to the band. Keep it nearby and try again.")
            }
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard self.central === central, let preferredID,
              let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let band = restored.first(where: { $0.identifier == preferredID }) else { return }
        selected = band
        band.delegate = self
        restorePending = true
    }

    func stop() {
        #if DEBUG
        accessoryProbe = nil
        #endif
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
        connectedID = nil
        preferredID = nil
        restorePending = false
        phase = .idle
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        switch central.state {
        case .poweredOn:
            switch phase {
            case .preparing, .unavailable(_, recovery: .system): break
            default: return
            }
            if restorePending, let selected {
                restorePending = false
                beginConnection(selected, waitingForReturn: true)
                return
            }
            if let preferredID, let band = central.retrievePeripherals(withIdentifiers: [preferredID]).first {
                beginConnection(band, waitingForReturn: true)
                return
            }
            phase = .scanning
            for band in central.retrieveConnectedPeripherals(withServices: [heartRate]) {
                addCandidate(band, named: band.name)
            }
            if let preferredID, let band = discovered[preferredID] {
                beginConnection(band, waitingForReturn: true)
                return
            }
            central.scanForPeripherals(withServices: nil)
            expire(after: .seconds(12)) { monitor in
                monitor.central?.stopScanIfPoweredOn()
                if monitor.preferredID != nil, monitor.candidates.isEmpty {
                    monitor.fail("The band is out of range.")
                } else {
                    monitor.phase = .ready
                }
            }
        case .unauthorized:
            fail("Allow Bluetooth for Dr Jay in iPhone Settings to scan.", recovery: .settings)
        case .poweredOff:
            waitForBluetooth("Turn on Bluetooth to reconnect.")
        case .unsupported:
            fail("Bluetooth Low Energy isn’t available on this device.", recovery: .manual)
        case .resetting:
            waitForBluetooth("Bluetooth is restarting.")
        case .unknown:
            break
        @unknown default:
            fail("Bluetooth is unavailable.", recovery: .manual)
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
        if peripheral.identifier == preferredID, discovered[peripheral.identifier] != nil {
            beginConnection(peripheral, waitingForReturn: true)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central, selected === peripheral, phase == .connecting else { return }
        discoverHeartRate(on: peripheral)
    }

    private func discoverHeartRate(on band: CBPeripheral) {
        band.discoverServices([heartRate])
        expire(after: .seconds(15)) { monitor in
            monitor.fail("The band didn’t respond. Try again while it is nearby.")
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, selected === peripheral else { return }
        fail("The band didn’t accept the Bluetooth connection.")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, selected === peripheral else { return }
        if preferredID == peripheral.identifier, central.state == .poweredOn {
            beginConnection(peripheral, waitingForReturn: true)
        } else {
            fail("The band disconnected. Scan again when it’s nearby.")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        #if DEBUG
        if selected === peripheral, phase == .listening {
            accessoryProbe?.discoveredService(peripheral, error: error)
            return
        }
        #endif
        guard selected === peripheral, phase == .connecting else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == heartRate }) else {
            fail("The band didn’t expose its live heart-rate service.")
            return
        }
        peripheral.discoverCharacteristics([measurement], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        #if DEBUG
        if selected === peripheral, phase == .listening, service.uuid == Fit3AccessoryProbe.service {
            accessoryProbe?.discoveredCharacteristics(peripheral, service: service, error: error)
            return
        }
        #endif
        guard selected === peripheral, phase == .connecting, service.uuid == heartRate else { return }
        guard error == nil, let characteristic = service.characteristics?.first(where: { $0.uuid == measurement }),
              characteristic.properties.contains(.notify) else {
            fail("Live heart-rate readings aren’t available from this band.")
            return
        }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, characteristic.uuid == measurement, phase == .connecting else { return }
        guard error == nil, characteristic.isNotifying else {
            fail("The band didn’t start sending heart-rate readings.")
            return
        }
        deadline?.cancel()
        deadline = nil
        preferredID = peripheral.identifier
        connectedID = peripheral.identifier
        phase = .listening
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--probe-fit3-accessory") {
            let probe = Fit3AccessoryProbe()
            accessoryProbe = probe
            probe.discover(peripheral)
        }
        #endif
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, phase == .listening else { return }
        guard characteristic.uuid == measurement else {
            #if DEBUG
            accessoryProbe?.received(peripheral, characteristic: characteristic, error: error)
            #endif
            return
        }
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

    private func waitForBluetooth(_ reason: String) {
        #if DEBUG
        accessoryProbe = nil
        #endif
        deadline?.cancel()
        deadline = nil
        selected?.delegate = nil
        selected = nil
        discovered.removeAll()
        candidates.removeAll()
        connectedID = nil
        reading = nil
        restorePending = false
        phase = .unavailable(reason, recovery: .system)
    }

    private func fail(_ reason: String, recovery: Recovery? = nil) {
        let recovery = recovery ?? (preferredID == nil ? .manual : .automatic)
        stop()
        phase = .unavailable(reason, recovery: recovery)
    }
}

@MainActor
private extension CBCentralManager {
    func stopScanIfPoweredOn() {
        if state == .poweredOn, isScanning { stopScan() }
    }
}
