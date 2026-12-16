import Foundation
import TactiQCore

/// Buffers tracking output for one analysis session and writes it to SQLite
/// in one transaction per second (tech doc: batched writes). Analysis-queue confined.
final class TrackRecorder {
    let sessionID: UUID
    private let db: AppDatabase
    private var trackUUIDs: [Int: UUID] = [:]
    private var firstSeen: [Int: Double] = [:]
    private var lastSeen: [Int: Double] = [:]
    private var teams: [Int: (TeamSideCode?, Double)] = [:]
    private var samples: [TrackSampleRow] = []
    private var balls: [BallSampleRow] = []
    private var lastFlush: Double = 0

    init(sessionID: UUID, db: AppDatabase) {
        self.sessionID = sessionID
        self.db = db
    }

    func uuid(forTrack id: Int) -> UUID {
        if let u = trackUUIDs[id] { return u }
        let u = UUID(); trackUUIDs[id] = u; return u
    }

    func record(_ s: TrackingSnapshot, pitchPoint: (BoundingBox) -> Point2D?) {
        for p in s.people {
            let u = uuid(forTrack: p.trackID)
            if firstSeen[p.trackID] == nil { firstSeen[p.trackID] = s.t }
            lastSeen[p.trackID] = s.t
            teams[p.trackID] = (Self.side(p.team, ours: s.ourTeam, label: p.label), p.teamConfidence)
            samples.append(TrackSampleRow(trackUUID: u, t: s.t, box: p.box, pitch: pitchPoint(p.box),
                                          velocity: p.velocity, confidence: p.confidence, isPredicted: p.isPredicted))
        }
        let ballBox = s.ball.position.map { BoundingBox(centerX: $0.x, centerY: $0.y, width: 1, height: 0) }
        balls.append(BallSampleRow(t: s.t, box: ballBox, pitch: ballBox.flatMap(pitchPoint),
                                   confidence: s.ball.confidence, state: s.ball.state))
        if s.t - lastFlush >= 1 { flush(); lastFlush = s.t }
    }

    static func side(_ c: TeamCluster?, ours: TeamCluster?, label: DetectionClass) -> TeamSideCode? {
        if label == .referee { return .referee }
        guard let c else { return nil }
        switch c {
        case .other: return .unknown
        case .teamA, .teamB:
            guard let ours else { return .unknown } // coach has not said which kit is theirs
            return c == ours ? .home : .away
        }
    }

    func flush(then after: (@Sendable (AppDatabase) async throws -> Void)? = nil) {
        let rows = samples, ballRows = balls
        samples = []; balls = []
        let tracks = trackUUIDs.compactMap { (tid, u) -> (UUID, Int, TeamSideCode?, Double?, Double, Double)? in
            guard let f = firstSeen[tid], let l = lastSeen[tid] else { return nil }
            return (u, tid, teams[tid]?.0, teams[tid]?.1, f, l)
        }
        let session = sessionID, db = db
        Task.detached(priority: .utility) {
            try? await db.writeTracking(session: session, tracks: tracks, samples: rows, balls: ballRows)
            try? await after?(db)
        }
    }

    func coachSetTeam(trackID: Int, side: TeamSideCode) {
        let u = uuid(forTrack: trackID)
        flush { try await $0.setTrackTeamByCoach(u, side: side) }
    }

    func coachLink(trackID: Int, playerID: UUID?) {
        let u = uuid(forTrack: trackID)
        flush { try await $0.linkTrack(u, toPlayer: playerID) }
    }
}
