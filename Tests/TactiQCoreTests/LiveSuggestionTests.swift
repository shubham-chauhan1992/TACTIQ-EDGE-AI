import XCTest
@testable import TactiQCore

final class LiveSuggestionTests: XCTestCase {
    let dims = PitchDimensions.elevenASide
    let plan = FormationTemplate.presets.first { $0.name == "4-4-2" }!

    /// Plan positions in metres, squeezed in depth around the middle of the pitch.
    func shape(_ t: FormationTemplate, depth: Double = 0.6, width: Double = 1, shift: Double = 0) -> [Point2D] {
        t.slots.filter { $0.role != "GK" }.map {
            Point2D(x: ($0.x - 0.45) * dims.length * depth + 0.45 * dims.length + shift,
                    y: dims.width / 2 + ($0.y - 0.5) * dims.width * width)
        }
    }

    func players(_ pts: [Point2D], linked: [Int: (UUID, Int)] = [:]) -> [SnapshotPlayer] {
        var ps = [SnapshotPlayer(trackID: 0, position: Point2D(x: 3, y: 34))]  // goalkeeper
        for (i, p) in pts.enumerated() {
            ps.append(SnapshotPlayer(trackID: i + 1, position: p, playerID: linked[i]?.0, plannedSlot: linked[i]?.1))
        }
        return ps
    }

    /// Our compact 4-4-2 stands 4 / 6 / 0 across the thirds (lines at 31.5, 47.3 and 63 m);
    /// by default the opponent matches those numbers.
    func opponents(def: Int = 4, mid: Int = 6, att: Int = 0) -> [Point2D] {
        var o: [Point2D] = [Point2D(x: 102, y: 34)]  // their goalkeeper
        for (third, n) in [def, mid, att].enumerated() {
            for i in 0..<n { o.append(Point2D(x: Double(third) * 35 + 17, y: 4 + Double(i) * 8)) }
        }
        return o
    }

    /// Settings with only the given rules switched on.
    func only(_ types: SuggestionType..., sensitivity: [SuggestionType: SuggestionSensitivity] = [:]) -> SuggestionSettings {
        SuggestionSettings(enabled: Dictionary(uniqueKeysWithValues: SuggestionType.allCases.map { ($0, types.contains($0)) }),
                           sensitivity: sensitivity)
    }

    /// Runs the engine from kick-off for `seconds`, returning every card raised.
    func run(_ e: inout LiveSuggestionEngine, from start: Double = 0, seconds: Double, share: Double = 0.9,
             own: @autoclosure () -> [SnapshotPlayer], opp: [Point2D]? = nil, moved: Bool = false) -> [LiveSuggestionCard] {
        var cards: [LiveSuggestionCard] = []
        let o = opp ?? opponents()
        var t = start
        while t <= start + seconds {
            if let c = e.ingest(ShapeSnapshot(t: t, own: own(), opponents: o, trackedShare: share, cameraMoved: moved)) { cards.append(c) }
            t += 2
        }
        return cards
    }

    func testBalancedShapeRaisesNothing() {
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan)
        e.startHalf(1, at: 0)
        XCTAssertTrue(run(&e, seconds: 1200, own: players(shape(plan))).isEmpty)
        XCTAssertEqual(e.status, .active)
        XCTAssertEqual(e.samples.last?.observedName, "4-4-2")
    }

    func testStretchedWaitsForQuietStartAndThenFires() {
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan, settings: only(.stretched))
        e.startHalf(1, at: 0)
        // Depth 1.0: lines 26 m apart each, 52 m back-to-front.
        let cards = run(&e, seconds: 400, own: players(shape(plan, depth: 1)))
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].type, .stretched)
        XCTAssertGreaterThanOrEqual(cards[0].t, 300, "no card in the first 5 minutes of a half")
        XCTAssertEqual(cards[0].evidence["length"]!, 52.5, accuracy: 0.5)
        XCTAssertTrue(cards[0].observation.contains("53 m") || cards[0].observation.contains("52 m"))
        XCTAssertEqual(cards[0].confidence, .high)
    }

    func testAtMostOneCardEveryThreeMinutes() {
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan,
                                     settings: only(.stretched, .narrow, .defenceMidfieldGap))
        e.startHalf(1, at: 0)
        // Stretched and narrow at once, for 20 minutes.
        let cards = run(&e, seconds: 1200, own: players(shape(plan, depth: 1, width: 0.3)))
        XCTAssertGreaterThan(cards.count, 1)
        for (a, b) in zip(cards, cards.dropFirst()) { XCTAssertGreaterThanOrEqual(b.t - a.t, 180) }
        XCTAssertEqual(Set(cards.map(\.type)), [.stretched, .narrow, .defenceMidfieldGap])
    }

    func testPausesBelowSeventyPercentTrackedAndWhenCameraMoves() {
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan)
        e.startHalf(1, at: 0)
        XCTAssertTrue(run(&e, seconds: 900, share: 0.6, own: players(shape(plan, depth: 1))).isEmpty)
        XCTAssertEqual(e.status, .paused(.lowTracking))
        XCTAssertTrue(run(&e, from: 902, seconds: 600, own: players(shape(plan, depth: 1)), moved: true).isEmpty)
        XCTAssertEqual(e.status, .paused(.cameraMoved))
    }

    func testDismissStartsTenMinuteCooldownForThatSubject() {
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan, settings: only(.stretched))
        e.startHalf(1, at: 0)
        let own = players(shape(plan, depth: 1))
        let first = run(&e, seconds: 400, own: own)
        XCTAssertEqual(first.map(\.type), [.stretched])
        e.dismiss(first[0].id, at: first[0].t)
        let next = run(&e, from: 402, seconds: 490, own: own)
        XCTAssertTrue(next.isEmpty, "same rule and subject held back for 10 minutes after Dismiss")
        let later = run(&e, from: 894, seconds: 300, own: own)
        XCTAssertEqual(later.map(\.type), [.stretched])
        XCTAssertEqual(e.cards.first?.status, .dismissed)

        e.endHalf()
        XCTAssertTrue(run(&e, from: 1300, seconds: 900, own: own).isEmpty, "nothing between halves")
        XCTAssertEqual(e.status, .notStarted)
    }

    func testDisabledTypeNeverFiresAndSensitivityChangesThreshold() {
        var settings = only(.stretched, .narrow)
        settings.enabled[.stretched] = false
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan, settings: settings)
        e.startHalf(1, at: 0)
        XCTAssertTrue(run(&e, seconds: 900, own: players(shape(plan, depth: 1))).isEmpty)

        // 0.83 depth: 43.6 m back to front, below 45 m (normal) but above 39 m (high sensitivity).
        var normal = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan, settings: only(.stretched))
        normal.startHalf(1, at: 0)
        XCTAssertTrue(run(&normal, seconds: 600, own: players(shape(plan, depth: 0.83))).isEmpty)
        settings = only(.stretched, sensitivity: [.stretched: .high])
        var high = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan, settings: settings)
        high.startHalf(1, at: 0)
        XCTAssertEqual(run(&high, seconds: 600, own: players(shape(plan, depth: 0.83))).first?.type, .stretched)
    }

    func testThresholdsScaleWithPitch() {
        let t = SuggestionThresholds.scaled(for: PitchDimensions(length: 52.5, width: 34))
        XCTAssertEqual(t.stretchedLength, 22.5, accuracy: 1e-9)
        XCTAssertEqual(t.gapDistance, 10, accuracy: 1e-9)
        XCTAssertEqual(t.slotDistance, 6, accuracy: 1e-9)
        XCTAssertEqual(t.narrowWidthShare, 0.45)
    }

    func testFormationNotAsPlanned() {
        let plan433 = FormationTemplate.presets.first { $0.name == "4-3-3" }!
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan433)
        e.startHalf(1, at: 0)
        let cards = run(&e, seconds: 700, own: players(shape(plan)))  // plays 4-4-2
        XCTAssertEqual(cards.first?.type, .formationNotAsPlanned)
        XCTAssertEqual(cards.first?.title, "Playing 4-4-2, not the planned 4-3-3")
    }

    func testSlotDistanceIsBlockRelative() {
        let id = UUID()
        // Player index 9 is a striker (slot 10). The whole team pushed up 20 m is not a problem.
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan, settings: only(.playerOutOfPosition))
        e.setPlayerNames([id: "Sam Reid"])
        e.startHalf(1, at: 0)
        XCTAssertTrue(run(&e, seconds: 900, own: players(shape(plan, shift: 20), linked: [9: (id, 10)])).isEmpty)

        // The striker drifting 15 m towards the touchline is.
        var pts = shape(plan)
        pts[9].y = max(0, pts[9].y - 15)
        var e2 = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan, settings: only(.playerOutOfPosition))
        e2.setPlayerNames([id: "Sam Reid"])
        e2.startHalf(1, at: 0)
        let c = run(&e2, seconds: 600, own: players(pts, linked: [9: (id, 10)]))
        XCTAssertEqual(c.first?.type, .playerOutOfPosition)
        XCTAssertEqual(c.first?.playersInvolved, [id])
        XCTAssertTrue(c.first?.title.hasPrefix("Sam Reid") ?? false)
    }

    func testSwapNeedsTwoLinkedPlayersInEachOthersSlots() {
        let a = UUID(), b = UUID()
        var pts = shape(plan)
        pts.swapAt(0, 3)  // left back and right back have swapped sides (slots 1 and 4)
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan)
        e.setPlayerNames([a: "Ana", b: "Bea"])
        var off = SuggestionSettings(); off.enabled[.playerOutOfPosition] = false
        e.settings = off
        e.startHalf(1, at: 0)
        let cards = run(&e, seconds: 700, own: players(pts, linked: [0: (a, 1), 3: (b, 4)]))
        XCTAssertEqual(cards.first?.type, .positionSwap)
        XCTAssertEqual(Set(cards.first?.playersInvolved ?? []), [a, b])
        XCTAssertEqual(e.unavailableReason(.positionSwap, linkedPlayers: 1), "Needs at least two players linked to tracked players.")
    }

    func testOutnumberedInDefensiveThird() {
        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: nil)
        e.startHalf(1, at: 0)
        // Opponent puts 7 in our defensive third against our 4.
        let cards = run(&e, seconds: 600, own: players(shape(plan)), opp: opponents(def: 7, mid: 3, att: 0))
        XCTAssertEqual(cards.first?.type, .outnumberedInThird)
        XCTAssertEqual(cards.first?.subject, "third0")
        XCTAssertEqual(cards.first?.evidence["deficit"] ?? 0, 3, accuracy: 1e-9)
        XCTAssertNil(e.unavailableReason(.outnumberedInThird, linkedPlayers: 0))
        XCTAssertNotNil(e.unavailableReason(.formationNotAsPlanned, linkedPlayers: 0))
    }

    func testGoalkeeperIsLeftOutOfShape() {
        let e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan)
        let s = e.measure(ShapeSnapshot(t: 0, own: players(shape(plan)), opponents: opponents(), trackedShare: 1))
        XCTAssertEqual(s.lineCounts, [4, 4, 2])
        XCTAssertEqual(s.thirdBalance, [0, 0, 0])
        XCTAssertEqual(s.length ?? 0, 31.5, accuracy: 0.01)
    }

    func testCardsPersistAndAppearInReport() throws {
        let store = try TactiQStore(db: SQLiteDatabase(path: ":memory:"))
        let team = Team(name: "First XI")
        try store.save(team)
        let match = Match(teamID: team.id, opponent: "Rivals")
        try store.save(match)

        var e = LiveSuggestionEngine(format: .elevenASide, dimensions: dims, intended: plan, settings: only(.stretched))
        e.startHalf(1, at: 0)
        let card = run(&e, seconds: 400, own: players(shape(plan, depth: 1)))[0]
        try store.saveSuggestion(card, matchID: match.id)
        try store.updateSuggestionStatus(id: card.id, status: .confirmed, resolvedAt: 420)

        let loaded = try store.suggestions(matchID: match.id)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].title, card.title)
        XCTAssertEqual(loaded[0].half, 1)
        XCTAssertEqual(loaded[0].evidence, card.evidence)
        XCTAssertEqual(loaded[0].status, .confirmed)
        XCTAssertEqual(loaded[0].resolvedAt, 420)

        let report = PostMatchReportBuilder.build(.init(samples: [], dimensions: dims, format: .elevenASide, attacksRightFirstHalf: true,
                                                        secondHalfStart: nil, intended: plan, playerNames: [:], suggestions: loaded))
        XCTAssertEqual(report.suggestions?.map(\.id), [card.id])
        let decoded = try JSONDecoder().decode(PostMatchReport.self, from: JSONEncoder().encode(report))
        XCTAssertEqual(decoded.suggestions?.count, 1)
    }
}
