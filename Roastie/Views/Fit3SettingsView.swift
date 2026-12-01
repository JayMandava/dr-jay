import SwiftUI

struct Fit3SettingsView: View {
    let monitor: Fit3BluetoothMonitor
    @AppStorage(AppConfig.DefaultsKey.wearableEnabled, store: AppConfig.sharedDefaults) private var enabled = false
    @AppStorage(AppConfig.DefaultsKey.wearableBand, store: AppConfig.sharedDefaults) private var rememberedBand = ""
    @AppStorage(AppConfig.DefaultsKey.wearableWaterImport, store: AppConfig.sharedDefaults) private var importWater = false
    @AppStorage(AppConfig.DefaultsKey.dailyStepSource, store: AppConfig.sharedDefaults) private var stepSource = DailyStepSource.appleHealth

    var body: some View {
        Form {
            Section {
                Toggle("Connect Galaxy Fit3", isOn: $enabled)
                    .accessibilityIdentifier("fit3.connect.toggle")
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
            if enabled {
                Section("Connection") {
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
                Section {
                    Toggle("Count band water in Dr Jay", isOn: $importWater)
                } footer: {
                    Text("Two glasses logged on the band count as one bottle in today’s Dr Jay log.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(DrJayTheme.canvas)
        .navigationTitle("Galaxy Fit3")
        .navigationBarTitleDisplayMode(.inline)
        .tint(DrJayTheme.primary)
        .onChange(of: importWater) { _, enabled in
            if enabled {
                monitor.importWater()
                monitor.syncHistory()
            }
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
