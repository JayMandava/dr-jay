import SwiftUI

struct RingView: View {
    enum Center {
        case icon(String)
        case text(String)
    }

    var progress: Double
    var color: Color
    var center: Center
    var title: String
    var subtitle: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fill = min(1, max(0, progress))
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(color.opacity(0.15), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: fill)
                    .stroke(color, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: fill)
                switch center {
                case .icon(let name):
                    Image(systemName: name)
                        .font(.title3)
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                case .text(let value):
                    Text(value)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.horizontal, 10)
                }
            }
            .frame(width: 84, height: 84)

            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct CounterTileView: View {
    var value: String
    var color: Color
    var icon: String
    var title: String
    var subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(width: 20)
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(minHeight: 34, alignment: .leading)

            Text(value)
                .font(.system(.largeTitle, design: .default, weight: .medium))
                .monospacedDigit()
                .contentTransition(.numericText())
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .clinicalCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value), \(subtitle)")
    }
}

#Preview {
    HStack {
        RingView(progress: 0.75, color: DrJayTheme.sleep, center: .icon("moon.zzz.fill"), title: "Sleep", subtitle: "6.2h / 6h")
        RingView(progress: 0.5, color: DrJayTheme.water, center: .text("1,500 mL"), title: "Water", subtitle: "2 / 4 bottles")
    }
    .padding()
}
