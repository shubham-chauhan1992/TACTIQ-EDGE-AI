import XCTest
@testable import TactiQCore

final class CalibrationTests: XCTestCase {
    /// A known perspective mapping (pitch → image) used to synthesise taps.
    let truth = Homography(m: [12, 3, 200, 0.5, 6, 150, 0.0008, 0.004, 1])

    func image(of p: Point2D) -> Point2D { truth.apply(p)! }

    func testFourPointExactSolve() throws {
        let pitch = [Point2D(x: 0, y: 0), Point2D(x: 105, y: 0), Point2D(x: 105, y: 68), Point2D(x: 0, y: 68)]
        let img = pitch.map(image)
        let h = try Homography.solve(image: img, pitch: pitch)
        for p in [Point2D(x: 52.5, y: 34), Point2D(x: 11, y: 34), Point2D(x: 90, y: 5)] {
            let back = try XCTUnwrap(h.apply(image(of: p)))
            XCTAssertEqual(back.x, p.x, accuracy: 1e-6)
            XCTAssertEqual(back.y, p.y, accuracy: 1e-6)
        }
        let inv = try XCTUnwrap(h.inverse)
        XCTAssertEqual(try XCTUnwrap(inv.apply(Point2D(x: 52.5, y: 34))).x, image(of: Point2D(x: 52.5, y: 34)).x, accuracy: 1e-5)
    }

    func testLeastSquaresWithNoisyTapsAndPoorFitRejected() throws {
        let d = PitchDimensions.elevenASide
        var taps: [PitchLandmark: Point2D] = [:]
        for (i, l) in PitchLandmark.allCases.enumerated() {
            let p = image(of: l.position(in: d))
            taps[l] = Point2D(x: p.x + Double(i % 3) - 1, y: p.y + Double(i % 2))  // ±1 px tap noise
        }
        let cal = try PitchCalibration.make(points: taps, imageSize: Size2D(width: 1920, height: 1080), dimensions: d)
        XCTAssertLessThan(cal.meanErrorMetres, 0.5)
        let foot = try XCTUnwrap(cal.pitchPosition(ofImagePoint: image(of: Point2D(x: 30, y: 20))))
        XCTAssertEqual(foot.x, 30, accuracy: 0.5)
        XCTAssertEqual(foot.y, 20, accuracy: 0.5)

        // Swapping two landmarks (a typical tapping mistake) must be refused.
        var wrong = taps
        wrong[.farLeftCorner] = taps[.nearRightCorner]
        wrong[.nearRightCorner] = taps[.farLeftCorner]
        XCTAssertThrowsError(try PitchCalibration.make(points: wrong, imageSize: Size2D(width: 1920, height: 1080), dimensions: d))
    }

    func testCollinearOrTooFewPointsRejected() {
        let d = PitchDimensions.elevenASide
        let three: [PitchLandmark: Point2D] = [.farLeftCorner: .zero, .farRightCorner: Point2D(x: 1, y: 0), .nearLeftCorner: Point2D(x: 0, y: 1)]
        XCTAssertThrowsError(try PitchCalibration.make(points: three, imageSize: Size2D(width: 10, height: 10), dimensions: d))
        let line: [PitchLandmark: Point2D] = [.halfwayFar: Point2D(x: 1, y: 0), .centreCircleFar: Point2D(x: 1, y: 1),
                                              .centreSpot: Point2D(x: 1, y: 2), .halfwayNear: Point2D(x: 1, y: 3)]
        XCTAssertThrowsError(try PitchCalibration.make(points: line, imageSize: Size2D(width: 10, height: 10), dimensions: d))
    }

    func testOffPitchPointsAreNotMapped() throws {
        let d = PitchDimensions.elevenASide
        var taps: [PitchLandmark: Point2D] = [:]
        for l in [PitchLandmark.farLeftCorner, .farRightCorner, .nearRightCorner, .nearLeftCorner] { taps[l] = image(of: l.position(in: d)) }
        let cal = try PitchCalibration.make(points: taps, imageSize: Size2D(width: 1920, height: 1080), dimensions: d)
        XCTAssertNil(cal.pitchPosition(ofImagePoint: image(of: Point2D(x: -30, y: 20))))
    }

    func testDriftMonitorDetectsShiftButNotPlayers() {
        var m = CameraDriftMonitor(width: 32, height: 18)
        func scene(shift: Int, blob: Int?) -> [Double] {
            (0..<18).flatMap { y in (0..<32).map { x -> Double in
                if let b = blob, abs(x - b) < 2, abs(y - 9) < 3 { return 255 }  // a player
                let sx = x - shift
                return Double((sx * 37 + y * 91) % 200)
            } }
        }
        m.setReference(scene(shift: 0, blob: nil))
        XCTAssertFalse(m.needsRecalibration(scene(shift: 0, blob: 10)), "moving players are not camera movement")
        XCTAssertTrue(m.needsRecalibration(scene(shift: 3, blob: nil)))
    }
}
