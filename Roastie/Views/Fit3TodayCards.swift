import SwiftUI

struct Fit3TodayCards: View {
    let monitor: Fit3BluetoothMonitor
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let now = context.date
            let history = enabled ? monitor.history : nil
            let live = enabled && monitor.phase == .listening
                ? monitor.reading.flatMap { now.timeIntervalSince($0.receivedAt) < 10 ? $0 : nil }
                : nil

            VStack(spacing: 20) {
                TodayReadingCard(
                    title: "Heart rate", tint: DrJayTheme.roast,
                    value: (live?.bpm ?? history?.heartRate(on: now)).map { "\($0.formatted()) bpm" }
                ) {
                    heartIcon(live: live)
                }
                TodayReadingCard(
                    title: "Blood oxygen", tint: DrJayTheme.water,
                    value: history?.bloodOxygen(on: now).map { (Double($0) / 100).formatted(.percent) }
                ) {
                    TodayReadingIconAnimation { elapsed in
                        let expansion = (1 - cos(2 * .pi * elapsed / 4)) / 2
                        Image(systemName: "lungs.fill")
                            .scaleEffect(1 + 0.13 * expansion)
                    }
                }
                TodayReadingCard(
                    title: "Band sleep", tint: DrJayTheme.sleep,
                    value: history?.sleepHours(at: now).map { "\($0.formatted(.number.precision(.fractionLength(1)))) h" }
                ) {
                    SleepingReadingIcon()
                }
            }
        }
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

struct TodayReadingCard<Icon: View>: View {
    let title: String
    let tint: Color
    let value: String?
    var status: String? = nil
    var detail: String? = nil
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 14) {
            icon()
                .font(.title2.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 42, height: 42)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                if let value {
                    Text(value)
                        .font(.title2.bold().monospacedDigit())
                } else if let status {
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("N/A")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Not available")
                }
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
        .accessibilityElement(children: .combine)
    }
}

struct TodayReadingIconAnimation<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @ViewBuilder let content: (TimeInterval) -> Content

    var body: some View {
        let paused = reduceMotion || !isVisible || scenePhase != .active
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: paused)) { context in
            content(paused ? 0 : context.date.timeIntervalSinceReferenceDate)
        }
        .onScrollVisibilityChange(threshold: 0.15) { isVisible = $0 }
    }
}

struct WalkingReadingIcon: View {
    var body: some View {
        TodayReadingIconAnimation { elapsed in
            let strideDuration = 1.58
            WalkingPose(progress: elapsed.truncatingRemainder(dividingBy: strideDuration) / strideDuration)
        }
    }
}

private struct SleepingReadingIcon: View {
    var body: some View {
        TodayReadingIconAnimation { elapsed in
            if elapsed == 0 {
                Image(systemName: "moon.zzz.fill")
            } else {
                ZStack(alignment: .topLeading) {
                    Image(systemName: "moon.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .position(x: 10, y: 17)

                    ForEach(0..<3) { index in
                        let phase = (elapsed / 3.2 + Double(index) / 3).truncatingRemainder(dividingBy: 1)
                        Text("z")
                            .font(.system(size: 7 + 4 * phase, weight: .bold, design: .rounded))
                            .opacity(sin(.pi * phase))
                            .position(x: 16.5 + 7.5 * phase, y: 18 - 15.5 * phase)
                    }
                }
                .frame(width: 28, height: 28)
            }
        }
    }
}

private struct WalkingPose: View {
    let progress: Double

    var body: some View {
        Canvas { context, _ in
            let rise = 0.55 * pow(sin(2 * .pi * progress), 2)
            let center: CGFloat = 13.3
            let hip = CGPoint(x: center, y: 14.1 - rise)
            let shoulder = CGPoint(x: center, y: 9 - rise)
            let head = CGRect(x: center - 2.75, y: 1.8 - rise, width: 5.5, height: 5.5)
            let otherStep = (progress + 0.5).truncatingRemainder(dividingBy: 1)

            var distant = context
            distant.opacity = 0.58
            distant.stroke(leg(from: hip, step: otherStep), with: .foreground, style: stroke(2.55))
            distant.stroke(arm(from: shoulder, step: otherStep), with: .foreground, style: stroke(2.05))

            context.stroke(Path { path in
                path.move(to: shoulder)
                path.addLine(to: hip)
            }, with: .foreground, style: stroke(3.8))
            context.stroke(leg(from: hip, step: progress), with: .foreground, style: stroke(2.8))
            context.stroke(arm(from: shoulder, step: progress), with: .foreground, style: stroke(2.35))
            context.fill(Path(ellipseIn: head), with: .foreground)
        }
        .frame(width: 28, height: 28)
    }

    private func stroke(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    private func leg(from hip: CGPoint, step: Double) -> Path {
        // Each foot stays planted through most of the stride, then swings forward with a bent knee.
        let stance = 0.65
        let grounded = step < stance
        let swing = grounded ? 0 : (step - stance) / (1 - stance)
        let heelRise = max(0, (step / stance - 0.75) / 0.25)
        let pushOff = grounded ? (1 - cos(.pi * heelRise)) / 2 : (1 + cos(.pi * swing)) / 2
        let lift = 0.9 * pushOff + 1.9 * sin(.pi * swing)
        let stride = grounded ? 1 - 2 * step / stance : -cos(.pi * swing)
        let ankle = CGPoint(x: hip.x + 4.65 * stride, y: 24.5 - lift)

        // Put the knee on the forward side of the hip–ankle line and keep both segments the same length.
        let dx = ankle.x - hip.x
        let dy = ankle.y - hip.y
        let reach = hypot(dx, dy)
        let bend = sqrt(max(0, 5.7 * 5.7 - reach * reach / 4)) / reach
        let knee = CGPoint(x: (hip.x + ankle.x) / 2 + dy * bend,
                           y: (hip.y + ankle.y) / 2 - dx * bend)
        let toe = CGPoint(x: ankle.x + 2.45, y: ankle.y + 0.9 * pushOff)

        return Path { path in
            path.move(to: hip)
            path.addLine(to: knee)
            path.addLine(to: ankle)
            path.addLine(to: toe)
        }
    }

    private func arm(from shoulder: CGPoint, step: Double) -> Path {
        let swing = -cos(2 * .pi * step)
        let elbow = CGPoint(x: shoulder.x + 1.8 * swing - 0.45, y: shoulder.y + 4.1)
        let hand = CGPoint(x: elbow.x + 0.8 + 1.05 * swing, y: elbow.y + 3)
        return Path { path in
            path.move(to: shoulder)
            path.addLine(to: elbow)
            path.addLine(to: hand)
        }
    }
}
