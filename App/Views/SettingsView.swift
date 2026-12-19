import SwiftUI
import TactiQCore

struct SettingsView: View {
    @EnvironmentObject var app: AppModel
    @State private var exportURL: URL?
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Recording") {
                    Picker("Quality", selection: $app.recordingQualityRaw) {
                        ForEach(RecordingQuality.allCases) { Text($0.displayName).tag($0.rawValue) }
                    }
                    Picker("Lens", selection: $app.cameraLensRaw) {
                        ForEach(CameraLens.allCases) { Text($0.displayName).tag($0.rawValue) }
                    }
                    Toggle("Record audio", isOn: $app.recordAudio)
                    let free = AppPaths.freeDiskBytes()
                    LabeledContent("Free space", value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
                    LabeledContent("Recording time available",
                                   value: "\(Int(StorageEstimator.minutesAvailable(freeBytes: free, quality: app.recordingQuality))) min")
                    if !StorageEstimator.canRecordFullMatch(freeBytes: free, quality: app.recordingQuality) {
                        Text("Not enough space for a full match at this quality.").foregroundStyle(Theme.warning)
                    }
                }

                Section("AI") {
                    NavigationLink("AI models and benchmark") { ModelsView() }
                    NavigationLink("Live suggestions (Beta)") { LiveSuggestionSettingsView() }
                    NavigationLink("Second iPhone viewer (Beta)") { ViewerSettingsView() }
                }

                Section {
                    Button("Export all data (JSON)") {
                        Task { exportURL = await app.exportData() }
                    }
                    if let exportURL {
                        ShareLink(item: exportURL) { Label("Share export", systemImage: "square.and.arrow.up") }
                    }
                    Button("Delete all data and videos", role: .destructive) { confirmDelete = true }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("All video and match data stay on this iPhone. TactiQ makes no network requests and works in airplane mode.")
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Delete every team, player, match and video from this iPhone? This cannot be undone.",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) { Task { await app.deleteAllData() } }
            }
        }
    }
}
