import SwiftUI

struct SurroundingsFoodIdeasSheet: View {
    let weather: SurroundingsWeatherService
    let foodPicks: [String]
    let onPickFood: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var saveError = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let snapshot = weather.snapshot,
                       let suggestion = SurroundingsSuggestion.make(weather: snapshot, now: .now) {
                        let ideas = suggestion.foodPointers(in: snapshot.region, on: .now)
                        foodIdeas(ideas)
                            .task(id: ideas) {
                                guard !ideas.isEmpty else { return }
                                await NotificationManager.recordSurroundingsIdeasGenerated()
                            }
                    } else if weather.isLoading {
                        ProgressView("Finding food ideas…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if weather.enabled {
                        Text(weather.statusMessage ?? "Food ideas are unavailable.")
                            .foregroundStyle(.secondary)
                        Button("Try Again", action: weather.refresh)
                            .buttonStyle(.bordered)
                    } else {
                        Text("Turn on Surroundings Awareness in Settings for food ideas near you.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .clinicalCard()
                .padding()
            }
            .background(DrJayTheme.canvas.ignoresSafeArea())
            .navigationTitle("Food Ideas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(DrJayTheme.primary)
    }

    private func foodIdeas(_ ideas: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(ideas + foodPicks.filter { !ideas.contains($0) }, id: \.self) { idea in
                let picked = foodPicks.contains(idea)
                Button {
                    isSaving = true
                    saveError = false
                    Task {
                        if weather.snapshot?.isUsable(at: .now) == true {
                            saveError = !(await onPickFood(idea))
                        } else {
                            weather.refresh()
                        }
                        isSaving = false
                    }
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(picked ? DrJayTheme.primary : Color.secondary)
                        Text(idea)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(picked || isSaving || foodPicks.count >= SurroundingsSuggestion.foodSlotCount)
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
            Text("Tap an idea you followed. Check ingredients against your diet and allergies.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if saveError {
                Text("Couldn’t save this idea. Please try again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Link("Weather by Open-Meteo · CC BY 4.0", destination: URL(string: "https://open-meteo.com/")!)
                .font(.caption2)
        }
        .font(.subheadline)
    }
}

/// Kept apart from TodayView's long modifier chain, which the type checker struggles with.
struct SurroundingsWaterWatcher: ViewModifier {
    let snapshot: SurroundingsWeather?
    let waterLogged: Int?
    let onSnapshot: (SurroundingsWeather?) -> Void
    let onWaterLogged: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: snapshot) { _, new in onSnapshot(new) }
            .onChange(of: waterLogged) { _, _ in onWaterLogged() }
    }
}
