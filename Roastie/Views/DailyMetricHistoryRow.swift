import SwiftUI

struct DailyMetricHistoryRow: View {
    let field: DailyMetricCorrection.Field
    let log: DailyLog
    let healthKitEnabled: Bool

    @State private var input = ""
    @State private var initialInput = ""
    @State private var isEditing = false
    @State private var isSaving = false
    @State private var showConfirmation = false
    @State private var pending: Edit?
    @State private var error: String?

    private enum Edit { case total(DailyMetricCorrection), health }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: field == .water ? "drop.fill" : "moon.zzz.fill")
                    .foregroundStyle(field == .water ? DrJayTheme.water : DrJayTheme.sleep)
                    .frame(width: 22)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(field.title)
                        .font(.subheadline.weight(.medium))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if remaining > 0 {
                    Menu {
                        Button("Edit \(field.title)", systemImage: "pencil") {
                            initialInput = currentInput
                            input = initialInput
                            error = nil
                            isEditing = true
                        }
                        if field == .sleep, healthKitEnabled {
                            Button("Use Health Total", systemImage: "heart.text.square") {
                                confirm(.health)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Edit \(field.rawValue)")
                    .disabled(isSaving)
                }
            }

            if isEditing, remaining > 0 {
                inlineEditor
            }

            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(DrJayTheme.roast)
                    .padding(.leading, 32)
            }
        }
        .confirmationDialog("Save this correction?", isPresented: $showConfirmation, titleVisibility: .visible) {
            Button("Save correction") { save() }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("You can edit today’s \(field.rawValue) twice. Saving uses one of your \(remaining) remaining \(remaining == 1 ? "edit" : "edits").")
        }
    }

    private var inlineEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(field == .water ? "Total bottles" : "Total hours", text: $input)
                .font(.subheadline.monospacedDigit())
                .textFieldStyle(.roundedBorder)
                .keyboardType(field == .water ? .numberPad : .decimalPad)
                .disabled(isSaving)

            HStack {
                Button("Cancel") {
                    isEditing = false
                    error = nil
                }
                .disabled(isSaving)
                Button("Save") {
                    if let correction { confirm(.total(correction)) }
                }
                .disabled(isSaving || correction == nil || input == initialInput)
                if isSaving { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.leading, 32)
    }

    private var remaining: Int { field.remaining(in: log) }

    private var detail: String {
        let total: String
        switch field {
        case .water:
            total = GoalCalculator.waterDetail(bottlesLogged: log.waterBottlesLogged, goal: log.waterGoalBottles)
        case .sleep:
            total = GoalCalculator.sleepDetail(hours: log.sleepHours)
        }
        let allowance = remaining == 0 ? "Daily edit limit reached" : "\(remaining) \(remaining == 1 ? "edit" : "edits") left"
        return "\(total) · \(allowance)"
    }

    private var currentInput: String {
        switch field {
        case .water: String(log.waterBottlesLogged)
        case .sleep: log.sleepHours?.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) ?? ""
        }
    }

    private var correction: DailyMetricCorrection? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .water:
            return Int(text).flatMap { $0 >= 0 ? .water($0) : nil }
        case .sleep:
            let hours = try? FloatingPointFormatStyle<Double>.number.parseStrategy.parse(text)
            return hours.flatMap { $0.isFinite && (0...24).contains($0) ? .sleep($0) : nil }
        }
    }

    private func confirm(_ edit: Edit) {
        pending = edit
        showConfirmation = true
    }

    private func save() {
        guard let pending, !isSaving else { return }
        self.pending = nil
        isSaving = true
        error = nil
        let dayKey = log.dayKey
        Task {
            defer { isSaving = false }
            do {
                switch pending {
                case .total(let correction):
                    try await DayCoordinator.shared.correctTodayMetric(correction, dayKey: dayKey)
                case .health:
                    try await DayCoordinator.shared.correctTodaySleepFromHealth(dayKey: dayKey)
                }
                isEditing = false
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
