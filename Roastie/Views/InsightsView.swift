import SwiftData
import SwiftUI

struct InsightsView: View {
    @Query(sort: \DailyLog.date, order: .reverse) private var logs: [DailyLog]
    let intensity: RoastIntensity
    let foodRoastsEnabled: Bool
    let stepGoal: Int
    let movementGoalMinutes: Int
    @AppStorage(AppConfig.DefaultsKey.dailyStepSource, store: AppConfig.sharedDefaults) private var stepSource = DailyStepSource.appleHealth

    @State private var period: InsightsPeriod = .sevenDays
    @State private var commentary: ReportCommentary?
    @State private var isGenerating = false
    @State private var commentaryModels = BrainDumpModelManager.shared
    @State private var stepCounts: [Date: Int]?

    private var report: LongitudinalInsightReport {
        let recent = stepCounts ?? [:]
        let counts = stepSource == .wearable
            ? recent.merging(Fit3History.archivedSteps(in: logs)) { _, archived in archived }
            : recent
        return LongitudinalInsightsCalculator.calculate(logs: logs, period: period, stepsByDay: counts,
                                                 stepGoal: stepGoal, movementGoalMinutes: movementGoalMinutes)
    }

    private var presenceEntries: [PresenceEntry] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let start = calendar.date(byAdding: .day, value: -(period.rawValue - 1), to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? .now
        return logs.flatMap { $0.presenceEntries ?? [] }
            .filter { $0.timestamp >= start && $0.timestamp < end && $0.timestamp <= .now }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Analysis window", selection: $period) {
                    ForEach(InsightsPeriod.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                coverageCard
                commentaryCard

                ForEach(report.metrics) { metric in
                    metricCard(metric)
                }

                ActionFollowThroughCard()
                AdvancedPatternCard(logs: logs, settings: SharedStore.loadSettings())

                exposureCard

                if !presenceEntries.isEmpty {
                    PresenceCard(
                        summary: PresenceSummary(entries: presenceEntries),
                        title: "Presence · \(period.label)"
                    )
                    let count = Set(presenceEntries.map { $0.timestamp.dayKey }).count
                    Text("Logged on \(count.formatted()) \(count == 1 ? "day" : "days"). The summary describes recorded time.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let association = report.association {
                    Label(association, systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .clinicalCard()
                }

            }
            .padding()
        }
        .background(DrJayTheme.canvas.ignoresSafeArea())
        .navigationTitle("Insights")
        .navigationBarTitleDisplayMode(.inline)
        .tint(DrJayTheme.primary)
        .task(id: stepSource) {
            await loadStepHistory()
        }
        .task(id: stepCounts.map { _ in report.factSummary }) {
            guard stepCounts != nil else { return }
            await generateCommentary()
        }
    }

    private var coverageCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Coverage", systemImage: "calendar.badge.clock")
                    .font(.headline)
                Spacer()
                Text(report.coverageText)
                    .font(.subheadline.weight(.semibold))
            }
            ProgressView(value: Double(report.trackedDays), total: Double(period.rawValue))
                .tint(DrJayTheme.primary)
            Text("\(report.completeDays) complete core day\(report.completeDays == 1 ? "" : "s") · trends need at least 7 logged days in both windows")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .clinicalCard()
    }

    private var commentaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Dr Jay’s analysis", systemImage: "brain.head.profile")
                    .font(.headline)
                Spacer()
                if isGenerating {
                    ProgressView()
                }
            }
            if let commentary {
                ReportCommentaryRows(commentary: commentary)
            } else {
                Text("Reading the chart…")
                    .foregroundStyle(.secondary)
            }
            if report.hasMinimumData {
                Button("Regenerate") {
                    Task { await generateCommentary() }
                }
                .font(.caption.weight(.semibold))
                .disabled(isGenerating)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
    }

    private func metricCard(_ metric: InsightMetric) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(metric.title)
                    .font(.headline)
                Spacer()
                Text(metric.value)
                    .font(.title2.bold().monospacedDigit())
            }
            if let score = metric.score {
                ProgressView(value: score, total: 100)
                    .tint(metricColor(metric))
            }
            HStack {
                Text(metric.detail)
                Spacer()
                Label(metric.direction.label, systemImage: metric.direction.symbol)
                    .foregroundStyle(metricColor(metric))
            }
            .font(.caption)
        }
        .padding(16)
        .clinicalCard()
    }

    private var exposureCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                exposureMetric(
                    value: report.exposureDays > 0 ? "\(report.caffeineTotal)" : "—",
                    label: "Caffeine",
                    icon: "cup.and.saucer.fill",
                    color: DrJayTheme.muted
                )
                Divider()
                    .frame(height: 48)
                exposureMetric(
                    value: report.exposureDays > 0 ? "\(report.sugaryItemTotal)" : "—",
                    label: "Sugary items",
                    icon: "birthday.cake.fill",
                    color: DrJayTheme.roast
                )
            }
            Text(report.exposureDays > 0 ? "Confirmed across \(report.exposureDays) logged food days" : "No confirmed exposure baseline")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .clinicalCard()
    }

    private func exposureMetric(value: String, label: String, icon: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Label(value, systemImage: icon)
                .font(.title3.bold())
                .foregroundStyle(color)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func metricColor(_ metric: InsightMetric) -> Color {
        switch metric.direction {
        case .improving: DrJayTheme.primary
        case .slipping: DrJayTheme.roast
        case .steady, .buildingBaseline: DrJayTheme.muted
        }
    }

    private func generateCommentary() async {
        let current = report
        isGenerating = true
        let previousRoast = commentary?.roast
        let generated = await InsightsNarrativeGenerator.generate(
            report: current,
            intensity: intensity,
            foodRoastsEnabled: foodRoastsEnabled,
            provider: commentaryModels.selectedProvider,
            previousRoast: previousRoast
        )
        guard !Task.isCancelled, current == report else { return }
        commentary = generated
        isGenerating = false
    }

    private func loadStepHistory() async {
        let source = stepSource
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let start = calendar.date(byAdding: .day, value: -2 * InsightsPeriod.thirtyDays.rawValue, to: today) ?? today
        let dates = start..<today
        stepCounts = nil
        let counts: [Date: Int]
        do {
            switch source {
            case .appleHealth:
                counts = try await HealthKitManager.shared.dailySteps(in: dates)
            case .wearable:
                let defaults = AppConfig.sharedDefaults
                if defaults.bool(forKey: AppConfig.DefaultsKey.wearableEnabled),
                   let band = defaults.string(forKey: AppConfig.DefaultsKey.wearableBand).flatMap(UUID.init(uuidString:)) {
                    counts = try await Task.detached(priority: .userInitiated) {
                        try Fit3History.loadSaved(for: band).dailySteps(in: dates, calendar: calendar)
                    }.value
                } else {
                    counts = [:]
                }
            }
        } catch {
            AppLogger.report(error, operation: "Read step history for Insights", logger: AppLogger.health)
            counts = [:]
        }
        guard !Task.isCancelled, source == stepSource else { return }
        stepCounts = counts
    }
}
