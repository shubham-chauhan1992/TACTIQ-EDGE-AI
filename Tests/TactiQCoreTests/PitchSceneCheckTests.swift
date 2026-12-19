import XCTest
@testable import TactiQCore

final class PitchSceneCheckTests: XCTestCase {
    let w = 64, h = 36

    func image(_ pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) -> [UInt8] {
        var out: [UInt8] = []
        for y in 0..<h { for x in 0..<w { let p = pixel(x, y); out += [p.0, p.1, p.2] } }
        return out
    }

    func testGrassWithLinesIsPitchAndCarParkIsNot() {
        // Sky on top, grass below with two painted lines.
        let pitch = image { _, y in
            if y < 10 { return (150, 190, 230) }
            if y == 20 || y == 30 { return (240, 240, 240) }
            return (40, 120, 50)
        }
        let m = PitchSceneCheck.measure(rgb: pitch, width: w, height: h)
        XCTAssertGreaterThan(m.turfShare, 0.8)
        XCTAssertEqual(m.whiteLineRows, 2)
        XCTAssertTrue(m.looksLikePitch)

        // Grey tarmac and a brown fence.
        let carPark = image { x, _ in x % 7 == 0 ? (120, 80, 40) : (90, 90, 95) }
        XCTAssertFalse(PitchSceneCheck.measure(rgb: carPark, width: w, height: h).looksLikePitch)

        // Dark floodlit artificial turf still counts.
        let night = image { _, _ in (20, 60, 35) }
        XCTAssertTrue(PitchSceneCheck.measure(rgb: night, width: w, height: h).looksLikePitch)
    }

    func testDebounceAndUseAnyway() {
        var c = PitchSceneCheck()
        let no = PitchSceneCheck.Measurement(turfShare: 0.05, whiteLineRows: 0)
        let yes = PitchSceneCheck.Measurement(turfShare: 0.7, whiteLineRows: 3)
        XCTAssertTrue(c.update(no, at: 0), "starts assuming a pitch")
        XCTAssertTrue(c.update(no, at: 4))
        XCTAssertFalse(c.update(no, at: 5.5), "switches after 5 s")
        XCTAssertFalse(c.update(yes, at: 6))
        XCTAssertFalse(c.update(no, at: 7), "a one-off flicker resets the timer")
        XCTAssertFalse(c.update(yes, at: 8))
        XCTAssertTrue(c.update(yes, at: 13.5))
        c.overridden = true
        XCTAssertTrue(c.update(no, at: 20))
        XCTAssertTrue(c.update(no, at: 40))
    }
}
