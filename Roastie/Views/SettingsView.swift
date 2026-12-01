import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct SettingsView: View {
    @Binding var settings: AppSettings
    @Binding var appearance: AppAppearance
    @Binding var theme: AppTheme
    @Binding var stepSource: DailyStepSource
    let fit3Monitor: Fit3BluetoothMonitor
    @Environment(\.dismiss) private var dismiss
    @State private var healthKitError: String?
    @State private var showResetConfirmation = false
    @State private var isResetting = false
    @State private var resetError: String?
    @State private var showImporter = false
    @State private var showShareSheet = false
    @State private var backupError: String?
    @State private var importResultMessage: String?
    @State private var isImporting = false
    @State private var brainDumpModels = BrainDumpModelManager.shared
    @State private var isStepAccessConfigured: Bool?
    @State private var isRequestingStepAccess = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    NavigationLink {
                        ThemePickerView(selection: $theme)
                    } label: {
                        LabeledContent("Theme") {
                            HStack(spacing: 8) {
                                ThemeSwatches(theme: theme, count: 4)
                                    .frame(width: 56, height: 10)
                                Text(theme.label)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("Water") {
                    Stepper("Daily goal: \(settings.waterGoalBottles) bottles", value: $settings.waterGoalBottles, in: 1...12)
                    Stepper("Bottle size: \(settings.bottleSizeMl) ml", value: $settings.bottleSizeMl, in: 250...1500, step: 250)
                }

                Section("Daily history") {
                    NavigationLink("Edit today’s water or sleep") {
                        HistoryView(expandToday: true)
                    }
                }

                Section {
                    Toggle("Surroundings Awareness", isOn: $settings.surroundingsAwarenessEnabled)
                } header: {
                    Text("Surroundings")
                } footer: {
                    SettingsFootnote("Off by default. Check Weather on Today shares your approximate location and IP address with Open-Meteo. No health logs are sent. The same area also picks food examples on your device. Details in Privacy Policy below.")
                }

                Section("Wearable") {
                    NavigationLink {
                        Fit3SettingsView(monitor: fit3Monitor, stepSource: $stepSource, onSelectAppleHealth: requestStepAccess)
                    } label: {
                        Label("Galaxy Fit3", systemImage: "applewatch")
                    }
                }

                Section("Apple Health") {
                    Text("Healthy range is fixed at 6–9 hours.")
                        .foregroundStyle(.secondary)
                    Toggle("Read sleep from Health", isOn: Binding(
                        get: { settings.healthKitEnabled },
                        set: { newValue in
                            if newValue {
                                Task {
                                    do {
                                        try await HealthKitManager.shared.requestAuthorization()
                                        settings.healthKitEnabled = true
                                    } catch {
                                        healthKitError = error.localizedDescription
                                        settings.healthKitEnabled = false
                                    }
                                }
                            } else {
                                settings.healthKitEnabled = false
                            }
                        }
                    ))

                    if let isStepAccessConfigured {
                        if isStepAccessConfigured {
                            LabeledContent("Step data", value: "Connected")
                        } else {
                            Button {
                                requestStepAccess()
                            } label: {
                                HStack {
                                    Text("Step data")
                                    Spacer()
                                    Text("Not Connected")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(isRequestingStepAccess)
                        }
                    }

                    if let healthKitError {
                        Text(healthKitError).font(.caption).foregroundStyle(.red)
                    }
                }
                .task {
                    await refreshStepAccessState()
                }

                Section("Check-in times") {
                    ForEach(CheckInWindow.allCases) { window in
                        Stepper(
                            "\(window.label): \(formattedHour(settings.checkInHours[window] ?? window.defaultHour))",
                            value: Binding(
                                get: { settings.checkInHours[window] ?? window.defaultHour },
                                set: { settings.checkInHours[window] = $0 }
                            ),
                            in: 0...23
                        )
                    }
                }

                Section {
                    Picker("Tone", selection: $settings.roastIntensity) {
                        ForEach(RoastIntensity.allCases) { intensity in
                            Text(intensity.label).tag(intensity)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Roast intensity")
                } footer: {
                    SettingsFootnote("Gentle implies. Playful teases. Spicy lands a short, unsparing punchline.")
                }

                Section {
                    Toggle("Include food in roasts", isOn: $settings.foodRoastsEnabled)
                } header: {
                    Text("Food feedback")
                } footer: {
                    SettingsFootnote("Food classifications are on-device estimates. When this is off, food still contributes to the score but receives no roast. Dr Jay never comments on calories, body, or weight.")
                }

                Section {
                    Picker("Profile", selection: $settings.dailyScoreProfile) {
                        ForEach(DailyScoreProfile.allCases) { profile in
                            Text(profile.label).tag(profile)
                        }
                    }

                    Text(settings.dailyScoreProfile.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    scoreWeightSummary(settings.dailyScoreProfile)
                } header: {
                    Text("Daily score")
                } footer: {
                    SettingsFootnote("Missing metrics are shown as unavailable and the remaining weights are rebalanced. Reports without sleep or food are marked provisional.")
                }

                Section {
                    if brainDumpModels.isReady {
                        Picker(
                            "On-device model",
                            selection: Binding(
                                get: { brainDumpModels.selectedProvider },
                                set: { brainDumpModels.select($0) }
                            )
                        ) {
                            ForEach(BrainDumpModelProvider.allCases) { provider in
                                Text(provider.label).tag(provider)
                            }
                        }
                    } else {
                        LabeledContent("On-device model", value: BrainDumpModelProvider.apple.label)
                    }

                    brainDumpModelStatus

                    switch brainDumpModels.state {
                    case .notDownloaded, .failed:
                        Button {
                            brainDumpModels.download()
                        } label: {
                            Label("Download Gemma 4 E2B", systemImage: "arrow.down.circle")
                        }
                    case .ready:
                        Button(role: .destructive) {
                            Task { await brainDumpModels.deleteModel() }
                        } label: {
                            Label("Delete Gemma Model", systemImage: "trash")
                        }
                    case .downloading, .verifying:
                        EmptyView()
                    }
                } header: {
                    Text("Extended Commentary")
                } footer: {
                    SettingsFootnote("Used by Brain Dump, Daily Report, and Insights. Apple Intelligence remains the default. Gemma is an optional 2.59 GB download, runs entirely on device, and is excluded from backups. Conversations and generated commentary are never saved.")
                }

                Section {
                    NavigationLink {
                        FoodMemoriesView()
                    } label: {
                        Label("Food Memories", systemImage: "brain.head.profile")
                    }
                } footer: {
                    SettingsFootnote("Corrections teach Dr Jay how to classify the same food next time. Everything stays on device.")
                }

                Section {
                    if let daysRemaining {
                        Label(
                            daysRemaining <= 0
                                ? "Install has expired"
                                : "Expires in \(daysRemaining) day\(daysRemaining == 1 ? "" : "s")",
                            systemImage: "clock.badge.exclamationmark"
                        )
                        .foregroundStyle(daysRemaining <= 2 ? DrJayTheme.roast : Color.secondary)
                    }

                    Button {
                        do {
                            try DayCoordinator.shared.writeBackupNow()
                            backupError = nil
                            showShareSheet = true
                        } catch {
                            AppLogger.report(error, operation: "Prepare backup export", logger: AppLogger.backup)
                            backupError = "Export failed: \(error.localizedDescription)"
                        }
                    } label: {
                        Label("Export Backup", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        showImporter = true
                    } label: {
                        if isImporting {
                            Label("Importing…", systemImage: "arrow.triangle.2.circlepath")
                        } else {
                            Label("Import Backup", systemImage: "square.and.arrow.down")
                        }
                    }
                    .disabled(isImporting)

                    if let importResultMessage {
                        Text(importResultMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let backupError {
                        Text(backupError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Data")
                } footer: {
                    SettingsFootnote(AppConfig.provisioningExpiryDate == nil
                         ? "Export a JSON backup to keep a separate copy of your history, exercise logs, and learned food corrections. Keep exported files somewhere private."
                         : "Development-signed installs expire. Export a backup before reinstalling to keep your history, exercise logs, and learned food corrections.")
                }

                Section("About") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Dr Jay", systemImage: "stethoscope")
                            .font(.headline)
                        Text("Sleep, water, food, optional exercise, caffeine, sugary items, and a lightweight step check—with clinical honesty and an unhealthy amount of sarcasm.")
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Label("Private by design", systemImage: "lock.shield")
                            .font(.headline)
                        Text("Roasts, food analysis, exercise and Presence logs, and learned corrections stay on device. Health access is read-only. Today's step count is displayed but never stored or exported.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    aboutDetail(
                        "Food score",
                        detail: "Good 80–100 · Bad 60–79 · Ugly 0–59"
                    )

                    aboutDetail(
                        "Daily report",
                        detail: "\(settings.dailyScoreProfile.label) · \(weightSummary(settings.dailyScoreProfile))"
                    )

                    aboutDetail(
                        "Presence",
                        detail: "Optional solo and together time · Always Gentle · No score or streak"
                    )

                    Text("Generate a full report anytime from Today. The score uses fixed arithmetic; score commentary uses the on-device model. Presence uses a fixed local Gentle phrase bank and never changes the score.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    LabeledContent("Version", value: appVersion)
                    NavigationLink("Privacy Policy") {
                        LegalDocumentView(title: "Privacy Policy", resource: "PRIVACY", fileExtension: "md")
                    }
                    NavigationLink("Licenses and Notices") {
                        LicensesView()
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showResetConfirmation = true
                    } label: {
                        if isResetting {
                            Label("Resetting…", systemImage: "arrow.triangle.2.circlepath")
                        } else {
                            Label("Reset App Data", systemImage: "trash")
                        }
                    }
                    .disabled(isResetting)
                    if let resetError { Text(resetError).foregroundStyle(.red) }
                } footer: {
                    SettingsFootnote("Erases all logged history, including exercise and Presence notes, learned food corrections, streaks, and settings, and starts onboarding over. This can't be undone.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(DrJayTheme.canvas)
            .navigationTitle("Settings")
            .confirmationDialog(
                "Reset all app data?",
                isPresented: $showResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Reset Everything", role: .destructive) {
                    isResetting = true
                    resetError = nil
                    Task {
                        do {
                            try fit3Monitor.eraseHistory()
                        } catch {
                            AppLogger.report(error, operation: "Erase Fit3 history during reset", logger: AppLogger.persistence)
                            resetError = "Dr Jay couldn’t erase wearable readings. Please try again."
                            isResetting = false
                            return
                        }
                        await brainDumpModels.deleteModel()
                        await DayCoordinator.shared.resetAllData()
                        settings = AppSettings()
                        appearance = .system
                        theme = .tropicTonalities
                        isResetting = false
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes all sleep, water, food, exercise, and Presence history and notes, learned food corrections, your streak, and every setting. It can't be undone.")
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    isImporting = true
                    Task {
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let count = try await DayCoordinator.shared.importBackup(from: url)
                            importResultMessage = "Imported \(count) day\(count == 1 ? "" : "s") of history."
                        } catch {
                            importResultMessage = "Import failed: \(error.localizedDescription)"
                        }
                        isImporting = false
                    }
                case .failure(let error):
                    importResultMessage = "Import failed: \(error.localizedDescription)"
                }
            }
            .sheet(isPresented: $showShareSheet) {
                ActivityShareSheet(items: [BackupManager.fileURL])
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        SharedStore.save(settings)
                        Task {
                            await DayCoordinator.shared.applyWaterGoalChange(settings.waterGoalBottles)
                            await DayCoordinator.shared.applyFoodFeedbackSettings()
                            await DayCoordinator.shared.refreshToday()
                        }
                        dismiss()
                    }
                }
            }
            .tint(DrJayTheme.primary)
            .task {
                brainDumpModels.refreshStatus()
            }
        }
        .preferredColorScheme(appearance.colorScheme)
    }

    private func requestStepAccess() {
        guard !isRequestingStepAccess else { return }
        isRequestingStepAccess = true
        Task {
            defer { isRequestingStepAccess = false }
            do {
                if try await !HealthKitManager.shared.isStepAccessConfigured() {
                    try await HealthKitManager.shared.requestStepAuthorization()
                }
                healthKitError = nil
                NotificationCenter.default.post(name: .healthStepCountDidChange, object: nil)
                await DayCoordinator.shared.refreshDailySummary()
            } catch {
                AppLogger.report(error, operation: "Request step access", logger: AppLogger.health)
                healthKitError = error.localizedDescription
            }
            await refreshStepAccessState()
        }
    }

    private func refreshStepAccessState() async {
        guard HealthKitManager.shared.isAvailable else {
            isStepAccessConfigured = nil
            return
        }
        do {
            isStepAccessConfigured = try await HealthKitManager.shared.isStepAccessConfigured()
        } catch {
            AppLogger.report(error, operation: "Check step access", logger: AppLogger.health)
            healthKitError = error.localizedDescription
        }
    }

    @ViewBuilder
    private var brainDumpModelStatus: some View {
        switch brainDumpModels.state {
        case .notDownloaded:
            Label("Gemma not downloaded", systemImage: "externaldrive")
                .foregroundStyle(.secondary)
        case .downloading:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: brainDumpModels.downloadProgress)
                Text("Downloading \(brainDumpModels.downloadProgress.formatted(.percent.precision(.fractionLength(0))))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .verifying:
            HStack(spacing: 8) {
                ProgressView()
                Text("Checking integrity and starting LiteRT…")
            }
            .foregroundStyle(.secondary)
        case .ready:
            Label("Gemma verified and ready", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(DrJayTheme.roast)
        }
    }

    private var daysRemaining: Int? {
        guard let expiry = AppConfig.provisioningExpiryDate else { return nil }
        let days = Int(ceil(expiry.timeIntervalSinceNow / 86_400))
        return max(0, days)
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            return version
        }
        return "\(version) (\(build))"
    }

    private func aboutDetail(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func scoreWeightSummary(_ profile: DailyScoreProfile) -> some View {
        Text(weightSummary(profile))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }

    private func weightSummary(_ profile: DailyScoreProfile) -> String {
        let weights = profile.weights
        return "Sleep \(percent(weights.sleep)) · Water \(percent(weights.water)) · Food \(percent(weights.food)) · Movement \(percent(weights.movement))"
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func formattedHour(_ hour: Int) -> String {
        let components = DateComponents(hour: hour)
        let date = Calendar.current.date(from: components) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }
}

private struct ThemePickerView: View {
    @Binding var selection: AppTheme

    var body: some View {
        Form {
            Section {
                ForEach(AppTheme.allCases) { theme in
                    Button {
                        selection = theme
                    } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(theme.label)
                                    .foregroundStyle(.primary)
                                ThemeSwatches(theme: theme, count: 8)
                                    .frame(height: 12)
                            }

                            Spacer()

                            if selection == theme {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(DrJayTheme.primary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.label)
                    .accessibilityAddTraits(selection == theme ? .isSelected : [])
                }
            } footer: {
                SettingsFootnote("Inspired by Pantone colors.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(DrJayTheme.canvas)
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
        .tint(DrJayTheme.primary)
    }
}

private struct ThemeSwatches: View {
    let theme: AppTheme
    let count: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(theme.previewColors.prefix(count).enumerated()), id: \.offset) { _, color in
                Capsule(style: .continuous)
                    .fill(color)
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                    }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// UIKit supplies paragraph justification, which SwiftUI Text does not expose.
/// The final line keeps its natural alignment rather than stretching short text.
private struct SettingsFootnote: UIViewRepresentable {
    let text: String
    @ScaledMetric(relativeTo: .footnote) private var fontSize: CGFloat = 13

    init(_ text: String) {
        self.text = text
    }

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.textAlignment = .justified
        label.textColor = .secondaryLabel
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.isAccessibilityElement = true
        label.accessibilityTraits = .staticText
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = text
        // SwiftUI scales this metric, including environment overrides used in previews.
        label.font = .systemFont(
            ofSize: fontSize,
            weight: context.environment.legibilityWeight == .bold ? .bold : .regular
        )
        label.semanticContentAttribute = context.environment.layoutDirection == .rightToLeft
            ? .forceRightToLeft : .forceLeftToRight
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}
