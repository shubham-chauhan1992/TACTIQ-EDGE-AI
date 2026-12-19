import SwiftUI
import TactiQCore

/// Matches list with recordings and the post-match report (Module M, R1 scope).
struct MatchesView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        NavigationStack {
            List {
                if app.matches.isEmpty { Text("No matches yet. Set one up on the Record tab.").foregroundStyle(.secondary) }
                ForEach(app.matches) { m in
                    NavigationLink { MatchDetailView(match: m) } label: {
                        VStack(alignment: .leading) {
                            Text("vs \(m.opponent)").font(.headline)
                            Text([m.kickoffAt?.formatted(date: .abbreviated, time: .shortened), m.status.rawValue.capitalized]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("All recordings") {
                    NavigationLink("Recordings") { RecordingsView() }
                }
            }
            .navigationTitle("Matches")
            .refreshable { await app.reload() }
        }
    }
}

struct MatchDetailView: View {
    @EnvironmentObject var app: AppModel
    let match: Match
    @State private var report: PostMatchReport?
    @State private var generating = false
    @State private var showPlan = false
    @State private var attacksRight = true

    var body: some View {
        List {
            Section("Recordings") {
                let recs = app.recordings.filter { $0.matchID == match.id }
                if recs.isEmpty { Text("No video for this match.").foregroundStyle(.secondary) }
                ForEach(recs) { r in NavigationLink { RecordingPlayerView(recording: r) } label: { RecordingRow(recording: r) } }
            }
            Section {
                Button("Match plan and formation") { showPlan = true }
                Picker("Your team attacked in the 1st half", selection: $attacksRight) {
                    Text("Left → right").tag(true); Text("Right → left").tag(false)
                }
                Button(generating ? "Building report…" : (report == nil ? "Build post-match report" : "Rebuild report")) {
                    generating = true
                    Task { report = await app.generateReport(for: match, attacksRightFirstHalf: attacksRight); generating = false }
                }.disabled(generating)
            } footer: {
                Text("The report uses only tracked positions saved during this match. Calibrate the pitch before kick-off, choose your kit colour and mark half-time so it has data to work with.")
            }
            if let report { ReportSections(report: report) }
        }
        .navigationTitle("vs \(match.opponent)")
        .sheet(isPresented: $showPlan) { MatchPlanView(match: match) }
        .task {
            attacksRight = app.attacksRightFirstHalf
            report = await app.savedReport(for: match)
        }
    }
}

struct ReportSections: View {
    let report: PostMatchReport

    var body: some View {
        Section("Coverage") {
            LabeledContent("Tracked time", value: MatchClock.mmss(report.trackedSeconds))
            LabeledContent("Generated", value: report.generatedAt.formatted(date: .abbreviated, time: .shortened))
            LabeledContent("Tracks not linked to players", value: "\(report.unlinkedTrackCount)")
        }
        if !report.limitations.isEmpty {
            Section("Not covered") {
                ForEach(report.limitations, id: \.self) { Text($0).font(.footnote).foregroundStyle(Theme.warning) }
            }
        }
        ForEach(report.halves, id: \.half) { h in
            Section(h.half == 1 ? "First half" : "Second half") {
                LabeledContent("Observed formation",
                               value: h.observedFormation.map { "\($0) (\(Int((h.formationShare ?? 0) * 100))% of the time)" } ?? "Not enough data")
                if let c = h.closestPreset { LabeledContent("Closest preset shape", value: c) }
                ValueRow(label: "Width", value: h.width)
                ValueRow(label: "Depth", value: h.depth)
                ValueRow(label: "Area covered by team", value: h.compactnessArea)
                ForEach(Array(h.lineGaps.enumerated()), id: \.offset) { i, g in
                    ValueRow(label: "Gap between lines \(i + 1) and \(i + 2)", value: g)
                }
                ValueRow(label: "Average distance from planned positions", value: h.intendedDeviation)
                LabeledContent("Snapshots analysed", value: "\(h.snapshots)")
            }
        }
        if let cards = report.suggestions { ReportSuggestionsSection(cards: cards) }
        Section("Team heatmap (your team)") {
            HeatmapView(heatmap: report.teamHeatmap, tint: TeamCluster.teamA.color)
        }
        Section("Opponent heatmap") {
            HeatmapView(heatmap: report.opponentHeatmap, tint: TeamCluster.teamB.color)
        }
        if !report.players.isEmpty {
            Section("Players (linked by you)") {
                ForEach(report.players, id: \.playerID) { p in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(p.name).font(.headline)
                        HeatmapView(heatmap: p.heatmap)
                        ValueRow(label: "Distance tracked", value: p.distance)
                        Text("\(p.samples) position samples").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct ValueRow: View {
    let label: String
    let value: ReportValue?
    var body: some View {
        LabeledContent(label) {
            if let v = value {
                HStack(spacing: 6) {
                    Text(String(format: "%.1f %@", v.value, v.unit))
                    Text(v.certainty.rawValue).font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                        .background((v.certainty == .observed ? Theme.accent : Theme.warning).opacity(0.25), in: Capsule())
                }
            } else {
                Text("Not enough data").foregroundStyle(.secondary)
            }
        }
    }
}
