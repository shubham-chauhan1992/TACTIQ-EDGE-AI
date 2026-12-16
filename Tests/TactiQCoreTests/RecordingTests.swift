import XCTest
@testable import TactiQCore

final class RecordingTests: XCTestCase {
    func testStorageEstimate() {
        // 1080p30 ≈ 8.096 Mbit/s * 1.02 ≈ 1.032 MB/s ≈ 62 MB/min
        let mins = StorageEstimator.minutesAvailable(freeBytes: 12_000_000_000, quality: .hd1080p30)
        XCTAssertEqual(mins, 10_000_000_000 / RecordingQuality.hd1080p30.estimatedBytesPerSecond / 60, accuracy: 1e-6)
        XCTAssertTrue(StorageEstimator.canRecordFullMatch(freeBytes: 12_000_000_000, quality: .hd1080p30))
        XCTAssertFalse(StorageEstimator.canRecordFullMatch(freeBytes: 3_000_000_000, quality: .uhd4k30))
        XCTAssertEqual(StorageEstimator.minutesAvailable(freeBytes: 1_000, quality: .hd720p30), 0)
    }

    func testMatchClockFlow() throws {
        var c = MatchClock(halfLengthMinutes: 45)
        XCTAssertEqual(c.display(at: 0), "00:00")
        try c.kickOff(at: 100)
        XCTAssertEqual(c.display(at: 100 + 61), "01:01")
        c.pause(at: 200)
        XCTAssertEqual(c.elapsedInPeriod(at: 500), 100)
        c.resume(at: 500)
        XCTAssertEqual(c.elapsedInPeriod(at: 510), 110)
        XCTAssertEqual(c.display(at: 500 + 45 * 60 - 100 + 70), "45:00+01:10")
        try c.endPeriod(at: 4000)
        XCTAssertEqual(c.display(at: 4100), "HT")
        try c.kickOff(at: 5000)
        XCTAssertEqual(c.display(at: 5000 + 60), "46:00")
        try c.endPeriod(at: 9000)
        XCTAssertEqual(c.display(at: 9001), "FT")
        XCTAssertThrowsError(try c.kickOff(at: 9100))
    }
}
