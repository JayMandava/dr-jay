import SwiftUI

struct Fit3VitalsCard: View {
    let monitor: Fit3BluetoothMonitor
    let enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Vitals")
                .font(.headline)

            if enabled {
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    let now = context.date
                    let live = monitor.phase == .listening
                        ? monitor.reading.flatMap { now.timeIntervalSince($0.receivedAt) < 10 ? $0.bpm : nil }
                        : nil
                    let oxygen = monitor.history.latestBloodOxygen(at: now)?.percent
                    readings(heartRate: live ?? monitor.history.heartRate(on: now), oxygen: oxygen)
                }
            } else {
                readings(heartRate: nil, oxygen: nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()

    }

    private func readings(heartRate: Int?, oxygen: Int?) -> some View {
        HStack(alignment: .top, spacing: 16) {
            reading("Heart rate", icon: "heart.fill", tint: DrJayTheme.roast,
                    value: heartRate.map { "\($0.formatted()) bpm" })
            reading("SpO₂", icon: "lungs.fill", tint: DrJayTheme.water,
                    value: oxygen.map { (Double($0) / 100).formatted(.percent) })
        }
    }

    private func reading(_ title: String, icon: String, tint: Color, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(tint)
            Text(value ?? "—")
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(value == nil ? .secondary : .primary)
                .accessibilityLabel(value ?? "Unavailable")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
