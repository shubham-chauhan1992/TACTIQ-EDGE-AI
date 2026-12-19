import Foundation
import SwiftUI
import UIKit
import TactiQCore

/// Runs the live suggestion engine on the recording phone during a match.
/// Snapshots come from the tracking pipeline; cards are saved as they are raised.
@MainActor
final class LiveSuggestionController: ObservableObject {
    /// The newest card the coach has not answered yet.
    @Published private(set) var current: LiveSuggestionCard?
    @Published private(set) var cards: [LiveSuggestionCard] = []
    @Published private(set) var status: LiveSuggestionStatus = .notStarted
    /// Why suggestions can't run at all right now (no calibration, no team colour…), shown instead of a status.
    @Published private(set) var blocker: String?
    @Published var settings: SuggestionSettings {
        didSet {
            engine?.settings = settings
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
        }
    }

    private static let settingsKey = "liveSuggestionSettings"
    private var engine: LiveSuggestionEngine?
    private var matchID: UUID?
    private var db: AppDatabase?
    private var format: TeamFormat = .elevenASide
    private var attacksRight = true
    private var lineupSlots: [UUID: Int] = [:]
    private var names: [UUID: String] = [:]
    private var intended: FormationTemplate?
    private var lastIngest: Double = -.infinity

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(SuggestionSettings.self, from: data) {
            settings = s
        } else {
            settings = SuggestionSettings()
        }
    }

    /// Loads the plan for a match. Call before kick-off.
    func prepare(match: Match, db: AppDatabase, intended: FormationTemplate?, lineup: [LineupEntry], names: [UUID: String]) {
        matchID = match.id; self.db = db; format = match.format
        self.intended = intended; self.names = names
        lineupSlots = Dictionary(lineup.compactMap { e in e.slotIndex.map { (e.playerID, $0) } }, uniquingKeysWith: { a, _ in a })
        engine = nil
        cards = []; current = nil; status = .notStarted
    }

    /// Kick-off of a half. `dims` is the calibrated pitch.
    func startHalf(_ half: Int, at t: Double, attacksRight: Bool, dims: PitchDimensions) {
        self.attacksRight = attacksRight
        if engine == nil || engine?.dimensions != dims {
            var e = LiveSuggestionEngine(format: format, dimensions: dims, intended: intended, settings: settings)
            e.setPlayerNames(names)
            engine = e
        }
        engine?.startHalf(half, at: t)
        status = engine?.status ?? .notStarted
        lastIngest = -.infinity
    }

    /// Half-time or full-time: stop raising cards until the next kick-off.
    func endHalf() {
        engine?.endHalf()
        status = .notStarted
    }

    func linkedPlayersCount() -> Int { lineupSlots.count }

    /// GoPro feed lost: show the pause. Missing snapshots already count against every rule.
    func markNoFeed() { if engine != nil, status != .notStarted { status = .paused(.noFeed) } }

    /// Newest measured shape (for the viewer summary).
    var latestSample: ShapeSample? { engine?.samples.last { $0.valid } }
    var plannedFormationName: String? { intended?.name }
    var half: Int { engine?.half ?? 0 }

    func unavailableReason(_ type: SuggestionType) -> String? {
        engine?.unavailableReason(type, linkedPlayers: lineupSlots.count)
            ?? (type.needsPlan && intended == nil ? "Needs a planned formation for this match." : nil)
    }

    /// Feeds one tracking snapshot taken while recording (timeline seconds).
    func ingest(_ snap: TrackingSnapshot, ourTeam: TeamCluster?, calibration: PitchCalibration?,
                cameraMoved: Bool, pitchInView: Bool) {
        guard engine != nil, snap.t - lastIngest >= 2 else { return }
        guard let calibration else { blocker = "Calibrate the pitch to start suggestions."; return }
        guard let ourTeam else { blocker = "Choose your team's kit colour to start suggestions."; return }
        blocker = nil
        lastIngest = snap.t
        let dims = calibration.dimensions
        let frame = AttackFrame(dimensions: dims, attacksRight: attacksRight)
        func metres(_ p: Point2D) -> Point2D {
            let n = frame.normalise(p); return Point2D(x: n.x * dims.length, y: n.y * dims.width)
        }
        let people = snap.people.filter { ($0.label == .player || $0.label == .goalkeeper || $0.label == .person) && !$0.isPredicted }
        var own: [SnapshotPlayer] = [], opp: [Point2D] = []
        for p in people {
            guard let pitch = p.pitch, dims.contains(pitch), let team = p.team else { continue }
            if team == ourTeam {
                own.append(SnapshotPlayer(trackID: p.trackID, position: metres(pitch), playerID: p.playerID,
                                          name: p.playerID.flatMap { names[$0] },
                                          plannedSlot: p.playerID.flatMap { lineupSlots[$0] }))
            } else {
                opp.append(metres(pitch))
            }
        }
        let share = min(1, Double(own.count) / Double(format.playersOnPitch))
        let shape = ShapeSnapshot(t: snap.t, own: own, opponents: opp, trackedShare: share,
                                  cameraMoved: cameraMoved, pitchInView: pitchInView)
        guard let card = engine?.ingest(shape) else { status = engine?.status ?? .notStarted; return }
        status = engine?.status ?? .notStarted
        cards = engine?.cards ?? cards
        current = card
        if settings.vibrate { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        save(card)
    }

    func accept(_ id: UUID, at t: Double) {
        engine?.accept(id, at: t)
        resolve(id, .confirmed, at: t)
    }

    func dismiss(_ id: UUID, at t: Double) {
        engine?.dismiss(id, at: t)
        resolve(id, .dismissed, at: t)
    }

    private func resolve(_ id: UUID, _ status: SuggestionStatus, at t: Double) {
        cards = engine?.cards ?? cards
        if current?.id == id { current = nil }
        guard let db else { return }
        Task { try? await db.updateSuggestionStatus(id: id, status: status, resolvedAt: t) }
    }

    private func save(_ card: LiveSuggestionCard) {
        guard let db, let matchID else { return }
        Task { try? await db.saveSuggestion(card, matchID: matchID) }
    }
}

extension LiveSuggestionStatus {
    var message: String? {
        switch self {
        case .notStarted: return "Suggestions start at kick-off."
        case let .warmingUp(s): return "Suggestions start in \(Int((s / 60).rounded(.up))) min (first 5 minutes of each half are quiet)."
        case .active: return nil
        case let .paused(r): return r.message
        }
    }
}
