import Foundation

/// One row for `track_samples`, buffered in memory and batch-written.
public struct TrackSampleRow: Sendable, Equatable {
    public let trackUUID: UUID
    public let t: Double
    public let box: BoundingBox
    public let pitch: Point2D?
    public let velocity: Point2D
    public let confidence: Double
    public let isPredicted: Bool

    public init(trackUUID: UUID, t: Double, box: BoundingBox, pitch: Point2D?, velocity: Point2D,
                confidence: Double, isPredicted: Bool) {
        self.trackUUID = trackUUID; self.t = t; self.box = box; self.pitch = pitch
        self.velocity = velocity; self.confidence = confidence; self.isPredicted = isPredicted
    }
}

public struct BallSampleRow: Sendable, Equatable {
    public let t: Double
    public let box: BoundingBox?
    public let pitch: Point2D?
    public let confidence: Double
    public let state: BallState

    public init(t: Double, box: BoundingBox?, pitch: Point2D?, confidence: Double, state: BallState) {
        self.t = t; self.box = box; self.pitch = pitch; self.confidence = confidence; self.state = state
    }
}

public enum TeamSideCode: String, Codable, Sendable, CaseIterable { case home, away, referee, unknown }

public struct StoredTrack: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let trackerID: Int
    public let teamSide: TeamSideCode?
    public let teamConfidence: Double?
    public let teamSource: String?
    public let playerID: UUID?
    public let firstT: Double
    public let lastT: Double
}

extension TactiQStore {
    public func createAnalysisSession(id: UUID = UUID(), matchID: UUID, detectorModelID: UUID?,
                                      mode: String = "live", computeUnits: String?) throws -> UUID {
        try db.run("""
            INSERT INTO analysis_sessions (id, match_id, detector_model_id, mode, started_at, compute_units)
            VALUES (?,?,?,?,?,?)
            """, [id, matchID, detectorModelID, mode, Date(), computeUnits])
        return id
    }

    public func finishAnalysisSession(_ id: UUID, framesOffered: Int, framesAnalysed: Int,
                                      meanInferenceMs: Double, p95InferenceMs: Double) throws {
        try db.run("""
            UPDATE analysis_sessions SET ended_at = ?, frames_offered = ?, frames_analysed = ?,
                mean_inference_ms = ?, p95_inference_ms = ? WHERE id = ?
            """, [Date(), framesOffered, framesAnalysed, meanInferenceMs, p95InferenceMs, id])
    }

    /// Inserts or extends a track row. Team data from the model never
    /// overwrites a coach correction.
    public func upsertTrack(id: UUID, sessionID: UUID, trackerID: Int, teamSide: TeamSideCode?,
                            teamConfidence: Double?, firstT: Double, lastT: Double) throws {
        try db.run("""
            INSERT INTO tracks (id, session_id, tracker_id, team_side, team_confidence, team_source, first_t, last_t)
            VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET last_t = excluded.last_t,
                team_side = CASE WHEN tracks.team_source = 'coach' THEN tracks.team_side ELSE excluded.team_side END,
                team_confidence = CASE WHEN tracks.team_source = 'coach' THEN tracks.team_confidence ELSE excluded.team_confidence END,
                team_source = CASE WHEN tracks.team_source = 'coach' THEN 'coach' ELSE excluded.team_source END
            """, [id, sessionID, trackerID, teamSide?.rawValue, teamConfidence,
                  teamSide == nil ? nil : "model", firstT, lastT])
    }

    public func setTrackTeamByCoach(_ trackID: UUID, side: TeamSideCode) throws {
        try db.run("UPDATE tracks SET team_side = ?, team_confidence = 1, team_source = 'coach' WHERE id = ?",
                    [side.rawValue, trackID])
    }

    /// Links a track to a roster player. Only ever called from a coach action.
    public func linkTrack(_ trackID: UUID, toPlayer playerID: UUID?) throws {
        try db.run("UPDATE tracks SET player_id = ?, identity_source = ? WHERE id = ?",
                    [playerID, playerID == nil ? nil : "coach", trackID])
    }

    public func insertTrackSamples(_ rows: [TrackSampleRow]) throws {
        try db.batch("""
            INSERT INTO track_samples (track_id, t_video, box_x, box_y, box_w, box_h, pitch_x, pitch_y, vx, vy,
                                       confidence, is_predicted)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
            """, rows.map { r in
                [r.trackUUID, r.t, r.box.x, r.box.y, r.box.width, r.box.height, r.pitch?.x, r.pitch?.y,
                 r.velocity.x, r.velocity.y, r.confidence, r.isPredicted] as [SQLBindable]
            })
    }

    public func insertBallSamples(_ rows: [BallSampleRow], sessionID: UUID) throws {
        try db.batch("""
            INSERT INTO ball_samples (session_id, t_video, box_x, box_y, box_w, box_h, pitch_x, pitch_y, confidence, state)
            VALUES (?,?,?,?,?,?,?,?,?,?)
            """, rows.map { r in
                [sessionID, r.t, r.box?.x, r.box?.y, r.box?.width, r.box?.height, r.pitch?.x, r.pitch?.y,
                 r.confidence, r.state.rawValue] as [SQLBindable]
            })
    }

    public func tracks(sessionID: UUID) throws -> [StoredTrack] {
        try db.query("SELECT * FROM tracks WHERE session_id = ? ORDER BY tracker_id", [sessionID]).compactMap { r in
            guard let id = r.uuid("id"), let tid = r.int("tracker_id"), let f = r.double("first_t"),
                  let l = r.double("last_t") else { return nil }
            return StoredTrack(id: id, trackerID: tid, teamSide: r.string("team_side").flatMap(TeamSideCode.init(rawValue:)),
                               teamConfidence: r.double("team_confidence"), teamSource: r.string("team_source"),
                               playerID: r.uuid("player_id"), firstT: f, lastT: l)
        }
    }

    /// Pitch positions (metres) of observed (not predicted) samples for a set of tracks, for heatmaps.
    public func pitchPositions(trackIDs: [UUID], from t0: Double = -.infinity, to t1: Double = .infinity) throws -> [Point2D] {
        var out: [Point2D] = []
        for id in trackIDs {
            let rows = try db.query("""
                SELECT pitch_x, pitch_y FROM track_samples
                WHERE track_id = ? AND is_predicted = 0 AND pitch_x IS NOT NULL AND t_video >= ? AND t_video <= ?
                """, [id, t0, t1])
            out += rows.compactMap { r in
                guard let x = r.double("pitch_x"), let y = r.double("pitch_y") else { return nil }
                return Point2D(x: x, y: y)
            }
        }
        return out
    }

    public func analysisSessions(matchID: UUID) throws -> [UUID] {
        try db.query("SELECT id FROM analysis_sessions WHERE match_id = ? ORDER BY started_at", [matchID])
            .compactMap { $0.uuid("id") }
    }
}
