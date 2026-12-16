import SwiftUI
import TactiQCore

/// Formation builder and lineup for one match (Module D). The plan is the
/// coach's intended formation that later analysis compares against.
struct MatchPlanView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let match: Match

    @State private var template: FormationTemplate
    @State private var assignments: [Int: UUID] = [:]     // slot index → player
    @State private var substitutes: Set<UUID> = []
    @State private var players: [Player] = []
    @State private var attacking = ""
    @State private var defensive = ""
    @State private var pickingSlot: FormationSlot?
    @State private var dragging: Int?

    init(match: Match) {
        self.match = match
        _template = State(initialValue: FormationTemplate.presets(for: match.format).first!)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Formation") {
                    Picker("Shape", selection: Binding(get: { template.name }, set: { name in
                        if let t = FormationTemplate.presets(for: match.format).first(where: { $0.name == name }) {
                            template = t
                            assignments = assignments.filter { $0.key < t.slots.count }
                        }
                    })) {
                        ForEach(FormationTemplate.presets(for: match.format)) { Text($0.name).tag($0.name) }
                        if !FormationTemplate.presets.contains(where: { $0.name == template.name }) {
                            Text(template.name).tag(template.name)
                        }
                    }
                    pitch.frame(height: 260).listRowInsets(EdgeInsets())
                    Text("Drag a position to adjust it (makes the formation custom). Tap a position to pick its player.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Substitutes") {
                    let benched = players.filter { !assignments.values.contains($0.id) }
                    if benched.isEmpty { Text("Everyone is in the starting line-up.").foregroundStyle(.secondary) }
                    ForEach(benched) { p in
                        Toggle(p.displayName, isOn: Binding(get: { substitutes.contains(p.id) },
                                                            set: { if $0 { substitutes.insert(p.id) } else { substitutes.remove(p.id) } }))
                    }
                }
                Section("Instructions") {
                    TextField("Attacking instructions", text: $attacking, axis: .vertical)
                    TextField("Defensive instructions", text: $defensive, axis: .vertical)
                }
            }
            .navigationTitle("Match plan vs \(match.opponent)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
            .sheet(item: $pickingSlot) { slot in
                NavigationStack {
                    List {
                        Button("Empty") { assignments[slot.index] = nil; pickingSlot = nil }
                        ForEach(players) { p in
                            Button {
                                assignments = assignments.filter { $0.value != p.id }
                                assignments[slot.index] = p.id
                                substitutes.remove(p.id)
                                pickingSlot = nil
                            } label: {
                                HStack {
                                    Text(p.displayName)
                                    Spacer()
                                    Text(p.primaryPosition ?? "").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .navigationTitle(slot.role)
                }
                .presentationDetents([.medium])
            }
            .task { await load() }
        }
    }

    private var pitch: some View {
        GeometryReader { geo in
            let dims = PitchDimensions(length: 1, width: 0.65, centreCircleRadius: 0.087,
                                       penaltyAreaDepth: 0.157, penaltyAreaWidth: 0.384)  // drawing only
            let g = PitchGeometry(dims: dims, in: geo.size)
            ZStack {
                Canvas { ctx, _ in g.draw(in: &ctx) }
                ForEach(template.slots) { slot in
                    let pt = g.point(Point2D(x: slot.x, y: slot.y * dims.width))
                    let name = assignments[slot.index].flatMap { id in players.first { $0.id == id } }
                    VStack(spacing: 2) {
                        Circle().fill(name == nil ? Color.gray : Theme.accent).frame(width: 30, height: 30)
                            .overlay(Text(name?.shirtNumber.map(String.init) ?? slot.role).font(.caption2.bold()).foregroundStyle(.black))
                        Text(name?.firstName ?? slot.role).font(.caption2).lineLimit(1)
                    }
                    .frame(width: 64)
                    .position(pt)
                    .onTapGesture { pickingSlot = slot }
                    .gesture(DragGesture().onChanged { v in
                        let p = g.pitch(v.location)
                        if let i = template.slots.firstIndex(where: { $0.index == slot.index }) {
                            template.slots[i].x = min(1, max(0, p.x))
                            template.slots[i].y = min(1, max(0, p.y / dims.width))
                            if !template.name.hasSuffix(" (custom)") { template.name += " (custom)" }
                        }
                    })
                }
            }
        }
    }

    private func load() async {
        if let team = app.teams.first(where: { $0.id == match.teamID }) { players = await app.players(of: team) }
        guard let plan = await app.matchPlan(for: match) else { return }
        if let fid = plan.formationID, let f = await app.formation(id: fid) { template = f.template }
        attacking = plan.attacking ?? ""; defensive = plan.defensive ?? ""
        for e in plan.lineup {
            if e.role == .starter, let s = e.slotIndex { assignments[s] = e.playerID } else if e.role == .substitute { substitutes.insert(e.playerID) }
        }
    }

    private func save() async {
        var lineup = assignments.map { slot, pid in
            LineupEntry(playerID: pid, role: .starter, slotIndex: slot, roleCode: template.slots.first { $0.index == slot }?.role)
        }
        lineup += substitutes.map { LineupEntry(playerID: $0, role: .substitute) }
        if await app.saveMatchPlan(match: match, template: template, attacking: attacking.isEmpty ? nil : attacking,
                                   defensive: defensive.isEmpty ? nil : defensive, lineup: lineup) {
            dismiss()
        }
    }
}
