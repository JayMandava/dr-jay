import SwiftUI

struct Fit3SettingsView: View {
    let monitor: Fit3BluetoothMonitor
    @Binding var stepSource: DailyStepSource
    let onSelectAppleHealth: () -> Void
    @AppStorage(AppConfig.DefaultsKey.wearableEnabled, store: AppConfig.sharedDefaults) private var enabled = false
    @AppStorage(AppConfig.DefaultsKey.wearableBand, store: AppConfig.sharedDefaults) private var rememberedBand = ""
    @AppStorage(AppConfig.DefaultsKey.wearableWaterImport, store: AppConfig.sharedDefaults) private var importWater = false
    @AppStorage(AppConfig.DefaultsKey.wearableSleepImport, store: AppConfig.sharedDefaults) private var importSleep = false
    @AppStorage(AppConfig.DefaultsKey.wearableWorkoutImport, store: AppConfig.sharedDefaults) private var importWorkouts = false

    var body: some View {
        Form {
            Section {
                Toggle("Connect Galaxy Fit3", isOn: $enabled)
                    .accessibilityIdentifier("fit3.connect.toggle")
                if enabled {
                    if monitor.handoff.isActive {
                        Label("Handoff is on", systemImage: "pause.circle")
                        Text("Turn off Handoff in Health & Wearables to resume syncing.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        connectionDetails
                    }
                }
            } header: {
                Text("Connection")
            } footer: {
                Text("Dr Jay connects directly to your band and keeps synced readings on this iPhone.")
            }
            Section {
                Picker("Step source", selection: $stepSource) {
                    ForEach(DailyStepSource.allCases, id: \.self) { source in
                        Text(source.label).tag(source)
                    }
                }
            } footer: {
                Text(stepSource == .wearable && !enabled
                     ? "Connect your Galaxy Fit3 to use its steps in the daily score."
                     : "The daily score and report use steps from your selected source.")
            }
            Section {
                Toggle("Sync water from band", isOn: $importWater)
                    .disabled(!enabled)
            } footer: {
                Text("Water you log on your Galaxy Fit3 counts on the day you record it. Two glasses count as one bottle.")
            }
            Section {
                Toggle("Sync sleep from band", isOn: $importSleep)
                    .disabled(!enabled)
            } footer: {
                Text("Galaxy Fit3 sleep, including naps recorded by the band, counts on the day you wake. Entries you log or edit yourself take priority.")
            }
            Section {
                Toggle("Import band workouts", isOn: $importWorkouts)
                    .disabled(!enabled)
            } footer: {
                Text("Add synced workouts to Exercise and count their duration toward Movement. Saved workouts stay in your history if you turn this off.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(DrJayTheme.canvas)
        .navigationTitle("Galaxy Fit3")
        .navigationBarTitleDisplayMode(.inline)
        .tint(DrJayTheme.primary)
        .onChange(of: stepSource) { _, source in
            if source == .appleHealth { onSelectAppleHealth() }
        }
        .onChange(of: importWater) { _, enabled in
            if enabled { monitor.syncHistory() }
        }
        .onChange(of: importWorkouts) { _, enabled in
            if enabled { monitor.syncHistory() }
        }
        .onChange(of: importSleep) { _, enabled in
            if enabled { monitor.syncHistory() }
            Task { await DayCoordinator.shared.refreshToday() }
        }
    }

    @ViewBuilder
    private var connectionDetails: some View {
        switch monitor.phase {
        case .idle:
            Button("Scan for Galaxy Fit3", action: scan)
        case .preparing, .scanning:
            ProgressView("Looking for Galaxy Fit3")
            candidates
        case .ready:
            if monitor.candidates.isEmpty { Text("No Galaxy Fit3 found").foregroundStyle(.secondary) }
            candidates
            Button("Scan again", action: scan)
        case .connecting:
            ProgressView("Connecting")
            Button("Choose another band", action: chooseAnotherBand)
        case .listening:
            Label("Connected", systemImage: "checkmark.circle")
            syncControls
            Button("Choose another band", action: chooseAnotherBand)
        case .unavailable(let reason, _):
            Text(reason).foregroundStyle(.secondary)
            Button("Try again", action: scan)
            if !rememberedBand.isEmpty { Button("Choose another band", action: chooseAnotherBand) }
        }
    }

    private var candidates: some View {
        ForEach(monitor.candidates) { band in
            Button(band.name) { monitor.connect(to: band.id) }
        }
    }

    @ViewBuilder
    private var syncControls: some View {
        switch monitor.syncStatus {
        case .idle, .synced:
            Button("Sync stored readings") { monitor.syncHistory() }
                .disabled(!monitor.canSyncHistory)
        case .syncing:
            ProgressView("Syncing stored readings")
        case .noNewRecords:
            Text("No recent readings were available to import.")
                .foregroundStyle(.secondary)
            Button("Sync again") { monitor.syncHistory() }
        case .unavailable(let reason):
            Text(reason).foregroundStyle(.secondary)
            Button("Reconnect", action: scan)
        }
        if let lastSync = monitor.history.lastSyncedAt {
            LabeledContent("Last sync", value: lastSync.formatted(date: .abbreviated, time: .shortened))
        }
    }

    private func scan() {
        monitor.scan(preferredID: UUID(uuidString: rememberedBand))
    }

    private func chooseAnotherBand() {
        rememberedBand = ""
        scan()
    }
}
