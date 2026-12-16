import SwiftUI
import TactiQCore

extension TeamCluster {
    var displayName: String {
        switch self {
        case .teamA: return "Team A"
        case .teamB: return "Team B"
        case .other: return "Other"
        }
    }
    var color: Color {
        switch self {
        case .teamA: return Color(red: 0.25, green: 0.85, blue: 1.0)
        case .teamB: return Color(red: 1.0, green: 0.35, blue: 0.75)
        case .other: return Theme.referee
        }
    }
}

/// Maps frame pixel coordinates into the aspect-fit preview.
struct FitTransform {
    let scale: Double, ox: Double, oy: Double
    init(source: Size2D, view: CGSize) {
        scale = min(view.width / source.width, view.height / source.height)
        ox = (view.width - source.width * scale) / 2
        oy = (view.height - source.height * scale) / 2
    }
    func rect(_ b: BoundingBox) -> CGRect {
        CGRect(x: ox + b.x * scale, y: oy + b.y * scale, width: b.width * scale, height: b.height * scale)
    }
    func point(_ p: Point2D) -> CGPoint { CGPoint(x: ox + p.x * scale, y: oy + p.y * scale) }
    func toSource(_ p: CGPoint) -> Point2D { Point2D(x: (p.x - ox) / scale, y: (p.y - oy) / scale) }
}

/// Draws confirmed tracks (anonymous IDs, team colour if known) and the ball.
/// Predicted positions are dashed; a predicted ball is drawn hollow and
/// labelled "predicted". Tap a player to correct team or link a roster player.
struct TrackingOverlay: View {
    let snapshot: TrackingSnapshot
    let onSelect: (TrackedPerson) -> Void

    var body: some View {
        GeometryReader { geo in
            let fit = FitTransform(source: snapshot.sourceSize, view: geo.size)
            Canvas { ctx, _ in
                for p in snapshot.people {
                    let r = fit.rect(p.box)
                    let color = p.team?.color ?? .white
                    let style = StrokeStyle(lineWidth: 2, dash: p.isPredicted ? [5, 4] : [])
                    ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(color), style: style)
                    var label = "#\(p.trackID)"
                    if p.label == .goalkeeper { label += " GK" }
                    if p.label == .referee { label += " REF" }
                    if p.playerID != nil { label += " ✓" }
                    ctx.draw(Text(label).font(.system(size: 11, weight: .bold)).foregroundColor(color),
                             at: CGPoint(x: r.midX, y: r.minY - 8))
                }
                if let pos = snapshot.ball.position {
                    let c = fit.point(pos)
                    let r = CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)
                    if snapshot.ball.state == .detected {
                        ctx.fill(Path(ellipseIn: r), with: .color(Theme.ball))
                    } else {
                        ctx.stroke(Path(ellipseIn: r), with: .color(Theme.ball), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                        ctx.draw(Text("predicted").font(.system(size: 9)).foregroundColor(Theme.ball),
                                 at: CGPoint(x: c.x, y: c.y + 14))
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                let p = fit.toSource(location)
                let hit = snapshot.people
                    .filter { $0.box.minX - 10 <= p.x && p.x <= $0.box.maxX + 10 && $0.box.minY - 10 <= p.y && p.y <= $0.box.maxY + 10 }
                    .min { $0.box.center.distance(to: p) < $1.box.center.distance(to: p) }
                if let hit { onSelect(hit) }
            }
        }
    }
}

struct TeamSetupBanner: View {
    let state: TeamModelState
    let ourTeam: TeamCluster?
    let onChooseOurTeam: (TeamCluster) -> Void

    var body: some View {
        Group {
            switch state {
            case let .learning(n, needed):
                Label("Learning kit colours… \(min(100, n * 100 / max(needed, 1)))%", systemImage: "paintpalette")
            case .ready:
                if let ourTeam {
                    Label("Your team: \(ourTeam.displayName)", systemImage: "checkmark.circle")
                        .foregroundStyle(ourTeam.color)
                } else {
                    HStack {
                        Text("Which boxes are your team?")
                        Button("Team A") { onChooseOurTeam(.teamA) }.tint(TeamCluster.teamA.color)
                        Button("Team B") { onChooseOurTeam(.teamB) }.tint(TeamCluster.teamB.color)
                    }
                    .buttonStyle(.borderedProminent)
                }
            case let .failed(msg):
                Label(msg, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
            }
        }
        .font(.caption)
        .padding(8)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Coach correction for one track. Nothing here changes automatically.
struct TrackCorrectionView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var pipeline: AnalysisPipeline
    @Environment(\.dismiss) private var dismiss
    let person: TrackedPerson
    @State private var players: [Player] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Tracking ID", value: "#\(person.trackID)")
                    LabeledContent("Detected as", value: person.label.rawValue)
                    LabeledContent("Team", value: teamText)
                } footer: {
                    Text("Tracking IDs are anonymous and can change after occlusions. Linking a player here is your decision; TactiQ never identifies players by itself.")
                }
                Section("Correct team") {
                    ForEach([TeamCluster.teamA, .teamB, .other], id: \.self) { c in
                        Button(c.displayName) {
                            pipeline.setTeam(c, forTrack: person.trackID, ourTeam: app.ourTeamCluster)
                            dismiss()
                        }.foregroundStyle(c.color)
                    }
                }
                Section("Link to player") {
                    if players.isEmpty { Text("No squad loaded for this match.").foregroundStyle(.secondary) }
                    ForEach(players) { p in
                        Button {
                            pipeline.link(trackID: person.trackID, toPlayer: p.id)
                            dismiss()
                        } label: {
                            HStack {
                                Text(p.shirtNumber.map { "\($0)" } ?? "–").frame(width: 30)
                                Text(p.displayName)
                                if person.playerID == p.id { Spacer(); Image(systemName: "checkmark") }
                            }
                        }
                    }
                    if person.playerID != nil {
                        Button("Remove link", role: .destructive) {
                            pipeline.link(trackID: person.trackID, toPlayer: nil); dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Player #\(person.trackID)")
            .toolbar { Button("Done") { dismiss() } }
            .task {
                if let m = app.currentMatch, let team = app.teams.first(where: { $0.id == m.teamID }) {
                    players = await app.players(of: team)
                }
            }
        }
    }

    private var teamText: String {
        guard let t = person.team else { return "Unknown" }
        let src = person.teamByCoach ? "set by you" : String(format: "%.0f%% confidence", person.teamConfidence * 100)
        return "\(t.displayName) (\(src))"
    }
}

struct MatchSetupView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var teamID: UUID?
    @State private var opponent = ""
    @State private var venue = ""

    var body: some View {
        NavigationStack {
            Form {
                if app.teams.isEmpty {
                    Text("Create a team first in the Teams tab.").foregroundStyle(.secondary)
                } else {
                    Picker("Your team", selection: $teamID) {
                        Text("Choose…").tag(UUID?.none)
                        ForEach(app.teams) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    TextField("Opponent", text: $opponent)
                    TextField("Venue (optional)", text: $venue)
                }
                Section {
                    Text("Place the iPhone on an elevated tripod near the halfway line, in landscape, with the whole pitch in view.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Prepare match")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        guard let team = app.teams.first(where: { $0.id == teamID }) else { return }
                        Task {
                            await app.prepareMatch(team: team, opponent: opponent.trimmingCharacters(in: .whitespaces),
                                                   venue: venue.isEmpty ? nil : venue)
                            dismiss()
                        }
                    }
                    .disabled(teamID == nil || opponent.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { teamID = app.currentMatch?.teamID ?? app.teams.first?.id }
        }
    }
}
