import XCTest
@testable import TactiQCore

final class TeamTests: XCTestCase {
    typealias RGB = (r: UInt8, g: UInt8, b: UInt8)
    let grass: RGB = (40, 140, 50)

    /// A synthetic frame: grass everywhere, with the given kit colour inside `box`'s torso.
    func feature(kit: RGB, noise: Int = 0, seed: Int = 0) -> ColorFeature? {
        let box = BoundingBox(x: 100, y: 100, width: 40, height: 100)
        let torso = ColorFeature.torso(of: box)
        return ColorFeature.extract(box: box, imageSize: Size2D(width: 400, height: 400)) { x, y in
            guard Double(x) >= torso.minX, Double(x) < torso.maxX, Double(y) >= torso.minY, Double(y) < torso.maxY else { return self.grass }
            // Mix in some grass and noise, as real crops have.
            if (x * 7 + y * 13 + seed) % 5 == 0 { return self.grass }
            let n = noise == 0 ? 0 : ((x * 31 + y * 17 + seed) % (2 * noise + 1)) - noise
            func c(_ v: UInt8) -> UInt8 { UInt8(max(0, min(255, Int(v) + n))) }
            return (c(kit.r), c(kit.g), c(kit.b))
        }
    }

    func testHSVConversion() {
        let (h, s, v) = ColorFeature.hsv(255, 0, 0)
        XCTAssertEqual(h, 0); XCTAssertEqual(s, 1); XCTAssertEqual(v, 1)
        XCTAssertEqual(ColorFeature.hsv(0, 0, 255).0, 240, accuracy: 1e-9)
        XCTAssertEqual(ColorFeature.hsv(128, 128, 128).1, 0)
    }

    func testGrassIsExcluded() {
        XCTAssertNil(ColorFeature.extract(box: BoundingBox(x: 0, y: 0, width: 40, height: 100),
                                          imageSize: Size2D(width: 100, height: 100)) { _, _ in self.grass })
    }

    func testRedVsWhiteTeamsSeparatedAndOutliersFlagged() throws {
        var samples: [ColorFeature] = []
        for i in 0..<40 {
            samples.append(try XCTUnwrap(feature(kit: (200, 30, 30), noise: 20, seed: i)))
            samples.append(try XCTUnwrap(feature(kit: (235, 235, 235), noise: 15, seed: i)))
        }
        for i in 0..<6 { samples.append(try XCTUnwrap(feature(kit: (240, 220, 0), noise: 10, seed: i))) } // yellow keeper
        let model = try TeamColorModel.fit(samples)
        let red = model.assign(try XCTUnwrap(feature(kit: (190, 40, 35), noise: 20, seed: 99)))
        let white = model.assign(try XCTUnwrap(feature(kit: (240, 240, 240), seed: 98)))
        XCTAssertNotEqual(red.cluster, .other)
        XCTAssertNotEqual(white.cluster, .other)
        XCTAssertNotEqual(red.cluster, white.cluster)
        XCTAssertGreaterThan(red.confidence, 0.3)
        let keeper = model.assign(try XCTUnwrap(feature(kit: (30, 30, 220), seed: 5))) // blue: neither kit
        XCTAssertEqual(keeper.cluster, .other)
    }

    func testFitRefusesTooFewSamplesOrIdenticalKits() throws {
        let one = try XCTUnwrap(feature(kit: (200, 30, 30)))
        XCTAssertThrowsError(try TeamColorModel.fit([one, one]))
        let same = (0..<60).compactMap { feature(kit: (200, 30, 30), noise: 5, seed: $0) }
        XCTAssertThrowsError(try TeamColorModel.fit(same))
    }

    func testVoterMajorityAndCoachOverride() {
        var v = TrackTeamVoter(window: 10)
        XCTAssertEqual(v.team(for: 1).source, .none)
        for i in 0..<10 { v.add(TeamAssignment(cluster: i < 8 ? .teamA : .teamB, confidence: 0.6), trackID: 1) }
        let r = v.team(for: 1)
        XCTAssertEqual(r.cluster, .teamA)
        XCTAssertEqual(r.source, .model)
        XCTAssertGreaterThan(r.confidence, 0.7)
        v.setOverride(.teamB, trackID: 1)
        XCTAssertEqual(v.team(for: 1), .init(cluster: .teamB, confidence: 1, source: .coach))
    }

    func testFewVotesGiveLowConfidence() {
        var v = TrackTeamVoter(window: 30)
        v.add(TeamAssignment(cluster: .teamA, confidence: 0.9), trackID: 7)
        XCTAssertLessThan(v.team(for: 7).confidence, 0.2)
    }
}
