import SwiftUI

struct Fit3TodayCards: View {
    @State private var monitor = Fit3BluetoothMonitor()
    @State private var showControls = false
    @AppStorage(AppConfig.DefaultsKey.wearableEnabled, store: AppConfig.sharedDefaults) private var enabled = false
    @AppStorage(AppConfig.DefaultsKey.wearableBand, store: AppConfig.sharedDefaults) private var rememberedBand = ""
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                Haptics.tap()
                showControls = true
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "applewatch.radiowaves.left.and.right")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(DrJayTheme.primary)
                        .frame(width: 42, height: 42)
                        .background(DrJayTheme.capri.opacity(0.34), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    Text("Wearable").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("fit3.connect.card")
            .accessibilityValue(Text(enabled ? "On" : "Off"))

            if enabled {
                Divider()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let live = monitor.reading.flatMap {
                        context.date.timeIntervalSince($0.receivedAt) < 10 ? $0 : nil
                    }
                    row("Heart rate", value: live.map { "\($0.bpm.formatted()) bpm" }, icon: "heart.fill", tint: DrJayTheme.roast)
                }
                row("Steps", value: nil, icon: "figure.walk", tint: DrJayTheme.primary)
                row("Sleep", value: nil, icon: "moon.zzz.fill", tint: DrJayTheme.sleep)
                row("Blood oxygen", value: nil, icon: "lungs.fill", tint: DrJayTheme.water)
                row("Workouts", value: nil, icon: "figure.run", tint: DrJayTheme.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
        .sheet(isPresented: $showControls) { controlSheet }
        .task { resumeConnection() }
        .task(id: reconnectDelay) {
            guard let delay = reconnectDelay else { return }
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, reconnectDelay != nil else { return }
            retry()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { resumeConnection() }
        }
        .onChange(of: enabled) { _, on in
            if on { resumeConnection() } else { monitor.stop() }
        }
        .onChange(of: monitor.connectedID) { _, id in
            if enabled, let id { rememberedBand = id.uuidString }
        }
    }

    private var controlSheet: some View {
        NavigationStack {
            Form {
                Toggle("Wearable", isOn: $enabled)
                    .accessibilityIdentifier("fit3.connect.toggle")
                if enabled {
                    switch monitor.phase {
                    case .idle:
                        Button("Scan for Galaxy Fit3") { retry() }
                    case .preparing, .scanning:
                        ProgressView("Looking for Galaxy Fit3")
                        candidates
                    case .ready:
                        if monitor.candidates.isEmpty { Text("No band found").foregroundStyle(.secondary) }
                        candidates
                        Button("Scan again") { retry() }
                    case .connecting:
                        ProgressView("Connecting")
                    case .listening:
                        Label("Connected", systemImage: "checkmark.circle")
                    case .unavailable(let reason, _):
                        Text(reason).foregroundStyle(.secondary)
                        Button("Try again") { retry() }
                    }
                }
            }
            .navigationTitle("Wearable")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showControls = false }
                }
            }
        }
        .tint(DrJayTheme.primary)
    }

    private var candidates: some View {
        ForEach(monitor.candidates) { band in
            Button(band.name) { monitor.connect(to: band.id) }
        }
    }

    private var reconnectDelay: Duration? {
        guard enabled, scenePhase == .active, UUID(uuidString: rememberedBand) != nil else { return nil }
        return monitor.phase.reconnectDelay
    }

    private func resumeConnection() {
        guard enabled, scenePhase == .active, monitor.phase.restartsOnForeground else { return }
        retry()
    }

    private func retry() {
        monitor.scan(preferredID: UUID(uuidString: rememberedBand))
    }

    private func row(_ title: String, value: String?, icon: String, tint: Color) -> some View {
        LabeledContent {
            Text(value ?? "—")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .accessibilityLabel(value ?? "No reading")
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(tint)
        }
    }
}
