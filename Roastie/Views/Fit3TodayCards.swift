import SwiftUI

struct Fit3TodayCards: View {
    let monitor: Fit3BluetoothMonitor
    @ScaledMetric(relativeTo: .body) private var tileWidth = 130.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            card(at: context.date)
        }
    }

    private func card(at now: Date) -> some View {
        let history = monitor.history
        let live = monitor.reading.flatMap { now.timeIntervalSince($0.receivedAt) < 10 ? $0 : nil }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Wearable", systemImage: "applewatch")
                    .font(.headline)
                    .foregroundStyle(DrJayTheme.primary)
                Spacer()
                refreshButton
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 8)], spacing: 8) {
                metric("Heart rate", tint: DrJayTheme.roast,
                       value: (live?.bpm ?? history.heartRate(on: now)).map { "\($0.formatted()) bpm" }) {
                    heartIcon(live: live)
                }
                metric("Synced steps", icon: "figure.walk", tint: DrJayTheme.primary,
                       value: history.steps(on: now).map { $0.formatted() })
                metric("Sleep", icon: "moon.zzz.fill", tint: DrJayTheme.sleep,
                       value: history.sleepHours(at: now).map { "\($0.formatted(.number.precision(.fractionLength(1)))) h" })
                metric("Blood oxygen", icon: "lungs.fill", tint: DrJayTheme.water,
                       value: history.bloodOxygen(on: now).map { (Double($0) / 100).formatted(.percent) })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
    }

    private var refreshButton: some View {
        let syncing = monitor.syncStatus == .syncing
        let canSync = monitor.canSyncHistory
        return Button {
            monitor.syncHistory()
        } label: {
            Group {
                if syncing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(DrJayTheme.primary)
        .disabled(syncing || !canSync)
        .opacity(canSync ? 1 : 0.4)
        .accessibilityLabel(syncing ? "Syncing wearable readings" : "Refresh wearable readings")
    }

    private func metric(_ title: String, icon: String, tint: Color, value: String?) -> some View {
        metric(title, tint: tint, value: value) {
            Image(systemName: icon)
        }
    }

    private func metric<Icon: View>(_ title: String, tint: Color, value: String?,
                                    @ViewBuilder icon: () -> Icon) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label { Text(title) } icon: { icon().accessibilityHidden(true) }
                .font(.caption)
                .foregroundStyle(tint)
            Text(value ?? "—")
                .font(.headline.monospacedDigit())
                .accessibilityLabel(value ?? "No reading")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func heartIcon(live reading: Fit3BluetoothMonitor.Reading?) -> some View {
        if let reading, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(reading.receivedAt))
                let phase = (elapsed * Double(reading.bpm) / 60).truncatingRemainder(dividingBy: 1)
                let pulse = elapsed < 10 ? max(0, 1 - abs(phase - 0.15) / 0.15) : 0
                Image(systemName: "heart.fill")
                    .scaleEffect(1 + 0.25 * pulse)
            }
        } else {
            Image(systemName: "heart.fill")
        }
    }
}
