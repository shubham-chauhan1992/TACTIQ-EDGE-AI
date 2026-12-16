import AVKit
import SwiftUI
import TactiQCore

struct RecordingsView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        NavigationStack {
            List {
                if app.recordings.isEmpty {
                    Text("No recordings yet.").foregroundStyle(.secondary)
                }
                ForEach(app.recordings) { rec in
                    NavigationLink { RecordingPlayerView(recording: rec) } label: { RecordingRow(recording: rec) }
                        .swipeActions {
                            Button("Delete", role: .destructive) { Task { await app.deleteRecording(rec) } }
                        }
                }
            }
            .navigationTitle("Matches")
            .refreshable { await app.reload() }
        }
    }
}

struct RecordingRow: View {
    let recording: MatchRecording

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(recording.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.headline)
            HStack(spacing: 8) {
                Text(recording.durationSeconds.map { MatchClock.mmss($0) } ?? "–")
                if let q = recording.quality { Text(q.displayName) }
                if let b = recording.fileSizeBytes {
                    Text(ByteCountFormatter.string(fromByteCount: b, countStyle: .file))
                }
                if recording.segmentIndex > 0 { Text("segment \(recording.segmentIndex + 1)") }
            }
            .font(.caption).foregroundStyle(.secondary)
            if recording.status != .finished {
                Text(recording.status.rawValue.capitalized + (recording.error.map { ": \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(Theme.warning)
            }
        }
    }
}

struct RecordingPlayerView: View {
    let recording: MatchRecording
    @State private var player: AVPlayer?

    var body: some View {
        let url = AppPaths.recordingURL(relativePath: recording.relativePath)
        VStack {
            if FileManager.default.fileExists(atPath: url.path) {
                VideoPlayer(player: player).onAppear { player = AVPlayer(url: url) }
                ShareLink(item: url) { Label("Export video", systemImage: "square.and.arrow.up") }.padding()
            } else {
                UnavailableBanner(title: "Video file missing", message: "The file for this recording is no longer on the device.")
            }
        }
        .navigationTitle("Recording")
        .onDisappear { player?.pause() }
    }
}
