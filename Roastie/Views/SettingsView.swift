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
    @State private var handoffError = false
    @State private var healthKitError: String?
    @State private var showResetConfirmation = false
    @State private var showClearSuggestionLearning = false
    @State private var suggestionLearningError: String?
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

    @AppStorage(AppConfig.DefaultsKey.foodPhotoMetal, store: AppConfig.sharedDefaults) private var foodPhotoMetal = false
    @AppStorage(AdvancedPreferences.insightsModel, store: AppConfig.sharedDefaults) private var insightsModel = ""
    @AppStorage(AdvancedPreferences.checklistModel, store: AppConfig.sharedDefaults) private var checklistModel = ""
    @AppStorage(AdvancedPreferences.checklistEnabled, store: AppConfig.sharedDefaults) private var checklistEnabled = false
    @AppStorage(AdvancedPreferences.patternNotifications, store: AppConfig.sharedDefaults) private var patternNotifications = false
    @State private var showMedGemmaImporter = false
    @State private var showMedGemmaDownload = false
    @State private var medGemmaToken = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Goals") {
                    Stepper("Water: ^[\(settings.waterGoalBottles) bottles](inflect: true)", value: $settings.waterGoalBottles, in: 1...12)
                    Stepper("Bottle size: \(settings.bottleSizeMl) mL", value: $settings.bottleSizeMl, in: 250...1500, step: 250)
                    Stepper("Steps: \(settings.stepGoal.formatted())", value: $settings.stepGoal, in: 500...30_000, step: 500)
                    Stepper("Movement: \(settings.movementGoalMinutes) min", value: $settings.movementGoalMinutes, in: 5...180, step: 5)
                }

                Section {
                    Picker("Profile", selection: $settings.dailyScoreProfile) {
                        ForEach(DailyScoreProfile.allCases) { profile in
                            Text(profile.label).tag(profile)
                        }
                    }

                    scoreWeightSummary(settings.dailyScoreProfile)
                } header: {
                    Text("Daily score")
                } footer: {
                    JustifiedParagraph("Missing sleep or food rebalances the remaining weights. Steps and exercise always count towards Movement.")
                }

                Section {
                    Picker("Roast intensity", selection: $settings.roastIntensity) {
                        ForEach(RoastIntensity.allCases) { intensity in
                            Text(intensity.label).tag(intensity)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("Include food in roasts", isOn: $settings.foodRoastsEnabled)
                    NavigationLink {
                        FoodMemoriesView()
                    } label: {
                        Label("Food Memories", systemImage: "brain.head.profile")
                    }
                } header: {
                    Text("Roasts & Food")
                } footer: {
                    JustifiedParagraph("Food always contributes when assessed. Food Memories keeps your corrections on this device.")
                }

                Section {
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
                } header: {
                    Text("Check-in times")
                } footer: {
                    JustifiedParagraph("Night checks cover water and recorded movement progress. Your daily report is scheduled for 10 p.m.")
                }

                Section("Health & Wearables") {
                    NavigationLink {
                        Fit3SettingsView(monitor: fit3Monitor, stepSource: $stepSource, onSelectAppleHealth: requestStepAccess)
                    } label: {
                        Label("Galaxy Fit3", systemImage: "applewatch")
                    }
                    Toggle("Handoff", isOn: Binding(
                        get: { fit3Monitor.handoff.isActive },
                        set: { active in
                            do {
                                try fit3Monitor.setHandoff(active)
                            } catch {
                                AppLogger.report(error, operation: "Save wearable handoff", logger: AppLogger.persistence)
                                handoffError = true
                            }
                        }
                    ))
                    .accessibilityIdentifier("fit3.handoff.toggle")
                    .alert("Couldn’t change Handoff", isPresented: $handoffError) {
                        Button("OK", role: .cancel) {}
                    }
                    JustifiedParagraph("Turn this on before lending your band. Dr Jay skips Galaxy Fit3 readings from the time Handoff is on, even after syncing resumes.")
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
                            LabeledContent("Apple Health steps", value: "Connected")
                        } else {
                            Button("Connect Apple Health steps", action: requestStepAccess)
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

                Section {
                    Picker(
                        "On-device model",
                        selection: Binding(
                            get: { brainDumpModels.selectedProvider },
                            set: { brainDumpModels.select($0) }
                        )
                    ) {
                        ForEach(brainDumpModels.primaryProviders) { provider in
                            Text(provider.label).tag(provider)
                        }
                    }
                    ForEach(brainDumpModels.downloads, id: \.artifact) { download in
                        brainDumpModelStatus(download)
                    }
                    Toggle("Use Metal for Gemma photos", isOn: $foodPhotoMetal)
                } header: {
                    Text("On-device Models")
                } footer: {
                    JustifiedParagraph("The selected model is used for photo recognition, Brain Dump, and the Daily Report. Photos fall back to CPU if Metal is unavailable.")
                }

                Section {
                    advancedModelPicker("Insights model", selection: $insightsModel)
                    advancedModelPicker("Checklist model", selection: $checklistModel)
                    Toggle("Improvement Checklist", isOn: $checklistEnabled)
                        .onChange(of: checklistEnabled) { _, _ in
                            AppDelegate.scheduleImprovementRefresh()
                            Task { await NotificationManager.syncEveningReminder(.checklist) }
                        }
                    Toggle("Wearable pattern notifications", isOn: $patternNotifications)
                        .onChange(of: patternNotifications) { _, enabled in
                            if enabled { Task { _ = await NotificationManager.requestAuthorization() } }
                        }
                    Button("Clear suggestion learning", role: .destructive) {
                        suggestionLearningError = nil
                        showClearSuggestionLearning = true
                    }
                    if let suggestionLearningError {
                        Text(suggestionLearningError).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Advanced Analysis")
                } footer: {
                    JustifiedParagraph("Insights and Checklist default to your On-device Model selection. The Insights model powers Activity Map and Food Ideas. The checklist runs from noon to noon.")
                }

                Section {
                    Toggle("Location Access", isOn: $settings.surroundingsAwarenessEnabled)
                }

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

                Section {
                    ForEach(DailySummaryBand.allCases, id: \.self) { band in
                        LabeledContent {
                            Text("\(band.scoreRange.lowerBound)–\(band.scoreRange.upperBound)")
                                .monospacedDigit()
                        } label: {
                            Label(band.rawValue, systemImage: "circle.fill")
                                .foregroundStyle(band.tint)
                        }
                    }
                } header: {
                    Text("Report & Streaks")
                } footer: {
                    JustifiedParagraph("The Daily Report scores sleep, water, food, steps, and exercise using your selected profile.\n\nYour streak counts consecutive days with 6–9 hours of sleep and your water goal met.")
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
                    JustifiedParagraph(AppConfig.provisioningExpiryDate == nil
                         ? "Export a JSON backup to keep a separate copy of your history, exercise logs, and learned food corrections. Keep exported files somewhere private."
                         : "Development-signed installs expire. Export a backup before reinstalling to keep your history, exercise logs, and learned food corrections.")
                }

                Section("About") {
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
                    JustifiedParagraph("Erases all logged history, including exercise and Presence notes, learned food corrections, streaks, and settings, and starts onboarding over. This can't be undone.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(DrJayTheme.canvas)
            .navigationTitle("Settings")
            .confirmationDialog("Clear suggestion learning?", isPresented: $showClearSuggestionLearning,
                                titleVisibility: .visible) {
                Button("Clear suggestion learning", role: .destructive) {
                    guard ActionLearningStore.shared.clear() else {
                        suggestionLearningError = "Couldn’t clear suggestion learning. Try again."
                        return
                    }
                    do { try DayCoordinator.shared.writeBackupNow() } catch {
                        AppLogger.report(error, operation: "Update backup after clearing learning", logger: AppLogger.backup)
                        suggestionLearningError = "Learning cleared. The backup couldn’t be updated."
                    }
                }
            } message: {
                Text("This clears recorded suggestion feedback used to personalize future ideas. Your logs and current checklists stay available.")
            }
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
                        await brainDumpModels.deleteAllModels()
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
    private func advancedModelPicker(_ title: String, selection: Binding<String>) -> some View {
        let available = AdvancedPreferences.availableProviders
        Picker(title, selection: selection) {
            Text("Use on-device selection").tag("")
            ForEach(available) { provider in
                Text(provider.label).tag(provider.rawValue)
            }
            if !selection.wrappedValue.isEmpty,
               !available.contains(where: { $0.rawValue == selection.wrappedValue }) {
                let label = BrainDumpModelProvider(rawValue: selection.wrappedValue)?.label ?? "Selected model"
                Text("\(label) · Unavailable").tag(selection.wrappedValue)
            }
        }
    }

    @ViewBuilder
    private func brainDumpModelStatus(_ download: BrainDumpModelDownload) -> some View {
        switch download.state {
        case .notDownloaded, .failed:
            if case .failed(let message) = download.state {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(DrJayTheme.roast)
            }
            if download.artifact == .medGemma {
                Button("Set Up MedGemma (Experimental)", systemImage: "arrow.down.circle") {
                    showMedGemmaDownload = true
                }
                .disabled(brainDumpModels.hasDownloadInProgress)
                .sheet(isPresented: $showMedGemmaDownload, onDismiss: { medGemmaToken = "" }) {
                    NavigationStack {
                        Form {
                            Section {
                                Link("1. Sign in and accept access", destination: BrainDumpModelArtifact.medGemmaDownloadPage)
                                Link("2. Download MedGemma · 4.69 GB", destination: MedGemmaDownload.fileURL.appending(queryItems: [
                                    URLQueryItem(name: "download", value: "true")
                                ]))
                                Button("3. Install from Files", systemImage: "folder") {
                                    showMedGemmaImporter = true
                                }
                                .fileImporter(isPresented: $showMedGemmaImporter, allowedContentTypes: [.item]) { result in
                                    guard case .success(let url) = result else { return }
                                    showMedGemmaDownload = false
                                    download.importModel(from: url)
                                }
                            } footer: {
                                Text("Wait for the browser download to finish, then choose medgemma-2-e4b-it.litertlm in Downloads.")
                            }
                            DisclosureGroup("Download in Dr Jay with a token") {
                                Link("Create a token with read access", destination: URL(string: "https://huggingface.co/settings/tokens")!)
                                SecureField("Hugging Face token", text: $medGemmaToken)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                Button("Start In-App Download") {
                                    let token = medGemmaToken
                                    medGemmaToken = ""
                                    showMedGemmaDownload = false
                                    download.download(medGemmaToken: token)
                                }
                                .disabled(medGemmaToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .navigationTitle("Set Up MedGemma")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showMedGemmaDownload = false }
                            }
                        }
                    }
                }
                JustifiedParagraph("Google recommends a device with at least 12 GB of memory.")
            } else {
                Button {
                    download.download()
                } label: {
                    Label {
                        Text("Download \(download.artifact.label) · \(download.artifact.downloadSize)")
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
                .disabled(brainDumpModels.hasDownloadInProgress)
            }
        case .downloading:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: download.downloadProgress)
                Text("Downloading \(download.artifact.label) \(download.downloadProgress.formatted(.percent.precision(.fractionLength(0))))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .verifying:
            HStack(spacing: 8) {
                ProgressView()
                Text("Verifying \(download.artifact.label)…")
            }
            .foregroundStyle(.secondary)
        case .ready:
            LabeledContent(download.artifact.label, value: "Ready")
            Button("Delete \(download.artifact.label)", systemImage: "trash", role: .destructive) {
                Task { await brainDumpModels.deleteModel(download) }
            }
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

    private func scoreWeightSummary(_ profile: DailyScoreProfile) -> some View {
        let weights = profile.weights
        return Text("Sleep \(percent(weights.sleep)) · Water \(percent(weights.water)) · Food \(percent(weights.food)) · Movement \(percent(weights.movement))")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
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
                JustifiedParagraph("Inspired by Pantone colors.")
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
struct JustifiedParagraph: UIViewRepresentable {
    let text: String
    private let color: UIColor
    @ScaledMetric private var fontSize: CGFloat

    init(_ text: String, size: CGFloat = 13, relativeTo: Font.TextStyle = .footnote,
         color: UIColor = .secondaryLabel) {
        self.text = text
        self.color = color
        _fontSize = ScaledMetric(wrappedValue: size, relativeTo: relativeTo)
    }

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.textAlignment = .justified
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.isAccessibilityElement = true
        label.accessibilityTraits = .staticText
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = text
        label.textColor = color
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
