import SwiftUI

struct Fit3BluetoothView: View {
    @State private var monitor = Fit3BluetoothMonitor()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                switch monitor.phase {
                case .idle:
                    Button("Scan for Galaxy Fit3") { monitor.scan() }
                case .preparing:
                    ProgressView("Starting Bluetooth")
                    Button("Cancel") { monitor.stop() }
                case .scanning, .ready:
                    if monitor.phase == .scanning {
                        ProgressView("Looking for Galaxy Fit3")
                    } else if monitor.candidates.isEmpty {
                        Text("No Galaxy Fit3 found. Bring your band nearby and wake its screen.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(monitor.candidates) { band in
                        Button(band.name) { monitor.connect(to: band.id) }
                    }
                    if monitor.phase == .ready {
                        Button("Scan again") { monitor.scan() }
                    } else {
                        Button("Cancel") { monitor.stop() }
                    }
                case .connecting:
                    ProgressView("Connecting to the band")
                    Button("Cancel") { monitor.stop() }
                case .listening:
                    Label("Connected directly", systemImage: "checkmark.circle")
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if let reading = monitor.reading, context.date.timeIntervalSince(reading.receivedAt) < 10 {
                            LabeledContent("Live heart rate", value: "\(reading.bpm) bpm")
                                .monospacedDigit()
                        } else {
                            Text("Waiting for a reading. If your band isn’t measuring, open Heart Rate on the band or start a workout.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button("Disconnect") { monitor.stop() }
                case .unavailable(let reason):
                    Text(reason).foregroundStyle(.secondary)
                    Button("Scan again") { monitor.scan() }
                }
            } footer: {
                Text("Reads live heart rate directly over Bluetooth while this screen is open. No Fit3 Bridge, Apple Health permission, or account needed. Does not import steps, sleep, blood oxygen, or workout history.")
            }
        }
        .navigationTitle("Live from Galaxy Fit3")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { monitor.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { monitor.stop() }
        }
    }
}
