import XCTest
@testable import TactiQCore

final class TrackingTests: XCTestCase {
    func det(_ x: Double, _ y: Double, conf: Double = 0.9, label: DetectionClass = .player,
             w: Double = 20, h: Double = 50) -> Detection {
        Detection(box: BoundingBox(x: x, y: y, width: w, height: h), label: label, confidence: conf, modelClassIndex: 0)
    }

    func testHungarianOptimalAndThreshold() {
        let cost = [[4.0, 1, 3], [2, 0, 5], [3, 2, 2]]
        let r = LinearAssignment.solve(cost)
        let total = r.matches.reduce(0) { $0 + cost[$1.row][$1.col] }
        XCTAssertEqual(total, 5)  // (0,1)=1,(1,0)=2,(2,2)=2
        let limited = LinearAssignment.solve([[0.1, 0.9], [0.95, 0.99]], maxCost: 0.5)
        XCTAssertEqual(limited.matches.count, 1)
        XCTAssertEqual(limited.unmatchedRows, [1])
        XCTAssertEqual(limited.unmatchedCols, [1])
    }

    func testHungarianRectangular() {
        let r = LinearAssignment.solve([[1.0, 0.2, 3, 0.5]])
        XCTAssertEqual(r.matches.first?.col, 1)
        XCTAssertEqual(r.unmatchedCols, [0, 2, 3])
        let empty = LinearAssignment.solve([])
        XCTAssertTrue(empty.matches.isEmpty)
    }

    func testKalmanEstimatesConstantVelocity() {
        var kf = KalmanBoxFilter(box: BoundingBox(x: 0, y: 0, width: 20, height: 50))
        for i in 1...30 {
            kf.predict(dt: 0.1)
            kf.update(box: BoundingBox(x: Double(i) * 10, y: 0, width: 20, height: 50)) // 100 px/s
        }
        XCTAssertEqual(kf.velocity.x, 100, accuracy: 5)
        XCTAssertEqual(kf.velocity.y, 0, accuracy: 2)
        kf.predict(dt: 0.5)
        XCTAssertEqual(kf.box.center.x, 300 + 10 + 50, accuracy: 6)
    }

    func testStableIDsForMovingPlayers() {
        let tracker = ByteTracker()
        var ids: Set<Int> = []
        for f in 0..<20 {
            let t = Double(f) * 0.1
            let out = tracker.update(detections: [det(100 + Double(f) * 5, 100), det(400 - Double(f) * 5, 120)], at: t)
            if f >= 1 { XCTAssertEqual(out.count, 2) }
            ids.formUnion(out.map(\.id))
        }
        XCTAssertEqual(ids.count, 2, "no ID switches or duplicates")
    }

    func testTentativeTracksNeedTwoHitsAndSpuriousDetectionsVanish() {
        let tracker = ByteTracker()
        XCTAssertTrue(tracker.update(detections: [det(10, 10)], at: 0).isEmpty)
        XCTAssertEqual(tracker.update(detections: [det(11, 10)], at: 0.1).count, 1)
        // A one-frame false positive never becomes a track.
        _ = tracker.update(detections: [det(12, 10), det(500, 500)], at: 0.2)
        XCTAssertEqual(tracker.update(detections: [det(13, 10)], at: 0.3).count, 1)
    }

    func testLowConfidenceDetectionKeepsTrackAlive() {
        let tracker = ByteTracker()
        _ = tracker.update(detections: [det(100, 100)], at: 0)
        _ = tracker.update(detections: [det(102, 100)], at: 0.1)
        let out = tracker.update(detections: [det(104, 100, conf: 0.3)], at: 0.2)
        XCTAssertEqual(out.first?.state, .tracked)
        XCTAssertEqual(out.first?.confidence ?? 0, 0.3, accuracy: 1e-9)
    }

    func testOcclusionRecoveryWithinTwoSeconds() {
        let tracker = ByteTracker()
        var id = 0
        for f in 0..<5 { id = tracker.update(detections: [det(100 + Double(f) * 4, 100)], at: Double(f) * 0.1).first?.id ?? id }
        // Hidden for 1 s: the track is lost but kept, with a predicted box.
        var out: [Track] = []
        for f in 5..<15 { out = tracker.update(detections: [], at: Double(f) * 0.1) }
        XCTAssertEqual(out.first?.state, .lost)
        // Reappears where the motion predicts.
        out = tracker.update(detections: [det(100 + 15 * 4, 100)], at: 1.5)
        XCTAssertEqual(out.first?.id, id)
        XCTAssertEqual(out.first?.state, .tracked)
    }

    func testLostTracksRemovedAfterTwoSeconds() {
        let tracker = ByteTracker()
        _ = tracker.update(detections: [det(100, 100)], at: 0)
        _ = tracker.update(detections: [det(100, 100)], at: 0.1)
        XCTAssertEqual(tracker.update(detections: [], at: 2.0).count, 1)
        XCTAssertEqual(tracker.update(detections: [], at: 2.2).count, 0)
    }

    func testBallIsIgnoredByPlayerTracker() {
        let tracker = ByteTracker()
        _ = tracker.update(detections: [det(5, 5, label: .ball, w: 5, h: 5)], at: 0)
        XCTAssertTrue(tracker.update(detections: [det(5, 5, label: .ball, w: 5, h: 5)], at: 0.1).isEmpty)
    }

    func testBallPredictionIsLabelledAndExpires() {
        var b = BallTracker()
        let ball = { (x: Double) in Detection(box: BoundingBox(centerX: x, centerY: 50, width: 8, height: 8),
                                               label: .ball, confidence: 0.8, modelClassIndex: 3) }
        XCTAssertEqual(b.update(balls: [ball(100)], at: 0).state, .detected)
        XCTAssertEqual(b.update(balls: [ball(120)], at: 0.1).state, .detected) // 200 px/s
        let p = b.update(balls: [], at: 0.6)
        XCTAssertEqual(p.state, .predicted)
        XCTAssertEqual(p.position?.x ?? 0, 220, accuracy: 30)
        XCTAssertLessThan(p.confidence, 0.8)
        let lost = b.update(balls: [], at: 1.3)
        XCTAssertEqual(lost.state, .lost)
        XCTAssertNil(lost.position)
    }

    func testBallGateRejectsFarDetectionWhileTracking() {
        var b = BallTracker()
        let ball = { (x: Double, c: Double) in Detection(box: BoundingBox(centerX: x, centerY: 50, width: 8, height: 8),
                                                          label: .ball, confidence: c, modelClassIndex: 3) }
        _ = b.update(balls: [ball(100, 0.8)], at: 0)
        // A far-away "ball" (e.g. a white sock) 0.1 s later is outside the gate.
        let o = b.update(balls: [ball(1500, 0.9)], at: 0.1)
        XCTAssertEqual(o.state, .predicted)
    }
}
