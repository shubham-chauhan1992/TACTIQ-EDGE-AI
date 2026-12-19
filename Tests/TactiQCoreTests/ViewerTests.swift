import XCTest
@testable import TactiQCore

final class ViewerTests: XCTestCase {
    func testMessagesRoundTripWithVersion() throws {
        let snap = ViewerSnapshot(t: 12, matchTitle: "vs Rivals", clock: "12:00 1st half", isRecording: true,
                                  suggestionStatus: "Suggestions on", observedFormation: "4-4-2",
                                  own: [Point2D(x: 0.3, y: 0.5)], pitch: .elevenASide)
        for m: ViewerMessage in [.snapshot(snap), .cardAnswer(cardID: UUID(), accept: true),
                                 .pairRequest(deviceID: UUID(), deviceName: "Coach iPhone", pin: "123456")] {
            XCTAssertEqual(try ViewerMessage.decode(m.encoded()), m)
        }
        let future = Data(#"{"v":99,"message":{"rejected":{"reason":"x"}}}"#.utf8)
        XCTAssertThrowsError(try ViewerMessage.decode(future))
    }

    func testPinIsSixDigitsExpiresAndLocksAfterFiveWrongTries() {
        var pin = PairingPIN(now: 0)
        XCTAssertEqual(pin.code.count, 6)
        XCTAssertTrue(pin.code.allSatisfy(\.isNumber))
        XCTAssertEqual(pin.secondsLeft(at: 30), 90)
        XCTAssertFalse(pin.isLive(at: 120))
        var p2 = PairingPIN(now: 0, code: "000111")
        for _ in 0..<5 { XCTAssertFalse(p2.verify("999999", at: 1)) }
        XCTAssertFalse(p2.verify("000111", at: 2), "locked after five wrong tries")
        XCTAssertTrue(PairingPIN(now: 0, code: "000111").isLive(at: 1))
        var p3 = PairingPIN(now: 0, code: "000111")
        XCTAssertTrue(p3.verify("000111", at: 1))
        _ = pin.verify(pin.code, at: 200)
    }

    func testPairingThenHelloThenRevoke() {
        var reg = ViewerPairingRegistry()
        let viewer = UUID()
        var pin: PairingPIN? = PairingPIN(now: 0, code: "424242")

        let wrong = reg.handle(.pairRequest(deviceID: viewer, deviceName: "Assistant", pin: "111111"), pin: &pin, now: 1, hostName: "Rec")
        XCTAssertNil(wrong.authorised)
        XCTAssertNotNil(pin, "PIN still usable after one wrong try")

        let ok = reg.handle(.pairRequest(deviceID: viewer, deviceName: "Assistant", pin: "424242"), pin: &pin, now: 2, hostName: "Rec")
        XCTAssertEqual(ok.authorised, viewer)
        guard case let .paired(token, host) = ok.reply else { return XCTFail("not paired") }
        XCTAssertEqual(host, "Rec")
        XCTAssertEqual(token.count, 64)
        XCTAssertNil(pin, "one PIN pairs one viewer")

        XCTAssertEqual(reg.handle(.hello(deviceID: viewer, deviceName: "Assistant", token: token), pin: &pin, now: 500, hostName: "Rec").authorised, viewer)
        XCTAssertNil(reg.handle(.hello(deviceID: viewer, deviceName: "Assistant", token: "bad"), pin: &pin, now: 500, hostName: "Rec").authorised)
        XCTAssertNil(reg.handle(.cardAnswer(cardID: UUID(), accept: true), pin: &pin, now: 500, hostName: "Rec").authorised,
                     "answers before pairing are refused")

        reg.revoke(viewer)
        XCTAssertNil(reg.handle(.hello(deviceID: viewer, deviceName: "Assistant", token: token), pin: &pin, now: 600, hostName: "Rec").authorised)
    }

    func testExpiredPinRefused() {
        var reg = ViewerPairingRegistry()
        var pin: PairingPIN? = PairingPIN(now: 0, code: "424242")
        XCTAssertNil(reg.handle(.pairRequest(deviceID: UUID(), deviceName: "x", pin: "424242"), pin: &pin, now: 121, hostName: "Rec").authorised)
    }
}
