import Foundation

/// A forward-only schema migration. Versions are stored in `PRAGMA user_version`.
public struct Migration: Sendable {
    public let version: Int
    public let name: String
    public let sql: String
    /// Table rebuilds must run with foreign keys off (SQLite's documented
    /// 12-step procedure), followed by a foreign key check before commit.
    public var rebuildsTables = false
}

/// Schema for the whole product, created up-front so later milestones add
/// data, not tables. Design notes:
/// * Primary keys are UUID strings (spec requirement); high-volume tracking
///   rows use INTEGER rowid keys and reference UUID parents.
/// * Times: wall-clock values are REAL Unix seconds; positions inside a match
///   are REAL seconds from the start of the match recording (`t_video`).
/// * Video files live on disk; the database stores only relative paths.
/// * Every AI-derived row records `model_version_id` and a `confidence`, so
///   any observation can be traced back to the model and evidence behind it.
public enum TactiQSchema {
    public static let migrations: [Migration] = [
        Migration(version: 1, name: "initial_schema", sql: v1),
        Migration(version: 2, name: "five_a_side_format", sql: v2, rebuildsTables: true),
    ]

    public static var latestVersion: Int { migrations.map(\.version).max() ?? 0 }

    /// Applies any migrations newer than the database's `user_version`, each in
    /// its own transaction.
    public static func migrate(_ db: SQLiteDatabase) throws {
        let current = db.userVersion
        for m in migrations.sorted(by: { $0.version < $1.version }) where m.version > current {
            if m.rebuildsTables { try db.execute("PRAGMA foreign_keys = OFF") }
            defer { if m.rebuildsTables { try? db.execute("PRAGMA foreign_keys = ON") } }
            try db.transaction {
                try db.execute(m.sql)
                if m.rebuildsTables {
                    let broken = try db.query("PRAGMA foreign_key_check")
                    if !broken.isEmpty {
                        throw SQLiteError(code: 787, message: "Migration \(m.version) left \(broken.count) broken foreign keys")
                    }
                }
                try db.setUserVersion(m.version)
            }
        }
    }

    /// Format values allowed from schema v2.
    static let formatCheckV1 = "CHECK (format IN ('sevenASide','elevenASide'))"
    static let formatCheckV2 = "CHECK (format IN ('fiveASide','sevenASide','elevenASide'))"

    /// v2: adds 5-a-side. SQLite cannot change a CHECK constraint in place, so
    /// teams, formations and matches are rebuilt from their v1 definitions.
    static var v2: String {
        ["teams", "formations", "matches"].map { table -> String in
            let create = createStatement(table, in: v1)
                .replacingOccurrences(of: formatCheckV1, with: formatCheckV2)
                .replacingOccurrences(of: "CREATE TABLE \(table) (", with: "CREATE TABLE \(table)_v2 (")
            let indexes = v1.components(separatedBy: "\n")
                .filter { $0.contains("CREATE INDEX") && $0.contains(" ON \(table)(") }
                .joined(separator: "\n")
            return """
            \(create)
            INSERT INTO \(table)_v2 SELECT * FROM \(table);
            DROP TABLE \(table);
            ALTER TABLE \(table)_v2 RENAME TO \(table);
            \(indexes)
            """
        }.joined(separator: "\n")
    }

    /// The full `CREATE TABLE name (...);` statement for a table in a schema script.
    static func createStatement(_ table: String, in sql: String) -> String {
        guard let start = sql.range(of: "CREATE TABLE \(table) ("),
              let end = sql.range(of: "\n);", range: start.upperBound..<sql.endIndex) else { return "" }
        return String(sql[start.lowerBound..<end.upperBound])
    }

    public static let allTables: [String] = [
        "clubs", "teams", "players", "player_attributes", "player_consents",
        "formations", "formation_slots",
        "matches", "match_recordings", "match_lineups", "match_events",
        "camera_calibrations", "model_versions", "analysis_sessions",
        "tracks", "track_samples", "ball_samples",
        "tactical_observations", "recommendations", "match_reports", "coach_notes",
    ]

    static let v1 = """
    CREATE TABLE clubs (
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE teams (
        id TEXT PRIMARY KEY NOT NULL,
        club_id TEXT REFERENCES clubs(id) ON DELETE SET NULL,
        name TEXT NOT NULL,
        age_group TEXT,
        competition TEXT,
        category TEXT,
        format TEXT NOT NULL CHECK (format IN ('sevenASide','elevenASide')),
        preferred_formation TEXT,
        playing_style TEXT,
        tactical_philosophy TEXT,
        is_youth INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE players (
        id TEXT PRIMARY KEY NOT NULL,
        team_id TEXT NOT NULL REFERENCES teams(id) ON DELETE CASCADE,
        first_name TEXT NOT NULL,
        last_name TEXT,
        shirt_number INTEGER,
        primary_position TEXT,
        preferred_roles TEXT,            -- JSON array of role codes
        date_of_birth REAL,              -- optional; only with consent for minors
        dominant_foot TEXT,
        notes TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX idx_players_team ON players(team_id);

    -- Each rating is one observation (coach-entered or evidence-derived), so
    -- development trends come from history instead of overwritten values.
    CREATE TABLE player_attributes (
        id TEXT PRIMARY KEY NOT NULL,
        player_id TEXT NOT NULL REFERENCES players(id) ON DELETE CASCADE,
        attribute TEXT NOT NULL,         -- e.g. 'passing', 'positioning'
        category TEXT NOT NULL CHECK (category IN ('technical','physical','tactical','defensive','mental')),
        rating INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 10),
        source TEXT NOT NULL CHECK (source IN ('coach','evidence')),
        evidence_match_id TEXT REFERENCES matches(id) ON DELETE SET NULL,
        note TEXT,
        recorded_at REAL NOT NULL
    );
    CREATE INDEX idx_player_attributes_player ON player_attributes(player_id, attribute, recorded_at);

    CREATE TABLE player_consents (
        id TEXT PRIMARY KEY NOT NULL,
        player_id TEXT NOT NULL REFERENCES players(id) ON DELETE CASCADE,
        guardian_name TEXT,
        consent_video INTEGER NOT NULL DEFAULT 0,
        consent_analysis INTEGER NOT NULL DEFAULT 0,
        recorded_by TEXT,
        recorded_at REAL NOT NULL,
        revoked_at REAL
    );

    CREATE TABLE formations (
        id TEXT PRIMARY KEY NOT NULL,
        team_id TEXT REFERENCES teams(id) ON DELETE CASCADE,
        name TEXT NOT NULL,              -- '4-3-3', '4-4-2', custom name
        format TEXT NOT NULL CHECK (format IN ('sevenASide','elevenASide')),
        is_preset INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL
    );

    -- Slot positions are normalised pitch coordinates: x 0 (own goal) .. 1
    -- (opponent goal), y 0 (left touchline) .. 1 (right touchline).
    CREATE TABLE formation_slots (
        id TEXT PRIMARY KEY NOT NULL,
        formation_id TEXT NOT NULL REFERENCES formations(id) ON DELETE CASCADE,
        slot_index INTEGER NOT NULL,
        role_code TEXT NOT NULL,
        x REAL NOT NULL,
        y REAL NOT NULL,
        UNIQUE (formation_id, slot_index)
    );

    CREATE TABLE matches (
        id TEXT PRIMARY KEY NOT NULL,
        team_id TEXT NOT NULL REFERENCES teams(id) ON DELETE CASCADE,
        opponent TEXT NOT NULL,
        venue TEXT,
        kickoff_at REAL,
        status TEXT NOT NULL CHECK (status IN ('planned','live','halfTime','completed','abandoned')),
        format TEXT NOT NULL CHECK (format IN ('sevenASide','elevenASide')),
        half_length_minutes REAL NOT NULL DEFAULT 45,
        intended_formation_id TEXT REFERENCES formations(id) ON DELETE SET NULL,
        attacking_instructions TEXT,
        defensive_instructions TEXT,
        home_score INTEGER NOT NULL DEFAULT 0,
        away_score INTEGER NOT NULL DEFAULT 0,
        pitch_length_m REAL,
        pitch_width_m REAL,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX idx_matches_team ON matches(team_id, kickoff_at);

    -- A match may be recorded in several segments (e.g. after an interruption).
    CREATE TABLE match_recordings (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT REFERENCES matches(id) ON DELETE CASCADE,
        relative_path TEXT NOT NULL,     -- relative to the app's Recordings directory
        segment_index INTEGER NOT NULL DEFAULT 0,
        started_at REAL NOT NULL,        -- wall clock
        match_offset_s REAL NOT NULL DEFAULT 0, -- where this segment starts in match video time
        duration_s REAL,
        width INTEGER,
        height INTEGER,
        fps REAL,
        codec TEXT,
        quality TEXT,
        file_size_bytes INTEGER,
        status TEXT NOT NULL CHECK (status IN ('recording','finished','failed','interrupted')),
        error TEXT
    );
    CREATE INDEX idx_recordings_match ON match_recordings(match_id, segment_index);

    CREATE TABLE match_lineups (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT NOT NULL REFERENCES matches(id) ON DELETE CASCADE,
        player_id TEXT NOT NULL REFERENCES players(id) ON DELETE CASCADE,
        role TEXT NOT NULL CHECK (role IN ('starter','substitute')),
        slot_index INTEGER,
        role_code TEXT,
        instructions TEXT,
        UNIQUE (match_id, player_id)
    );

    CREATE TABLE match_events (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT NOT NULL REFERENCES matches(id) ON DELETE CASCADE,
        t_video REAL NOT NULL,
        match_clock TEXT,
        kind TEXT NOT NULL,              -- kickOff, halfTime, goal, substitution, note, ...
        team_side TEXT CHECK (team_side IN ('home','away')),
        player_id TEXT REFERENCES players(id) ON DELETE SET NULL,
        related_player_id TEXT REFERENCES players(id) ON DELETE SET NULL,
        payload TEXT,                    -- JSON
        source TEXT NOT NULL CHECK (source IN ('coach','system','model')),
        created_at REAL NOT NULL
    );
    CREATE INDEX idx_match_events_match ON match_events(match_id, t_video);

    CREATE TABLE camera_calibrations (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT NOT NULL REFERENCES matches(id) ON DELETE CASCADE,
        t_video_from REAL NOT NULL,
        t_video_to REAL,
        image_width INTEGER NOT NULL,
        image_height INTEGER NOT NULL,
        homography TEXT NOT NULL,        -- JSON 3x3 row-major, image -> pitch metres
        keypoints TEXT NOT NULL,         -- JSON list of {image:[x,y], pitch:[x,y], name}
        reprojection_error_px REAL,
        created_at REAL NOT NULL
    );

    CREATE TABLE model_versions (
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,              -- e.g. 'tactiq-detector'
        version TEXT NOT NULL,
        kind TEXT NOT NULL CHECK (kind IN ('playerDetector','ballDetector','teamClassifier','reid')),
        architecture TEXT,               -- e.g. 'YOLOX-Tiny'
        license TEXT,
        classes TEXT,                    -- JSON array
        input_width INTEGER,
        input_height INTEGER,
        precision TEXT,                  -- 'float16', 'int8'
        sha256 TEXT,
        training_data TEXT,
        metrics TEXT,                    -- JSON, e.g. mAP from validation
        installed_at REAL NOT NULL,
        UNIQUE (name, version)
    );

    -- One run of the analysis pipeline over (part of) a match.
    CREATE TABLE analysis_sessions (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT NOT NULL REFERENCES matches(id) ON DELETE CASCADE,
        detector_model_id TEXT REFERENCES model_versions(id) ON DELETE SET NULL,
        mode TEXT NOT NULL CHECK (mode IN ('live','postMatch')),
        started_at REAL NOT NULL,
        ended_at REAL,
        frames_offered INTEGER NOT NULL DEFAULT 0,
        frames_analysed INTEGER NOT NULL DEFAULT 0,
        mean_inference_ms REAL,
        p95_inference_ms REAL,
        compute_units TEXT
    );

    -- A tracker identity. NOT a confirmed player: player_id is only set when
    -- the coach maps the track to a roster player.
    CREATE TABLE tracks (
        id TEXT PRIMARY KEY NOT NULL,
        session_id TEXT NOT NULL REFERENCES analysis_sessions(id) ON DELETE CASCADE,
        tracker_id INTEGER NOT NULL,
        team_side TEXT CHECK (team_side IN ('home','away','referee','unknown')),
        team_confidence REAL,
        team_source TEXT CHECK (team_source IN ('model','coach')),
        player_id TEXT REFERENCES players(id) ON DELETE SET NULL,
        identity_source TEXT CHECK (identity_source IN ('coach')),
        first_t REAL NOT NULL,
        last_t REAL NOT NULL,
        UNIQUE (session_id, tracker_id)
    );

    CREATE TABLE track_samples (
        rowid INTEGER PRIMARY KEY,
        track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
        t_video REAL NOT NULL,
        box_x REAL NOT NULL, box_y REAL NOT NULL, box_w REAL NOT NULL, box_h REAL NOT NULL,
        pitch_x REAL, pitch_y REAL,
        vx REAL, vy REAL,
        confidence REAL NOT NULL,
        is_predicted INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX idx_track_samples ON track_samples(track_id, t_video);

    CREATE TABLE ball_samples (
        rowid INTEGER PRIMARY KEY,
        session_id TEXT NOT NULL REFERENCES analysis_sessions(id) ON DELETE CASCADE,
        t_video REAL NOT NULL,
        box_x REAL, box_y REAL, box_w REAL, box_h REAL,
        pitch_x REAL, pitch_y REAL,
        confidence REAL NOT NULL,
        state TEXT NOT NULL CHECK (state IN ('detected','predicted','lost'))
    );
    CREATE INDEX idx_ball_samples ON ball_samples(session_id, t_video);

    CREATE TABLE tactical_observations (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT NOT NULL REFERENCES matches(id) ON DELETE CASCADE,
        session_id TEXT REFERENCES analysis_sessions(id) ON DELETE SET NULL,
        kind TEXT NOT NULL,              -- teamWidth, lineDistance, marking, gap, ...
        t_from REAL NOT NULL,
        t_to REAL NOT NULL,
        value REAL,
        unit TEXT,
        confidence REAL NOT NULL,
        certainty TEXT NOT NULL CHECK (certainty IN ('observed','estimated','hypothesis')),
        payload TEXT,                    -- JSON evidence
        created_at REAL NOT NULL
    );
    CREATE INDEX idx_observations_match ON tactical_observations(match_id, t_from);

    CREATE TABLE recommendations (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT NOT NULL REFERENCES matches(id) ON DELETE CASCADE,
        rule_id TEXT NOT NULL,
        observation TEXT NOT NULL,
        evidence TEXT NOT NULL,          -- JSON list of observation ids + values
        timestamps TEXT NOT NULL,        -- JSON list of t_video
        confidence REAL NOT NULL,
        severity TEXT NOT NULL CHECK (severity IN ('info','low','medium','high')),
        players_involved TEXT,           -- JSON list of player/track ids
        suggested_action TEXT NOT NULL,
        tradeoff TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('open','confirmed','dismissed')),
        created_at REAL NOT NULL,
        resolved_at REAL
    );

    CREATE TABLE match_reports (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT NOT NULL REFERENCES matches(id) ON DELETE CASCADE,
        kind TEXT NOT NULL CHECK (kind IN ('halfTime','fullTime')),
        generated_at REAL NOT NULL,
        engine_version TEXT NOT NULL,
        content TEXT NOT NULL            -- JSON report document
    );

    CREATE TABLE coach_notes (
        id TEXT PRIMARY KEY NOT NULL,
        match_id TEXT REFERENCES matches(id) ON DELETE CASCADE,
        t_video REAL,
        text TEXT,
        audio_relative_path TEXT,        -- local voice note file
        created_at REAL NOT NULL
    );
    """
}
