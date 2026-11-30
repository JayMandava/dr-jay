import SwiftUI

struct Fit3TodayCards: View {
    @State private var monitor = Fit3BluetoothMonitor()
    @State private var showControls = false
    @State private var enabled = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Button {
            Haptics.tap()
            showControls = true
        } label: {
            HStack(spacing: 14) {
                cardIcon("applewatch.radiowaves.left.and.right", tint: DrJayTheme.primary)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Connect to Fit").font(.headline)
                    Text(connectionStatus)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .clinicalCard()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("fit3.connect.card")
        .sheet(isPresented: $showControls) {
            NavigationStack {
                Form {
                    Section {
                        Toggle("Connect to Fit", isOn: Binding(
                            get: { enabled },
                            set: setEnabled
                        ))
                        .accessibilityIdentifier("fit3.connect.toggle")

                        if enabled {
                            Fit3BluetoothControls(monitor: monitor, showConnectionControls: false)
                        }
                    } footer: {
                        Text("Connect over Bluetooth for live heart rate. Turning this off disconnects Dr Jay. No Apple Health permissions are needed for the live connection.")
                    }
                }
                .navigationTitle("Connect to Fit")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showControls = false }
                    }
                }
            }
            .tint(DrJayTheme.primary)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { setEnabled(false) }
        }

        if enabled {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let live = monitor.reading.flatMap {
                    context.date.timeIntervalSince($0.receivedAt) < 10 ? $0 : nil
                }
                metricCard(
                    "Fit · Heart rate",
                    value: live.map { "\($0.bpm.formatted()) bpm" } ?? "—",
                    detail: live != nil ? "Live · Galaxy Fit3" : "Open Heart Rate on the band for a reading.",
                    icon: "heart.fill",
                    tint: DrJayTheme.roast
                )
            }
            metricCard("Fit · Steps", value: "—", detail: "Direct sync not available yet", icon: "figure.walk", tint: DrJayTheme.primary)
            metricCard("Fit · Sleep", value: "—", detail: "Direct sync not available yet", icon: "moon.zzz.fill", tint: DrJayTheme.sleep)
            metricCard("Fit · Blood oxygen", value: "—", detail: "Direct sync not available yet", icon: "lungs.fill", tint: DrJayTheme.water)
            metricCard("Fit · Workouts", value: "—", detail: "Direct sync not available yet", icon: "figure.run", tint: DrJayTheme.primary)
        }
    }

    private var connectionStatus: String {
        guard enabled else { return "Off" }
        switch monitor.phase {
        case .idle: return "Ready to scan"
        case .scanning, .preparing: return "Looking for your band…"
        case .ready: return monitor.candidates.isEmpty ? "No band found" : "Choose your band"
        case .connecting: return "Connecting…"
        case .listening: return "Connected directly"
        case .unavailable: return "Connection needs attention"
        }
    }

    private func setEnabled(_ newValue: Bool) {
        guard enabled != newValue else { return }
        enabled = newValue
        if newValue { monitor.scan() } else { monitor.stop() }
    }

    private func metricCard(_ title: String, value: String, detail: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 14) {
            cardIcon(icon, tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(value).font(.title2.bold().monospacedDigit())
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
        .accessibilityElement(children: .combine)
    }

    private func cardIcon(_ icon: String, tint: Color) -> some View {
        Image(systemName: icon)
            .font(.title2.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: 42, height: 42)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }
}
