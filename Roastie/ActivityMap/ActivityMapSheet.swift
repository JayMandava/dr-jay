import SwiftUI
import simd

struct TodayToolCard: View {
    let title: String
    let subtitle: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DrJayTheme.primary)
                    .frame(width: 32, height: 32)
                    .background(DrJayTheme.sunnyLime.opacity(0.36), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 42)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clinicalCard()
        .accessibilityElement(children: .combine)
    }
}

struct ActivityMapSheet: View {
    let logs: [DailyLog]
    let settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var session = ActivityMapSession.shared
    @State private var selection: Date?
    @State private var highlightedGroup: ActivityMapGroup?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    NavigationLink {
                        ActivityMapDeepDiveView(logs: logs, settings: settings)
                    } label: {
                        Label("Advanced Analysis", systemImage: "chart.bar.doc.horizontal")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    if let map = session.saved {
                        mapCard(map)
                        goalInsightsCard(map)
                    }
                    AdvancedPatternCard(logs: logs, settings: settings, useModelRanking: false)
                    if session.isGenerating {
                        ProgressView("Building your map on this device…")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .clinicalCard()
                    }
                    if let status = session.status {
                        Text(status)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .clinicalCard()
                    }
                    if session.saved != nil || session.status != nil {
                        regenerateButton
                    }
                }
                .padding()
            }
            .background(DrJayTheme.canvas.ignoresSafeArea())
            .navigationTitle("Activity Map")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { session.open(logs: logs, settings: settings) }
        .onChange(of: session.saved?.generatedAt, initial: true) {
            selection = session.saved?.points.last?.id
            highlightedGroup = session.saved?.note.focus
        }
        .presentationDetents([.large])
        .tint(DrJayTheme.primary)
    }

    private func mapCard(_ map: ActivityMap) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                let count = map.points.count
                Text(count == 1 ? "1 recorded day" : "\(count.formatted()) recorded days")
                    .font(.headline)
                Text("Each dot is a day. Days with similar goal progress appear closer together.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ActivityMapCanvas(points: map.points, focus: highlightedGroup ?? map.note.focus, selection: $selection)
                .id(map.generatedAt)

            Text("Drag to rotate, pinch to zoom, or tap a day. The colors highlight each day’s biggest gap.")
                .font(.caption)
                .foregroundStyle(.secondary)

            let groups = Dictionary(grouping: map.points, by: \.group)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(ActivityMapGroup.allCases, id: \.self) { group in
                        if let days = groups[group] {
                            Button {
                                highlightedGroup = group
                                selection = days.last?.id
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(group.tint)
                                        .frame(width: 7, height: 7)
                                        .accessibilityHidden(true)
                                    Text("\(group.title) · \(days.count.formatted())")
                                }
                                .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .tint(highlightedGroup == group ? DrJayTheme.primary : .secondary)
                            .accessibilityAddTraits(highlightedGroup == group ? .isSelected : [])
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)

            if let index = map.points.firstIndex(where: { $0.id == selection }) {
                let day = map.points[index].day
                Divider()
                HStack {
                    Button { selection = map.points[index - 1].id } label: { Image(systemName: "chevron.left") }
                        .disabled(index == 0)
                        .accessibilityLabel("Previous recorded day")
                    Spacer()
                    Text(day.date, format: .dateTime.month(.abbreviated).day().year())
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button { selection = map.points[index + 1].id } label: { Image(systemName: "chevron.right") }
                        .disabled(index == map.points.count - 1)
                        .accessibilityLabel("Next recorded day")
                }
                .buttonStyle(.bordered)

                ForEach(ActivityMapGoal.allCases, id: \.self) { goal in
                    LabeledContent(goal.title, value: day.progress[goal]?.formatted(.percent.precision(.fractionLength(0))) ?? "No reading")
                        .font(.caption)
                }
                if let wearable = logs.first(where: { $0.dayKey == day.date.dayKey })?.wearableSummary {
                    ForEach(AdvancedAnalysis.Vital.allCases, id: \.self) { vital in
                        let values = vital.readings(wearable).values
                        if let latest = values.max(by: { $0.time < $1.time }) {
                            LabeledContent {
                                Text("\(latest.value.formatted())\(vital.unit) · \(values.count.formatted()) recorded")
                            } label: {
                                Text("\(vital.label), latest")
                            }
                            .font(.caption)
                        }
                    }
                }
            }
        }
        .padding(16)
        .clinicalCard()
    }

    private func goalInsightsCard(_ map: ActivityMap) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Goal Insights", systemImage: "sparkle.magnifyingglass")
                .font(.headline)
            ForEach(ActivityMap.insights(for: map.points.map(\.day.progress))) { insight in
                VStack(alignment: .leading, spacing: 3) {
                    Text(insight.goal.title).font(.subheadline.weight(.semibold))
                    Text(insight.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("Near goal means 90% or more on a recorded day.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            Text("Map highlight")
                .font(.caption.weight(.semibold))
                .foregroundStyle(map.note.focus.tint)
            Text(map.note.displayText)
                .font(.subheadline)
            Text("Map updated \(map.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
    }

    private var regenerateButton: some View {
        Button { session.generate(logs: logs, settings: settings) } label: {
            Label("Regenerate Map", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.glass)
        .disabled(session.isGenerating)
    }
}

private struct ActivityMapCanvas: View {
    let points: [ActivityMap.Point]
    let focus: ActivityMapGroup
    @Binding var selection: Date?
    @State private var yaw = -0.25
    @State private var pitch = 0.24
    @State private var zoom = 1.0
    @GestureState private var drag = CGSize.zero
    @GestureState private var magnification = 1.0

    var body: some View {
        GeometryReader { geometry in
            let scene = projected(in: geometry.size)
            Canvas { context, _ in
                context.stroke(scene.axes, with: .color(DrJayTheme.outline.opacity(0.28)),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 5]))
                for group in ActivityMapGroup.allCases {
                    let dots = scene.dots.filter { $0.point.group == group }
                    guard !dots.isEmpty else { continue }
                    var halo = Path()
                    var core = Path()
                    for dot in dots {
                        halo.addEllipse(in: dot.circle(radius: dot.radius * 2.1))
                        core.addEllipse(in: dot.circle(radius: dot.radius))
                    }
                    let color = group.tint
                    context.fill(halo, with: .color(color.opacity(group == focus ? 0.18 : 0.08)))
                    context.fill(core, with: .color(color.opacity(group == focus ? 1 : 0.7)))
                }
                if let dot = scene.dots.first(where: { $0.point.id == selection }) {
                    context.stroke(Path(ellipseIn: dot.circle(radius: dot.radius + 5)), with: .color(.primary), lineWidth: 1.5)
                }
            }
            .background {
                LinearGradient(colors: [DrJayTheme.capri.opacity(0.25), DrJayTheme.canvas, DrJayTheme.sunnyLime.opacity(0.2)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(DrJayTheme.canvas)
            }
            .clipShape(.rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(DrJayTheme.outline.opacity(0.24), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 10)
                    .updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        yaw += value.translation.width * 0.012
                        pitch = min(1.5, max(-1.5, pitch + value.translation.height * 0.012))
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($magnification) { value, state, _ in state = value.magnification }
                    .onEnded { value in zoom = min(2.8, max(0.65, zoom * value.magnification)) }
            )
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                let closest = scene.dots.min { $0.distance(to: value.location) < $1.distance(to: value.location) }
                if let closest, closest.distance(to: value.location) < 26 { selection = closest.point.id }
            })
            .accessibilityHidden(true)
        }
        .frame(height: 290)
    }

    private func projected(in size: CGSize) -> (axes: Path, dots: [Dot]) {
        let angle = yaw + drag.width * 0.012
        let tilt = min(1.5, max(-1.5, pitch + drag.height * 0.012))
        let sy = sin(angle), cy = cos(angle), sx = sin(tilt), cx = cos(tilt)
        let scale = min(size.width, size.height) * 0.38 * min(2.8, max(0.65, zoom * magnification))
        func project(_ position: SIMD3<Double>) -> (center: CGPoint, perspective: Double) {
            let rx = cy * position.x + sy * position.z
            let z = -sy * position.x + cy * position.z
            let ry = cx * position.y - sx * z
            let rz = sx * position.y + cx * z
            let perspective = 3.5 / (3.5 - rz)
            return (CGPoint(x: size.width / 2 + rx * scale * perspective,
                            y: size.height / 2 - ry * scale * perspective), perspective)
        }
        var axes = Path()
        for endpoint in [SIMD3(1.08, 0, 0), SIMD3(0, 1.08, 0), SIMD3(0, 0, 1.08)] {
            axes.move(to: project(-endpoint).center)
            axes.addLine(to: project(endpoint).center)
        }
        let dots = points.enumerated().map { index, point in
            let (center, perspective) = project(point.position)
            // Small stable offsets keep days with identical scores distinguishable.
            let offset = Double(index) * 2.399963
            return Dot(point: point, center: CGPoint(
                x: center.x + cos(offset) * 3,
                y: center.y + sin(offset) * 3
            ), radius: (points.count > 150 ? 2.8 : 4.2) * perspective)
        }
        return (axes, dots)
    }

    private struct Dot {
        let point: ActivityMap.Point
        let center: CGPoint
        let radius: CGFloat

        func circle(radius: CGFloat) -> CGRect {
            CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }

        func distance(to other: CGPoint) -> CGFloat {
            hypot(center.x - other.x, center.y - other.y)
        }
    }
}

private extension ActivityMapGroup {
    var tint: Color {
        switch self {
        case .onTrack: DrJayTheme.primary
        case .sleep: DrJayTheme.sleep
        case .water: DrJayTheme.water
        case .food: DrJayTheme.roast
        case .steps: DrJayTheme.muted
        case .exercise: DrJayTheme.ugly
        }
    }
}
