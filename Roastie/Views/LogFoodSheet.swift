import AVFoundation
import SwiftUI
import UIKit

struct LogFoodSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @FocusState private var isFocused: Bool
    @State private var description = ""
    @State private var isLogging = false
    @State private var showingCamera = false
    @State private var requestingCamera = false
    @State private var cameraAccessDenied = false
    @State private var photoData: Data?
    @State private var photoMessage: String?
    @State private var previousPhotoDraft: (base: String, combined: String)?
    @State private var photoRecognizer = FoodPhotoRecognizer()

    private var isRecognizing: Bool { photoData != nil }

    let onSave: (String) async -> FoodEntry?
    let onLogged: (FoodEntry) -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("What did you eat?")
                    .font(.headline)

                Button("Take Photo", systemImage: "camera") {
                    Task { await openCamera() }
                }
                .buttonStyle(.bordered)
                .disabled(isLogging || isRecognizing || requestingCamera)

                if isRecognizing {
                    ProgressView("Identifying food…")
                } else if let photoMessage {
                    Text(photoMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                ZStack(alignment: .topLeading) {
                    if description.isEmpty {
                        Text("Example: 2 dosas with chutney and coffee")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }

                    TextEditor(text: $description)
                        .focused($isFocused)
                        .disabled(isRecognizing || isLogging)
                        .frame(minHeight: 130)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                }
                .background(DrJayTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(DrJayTheme.outline.opacity(0.7), lineWidth: 0.5)
                }

                Label(
                    "Food is assessed on this device. Nothing is sent elsewhere.",
                    systemImage: "lock.fill"
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Spacer()
            }
            .padding()
            .background(DrJayTheme.canvas.ignoresSafeArea())
            .navigationTitle("Log Food")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isLogging)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isLogging ? "Checking…" : "Log & Check") {
                        isLogging = true
                        Task {
                            if let entry = await onSave(description) {
                                onLogged(entry)
                                dismiss()
                            } else {
                                isLogging = false
                            }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || isLogging || isRecognizing || requestingCamera)
                }
            }
            .onAppear { isFocused = true }
            .tint(DrJayTheme.primary)
            .fullScreenCover(isPresented: $showingCamera) {
                FoodCamera { data in
                    showingCamera = false
                    if let data {
                        photoData = data
                    } else {
                        photoMessage = FoodPhotoRecognizer.Failure.unreadable.localizedDescription
                    }
                } onCancel: {
                    showingCamera = false
                }
                .ignoresSafeArea()
                .task { await photoRecognizer.prewarm() }
            }
            .task(id: photoData) {
                guard let photoData else { return }
                do {
                    let recognized = try await photoRecognizer.describe(photoData)
                    try Task.checkCancellation()
                    let existing = description.trimmingCharacters(in: .whitespacesAndNewlines)
                    let base = previousPhotoDraft?.combined == existing ? previousPhotoDraft?.base ?? existing : existing
                    description = base.isEmpty ? recognized.description : base + "\n" + recognized.description
                    previousPhotoDraft = (base, description)
                    photoMessage = "\(recognized.modelLabel). Review the description before logging."
                } catch {
                    guard !Task.isCancelled else { return }
                    photoMessage = error.localizedDescription
                }
                self.photoData = nil
            }
            .alert("Camera Access", isPresented: $cameraAccessDenied) {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Allow camera access in Settings to photograph your meal.")
            }
        }
        .interactiveDismissDisabled(isLogging)
        .presentationDetents([.medium, .large])
    }

    private func openCamera() async {
        guard !requestingCamera, !isRecognizing, !isLogging else { return }
        guard FoodPhotoRecognizer.isAvailable else {
            photoMessage = FoodPhotoRecognizer.Failure.unavailable.localizedDescription
            return
        }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            photoMessage = "Camera is unavailable. You can type your meal."
            return
        }
        requestingCamera = true
        defer { requestingCamera = false }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                cameraAccessDenied = true
                return
            }
        case .denied, .restricted:
            cameraAccessDenied = true
            return
        @unknown default:
            photoMessage = "Camera is unavailable. You can type your meal."
            return
        }
        isFocused = false
        photoMessage = nil
        showingCamera = true
    }
}
