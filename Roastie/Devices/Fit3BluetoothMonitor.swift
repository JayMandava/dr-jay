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
    private(set) var history = Fit3History()
    private(set) var handoff = Fit3Handoff.saved
    private(set) var syncStatus: Fit3AccessorySession.Status = .idle
    private(set) var canSyncHistory = false

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var discovered: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var selected: CBPeripheral?
    @ObservationIgnored private var preferredID: UUID?
    @ObservationIgnored private var restorePending = false
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private let heartRate = CBUUID(string: "180D")
    @ObservationIgnored private let measurement = CBUUID(string: "2A37")

    @ObservationIgnored private var accessory: Fit3AccessorySession?
    @ObservationIgnored private var lastHistoryRequest: Date?
    @ObservationIgnored private var lastArchivedHeartRateSlot: Date?
    static let historyRefreshInterval: TimeInterval = 120
    private(set) var historyBand: UUID?

    func setHandoff(_ active: Bool, now: Date = .now) throws {
        guard active != handoff.isActive else { return }
        var updated = handoff
        updated.setActive(active, at: now)
        try updated.save()
        handoff = updated
        if active {
            stop()
        } else if AppConfig.sharedDefaults.bool(forKey: AppConfig.DefaultsKey.wearableEnabled) {
            let band = AppConfig.sharedDefaults.string(forKey: AppConfig.DefaultsKey.wearableBand).flatMap(UUID.init(uuidString:))
            scan(preferredID: band)
        }
    }

    func scan(preferredID: UUID? = nil) {
        guard !handoff.isActive else { return }
        stop()
        phase = .preparing
        self.preferredID = preferredID
        loadHistory(for: preferredID)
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
        endAccessorySession()
        central.stopScanIfPoweredOn()
        selected = band
        loadHistory(for: band.identifier)
        band.delegate = self
        reading = nil
        connectedID = nil
        phase = .connecting
        if band.state == .connected {
            discoverServices(on: band)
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
        endAccessorySession()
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
            for band in central.retrieveConnectedPeripherals(withServices: [heartRate, Fit3AccessorySession.service]) {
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
        discoverServices(on: peripheral)
    }

    private func discoverServices(on band: CBPeripheral) {
        band.discoverServices([heartRate, Fit3AccessorySession.service])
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
        guard selected === peripheral, phase == .connecting else { return }
        let services = peripheral.services ?? []
        let live = services.first { $0.uuid == heartRate }
        let stored = services.first { $0.uuid == Fit3AccessorySession.service }
        guard error == nil, live != nil || stored != nil else {
            fail("The band didn’t expose its health services.")
            return
        }
        deadline?.cancel()
        deadline = nil
        preferredID = peripheral.identifier
        connectedID = peripheral.identifier
        phase = .listening
        if let live { peripheral.discoverCharacteristics([measurement], for: live) }
        if let stored {
            let bandID = peripheral.identifier
            let session = Fit3AccessorySession(peripheral: peripheral) { [weak self] status in
                self?.syncStatus = status
            } store: { [weak self] incoming in
                guard let self else { throw CancellationError() }
                guard !handoff.isActive else { return false }
                let records = incoming.filter(handoff.allows)
                guard !records.isEmpty else { return false }
                let now = Date.now
                let previousSteps = history.steps(on: now)
                var updated = history
                let hasRecentReadings = updated.merge(records, now: now)
                let syncsSleep = AppConfig.importsWearableSleep && records.contains { record in
                    switch record {
                    case .sleep, .sleepStage: true
                    default: false
                    }
                }
                let sleep = syncsSleep ? updated.sleepHoursByWakeDay(asOf: now) : [:]
                try updated.save(for: bandID)
                try DayCoordinator.shared.archiveWearableReadings(records, pastSleep: sleep, now: now)
                history = updated
                if DailyStepSource.selected == .wearable, updated.steps(on: now) != previousSteps {
                    Task { await DayCoordinator.shared.refreshDailySummary() }
                }
                if syncsSleep {
                    Task { await DayCoordinator.shared.refreshWearableSleep() }
                }
                if records.contains(where: {
                    if case .workout = $0 { return true }
                    return false
                }) {
                    importWorkouts()
                }
                return hasRecentReadings
            } retainUndecoded: { payload in
                try Fit3History.retainUndecoded(payload, for: bandID)
            }
            accessory = session
            canSyncHistory = true
            lastHistoryRequest = .now
            session.discoverChannels(in: stored)
        } else {
            syncStatus = .unavailable("This connection doesn’t expose stored readings.")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard selected === peripheral, phase == .listening else { return }
        if service.uuid == Fit3AccessorySession.service {
            accessory?.discoveredChannels(in: service, error: error)
            return
        }
        guard service.uuid == heartRate, error == nil,
              let characteristic = service.characteristics?.first(where: { $0.uuid == measurement }),
              characteristic.properties.contains(.notify) else { return }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, phase == .listening else { return }
        accessory?.notificationState(characteristic, error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral, phase == .listening else { return }
        guard characteristic.uuid == measurement else {
            accessory?.receive(characteristic, error: error)
            return
        }
        guard error == nil, let data = characteristic.value,
              let bpm = Fit3HeartRatePacket.beatsPerMinute(from: data) else {
            reading = nil
            return
        }
        let now = Date.now
        reading = Reading(bpm: bpm, receivedAt: now)
        archiveLiveHeartRate(bpm, at: now)
    }

    private func archiveLiveHeartRate(_ bpm: Int, at now: Date) {
        guard let hour = Calendar.current.dateInterval(of: .hour, for: now) else { return }
        let slot = now.timeIntervalSince(hour.start) < 1800 ? hour.start : hour.start.addingTimeInterval(1800)
        guard slot != lastArchivedHeartRateSlot else { return }
        lastArchivedHeartRateSlot = slot
        do {
            try DayCoordinator.shared.archiveWearableReadings([.heartRate(time: now, bpm: bpm)], now: now)
        } catch {
            AppLogger.report(error, operation: "Archive live Fit3 heart rate", logger: AppLogger.persistence)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard selected === peripheral else { return }
        accessory?.didWrite(characteristic, error: error)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard selected === peripheral else { return }
        accessory?.drainWrites()
    }

    func syncHistory() {
        requestHistory()
        applyCachedHistory()
    }

    func refreshHistoryIfNeeded() {
        if let lastHistoryRequest,
           (0..<Self.historyRefreshInterval).contains(Date.now.timeIntervalSince(lastHistoryRequest)) { return }
        requestHistory()
    }

    private func requestHistory() {
        guard !handoff.isActive, let accessory, syncStatus != .syncing else { return }
        lastHistoryRequest = .now
        accessory.sync()
    }

    private func importWorkouts() {
        guard AppConfig.importsWearableWorkouts else { return }
        let workouts = history.workouts
        guard !workouts.isEmpty else { return }
        Task { await DayCoordinator.shared.importWearableWorkouts(workouts) }
    }

    private func applyCachedHistory() {
        guard !handoff.isActive else { return }
        let now = Date.now
        let sleep = AppConfig.importsWearableSleep ? history.sleepHoursByWakeDay(asOf: now) : [:]
        do {
            try DayCoordinator.shared.archiveWearableReadings(history.records, pastSleep: sleep, now: now)
        } catch {
            AppLogger.report(error, operation: "Archive cached Fit3 history", logger: AppLogger.persistence)
        }
        importWorkouts()
    }

    func eraseHistory() throws {
        stop()
        lastArchivedHeartRateSlot = nil
        try Fit3History.erase()
        AppConfig.sharedDefaults.removeObject(forKey: AppConfig.DefaultsKey.wearableHandoff)
        handoff = Fit3Handoff()
        history = Fit3History()
        historyBand = nil
    }

    private func loadHistory(for band: UUID?) {
        guard band != historyBand else { return }
        historyBand = band
        history = Fit3History()
        guard let band else { return }
        do {
            history = try Fit3History.load(for: band)
            applyCachedHistory()
        } catch {
            AppLogger.report(error, operation: "Load Fit3 history", logger: AppLogger.persistence)
        }
    }

    private func endAccessorySession() {
        accessory?.stop()
        accessory = nil
        lastHistoryRequest = nil
        canSyncHistory = false
        syncStatus = .idle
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
        endAccessorySession()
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
