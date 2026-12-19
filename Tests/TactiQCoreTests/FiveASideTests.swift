import XCTest
@testable import TactiQCore

final class FiveASideTests: XCTestCase {
    func testV1DatabaseUpgradesToV2KeepingDataAndForeignKeys() throws {
        let path = NSTemporaryDirectory() + "tactiq-v1-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let team = Team(name: "Old team", format: .sevenASide)
        let player = Player(teamID: team.id, firstName: "Kai")
        let match = Match(teamID: team.id, opponent: "Rivals", format: .sevenASide, halfLengthMinutes: 25)
        do {
            // Build a v1 database exactly as R1 builds 1–6 shipped it.
            let db = try SQLiteDatabase(path: path)
            try db.transaction { try db.execute(TactiQSchema.v1); try db.setUserVersion(1) }
            XCTAssertThrowsError(try db.run("INSERT INTO teams (id, name, format, created_at, updated_at) VALUES (?,?,?,?,?)",
                                            [UUID(), "x", "fiveASide", Date(), Date()]), "v1 rejects 5-a-side")
            try db.run("INSERT INTO teams (id, name, format, is_youth, created_at, updated_at) VALUES (?,?,?,?,?,?)",
                       [team.id, team.name, "sevenASide", false, Date(), Date()])
            try db.run("INSERT INTO players (id, team_id, first_name, created_at, updated_at) VALUES (?,?,?,?,?)",
                       [player.id, team.id, "Kai", Date(), Date()])
            try db.run("""
                INSERT INTO matches (id, team_id, opponent, status, format, half_length_minutes, created_at, updated_at)
                VALUES (?,?,?,?,?,?,?,?)
                """, [match.id, team.id, "Rivals", "planned", "sevenASide", 25.0, Date(), Date()])
        }

        let store = try TactiQStore.open(at: path)
        XCTAssertEqual(store.db.userVersion, 2)
        XCTAssertEqual(try store.teams().map(\.name), ["Old team"])
        XCTAssertEqual(try store.matches().map(\.opponent), ["Rivals"])
        XCTAssertEqual(try store.players(teamID: team.id).map(\.firstName), ["Kai"])
        XCTAssertTrue(try store.db.query("PRAGMA foreign_key_check").isEmpty)
        let idx = try store.db.query("SELECT name FROM sqlite_master WHERE type='index' AND name='idx_matches_team'")
        XCTAssertEqual(idx.count, 1, "index on matches recreated")

        // 5-a-side now accepted everywhere it is stored.
        let five = Team(name: "Futsal", format: .fiveASide)
        try store.save(five)
        try store.save(Match(teamID: five.id, opponent: "Cage FC", format: .fiveASide, halfLengthMinutes: 20))
        let t = FormationTemplate.presets(for: .fiveASide)[0]
        _ = try store.saveFormation(teamID: five.id, template: t)
        XCTAssertEqual(try store.teams().first { $0.id == five.id }?.format, .fiveASide)

        // Cascades still work after the rebuild.
        try store.deleteTeam(team.id)
        XCTAssertTrue(try store.players(teamID: team.id).isEmpty)
        XCTAssertFalse(try store.matches().contains { $0.id == match.id })
    }

    func testFiveASidePresetsAndPitch() {
        let presets = FormationTemplate.presets(for: .fiveASide)
        XCTAssertEqual(presets.map(\.name), ["2-2", "1-2-1", "2-1-1", "1-1-2", "3-1"])
        for p in presets {
            XCTAssertEqual(p.slots.count, 5, p.name)
            XCTAssertEqual(p.slots[0].role, "GK")
            XCTAssertEqual(p.lines.reduce(0, +), 4)
        }
        XCTAssertEqual(PitchDimensions.default(for: .fiveASide).length, 40)
        XCTAssertEqual(PitchDimensions.default(for: .fiveASide).width, 20)
        XCTAssertEqual(TeamFormat.fiveASide.playersOnPitch, 5)
        XCTAssertEqual(TeamFormat.fiveASide.maxFormationLines, 2)
    }

    func testFormationReadingUsesTwoLines() {
        let d = PitchDimensions.fiveASide
        // A 1-2-1 diamond still reads as two lines in 5-a-side.
        let pts = [Point2D(x: 0.3, y: 0.5), Point2D(x: 0.5, y: 0.2), Point2D(x: 0.5, y: 0.8), Point2D(x: 0.7, y: 0.5)]
        let obs = FormationObservation.analyse(positions: pts, dims: d, format: .fiveASide, intended: nil)
        XCTAssertEqual(obs?.lineCounts.count, 2)
        // Five tracked outfield players (e.g. a sub coming on) still give two lines.
        XCTAssertEqual(LineClustering.bestLines(depths: [5, 6, 20, 21, 22], maxLines: 2).counts, [2, 3])
    }

    func testLiveSuggestionsOnFiveASidePitch() {
        let d = PitchDimensions(length: 40, width: 20)
        let plan = FormationTemplate.presets.first { $0.name == "2-1-1" && $0.format == .fiveASide }!
        var e = LiveSuggestionEngine(format: .fiveASide, dimensions: d, intended: plan)
        XCTAssertEqual(e.thresholds.stretchedLength, 45 * 40 / 105, accuracy: 1e-9)
        XCTAssertNotNil(e.unavailableReason(.defenceMidfieldGap, linkedPlayers: 0))
        e.startHalf(1, at: 0)
        // Compact 2-1-1 block: back pair at 12 m, midfielder 17 m, striker 22 m.
        func snap(_ t: Double, own: [Point2D]) -> ShapeSnapshot {
            ShapeSnapshot(t: t, own: [SnapshotPlayer(trackID: 0, position: Point2D(x: 1, y: 10))]
                            + own.enumerated().map { SnapshotPlayer(trackID: $0.offset + 1, position: $0.element) },
                          opponents: [Point2D(x: 12, y: 6), Point2D(x: 17, y: 10), Point2D(x: 22, y: 8), Point2D(x: 22, y: 14), Point2D(x: 39, y: 10)],
                          trackedShare: 1)
        }
        let good = [Point2D(x: 12, y: 5), Point2D(x: 12, y: 15), Point2D(x: 17, y: 10), Point2D(x: 22, y: 10)]
        var cards: [LiveSuggestionCard] = []
        for t in stride(from: 0.0, through: 900, by: 2) { if let c = e.ingest(snap(t, own: good)) { cards.append(c) } }
        XCTAssertTrue(cards.isEmpty, "a compact planned shape raises nothing: \(cards.map(\.title))")

        // Playing 3-1 instead: three across the back (other rules off; LS-07 would also see the midfield deficit).
        e.settings = SuggestionSettings(enabled: Dictionary(uniqueKeysWithValues: SuggestionType.allCases.map { ($0, $0 == .formationNotAsPlanned) }))
        let threeOne = [Point2D(x: 12, y: 4), Point2D(x: 12, y: 10), Point2D(x: 12, y: 16), Point2D(x: 22, y: 10)]
        for t in stride(from: 902.0, through: 1500, by: 2) { if let c = e.ingest(snap(t, own: threeOne)) { cards.append(c) } }
        XCTAssertEqual(cards.first?.type, .formationNotAsPlanned)
        XCTAssertEqual(cards.first?.title, "Playing 3-1, not the planned 2-1-1")
    }
}
