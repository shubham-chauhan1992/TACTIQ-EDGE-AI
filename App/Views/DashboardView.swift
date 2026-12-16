import SwiftUI
import TactiQCore

struct DashboardView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var pipeline: AnalysisPipeline
    @State private var showNewTeam = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        StatTile(value: "\(app.teams.count)", label: "Teams")
                        StatTile(value: "\(app.playerCount)", label: "Players")
                        StatTile(value: "\(app.recordings.count)", label: "Recordings")
                    }

                    detectorCard

                    Text("Quick actions").font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        Button { showNewTeam = true } label: { QuickAction(title: "Create team", icon: "plus.circle") }
                        NavigationLink { TeamsView() } label: { QuickAction(title: "Add player", icon: "person.badge.plus") }
                        NavigationLink { ModelsView() } label: { QuickAction(title: "AI models", icon: "cpu") }
                        NavigationLink { RecordingsView() } label: { QuickAction(title: "Previous matches", icon: "film") }
                    }

                    Text("Recent recordings").font(.headline)
                    if app.recordings.isEmpty {
                        Text("No matches recorded yet. Use the Record tab with the phone on a tripod near the halfway line.")
                            .foregroundStyle(.secondary).card()
                    } else {
                        ForEach(app.recordings.prefix(5)) { rec in RecordingRow(recording: rec).card() }
                    }

                    UnavailableBanner(
                        title: "Reports and player development",
                        message: "Tactical analysis, half-time and full-time reports arrive in later milestones. Nothing is shown here until it is computed from real match data.",
                        systemImage: "clock")
                }
                .padding()
            }
            .background(Theme.background)
            .navigationTitle("TactiQ Edge AI")
            .sheet(isPresented: $showNewTeam) { TeamEditorView(team: nil) }
        }
    }

    @ViewBuilder private var detectorCard: some View {
        switch pipeline.status {
        case let .ready(info):
            VStack(alignment: .leading, spacing: 6) {
                Label("Detector ready", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.accent).font(.headline)
                Text("\(info.architecture) \(info.version) · \(info.inputWidth)×\(info.inputHeight) · \(info.computeUnits.displayName)")
                    .font(.subheadline).foregroundStyle(.secondary)
                if !info.isFootballSpecific {
                    Text("Generic model: detects people, not football roles. Use a football-trained model for match analysis.")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
            }.card()
        case .loading:
            ProgressView("Loading detector…").card()
        case .notInstalled:
            UnavailableBanner(title: "Player detection unavailable",
                              message: "No trained detector is installed. Recording works; detection turns on once a model built with the TactiQ scripts is imported in AI models.")
        case let .failed(msg):
            UnavailableBanner(title: "Detector failed to load", message: msg)
        }
    }
}

struct QuickAction: View {
    let title: String
    let icon: String
    var body: some View {
        HStack {
            Image(systemName: icon).font(.title2).foregroundStyle(Theme.accent)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            Spacer()
        }
        .frame(minHeight: 44)
        .card()
    }
}
