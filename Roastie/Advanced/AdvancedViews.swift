import SwiftUI
import UserNotifications

struct ImprovementChecklistCard: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var checklist = ImprovementChecklist.shared
    @State private var now = Date.now

    var body: some View {
        let start = ImprovementChecklist.start(for: now)
        let key = start.dayKey
        let remaining = checklist.refreshUsage.remaining(on: now.dayKey)
        let isGenerating = checklist.generating.contains(key)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Improvement Checklist", systemImage: "checklist")
                    .font(.headline)
                Spacer()
                Button {
                    let requestedAt = Date.now
                    now = requestedAt
                    checklist.requestRefresh(now: requestedAt)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(isGenerating || remaining == 0)
            }
            if let end = Calendar.current.date(byAdding: .day, value: 1, to: start) {
                Text("Until \(end.formatted(.dateTime.weekday(.wide).hour().minute()))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let window = checklist.windows[key], window.isGenerated {
                ForEach(window.items) { item in
                    let checked = window.checked.contains(item.id)
                    ActionFeedbackRow(item: item.feedback(in: key), evidence: item.evidence, checked: checked,
                                      doneWhen: item.doneWhen) {
                        checklist.toggle(item, in: key)
                    }
                }
                ChecklistBonusFooter(earned: window.bonusEarned)
                if isGenerating { ProgressView("Refreshing…").font(.caption) }
            } else {
                if isGenerating { ProgressView("Preparing your checklist…").font(.caption) }
            }
            if let failure = checklist.failures[key], !isGenerating {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            }
            Text(remaining == 0 ? "Refreshes reset at midnight." : "\(remaining) of 2 refreshes left today.")
                .font(.caption)
                .foregroundStyle(.secondary)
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
                let calendar = Calendar.current
                let noon = calendar.date(byAdding: .day, value: 1, to: ImprovementChecklist.start(for: now))
                let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
                let next = [noon, midnight].compactMap { $0 }.min() ?? now.addingTimeInterval(60)
                let delay = max(1, next.timeIntervalSinceNow)
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
        }
    }
}

struct ActionFeedbackRow: View {
    let item: ActionFeedback.Item
    let evidence: String?
    let checked: Bool
    var canToggle = true
    var doneWhen: String? = nil
    let onToggle: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var learning = ActionLearningStore.shared

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 4))
        layout {
            Button(action: onToggle) {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.action)
                        if let evidence {
                            Text(evidence).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(checked ? DrJayTheme.primary : Color.secondary)
                        .accessibilityHidden(true)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canToggle)
            .accessibilityAddTraits(checked ? .isSelected : [])
            .accessibilityHint(doneWhen ?? "")
            HStack(spacing: 0) {
                ratingButton(.liked, symbol: "hand.thumbsup", label: "Like")
                ratingButton(.disliked, symbol: "hand.thumbsdown", label: "Dislike")
            }
        }
        .onScrollVisibilityChange(threshold: 0.5) { visible in
            if visible { learning.observe(item) }
        }
        .id(item.id)
    }

    private func ratingButton(_ rating: ActionFeedback.Rating, symbol: String, label: String) -> some View {
        let selected = learning.rating(for: item) == rating
        return Button {
            learning.rate(item, as: rating)
        } label: {
            Image(systemName: selected ? symbol + ".fill" : symbol)
                .font(.caption)
                .foregroundStyle(selected ? DrJayTheme.primary : Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(item.action)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ActionFollowThroughCard: View {
    @State private var learning = ActionLearningStore.shared

    var body: some View {
        let evidence = learning.profile().evidence
        if !evidence.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Follow-through", systemImage: "checklist")
                    .font(.headline)
                Text("Last 90 days").font(.caption).foregroundStyle(.secondary)
                ForEach(evidence, id: \.self) { observation in
                    Text(observation)
                        .font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .clinicalCard()
        }
    }
}

struct ChecklistBonusFooter: View {
    let earned: Bool

    var message: String {
        earned ? "+1 bonus point earned" : "Complete any item for +1 bonus point."
    }

    var body: some View {
        Text(message)
            .font(.caption.weight(.semibold))
            .foregroundStyle(DrJayTheme.primary)
    }
}

private struct WearableChangeRow: View {
    let change: AdvancedAnalysis.Change

    @AppStorage(AdvancedPreferences.wearablePlaceNotes, store: AppConfig.sharedDefaults)
    private var savedPlaces = Data()
    @State private var draft = ""
    @State private var editingPlace = false

    private var places: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: savedPlaces)) ?? [:]
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(change.readings.enumerated()), id: \.offset) { _, comparison in
                    JustifiedParagraph(change.detail(for: comparison), size: 12, relativeTo: .caption)
                }
                Button(places[change.id] == nil ? "Add Place Note" : "Edit Place Note") {
                    draft = places[change.id] ?? ""
                    editingPlace = true
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.top, 4)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                JustifiedParagraph(change.description, size: 15, relativeTo: .subheadline, color: .label)
                if let place = places[change.id] {
                    Label(place, systemImage: "mappin")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .alert("Place Note", isPresented: $editingPlace) {
            TextField("e.g. Home, office, or gym", text: $draft)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let note = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
                var updated = places
                updated[change.id] = note.isEmpty ? nil : note
                if let data = try? JSONEncoder().encode(updated) { savedPlaces = data }
            }
        } message: {
            Text("Add where you were for these readings. The note stays on this device.")
        }
    }
}

struct AdvancedPatternCard: View {
    let logs: [DailyLog]
    let settings: AppSettings
    var useModelRanking = true
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AdvancedPreferences.insightsModel, store: AppConfig.sharedDefaults) private var model = ""
    @AppStorage(AppConfig.DefaultsKey.dailyStepSource, store: AppConfig.sharedDefaults) private var stepSource = DailyStepSource.appleHealth
    @State private var analysis: AdvancedAnalysis?
    @State private var ranked: [AdvancedAnalysis.Association] = []
    @State private var stepRevision = 0

    private struct DayInput: Equatable {
        let date: Date
        let sleep: Double?
        let water: Int
        let waterGoal: Int
        let waterCheckIn: Bool
        let exercise: [ExerciseEntry]?
        let food: [FoodEntry]?
        let wearable: WearableDaySummary?
    }

    private struct Input: Equatable {
        let days: [DayInput]
        let model: String
        let stepSource: DailyStepSource
        let stepRevision: Int
        let stepGoal: Int
        let movementGoal: Int
        let profile: DailyScoreProfile
        let scenePhase: ScenePhase
    }

    private var input: Input {
        let days = logs.map { log in
            DayInput(date: log.date, sleep: log.sleepHours, water: log.waterBottlesLogged, waterGoal: log.waterGoalBottles,
                     waterCheckIn: log.checkIns.contains { $0.kind == .water }, exercise: log.exerciseEntries,
                     food: log.foodEntries, wearable: log.wearableSummary)
        }
        return Input(days: days, model: model, stepSource: stepSource, stepRevision: stepRevision,
                     stepGoal: settings.stepGoal, movementGoal: settings.movementGoalMinutes, profile: settings.dailyScoreProfile,
                     scenePhase: scenePhase)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Patterns", systemImage: "waveform.path")
                .font(.headline)
            if let analysis {
                if analysis.associations.isEmpty && analysis.changes.isEmpty {
                    let goalDays = analysis.days.filter { !$0.goals.isEmpty }.count
                    let wearableDays = analysis.days.filter { $0.wearable != nil }.count
                    Text("\(goalDays) days with goal logs · \(wearableDays) days with band readings")
                        .font(.caption)
                    JustifiedParagraph("There isn’t enough comparable data to show a pattern yet.",
                                       size: 15, relativeTo: .subheadline)
                }
                ForEach(analysis.changes.prefix(3)) { change in
                    WearableChangeRow(change: change)
                }
                ForEach(ranked.prefix(3)) { association in
                    Divider()
                    Text(association.goal.title)
                        .font(.subheadline.weight(.semibold))
                    JustifiedParagraph(association.description, size: 15, relativeTo: .subheadline, color: .label)
                }
                if !analysis.associations.isEmpty || !analysis.changes.isEmpty {
                    JustifiedParagraph("These are observations from your logs. Timing, activity, and band measurement can affect readings.",
                                       size: 12, relativeTo: .caption)
                }
            } else {
                ProgressView("Comparing recorded days…")
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .clinicalCard()
        .onReceive(NotificationCenter.default.publisher(for: .healthStepCountDidChange)) { _ in
            if stepSource == .appleHealth { stepRevision += 1 }
        }
        .task(id: input) {
            guard scenePhase == .active else { return }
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

}

@MainActor
enum WearablePatternNotifications {
    static let identifier = "advanced.wearable-pattern"
    static let destination = "activityMap"
    static let pendingOpen = "advanced.pendingActivityMap"
    static let openActivityMap = Notification.Name("openActivityMapRequested")
    private static var sending = false
    private static var lastReview: Date?

    static func review(_ days: [AdvancedAnalysis.Day], now: Date = .now) async {
        let defaults = AppConfig.sharedDefaults
        guard defaults.bool(forKey: AdvancedPreferences.patternNotifications), !sending,
              !Calendar.current.isDateInToday(defaults.object(forKey: AdvancedPreferences.lastPatternNotification) as? Date ?? .distantPast) else { return }
        sending = true
        defer { sending = false }
        let current = await Task.detached(priority: .utility) { AdvancedAnalysis.build(days, now: now).changes }.value
        let candidates = current.filter { Calendar.current.isDate($0.day, inSameDayAs: now) }
        guard !candidates.isEmpty,
              lastReview.map({ now.timeIntervalSince($0) >= 30 * 60 }) ?? true,
              defaults.bool(forKey: AdvancedPreferences.patternNotifications) else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional,
              defaults.bool(forKey: AdvancedPreferences.patternNotifications) else { return }
        guard let provider = AdvancedPreferences.provider(for: AdvancedPreferences.insightsModel) else { return }
        lastReview = now
        let context = candidates.map { "\($0.id): \($0.description)" }.joined(separator: "\n")
        guard let ranking = try? await AdvancedModel.rank(candidates.map(\.id), context: context, provider: provider),
              matchesReview(ranking, candidates: candidates),
              !Task.isCancelled, Calendar.current.isDateInToday(now),
              defaults.bool(forKey: AdvancedPreferences.patternNotifications) else { return }
        let content = UNMutableNotificationContent()
        content.title = "New Activity Map finding"
        content.body = "Today’s wearable pattern is ready to review in Activity Map."
        content.userInfo = [AppConfig.UserInfoKey.destination: destination]
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            defaults.set(now, forKey: AdvancedPreferences.lastPatternNotification)
        } catch {
            AppLogger.report(error, operation: "Send wearable pattern notification", logger: AppLogger.notifications)
        }
    }

    static func matchesReview(_ ranking: [String], candidates: [AdvancedAnalysis.Change]) -> Bool {
        ranking.contains { id in candidates.contains { $0.id == id } }
    }
}
