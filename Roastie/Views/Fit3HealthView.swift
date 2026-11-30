import SwiftUI

struct Fit3HealthView: View {
    @State private var reader = Fit3HealthReader()
    @State private var snapshot = Fit3HealthSnapshot()
    @State private var isLoading = false
    @State private var didLoad = false
    @State private var accessError = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section("Direct Bluetooth") {
                NavigationLink("Live heart rate from band") {
                    Fit3BluetoothView()
                }
            }
            Section {
                if !reader.isAvailable {
                    Text("Apple Health is unavailable on this device.")
                } else {
                    Button("Allow Apple Health access") {
                        Task { await load(requestAccess: true) }
                    }
                    Button("Refresh data") {
                        Task { await load() }
                    }
                    if accessError {
                        Text("Couldn’t request Health access. Try again or review Dr Jay’s access in Apple Health.")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Fit3 Bridge connects to your band and writes to Apple Health. Dr Jay only reads those records. To bring in new data, sync the band in Fit3 Bridge first.")
            }
            .disabled(isLoading)

            if reader.isAvailable, scenePhase == .active {
                Section {
                    if isLoading {
                        ProgressView("Reading Apple Health")
                    } else if snapshot.hasData {
                        LabeledContent("Steps today", value: snapshot.steps?.formatted() ?? "—")
                        LabeledContent("Sleep last night", value: snapshot.sleepHours.map {
                            "\($0.formatted(.number.precision(.fractionLength(1)))) h"
                        } ?? "—")
                        readingRow("Latest heart rate today", reading: snapshot.heartRate) { value in
                            "\(value.formatted(.number.precision(.fractionLength(0)))) bpm"
                        }
                        readingRow("Latest blood oxygen today", reading: snapshot.bloodOxygen) { value in
                            value.formatted(.percent.precision(.fractionLength(0)))
                        }
                        LabeledContent("Workouts today", value: snapshot.workouts?.formatted() ?? "—")
                    } else if didLoad {
                        Text("No readable Fit3 records yet. Check Health access for both apps, then sync in Fit3 Bridge and refresh.")
                            .foregroundStyle(.secondary)
                    }

                    if !isLoading, snapshot.incomplete {
                        Text("Apple Health couldn’t load some metrics. Refresh to try again.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("From Fit3 Bridge")
                } footer: {
                    Text("This view shows Fit3 Bridge records only, not iPhone or Apple Watch totals. Missing readings are left blank.")
                }
            }
        }
        .navigationTitle("Galaxy Fit3")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
        .refreshable { await load() }
    }

    private func readingRow(
        _ title: String, reading: Fit3HealthSnapshot.Reading?, format: (Double) -> String
    ) -> some View {
        LabeledContent {
            if let reading {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(format(reading.value))
                    Text(reading.date, style: .time)
                        .font(.caption)
                }
            } else {
                Text("—")
            }
        } label: {
            Text(title)
        }
    }

    private func load(requestAccess: Bool = false) async {
        guard reader.isAvailable, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        if requestAccess {
            accessError = false
            do {
                try await reader.requestAccess()
            } catch {
                accessError = true
            }
        }
        let latest = await reader.snapshot()
        guard !Task.isCancelled else { return }
        snapshot = latest
        didLoad = true
    }
}
