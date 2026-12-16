import XCTest
@testable import TactiQCore

final class TacticsTests: XCTestCase {
    let dims = PitchDimensions.elevenASide

    func positions(of t: FormationTemplate, jitter: Double = 0) -> [Point2D] {
        t.slots.filter { $0.role != "GK" }.enumerated().map { i, s in
            Point2D(x: s.x + (i % 2 == 0 ? jitter : -jitter), y: s.y + (i % 3 == 0 ? jitter : 0))
        }
    }

    func testPresetsHaveCorrectPlayerCounts() {
        for t in FormationTemplate.presets {
            XCTAssertEqual(t.slots.count, t.format.playersOnPitch, t.name)
            XCTAssertEqual(t.lines.reduce(0, +) + 1, t.slots.count, t.name)
        }
        XCTAssertEqual(FormationTemplate.presets(for: .elevenASide).count, 6)
    }

    func testLineClusteringExact() throws {
        let r = try XCTUnwrap(LineClustering.cluster([10, 11, 12, 30, 31, 50], k: 3))
        XCTAssertEqual(r.counts, [3, 2, 1])
        XCTAssertEqual(r.means[0], 11, accuracy: 1e-9)
    }

    func testObservedFormationRecognisesShapes() throws {
        for name in ["4-4-2", "4-3-3", "3-5-2", "5-3-2"] {
            let t = try XCTUnwrap(FormationTemplate.presets.first { $0.name == name })
            let obs = try XCTUnwrap(FormationObservation.analyse(positions: positions(of: t, jitter: 0.01), dims: dims,
                                                                  format: .elevenASide, intended: t))
            XCTAssertEqual(obs.observedName, name)
            XCTAssertEqual(obs.closestPreset, name)
            XCTAssertLessThan(try XCTUnwrap(obs.intendedMeanDeviation), 1.5)
        }
    }

    func testIntendedDeviationGrowsWhenShapeDiffers() throws {
        let t433 = try XCTUnwrap(FormationTemplate.presets.first { $0.name == "4-3-3" })
        let t442 = try XCTUnwrap(FormationTemplate.presets.first { $0.name == "4-4-2" })
        let obs = try XCTUnwrap(FormationObservation.analyse(positions: positions(of: t442), dims: dims,
                                                              format: .elevenASide, intended: t433))
        XCTAssertGreaterThan(try XCTUnwrap(obs.intendedMeanDeviation), 3)
        XCTAssertEqual(obs.intendedSlotDeviation.count, 10)
    }

    func testTeamShapeMeasurements() throws {
        let pts = [Point2D(x: 10, y: 10), Point2D(x: 10, y: 50), Point2D(x: 30, y: 10), Point2D(x: 30, y: 50)]
        let s = try XCTUnwrap(TeamShape.measure(pts))
        XCTAssertEqual(s.width, 40); XCTAssertEqual(s.depth, 20)
        XCTAssertEqual(s.compactnessArea, 800, accuracy: 1e-9)
        XCTAssertEqual(s.lineCounts, [2, 2])
        XCTAssertEqual(s.lineGaps, [20])
        XCTAssertNil(TeamShape.measure(Array(pts.prefix(2))))
    }

    func testAttackFrameFlipsSecondHalf() {
        let right = AttackFrame(dimensions: dims, attacksRight: true)
        let left = AttackFrame(dimensions: dims, attacksRight: false)
        XCTAssertEqual(right.normalise(Point2D(x: 105, y: 0)), Point2D(x: 1, y: 0))
        XCTAssertEqual(left.normalise(Point2D(x: 105, y: 0)), Point2D(x: 0, y: 1))
    }

    func testSmootherAndHeatmap() {
        var s = FormationSmoother(window: 5)
        _ = s.add("4-4-2"); _ = s.add("4-4-2"); _ = s.add("4-3-3")
        XCTAssertEqual(s.add("4-4-2").name, "4-4-2")
        var h = Heatmap(dimensions: dims, columns: 3, rows: 2)
        h.add(contentsOf: [Point2D(x: 1, y: 1), Point2D(x: 2, y: 2), Point2D(x: 100, y: 60), Point2D(x: 200, y: 5)])
        XCTAssertEqual(h.total, 3, "off-pitch point ignored")
        XCTAssertEqual(h.intensity(column: 0, row: 0), 1)
        XCTAssertEqual(h.intensity(column: 2, row: 1), 0.5)
        XCTAssertEqual(h.thirds[0], 2.0 / 3.0, accuracy: 1e-9)
    }
}
