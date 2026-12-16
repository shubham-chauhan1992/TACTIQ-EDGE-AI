import XCTest
@testable import TactiQCore

final class PersistenceTests: XCTestCase {
    func makeStore() throws -> TactiQStore { try TactiQStore(db: SQLiteDatabase(path: ":memory:")) }

    func testMigrationCreatesAllTablesAndIsIdempotent() throws {
        let store = try makeStore()
        XCTAssertEqual(store.db.userVersion, TactiQSchema.latestVersion)
        let names = Set(try store.db.query("SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0.string("name") })
        for t in TactiQSchema.allTables { XCTAssertTrue(names.contains(t), "missing table \(t)") }
        try TactiQSchema.migrate(store.db)   // second run is a no-op
        XCTAssertEqual(store.db.userVersion, TactiQSchema.latestVersion)
    }

    func testFileDatabaseMigratesAndReopens() throws {
        let path = NSTemporaryDirectory() + "tactiq-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let team = Team(name: "U12 Lions", format: .sevenASide, isYouth: true)
        do { try TactiQStore.open(at: path).save(team) }
        let reopened = try TactiQStore.open(at: path)
        XCTAssertEqual(try reopened.teams().map(\.id), [team.id])
    }

    func testTeamAndPlayerRoundTrip() throws {
        let s = try makeStore()
        let t = Team(name: "First XI", ageGroup: "Senior", format: .elevenASide, preferredFormation: "4-3-3")
        try s.save(t)
        var p = Player(teamID: t.id, firstName: "Sam", lastName: "Reid", shirtNumber: 9,
                       primaryPosition: "ST", preferredRoles: ["advancedForward", "pressingForward"])
        try s.save(p)
        p.shirtNumber = 10
        try s.save(p)  // upsert
        let loaded = try s.players(teamID: t.id)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].shirtNumber, 10)
        XCTAssertEqual(loaded[0].preferredRoles, ["advancedForward", "pressingForward"])
        XCTAssertEqual(loaded[0].displayName, "Sam Reid")
        XCTAssertThrowsError(try s.save(Team(name: "   ")))
    }

    func testDeletingTeamCascadesToPlayers() throws {
        let s = try makeStore()
        let t = Team(name: "A")
        try s.save(t)
        try s.save(Player(teamID: t.id, firstName: "X"))
        try s.deleteTeam(t.id)
        XCTAssertEqual(try s.playerCount(), 0)
    }

    func testRatingsValidatedAndLatestWins() throws {
        let s = try makeStore()
        let t = Team(name: "A"); try s.save(t)
        let p = Player(teamID: t.id, firstName: "X"); try s.save(p)
        XCTAssertThrowsError(try s.add(AttributeRating(playerID: p.id, attribute: "passing", category: .technical, rating: 11)))
        XCTAssertThrowsError(try s.add(AttributeRating(playerID: p.id, attribute: "positioning",
                                                       category: .tactical, rating: 6, source: .evidence)),
                             "evidence ratings need a match")
        try s.add(AttributeRating(playerID: p.id, attribute: "passing", category: .technical, rating: 5,
                                  recordedAt: Date(timeIntervalSince1970: 1000)))
        try s.add(AttributeRating(playerID: p.id, attribute: "passing", category: .technical, rating: 7,
                                  recordedAt: Date(timeIntervalSince1970: 2000)))
        XCTAssertEqual(try s.latestRatings(playerID: p.id)["passing"]?.rating, 7)
        XCTAssertEqual(try s.ratingHistory(playerID: p.id, attribute: "passing").map(\.rating), [5, 7])
    }

    func testRecordingLifecycleAndStaleRecovery() throws {
        let s = try makeStore()
        var r = MatchRecording(relativePath: "2026/abc.mov", quality: .hd1080p30)
        try s.save(r)
        XCTAssertEqual(try s.markStaleRecordingsInterrupted(), 1)
        XCTAssertEqual(try s.recordings().first?.status, .interrupted)
        r.status = .finished; r.durationSeconds = 5400; r.fileSizeBytes = 5_000_000_000
        try s.save(r)
        let loaded = try XCTUnwrap(s.recordings().first)
        XCTAssertEqual(loaded.status, .finished)
        XCTAssertEqual(loaded.fileSizeBytes, 5_000_000_000)
        XCTAssertEqual(loaded.quality, .hd1080p30)
    }

    func testBatchWriteTrackSamples() throws {
        let s = try makeStore()
        let t = Team(name: "A"); try s.save(t)
        let m = Match(teamID: t.id, opponent: "B"); try s.save(m)
        let session = UUID(), track = UUID()
        try s.db.run("INSERT INTO analysis_sessions (id, match_id, mode, started_at) VALUES (?,?,?,?)",
                     [session, m.id, "live", Date()])
        try s.db.run("INSERT INTO tracks (id, session_id, tracker_id, first_t, last_t) VALUES (?,?,?,?,?)",
                     [track, session, 1, 0.0, 10.0])
        let rows: [[SQLBindable]] = (0..<5000).map { i in
            [track, Double(i) * 0.1, 1.0, 2.0, 3.0, 4.0, 0.9]
        }
        try s.db.batch("""
            INSERT INTO track_samples (track_id, t_video, box_x, box_y, box_w, box_h, confidence)
            VALUES (?,?,?,?,?,?,?)
            """, rows)
        XCTAssertEqual(try s.rowCount("track_samples"), 5000)
        // A failing row rolls back the whole batch.
        XCTAssertThrowsError(try s.db.batch("INSERT INTO track_samples (track_id, t_video, box_x, box_y, box_w, box_h, confidence) VALUES (?,?,?,?,?,?,?)",
                                            [[track, 1.0, 1.0, 1.0, 1.0, 1.0, 0.5], [UUID(), 1.0, 1.0, 1.0, 1.0, 1.0, 0.5]]))
        XCTAssertEqual(try s.rowCount("track_samples"), 5000)
    }

    func testExportAndDeleteAll() throws {
        let s = try makeStore()
        let t = Team(name: "A"); try s.save(t)
        try s.save(Player(teamID: t.id, firstName: "X"))
        try s.register(ModelVersionRecord(name: "det", version: "1", kind: .playerDetector, classes: ["player"]))
        let json = try JSONSerialization.jsonObject(with: s.exportAllJSON()) as? [String: Any]
        XCTAssertEqual((json?["players"] as? [Any])?.count, 1)
        try s.deleteAllData()
        for table in TactiQSchema.allTables { XCTAssertEqual(try s.rowCount(table), 0, table) }
    }

    func testParameterCountMismatchThrows() throws {
        let s = try makeStore()
        XCTAssertThrowsError(try s.db.query("SELECT * FROM teams WHERE id = ?", []))
    }
}

final class TrackingStoreTests: XCTestCase {
    func testSessionTracksSamplesAndCoachOverridesSurviveModelUpdates() throws {
        let s = try TactiQStore(db: SQLiteDatabase(path: ":memory:"))
        let team = Team(name: "A"); try s.save(team)
        let match = Match(teamID: team.id, opponent: "B"); try s.save(match)
        let session = try s.createAnalysisSession(matchID: match.id, detectorModelID: nil, computeUnits: "cpuAndNeuralEngine")
        let track = UUID()
        try s.upsertTrack(id: track, sessionID: session, trackerID: 7, teamSide: .home, teamConfidence: 0.6, firstT: 0, lastT: 1)
        try s.setTrackTeamByCoach(track, side: .away)
        try s.upsertTrack(id: track, sessionID: session, trackerID: 7, teamSide: .home, teamConfidence: 0.9, firstT: 0, lastT: 5)
        let stored = try XCTUnwrap(s.tracks(sessionID: session).first)
        XCTAssertEqual(stored.teamSide, .away, "coach correction must win")
        XCTAssertEqual(stored.teamSource, "coach")
        XCTAssertEqual(stored.lastT, 5)
        XCTAssertNil(stored.playerID, "tracks are anonymous until the coach links them")

        let player = Player(teamID: team.id, firstName: "P"); try s.save(player)
        try s.linkTrack(track, toPlayer: player.id)
        XCTAssertEqual(try s.tracks(sessionID: session).first?.playerID, player.id)

        var rows: [TrackSampleRow] = []
        for i in 0..<100 {
            let pitch: Point2D? = i % 2 == 0 ? Point2D(x: Double(i), y: 1) : nil
            let box = BoundingBox(x: 0, y: 0, width: 10, height: 20)
            rows.append(TrackSampleRow(trackUUID: track, t: Double(i) * 0.1, box: box, pitch: pitch,
                                       velocity: .zero, confidence: 0.8, isPredicted: i == 98))
        }
        try s.insertTrackSamples(rows)
        XCTAssertEqual(try s.rowCount("track_samples"), 100)
        XCTAssertEqual(try s.pitchPositions(trackIDs: [track]).count, 49, "only observed samples with pitch coordinates")
        XCTAssertEqual(try s.pitchPositions(trackIDs: [track], from: 0, to: 1).count, 6)

        try s.insertBallSamples([BallSampleRow(t: 0, box: nil, pitch: nil, confidence: 0, state: .lost)], sessionID: session)
        XCTAssertEqual(try s.rowCount("ball_samples"), 1)
        try s.finishAnalysisSession(session, framesOffered: 10, framesAnalysed: 5, meanInferenceMs: 20, p95InferenceMs: 30)
        XCTAssertEqual(try s.analysisSessions(matchID: match.id), [session])
    }
}

final class TransactionTests: XCTestCase {
    func testNestedTransactionsUseSavepoints() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try db.execute("CREATE TABLE t (v INTEGER NOT NULL)")
        try db.transaction {
            try db.run("INSERT INTO t VALUES (1)")
            try db.batch("INSERT INTO t VALUES (?)", [[2], [3]])
            // A failing inner batch rolls back only itself.
            XCTAssertThrowsError(try db.batch("INSERT INTO t VALUES (?)", [[4], [SQLValue.null as Any as? Int]]))
        }
        XCTAssertEqual(try db.query("SELECT COUNT(*) AS n FROM t").first?.int("n"), 3)
    }
}
