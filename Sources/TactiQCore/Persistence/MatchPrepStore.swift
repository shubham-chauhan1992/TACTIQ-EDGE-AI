import Foundation

public struct SavedFormation: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var teamID: UUID?
    public var template: FormationTemplate
    public var isPreset: Bool
}

public enum LineupRole: String, Codable, Sendable { case starter, substitute }

public struct LineupEntry: Sendable, Equatable, Codable {
    public var playerID: UUID
    public var role: LineupRole
    public var slotIndex: Int?
    public var roleCode: String?
    public var instructions: String?

    public init(playerID: UUID, role: LineupRole, slotIndex: Int? = nil, roleCode: String? = nil, instructions: String? = nil) {
        self.playerID = playerID; self.role = role; self.slotIndex = slotIndex
        self.roleCode = roleCode; self.instructions = instructions
    }
}

public struct MatchEventRecord: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let matchID: UUID
    public let tVideo: Double
    public let kind: String
    public let payload: String?
}

public enum LineupError: Error, Equatable, CustomStringConvertible {
    case tooManyStarters(Int, allowed: Int)
    case slotUsedTwice(Int)
    public var description: String {
        switch self {
        case let .tooManyStarters(n, a): return "\(n) starters selected; this format allows \(a)."
        case let .slotUsedTwice(s): return "Two players are assigned to position \(s)."
        }
    }
}

extension TactiQStore {
    // MARK: Formations

    @discardableResult
    public func saveFormation(id: UUID = UUID(), teamID: UUID?, template: FormationTemplate, isPreset: Bool = false) throws -> UUID {
        try db.transaction {
            try db.run("""
                INSERT INTO formations (id, team_id, name, format, is_preset, created_at) VALUES (?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, format = excluded.format
                """, [id, teamID, template.name, template.format.rawValue, isPreset, Date()])
            try db.run("DELETE FROM formation_slots WHERE formation_id = ?", [id])
            try db.batch("INSERT INTO formation_slots (id, formation_id, slot_index, role_code, x, y) VALUES (?,?,?,?,?,?)",
                         template.slots.map { [UUID(), id, $0.index, $0.role, $0.x, $0.y] as [SQLBindable] })
        }
        return id
    }

    public func formation(id: UUID) throws -> SavedFormation? {
        guard let r = try db.query("SELECT * FROM formations WHERE id = ?", [id]).first,
              let name = r.string("name"), let fmt = r.string("format").flatMap(TeamFormat.init(rawValue:)) else { return nil }
        let slots = try db.query("SELECT * FROM formation_slots WHERE formation_id = ? ORDER BY slot_index", [id]).compactMap { s -> FormationSlot? in
            guard let i = s.int("slot_index"), let role = s.string("role_code"), let x = s.double("x"), let y = s.double("y") else { return nil }
            return FormationSlot(index: i, role: role, x: x, y: y)
        }
        return SavedFormation(id: id, teamID: r.uuid("team_id"), template: FormationTemplate(name: name, format: fmt, slots: slots),
                              isPreset: r.bool("is_preset") ?? false)
    }

    public func formations(teamID: UUID) throws -> [SavedFormation] {
        try db.query("SELECT id FROM formations WHERE team_id = ? ORDER BY created_at DESC", [teamID])
            .compactMap { $0.uuid("id") }.compactMap { try formation(id: $0) }
    }

    // MARK: Match preparation

    /// Stores the intended formation, instructions and lineup for a match, replacing any previous lineup.
    public func saveMatchPlan(matchID: UUID, formationID: UUID?, attackingInstructions: String?,
                              defensiveInstructions: String?, lineup: [LineupEntry], format: TeamFormat) throws {
        let starters = lineup.filter { $0.role == .starter }
        guard starters.count <= format.playersOnPitch else {
            throw LineupError.tooManyStarters(starters.count, allowed: format.playersOnPitch)
        }
        var used = Set<Int>()
        for s in starters { if let i = s.slotIndex { if used.contains(i) { throw LineupError.slotUsedTwice(i) }; used.insert(i) } }
        try db.transaction {
            try db.run("""
                UPDATE matches SET intended_formation_id = ?, attacking_instructions = ?, defensive_instructions = ?, updated_at = ?
                WHERE id = ?
                """, [formationID, attackingInstructions, defensiveInstructions, Date(), matchID])
            try db.run("DELETE FROM match_lineups WHERE match_id = ?", [matchID])
            try db.batch("""
                INSERT INTO match_lineups (id, match_id, player_id, role, slot_index, role_code, instructions)
                VALUES (?,?,?,?,?,?,?)
                """, lineup.map { [UUID(), matchID, $0.playerID, $0.role.rawValue, $0.slotIndex, $0.roleCode, $0.instructions] as [SQLBindable] })
        }
    }

    public func matchPlan(matchID: UUID) throws -> (formationID: UUID?, attacking: String?, defensive: String?, lineup: [LineupEntry]) {
        let m = try db.query("SELECT intended_formation_id, attacking_instructions, defensive_instructions FROM matches WHERE id = ?", [matchID]).first
        let lineup = try db.query("SELECT * FROM match_lineups WHERE match_id = ?", [matchID]).compactMap { r -> LineupEntry? in
            guard let p = r.uuid("player_id"), let role = r.string("role").flatMap(LineupRole.init(rawValue:)) else { return nil }
            return LineupEntry(playerID: p, role: role, slotIndex: r.int("slot_index"), roleCode: r.string("role_code"),
                               instructions: r.string("instructions"))
        }
        return (m?.uuid("intended_formation_id"), m?.string("attacking_instructions"), m?.string("defensive_instructions"), lineup)
    }

    // MARK: Events and calibration

    public func addMatchEvent(matchID: UUID, tVideo: Double, kind: String, clock: String?, payload: String? = nil,
                              source: String = "coach") throws {
        try db.run("""
            INSERT INTO match_events (id, match_id, t_video, match_clock, kind, payload, source, created_at)
            VALUES (?,?,?,?,?,?,?,?)
            """, [UUID(), matchID, tVideo, clock, kind, payload, source, Date()])
    }

    public func matchEvents(matchID: UUID) throws -> [MatchEventRecord] {
        try db.query("SELECT * FROM match_events WHERE match_id = ? ORDER BY t_video", [matchID]).compactMap { r in
            guard let id = r.uuid("id"), let t = r.double("t_video"), let k = r.string("kind") else { return nil }
            return MatchEventRecord(id: id, matchID: matchID, tVideo: t, kind: k, payload: r.string("payload"))
        }
    }

    public func saveCalibration(_ c: PitchCalibration, matchID: UUID, fromT: Double) throws {
        let kp = c.points.map { ["name": $0.key.rawValue, "image": [$0.value.x, $0.value.y], "pitch": [$0.key.position(in: c.dimensions).x, $0.key.position(in: c.dimensions).y]] as [String: Any] }
        let kpJSON = String(data: try JSONSerialization.data(withJSONObject: kp), encoding: .utf8) ?? "[]"
        let hJSON = String(data: try JSONEncoder().encode(c.homography.m), encoding: .utf8) ?? "[]"
        try db.transaction {
            try db.run("UPDATE camera_calibrations SET t_video_to = ? WHERE match_id = ? AND t_video_to IS NULL", [fromT, matchID])
            try db.run("""
                INSERT INTO camera_calibrations (id, match_id, t_video_from, image_width, image_height, homography, keypoints,
                                                 reprojection_error_px, created_at)
                VALUES (?,?,?,?,?,?,?,?,?)
                """, [UUID(), matchID, fromT, Int(c.imageSize.width), Int(c.imageSize.height), hJSON, kpJSON, c.meanErrorMetres, Date()])
            try db.run("UPDATE matches SET pitch_length_m = ?, pitch_width_m = ? WHERE id = ?",
                       [c.dimensions.length, c.dimensions.width, matchID])
        }
    }

    // MARK: Reports

    public func saveReport(matchID: UUID, kind: String, engineVersion: String, content: Data) throws {
        try db.run("""
            INSERT INTO match_reports (id, match_id, kind, generated_at, engine_version, content) VALUES (?,?,?,?,?,?)
            """, [UUID(), matchID, kind, Date(), engineVersion, String(data: content, encoding: .utf8) ?? "{}"])
    }

    public func latestReport(matchID: UUID, kind: String) throws -> Data? {
        try db.query("SELECT content FROM match_reports WHERE match_id = ? AND kind = ? ORDER BY generated_at DESC LIMIT 1",
                     [matchID, kind]).first?.string("content")?.data(using: .utf8)
    }

    /// All observed samples with pitch positions for a match, joined with their track's team and player link.
    public func pitchSamples(matchID: UUID) throws -> [PitchSample] {
        try db.query("""
            SELECT s.t_video, s.pitch_x, s.pitch_y, t.tracker_id, t.team_side, t.player_id, t.id AS track_uuid
            FROM track_samples s JOIN tracks t ON s.track_id = t.id JOIN analysis_sessions a ON t.session_id = a.id
            WHERE a.match_id = ? AND s.is_predicted = 0 AND s.pitch_x IS NOT NULL
            ORDER BY s.t_video
            """, [matchID]).compactMap { r in
            guard let t = r.double("t_video"), let x = r.double("pitch_x"), let y = r.double("pitch_y"),
                  let track = r.uuid("track_uuid") else { return nil }
            return PitchSample(t: t, position: Point2D(x: x, y: y), trackID: track,
                               side: r.string("team_side").flatMap(TeamSideCode.init(rawValue:)), playerID: r.uuid("player_id"))
        }
    }
}

public struct PitchSample: Sendable, Equatable {
    public let t: Double
    public let position: Point2D
    public let trackID: UUID
    public let side: TeamSideCode?
    public let playerID: UUID?
    public init(t: Double, position: Point2D, trackID: UUID, side: TeamSideCode?, playerID: UUID?) {
        self.t = t; self.position = position; self.trackID = trackID; self.side = side; self.playerID = playerID
    }
}
