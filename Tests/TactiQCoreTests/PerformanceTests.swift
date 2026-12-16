import XCTest
@testable import TactiQCore

final class PerformanceTests: XCTestCase {
    func testRollingRate() {
        var m = RollingRateMeter(window: 2)
        for i in 0..<21 { m.record(at: Double(i) * 0.1) }   // 10 Hz for 2 s
        XCTAssertEqual(m.rate, 10, accuracy: 1e-6)
        m.record(at: 10)                                     // old samples fall out
        XCTAssertEqual(m.rate, 0)
    }

    func testLatencyStats() {
        var s = LatencyStats(capacity: 100)
        for i in 1...100 { s.add(Double(i)) }
        XCTAssertEqual(s.mean, 50.5, accuracy: 1e-9)
        XCTAssertEqual(s.p95, 95, accuracy: 1)
        s.add(1000)
        XCTAssertEqual(s.samples.count, 100)
        XCTAssertEqual(s.totalCount, 101)
        XCTAssertEqual(s.max, 1000)
    }

    func testLatestValueSlotDropsStaleFrames() {
        let slot = LatestValueSlot<Int>()
        XCTAssertFalse(slot.offer(1))
        XCTAssertTrue(slot.offer(2))   // 1 dropped
        XCTAssertEqual(slot.take(), 2)
        XCTAssertNil(slot.take())
        XCTAssertEqual(slot.counters, .init(offered: 2, dropped: 1, taken: 1))
    }

    func testLatestValueSlotConcurrentOffersNeverBlock() {
        let slot = LatestValueSlot<Int>()
        DispatchQueue.concurrentPerform(iterations: 1000) { i in
            slot.offer(i)
            if i % 3 == 0 { _ = slot.take() }
        }
        let c = slot.counters
        XCTAssertEqual(c.offered, 1000)
        XCTAssertEqual(c.offered, c.dropped + c.taken + (slot.take() == nil ? 0 : 1))
    }

    func testAdaptivePolicy() {
        let p = AdaptiveInferencePolicy(targetFPS: 10, minimumFPS: 2)
        XCTAssertEqual(p.allowedFPS(thermal: .nominal, meanInferenceMs: 20), 10)
        // A slow model is capped at 80% of what it can sustain: 0.8 * 1000/200 = 4 FPS.
        XCTAssertEqual(p.allowedFPS(thermal: .nominal, meanInferenceMs: 200), 4, accuracy: 1e-9)
        XCTAssertEqual(p.allowedFPS(thermal: .serious, meanInferenceMs: 20), 4, accuracy: 1e-9)
        XCTAssertEqual(p.allowedFPS(thermal: .critical, meanInferenceMs: 20), 0)
        XCTAssertNil(p.minimumInterval(thermal: .critical, meanInferenceMs: 20))
        XCTAssertEqual(p.allowedFPS(thermal: .nominal, meanInferenceMs: 2000), 2, "floored at minimum")
    }
}
