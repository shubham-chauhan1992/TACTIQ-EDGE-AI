import XCTest
@testable import TactiQCore

final class ReportTests: XCTestCase {
    let dims = PitchDimensions.elevenASide

    /// Synthesises 60 s per half of a home team holding a 4-4-2, attacking right then left.
    func samples(formation name: String) -> [PitchSample] {
        let t = FormationTemplate.presets.first { $0.name == name }!
        let tracks = t.slots.map { _ in UUID() }
        var out: [PitchSample] = []
        for half in 0..<2 {
            let frame = AttackFrame(dimensions: dims, attacksRight: half == 0)
            for sec in 0..<60 {
                let time = Double(half * 3000 + sec)
                for (i, slot) in t.slots.enumerated() {
                    // Invert normalisation: attacking coordinates → pitch metres.
                    let nx = slot.x + 0.1 + 0.002 * Double(sec % 5), ny = slot.y
                    let px = frame.attacksRight ? nx * dims.length : (1 - nx) * dims.length
                    let py = frame.attacksRight ? ny * dims.width : (1 - ny) * dims.width
                    out.append(PitchSample(t: time, position: Point2D(x: px, y: py), trackID: tracks[i], side: .home,
                                           playerID: i == 9 ? UUID(uuidString: "00000000-0000-0000-0000-000000000009") : nil))
                }
                out.append(PitchSample(t: time, position: Point2D(x: 50, y: 30), trackID: UUID(), side: .away, playerID: nil))
            }
        }
        return out
    }

    func testReportFindsFormationPerHalfAndLabelsCertainty() throws {
        let pid = UUID(uuidString: "00000000-0000-0000-0000-000000000009")!
        let intended = FormationTemplate.presets.first { $0.name == "4-4-2" }
        let r = PostMatchReportBuilder.build(.init(samples: samples(formation: "4-4-2"), dimensions: dims, format: .elevenASide,
                                                   attacksRightFirstHalf: true, secondHalfStart: 3000,
                                                   intended: intended, playerNames: [pid: "Sam"]))
        XCTAssertEqual(r.halves.count, 2)
        for h in r.halves {
            XCTAssertEqual(h.observedFormation, "4-4-2")
            XCTAssertEqual(h.formationShare ?? 0, 1, accuracy: 1e-9)
            XCTAssertEqual(h.width?.certainty, .observed)
            XCTAssertGreaterThan(h.snapshots, 50)
            XCTAssertLessThan(h.intendedDeviation?.value ?? 99, 12)
        }
        XCTAssertEqual(r.players.count, 1)
        XCTAssertEqual(r.players[0].name, "Sam")
        XCTAssertEqual(r.players[0].distance?.certainty, .estimated)
        XCTAssertEqual(r.unlinkedTrackCount, 10)
        XCTAssertGreaterThan(r.teamHeatmap.total, 0)
        XCTAssertEqual(r.opponentHeatmap.total, 120)
        let data = try JSONEncoder().encode(r)
        XCTAssertEqual(try JSONDecoder().decode(PostMatchReport.self, from: data), r)
    }

    func testReportSaysWhatIsMissingInsteadOfInventing() {
        let away = [PitchSample(t: 0, position: Point2D(x: 1, y: 1), trackID: UUID(), side: .away, playerID: nil)]
        let r = PostMatchReportBuilder.build(.init(samples: away, dimensions: dims, format: .elevenASide, attacksRightFirstHalf: true,
                                                   secondHalfStart: nil, intended: nil, playerNames: [:]))
        XCTAssertTrue(r.halves.isEmpty)
        XCTAssertTrue(r.players.isEmpty)
        XCTAssertTrue(r.limitations.contains { $0.contains("No tracked positions were assigned to your team") })
    }

    func testDistanceSkipsGapsAndTeleports() {
        let id = UUID()
        let ss = [PitchSample(t: 0, position: Point2D(x: 0, y: 0), trackID: id, side: .home, playerID: nil),
                  PitchSample(t: 1, position: Point2D(x: 5, y: 0), trackID: id, side: .home, playerID: nil),
                  PitchSample(t: 2, position: Point2D(x: 50, y: 0), trackID: id, side: .home, playerID: nil),   // 45 m in 1 s
                  PitchSample(t: 10, position: Point2D(x: 60, y: 0), trackID: id, side: .home, playerID: nil)]  // gap
        XCTAssertEqual(PostMatchReportBuilder.estimatedDistance(ss)?.value, 5)
    }

    func testMatchPlanStoreValidatesLineup() throws {
        let s = try TactiQStore(db: SQLiteDatabase(path: ":memory:"))
        let team = Team(name: "A", format: .sevenASide); try s.save(team)
        let m = Match(teamID: team.id, opponent: "B", format: .sevenASide); try s.save(m)
        let t = FormationTemplate.presets(for: .sevenASide)[0]
        let fid = try s.saveFormation(teamID: team.id, template: t)
        XCTAssertEqual(try s.formation(id: fid)?.template, t)
        let players = (0..<9).map { Player(teamID: team.id, firstName: "P\($0)") }
        for p in players { try s.save(p) }
        let lineup = players.enumerated().map { i, p in
            LineupEntry(playerID: p.id, role: i < 7 ? .starter : .substitute, slotIndex: i < 7 ? i : nil)
        }
        try s.saveMatchPlan(matchID: m.id, formationID: fid, attackingInstructions: "Play wide", defensiveInstructions: nil,
                            lineup: lineup, format: .sevenASide)
        let plan = try s.matchPlan(matchID: m.id)
        XCTAssertEqual(plan.formationID, fid)
        XCTAssertEqual(plan.lineup.filter { $0.role == .starter }.count, 7)
        XCTAssertEqual(plan.attacking, "Play wide")
        let tooMany = players.map { LineupEntry(playerID: $0.id, role: .starter) }
        XCTAssertThrowsError(try s.saveMatchPlan(matchID: m.id, formationID: fid, attackingInstructions: nil,
                                                 defensiveInstructions: nil, lineup: tooMany, format: .sevenASide))
        let dup = [LineupEntry(playerID: players[0].id, role: .starter, slotIndex: 1),
                   LineupEntry(playerID: players[1].id, role: .starter, slotIndex: 1)]
        XCTAssertThrowsError(try s.saveMatchPlan(matchID: m.id, formationID: fid, attackingInstructions: nil,
                                                 defensiveInstructions: nil, lineup: dup, format: .sevenASide))
        try s.addMatchEvent(matchID: m.id, tVideo: 12, kind: "halfTime", clock: "25:00")
        XCTAssertEqual(try s.matchEvents(matchID: m.id).map(\.kind), ["halfTime"])
        try s.saveReport(matchID: m.id, kind: "fullTime", engineVersion: "x", content: Data("{\"a\":1}".utf8))
        XCTAssertNotNil(try s.latestReport(matchID: m.id, kind: "fullTime"))
        XCTAssertTrue(try s.pitchSamples(matchID: m.id).isEmpty)
    }
}
