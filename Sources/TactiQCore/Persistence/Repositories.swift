import Foundation

private func jsonString<T: Encodable>(_ v: T) -> String {
    (try? String(data: JSONEncoder().encode(v), encoding: .utf8)) ?? "[]"
}

private func jsonArray(_ s: String?) -> [String] {
    guard let s, let d = s.data(using: .utf8) else { return [] }
    return (try? JSONDecoder().decode([String].self, from: d)) ?? []
}

public enum RepositoryError: Error, Equatable, CustomStringConvertible {
    case invalidRating(Int)
    case emptyName
    case evidenceRequiresMatch

    public var description: String {
        switch self {
        case let .invalidRating(r): return "Rating \(r) is outside 1-10."
        case .emptyName: return "Name must not be empty."
        case .evidenceRequiresMatch: return "Evidence-based ratings must reference the match they come from."
        }
    }
}

/// Typed access to the TactiQ database. Thin and synchronous: callers decide
/// which thread or actor runs it.
public struct TactiQStore: Sendable {
    public let db: SQLiteDatabase

    public init(db: SQLiteDatabase) throws {
        self.db = db
        try TactiQSchema.migrate(db)
    }

    /// Opens the store at a file path, applying migrations.
    public static func open(at path: String) throws -> TactiQStore {
        try TactiQStore(db: SQLiteDatabase(path: path))
    }

    // MARK: Teams

    public func save(_ t: Team) throws {
        guard !t.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw RepositoryError.emptyName }
        try db.run("""
            INSERT INTO teams (id, name, age_group, competition, category, format, preferred_formation,
                               playing_style, tactical_philosophy, is_youth, created_at, updated_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET name=excluded.name, age_group=excluded.age_group,
                competition=excluded.competition, category=excluded.category, format=excluded.format,
                preferred_formation=excluded.preferred_formation, playing_style=excluded.playing_style,
                tactical_philosophy=excluded.tactical_philosophy, is_youth=excluded.is_youth,
                updated_at=excluded.updated_at
            """, [t.id, t.name, t.ageGroup, t.competition, t.category, t.format.rawValue,
                  t.preferredFormation, t.playingStyle, t.tacticalPhilosophy, t.isYouth,
                  t.createdAt, t.updatedAt])
    }

    public func teams() throws -> [Team] {
        try db.query("SELECT * FROM teams ORDER BY name COLLATE NOCASE").compactMap(Self.team)
    }

    public func deleteTeam(_ id: UUID) throws { try db.run("DELETE FROM teams WHERE id = ?", [id]) }

    static func team(_ r: SQLRow) -> Team? {
        guard let id = r.uuid("id"), let name = r.string("name"),
              let format = r.string("format").flatMap(TeamFormat.init(rawValue:)) else { return nil }
        return Team(id: id, name: name, ageGroup: r.string("age_group"), competition: r.string("competition"),
                    category: r.string("category"), format: format,
                    preferredFormation: r.string("preferred_formation"), playingStyle: r.string("playing_style"),
                    tacticalPhilosophy: r.string("tactical_philosophy"), isYouth: r.bool("is_youth") ?? false,
                    createdAt: r.date("created_at") ?? Date(), updatedAt: r.date("updated_at") ?? Date())
    }

    // MARK: Players

    public func save(_ p: Player) throws {
        guard !p.firstName.trimmingCharacters(in: .whitespaces).isEmpty else { throw RepositoryError.emptyName }
        try db.run("""
            INSERT INTO players (id, team_id, first_name, last_name, shirt_number, primary_position,
                                 preferred_roles, notes, created_at, updated_at)
            VALUES (?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET team_id=excluded.team_id, first_name=excluded.first_name,
                last_name=excluded.last_name, shirt_number=excluded.shirt_number,
                primary_position=excluded.primary_position, preferred_roles=excluded.preferred_roles,
                notes=excluded.notes, updated_at=excluded.updated_at
            """, [p.id, p.teamID, p.firstName, p.lastName, p.shirtNumber, p.primaryPosition,
                  jsonString(p.preferredRoles), p.notes, p.createdAt, p.updatedAt])
    }

    public func players(teamID: UUID) throws -> [Player] {
        try db.query("SELECT * FROM players WHERE team_id = ? ORDER BY shirt_number, first_name", [teamID])
            .compactMap(Self.player)
    }

    public func playerCount() throws -> Int {
        try db.query("SELECT COUNT(*) AS n FROM players").first?.int("n") ?? 0
    }

    public func deletePlayer(_ id: UUID) throws { try db.run("DELETE FROM players WHERE id = ?", [id]) }

    static func player(_ r: SQLRow) -> Player? {
        guard let id = r.uuid("id"), let team = r.uuid("team_id"), let first = r.string("first_name") else { return nil }
        return Player(id: id, teamID: team, firstName: first, lastName: r.string("last_name"),
                      shirtNumber: r.int("shirt_number"), primaryPosition: r.string("primary_position"),
                      preferredRoles: jsonArray(r.string("preferred_roles")), notes: r.string("notes"),
                      createdAt: r.date("created_at") ?? Date(), updatedAt: r.date("updated_at") ?? Date())
    }

    // MARK: Attribute ratings

    public func add(_ a: AttributeRating) throws {
        guard (1...10).contains(a.rating) else { throw RepositoryError.invalidRating(a.rating) }
        if a.source == .evidence && a.evidenceMatchID == nil { throw RepositoryError.evidenceRequiresMatch }
        try db.run("""
            INSERT INTO player_attributes (id, player_id, attribute, category, rating, source,
                                           evidence_match_id, note, recorded_at)
            VALUES (?,?,?,?,?,?,?,?,?)
            """, [a.id, a.playerID, a.attribute, a.category.rawValue, a.rating, a.source.rawValue,
                  a.evidenceMatchID, a.note, a.recordedAt])
    }

    /// The most recent rating per attribute for a player.
    public func latestRatings(playerID: UUID) throws -> [String: AttributeRating] {
        let rows = try db.query("""
            SELECT pa.* FROM player_attributes pa
            JOIN (SELECT attribute, MAX(recorded_at) AS m FROM player_attributes
                  WHERE player_id = ? GROUP BY attribute) latest
              ON pa.attribute = latest.attribute AND pa.recorded_at = latest.m
            WHERE pa.player_id = ?
            """, [playerID, playerID])
        var out: [String: AttributeRating] = [:]
        for r in rows {
            if let a = Self.rating(r) { out[a.attribute] = a }
        }
        return out
    }

    public func ratingHistory(playerID: UUID, attribute: String) throws -> [AttributeRating] {
        try db.query("SELECT * FROM player_attributes WHERE player_id = ? AND attribute = ? ORDER BY recorded_at",
                     [playerID, attribute]).compactMap(Self.rating)
    }

    static func rating(_ r: SQLRow) -> AttributeRating? {
        guard let id = r.uuid("id"), let pid = r.uuid("player_id"), let attr = r.string("attribute"),
              let cat = r.string("category").flatMap(AttributeCategory.init(rawValue:)),
              let rating = r.int("rating"),
              let src = r.string("source").flatMap(RatingSource.init(rawValue:)) else { return nil }
        return AttributeRating(id: id, playerID: pid, attribute: attr, category: cat, rating: rating,
                               source: src, evidenceMatchID: r.uuid("evidence_match_id"),
                               note: r.string("note"), recordedAt: r.date("recorded_at") ?? Date())
    }

    // MARK: Matches

    public func save(_ m: Match) throws {
        try db.run("""
            INSERT INTO matches (id, team_id, opponent, venue, kickoff_at, status, format,
                                 half_length_minutes, home_score, away_score, created_at, updated_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET opponent=excluded.opponent, venue=excluded.venue,
                kickoff_at=excluded.kickoff_at, status=excluded.status, format=excluded.format,
                half_length_minutes=excluded.half_length_minutes, home_score=excluded.home_score,
                away_score=excluded.away_score, updated_at=excluded.updated_at
            """, [m.id, m.teamID, m.opponent, m.venue, m.kickoffAt, m.status.rawValue, m.format.rawValue,
                  m.halfLengthMinutes, m.homeScore, m.awayScore, m.createdAt, m.updatedAt])
    }

    public func matches(teamID: UUID? = nil) throws -> [Match] {
        let rows: [SQLRow]
        if let teamID {
            rows = try db.query("SELECT * FROM matches WHERE team_id = ? ORDER BY kickoff_at DESC", [teamID])
        } else {
            rows = try db.query("SELECT * FROM matches ORDER BY kickoff_at DESC")
        }
        return rows.compactMap(Self.match)
    }

    static func match(_ r: SQLRow) -> Match? {
        guard let id = r.uuid("id"), let team = r.uuid("team_id"), let opp = r.string("opponent"),
              let status = r.string("status").flatMap(MatchStatus.init(rawValue:)),
              let format = r.string("format").flatMap(TeamFormat.init(rawValue:)) else { return nil }
        return Match(id: id, teamID: team, opponent: opp, venue: r.string("venue"), kickoffAt: r.date("kickoff_at"),
                     status: status, format: format, halfLengthMinutes: r.double("half_length_minutes") ?? 45,
                     homeScore: r.int("home_score") ?? 0, awayScore: r.int("away_score") ?? 0,
                     createdAt: r.date("created_at") ?? Date(), updatedAt: r.date("updated_at") ?? Date())
    }

    // MARK: Recordings

    public func save(_ rec: MatchRecording) throws {
        try db.run("""
            INSERT INTO match_recordings (id, match_id, relative_path, segment_index, match_offset_s, started_at,
                duration_s, width, height, fps, codec, quality, file_size_bytes, status, error)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET duration_s=excluded.duration_s, width=excluded.width,
                height=excluded.height, fps=excluded.fps, codec=excluded.codec, quality=excluded.quality,
                file_size_bytes=excluded.file_size_bytes, status=excluded.status, error=excluded.error
            """, [rec.id, rec.matchID, rec.relativePath, rec.segmentIndex, rec.matchOffsetSeconds, rec.startedAt, rec.durationSeconds,
                  rec.width, rec.height, rec.fps, rec.codec, rec.quality?.rawValue,
                  rec.fileSizeBytes, rec.status.rawValue, rec.error])
    }

    public func recordings(matchID: UUID? = nil) throws -> [MatchRecording] {
        let rows: [SQLRow]
        if let matchID {
            rows = try db.query("SELECT * FROM match_recordings WHERE match_id = ? ORDER BY segment_index", [matchID])
        } else {
            rows = try db.query("SELECT * FROM match_recordings ORDER BY started_at DESC")
        }
        return rows.compactMap(Self.recording)
    }

    public func deleteRecording(_ id: UUID) throws {
        try db.run("DELETE FROM match_recordings WHERE id = ?", [id])
    }

    /// Recordings left in `recording` state by a crash or forced quit.
    public func markStaleRecordingsInterrupted() throws -> Int {
        try db.run("UPDATE match_recordings SET status = 'interrupted' WHERE status = 'recording'")
        return db.changes
    }

    static func recording(_ r: SQLRow) -> MatchRecording? {
        guard let id = r.uuid("id"), let path = r.string("relative_path"),
              let status = r.string("status").flatMap(RecordingStatus.init(rawValue:)) else { return nil }
        return MatchRecording(id: id, matchID: r.uuid("match_id"), relativePath: path,
                              segmentIndex: r.int("segment_index") ?? 0,
                              matchOffsetSeconds: r.double("match_offset_s") ?? 0,
                              startedAt: r.date("started_at") ?? Date(), durationSeconds: r.double("duration_s"),
                              width: r.int("width"), height: r.int("height"), fps: r.double("fps"),
                              codec: r.string("codec"),
                              quality: r.string("quality").flatMap(RecordingQuality.init(rawValue:)),
                              fileSizeBytes: r.int("file_size_bytes").map(Int64.init),
                              status: status, error: r.string("error"))
    }

    // MARK: Model versions

    public func register(_ m: ModelVersionRecord) throws {
        try db.run("""
            INSERT INTO model_versions (id, name, version, kind, architecture, license, classes,
                input_width, input_height, precision, sha256, installed_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(name, version) DO UPDATE SET sha256=excluded.sha256, classes=excluded.classes,
                license=excluded.license, precision=excluded.precision
            """, [m.id, m.name, m.version, m.kind.rawValue, m.architecture, m.license, jsonString(m.classes),
                  m.inputWidth, m.inputHeight, m.precision, m.sha256, m.installedAt])
    }

    public func modelVersions() throws -> [ModelVersionRecord] {
        try db.query("SELECT * FROM model_versions ORDER BY installed_at DESC").compactMap { r in
            guard let id = r.uuid("id"), let name = r.string("name"), let ver = r.string("version"),
                  let kind = r.string("kind").flatMap(ModelKind.init(rawValue:)) else { return nil }
            return ModelVersionRecord(id: id, name: name, version: ver, kind: kind,
                                      architecture: r.string("architecture"), license: r.string("license"),
                                      classes: jsonArray(r.string("classes")), inputWidth: r.int("input_width"),
                                      inputHeight: r.int("input_height"), precision: r.string("precision"),
                                      sha256: r.string("sha256"), installedAt: r.date("installed_at") ?? Date())
        }
    }

    // MARK: Data management (privacy)

    /// Exports every row of every table as JSON (for the coach's own backup or
    /// a data-subject request). Video files are exported separately.
    public func exportAllJSON() throws -> Data {
        var out: [String: [[String: JSONScalar]]] = [:]
        for table in TactiQSchema.allTables {
            out[table] = try db.query("SELECT * FROM \(table)").map { row in
                row.values.mapValues(JSONScalar.init)
            }
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(out)
    }

    /// Deletes all coach data. Child tables go first (foreign keys are on).
    public func deleteAllData() throws {
        try db.transaction {
            for table in TactiQSchema.allTables.reversed() {
                try db.execute("DELETE FROM \(table)")
            }
        }
    }

    public func rowCount(_ table: String) throws -> Int {
        precondition(TactiQSchema.allTables.contains(table))
        return try db.query("SELECT COUNT(*) AS n FROM \(table)").first?.int("n") ?? 0
    }
}

/// JSON-encodable form of a SQLite value; blobs are base64.
public enum JSONScalar: Encodable, Equatable {
    case null, int(Int64), double(Double), string(String)

    init(_ v: SQLValue) {
        switch v {
        case .null: self = .null
        case let .integer(i): self = .int(i)
        case let .real(d): self = .double(d)
        case let .text(s): self = .string(s)
        case let .blob(b): self = .string(b.base64EncodedString())
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .int(i): try c.encode(i)
        case let .double(d): try c.encode(d)
        case let .string(s): try c.encode(s)
        }
    }
}
