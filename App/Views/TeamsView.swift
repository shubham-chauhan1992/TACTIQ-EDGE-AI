import SwiftUI
import TactiQCore

struct TeamsView: View {
    @EnvironmentObject var app: AppModel
    @State private var editing: Team?
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                if app.teams.isEmpty {
                    Text("No teams yet. Create your first team to add players.").foregroundStyle(.secondary)
                }
                ForEach(app.teams) { team in
                    NavigationLink { TeamDetailView(team: team) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(team.name).font(.headline)
                            Text([team.ageGroup, team.format.displayName, team.preferredFormation]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { Task { await app.deleteTeam(team.id) } }
                        Button("Edit") { editing = team }
                    }
                }
            }
            .navigationTitle("Teams")
            .toolbar { Button { creating = true } label: { Label("New team", systemImage: "plus") } }
            .sheet(isPresented: $creating) { TeamEditorView(team: nil) }
            .sheet(item: $editing) { TeamEditorView(team: $0) }
        }
    }
}

struct TeamEditorView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var team: Team
    private let isNew: Bool

    static let formations = ["4-3-3", "4-4-2", "4-2-3-1", "3-5-2", "3-4-3", "5-3-2", "2-3-1", "3-2-1", "2-1-2-1"]

    init(team: Team?) {
        _team = State(initialValue: team ?? Team(name: ""))
        isNew = team == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Team") {
                    TextField("Team name", text: $team.name)
                    TextField("Age group (e.g. U12, Senior)", text: binding(\.ageGroup))
                    TextField("Competition", text: binding(\.competition))
                    TextField("Category (e.g. Academy, Sunday league)", text: binding(\.category))
                    Toggle("Youth team (players under 18)", isOn: $team.isYouth)
                }
                Section("Format and tactics") {
                    Picker("Format", selection: $team.format) {
                        ForEach(TeamFormat.allCases) { Text($0.displayName).tag($0) }
                    }
                    Picker("Preferred formation", selection: binding(\.preferredFormation)) {
                        Text("Not set").tag("")
                        ForEach(Self.formations, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Playing style", text: binding(\.playingStyle))
                    TextField("Tactical philosophy", text: binding(\.tacticalPhilosophy), axis: .vertical)
                }
                if team.isYouth {
                    Section {
                        Text("Youth team: record parental consent for each player before filming. Video and data stay on this iPhone.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(isNew ? "New team" : "Edit team")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        team.updatedAt = Date()
                        Task { await app.save(team); dismiss() }
                    }
                    .disabled(team.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func binding(_ kp: WritableKeyPath<Team, String?>) -> Binding<String> {
        Binding(get: { team[keyPath: kp] ?? "" },
                set: { team[keyPath: kp] = $0.isEmpty ? nil : $0 })
    }
}

struct TeamDetailView: View {
    @EnvironmentObject var app: AppModel
    let team: Team
    @State private var players: [Player] = []
    @State private var addingPlayer = false

    var body: some View {
        List {
            Section("Squad (\(players.count))") {
                if players.isEmpty { Text("No players yet.").foregroundStyle(.secondary) }
                ForEach(players) { p in
                    NavigationLink { PlayerProfileView(player: p) } label: {
                        HStack {
                            Text(p.shirtNumber.map { "\($0)" } ?? "–")
                                .font(.headline.monospacedDigit()).frame(width: 36)
                            VStack(alignment: .leading) {
                                Text(p.displayName)
                                if let pos = p.primaryPosition { Text(pos).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                .onDelete { idx in
                    let ids = idx.map { players[$0].id }
                    Task { for id in ids { await app.deletePlayer(id) }; await refresh() }
                }
            }
            Section {
                UnavailableBanner(title: "Formation builder",
                                  message: "The drag-and-drop formation builder is part of the next milestone.",
                                  systemImage: "clock")
            }
        }
        .navigationTitle(team.name)
        .toolbar { Button { addingPlayer = true } label: { Label("Add player", systemImage: "person.badge.plus") } }
        .sheet(isPresented: $addingPlayer, onDismiss: { Task { await refresh() } }) {
            PlayerEditorView(player: Player(teamID: team.id, firstName: ""), isNew: true)
        }
        .task { await refresh() }
    }

    private func refresh() async { players = await app.players(of: team) }
}

struct PlayerEditorView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var player: Player
    let isNew: Bool
    @State private var shirt = ""

    static let positions = ["GK", "RB", "CB", "LB", "RWB", "LWB", "DM", "CM", "AM", "RM", "LM", "RW", "LW", "ST", "CF"]

    var body: some View {
        NavigationStack {
            Form {
                TextField("First name", text: $player.firstName)
                TextField("Last name", text: Binding(get: { player.lastName ?? "" },
                                                     set: { player.lastName = $0.isEmpty ? nil : $0 }))
                TextField("Shirt number", text: $shirt).keyboardType(.numberPad)
                Picker("Primary position", selection: Binding(get: { player.primaryPosition ?? "" },
                                                              set: { player.primaryPosition = $0.isEmpty ? nil : $0 })) {
                    Text("Not set").tag("")
                    ForEach(Self.positions, id: \.self) { Text($0).tag($0) }
                }
                TextField("Notes", text: Binding(get: { player.notes ?? "" },
                                                 set: { player.notes = $0.isEmpty ? nil : $0 }), axis: .vertical)
            }
            .navigationTitle(isNew ? "New player" : "Edit player")
            .onAppear { shirt = player.shirtNumber.map(String.init) ?? "" }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        player.shirtNumber = Int(shirt)
                        player.updatedAt = Date()
                        Task { await app.save(player); dismiss() }
                    }
                    .disabled(player.firstName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// Coach-entered ratings only. Each save adds a dated rating so development
/// over time is kept; nothing here is generated by the app.
struct PlayerProfileView: View {
    @EnvironmentObject var app: AppModel
    let player: Player
    @State private var ratings: [String: AttributeRating] = [:]
    @State private var editing = false

    var body: some View {
        List {
            Section {
                Text("Ratings are entered by the coach (1–10). TactiQ never invents ratings.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(AttributeCategory.allCases, id: \.self) { cat in
                Section(cat.rawValue.capitalized) {
                    ForEach(cat.attributes, id: \.self) { attr in
                        RatingRow(attribute: attr, rating: ratings[attr]?.rating) { value in
                            Task {
                                await app.addRating(AttributeRating(playerID: player.id, attribute: attr,
                                                                    category: cat, rating: value))
                                ratings = await app.latestRatings(for: player)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(player.displayName)
        .toolbar { Button("Edit") { editing = true } }
        .sheet(isPresented: $editing) { PlayerEditorView(player: player, isNew: false) }
        .task { ratings = await app.latestRatings(for: player) }
    }
}

struct RatingRow: View {
    let attribute: String
    let rating: Int?
    let onSet: (Int) -> Void

    var body: some View {
        HStack {
            Text(Self.title(attribute))
            Spacer()
            Menu {
                ForEach(1...10, id: \.self) { v in Button("\(v)") { onSet(v) } }
            } label: {
                Text(rating.map(String.init) ?? "Rate")
                    .font(.headline.monospacedDigit())
                    .frame(minWidth: 44, minHeight: 32)
                    .foregroundStyle(rating == nil ? Color.secondary : Theme.accent)
            }
        }
    }

    static func title(_ camel: String) -> String {
        camel.reduce(into: "") { out, ch in
            if ch.isUppercase { out += " " + ch.lowercased() } else { out.append(ch) }
        }.capitalized
    }
}
