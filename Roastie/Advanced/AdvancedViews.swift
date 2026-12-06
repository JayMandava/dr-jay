import SwiftUI
import UserNotifications

struct ImprovementChecklistCard: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var checklist = ImprovementChecklist.shared
    @State private var now = Date.now

    var body: some View {
        let start = ImprovementChecklist.start(for: now)
        let key = start.dayKey
        VStack(alignment: .leading, spacing: 12) {
            Label("Improvement Checklist", systemImage: "checklist")
                .font(.headline)
            if let end = Calendar.current.date(byAdding: .day, value: 1, to: start) {
                Text("Until \(end.formatted(.dateTime.weekday(.wide).hour().minute()))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let window = checklist.windows[key] {
                ForEach(window.items) { item in
                    let checked = window.checked.contains(item.id)
                    Button {
                        checklist.toggle(item, in: key)
                    } label: {
                        Label(item.action, systemImage: checked ? "checkmark.circle.fill" : "circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                }
                Text(window.checked.isEmpty ? "Complete any item for +1 bonus point." : "+1 bonus point earned")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DrJayTheme.primary)
            } else {
                ProgressView("Preparing your checklist…")
                    .font(.caption)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                now = .now
                await DayCoordinator.shared.prepareImprovementChecklist(now: now)
                let next = Calendar.current.date(byAdding: .day, value: 1, to: ImprovementChecklist.start(for: now))
                let delay = max(1, next?.timeIntervalSinceNow ?? 60)
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
        }
    }
}

struct AdvancedPatternCard: View {
    let logs: [DailyLog]
    let settings: AppSettings
    var useModelRanking = true
    @AppStorage(AdvancedPreferences.insightsModel, store: AppConfig.sharedDefaults) private var model = ""
    @State private var analysis: AdvancedAnalysis?
    @State private var ranked: [AdvancedAnalysis.Association] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Goals & Wearable Patterns", systemImage: "waveform.path")
                .font(.headline)
            if let analysis {
                if analysis.associations.isEmpty && analysis.changes.isEmpty {
                    Text("More days with both goal logs and wearable readings will help reveal patterns.")
                        .foregroundStyle(.secondary)
                }
                ForEach(analysis.changes.prefix(3)) { change in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(change.day, format: .dateTime.month(.abbreviated).day())
                            .font(.caption.weight(.semibold))
                        Text(change.description + " Check the recorded readings and look for the pattern again over time.")
                    }
                }
                ForEach(ranked.prefix(3)) { association in
                    Divider()
                    Text(association.goal.title)
                        .font(.subheadline.weight(.semibold))
                    Text(association.description)
                    Text(action(for: association.goal))
                        .foregroundStyle(.secondary)
                }
                if !analysis.associations.isEmpty || !analysis.changes.isEmpty {
                    Text("These are observations from your logs. Timing, activity, and band measurement can affect readings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Comparing recorded days…")
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
        .task(id: model) {
            let result = await ActivityMapSession.analysis(logs: logs, settings: settings)
            guard !Task.isCancelled else { return }
            analysis = result
            let goals: Set<ActivityMapGoal> = switch settings.dailyScoreProfile {
            case .balanced: []
            case .foodFocus: [.food]
            case .sleepFocus: [.sleep]
            case .movementFocus: [.steps, .exercise]
            }
            let candidates = result.associations.filter { goals.contains($0.goal) }
                + result.associations.filter { !goals.contains($0.goal) }
            ranked = candidates
            guard useModelRanking, candidates.count > 1,
                  let provider = AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel) else { return }
            let shortlist = Array(candidates.prefix(6))
            let context = (["Profile: \(settings.dailyScoreProfile.label)"] + shortlist.map { "\($0.id): \($0.description)" })
                .joined(separator: "\n")
            if let order = try? await AdvancedModel.rank(shortlist.map(\.id), context: context, provider: provider),
               !Task.isCancelled {
                var remaining = candidates
                let preferred = order.compactMap { id -> AdvancedAnalysis.Association? in
                    guard let index = remaining.firstIndex(where: { $0.id == id }) else { return nil }
                    return remaining.remove(at: index)
                }
                ranked = preferred + remaining
            }
        }
    }

    private func action(for goal: ActivityMapGoal) -> String {
        switch goal {
        case .sleep: "Try a consistent wind-down time and keep logging sleep."
        case .water: "Keep your bottle visible and log what you drink."
        case .food: "Plan one meal ahead and keep logging meals consistently."
        case .steps: "Pick a short route you can comfortably repeat and keep tracking steps."
        case .exercise: "Plan a movement break you already enjoy and log it when you do it."
        }
    }
}

@MainActor
enum WearablePatternNotifications {
    static let identifier = "advanced.wearable-pattern"
    static let destination = "activityMap"
    static let pendingOpen = "advanced.pendingActivityMap"
    static let openActivityMap = Notification.Name("openActivityMapRequested")
    private static var sending = false

    static func review(_ days: [AdvancedAnalysis.Day], now: Date = .now) async {
        let defaults = AppConfig.sharedDefaults
        guard defaults.bool(forKey: AdvancedPreferences.patternNotifications), !sending,
              !Calendar.current.isDateInToday(defaults.object(forKey: AdvancedPreferences.lastPatternNotification) as? Date ?? .distantPast) else { return }
        sending = true
        defer { sending = false }
        let current = await Task.detached(priority: .utility) { AdvancedAnalysis.build(days, now: now).changes }.value
        guard current.contains(where: { Calendar.current.isDate($0.day, inSameDayAs: now) }),
              defaults.bool(forKey: AdvancedPreferences.patternNotifications) else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional,
              defaults.bool(forKey: AdvancedPreferences.patternNotifications) else { return }
        let content = UNMutableNotificationContent()
        content.title = "New Activity Map observation"
        content.body = "Some wearable readings differ from your recent pattern. Open Activity Map to review the context."
        content.userInfo = [AppConfig.UserInfoKey.destination: destination]
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            defaults.set(now, forKey: AdvancedPreferences.lastPatternNotification)
        } catch {
            AppLogger.report(error, operation: "Send wearable pattern notification", logger: AppLogger.notifications)
        }
    }
}
