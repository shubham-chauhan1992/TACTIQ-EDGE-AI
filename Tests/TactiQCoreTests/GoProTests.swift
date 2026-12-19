import XCTest
@testable import TactiQCore

final class GoProTests: XCTestCase {
    /// Builds TS packets: PAT (PMT on 0x1000), PMT (H.264 on 0x100), then PES packets.
    func makeStream(accessUnits: [[UInt8]], pts: [UInt64]) -> [UInt8] {
        func packet(pid: Int, pusi: Bool, cc: Int, payload: [UInt8]) -> [UInt8] {
            var p: [UInt8] = [0x47, UInt8((pusi ? 0x40 : 0) | (pid >> 8)), UInt8(pid & 0xFF)]
            let room = 184
            if payload.count >= room {
                p.append(0x10 | UInt8(cc & 0xF)); p += payload.prefix(room)
            } else {
                // Adaptation field stuffing to fill the packet.
                let afLen = room - payload.count - 1
                p.append(0x30 | UInt8(cc & 0xF)); p.append(UInt8(afLen))
                if afLen > 0 { p.append(0x00); p += [UInt8](repeating: 0xFF, count: afLen - 1) }
                p += payload
            }
            return p
        }
        func psi(_ table: [UInt8]) -> [UInt8] { [0] + table + [0, 0, 0, 0] }  // pointer + table + fake CRC
        var out: [UInt8] = []
        let patBody: [UInt8] = [0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xF0, 0x00]  // program 1 → PID 0x1000
        out += packet(pid: 0, pusi: true, cc: 0, payload: psi(patBody))
        let pmtBody: [UInt8] = [0x02, 0xB0, 18, 0, 1, 0xC1, 0, 0, 0xE1, 0x00, 0xF0, 0x00, 0x1B, 0xE1, 0x00, 0xF0, 0x00]
        out += packet(pid: 0x1000, pusi: true, cc: 0, payload: psi(pmtBody))
        var cc = 0
        for (au, t) in zip(accessUnits, pts) {
            let b0 = UInt8(truncatingIfNeeded: 0x21 | ((t >> 29) & 0x0E))
            let b1 = UInt8(truncatingIfNeeded: (t >> 22) & 0xFF)
            let b2 = UInt8(truncatingIfNeeded: ((t >> 14) & 0xFE) | 1)
            let b3 = UInt8(truncatingIfNeeded: (t >> 7) & 0xFF)
            let b4 = UInt8(truncatingIfNeeded: ((t << 1) & 0xFE) | 1)
            let ptsBytes: [UInt8] = [b0, b1, b2, b3, b4]
            let header: [UInt8] = [0, 0, 1, 0xE0, 0, 0, 0x80, 0x80, 5]
            let pes: [UInt8] = header + ptsBytes + au
            var rest = pes[...], first = true
            while !rest.isEmpty {
                let take = min(184, rest.count)
                // Let the last chunk use stuffing if short.
                out += packet(pid: 0x100, pusi: first, cc: cc, payload: Array(rest.prefix(take)))
                rest = rest.dropFirst(take); first = false; cc += 1
            }
        }
        return out
    }

    func testDemuxesAccessUnitsAcrossArbitraryDatagramSplits() {
        let sps: [UInt8] = [0x67, 0x64, 0x00, 0x1F, 0xAC]
        let pps: [UInt8] = [0x68, 0xEE, 0x3C, 0x80]
        let idr: [UInt8] = [0x65] + [UInt8](repeating: 0xAB, count: 400)
        let p1: [UInt8] = [0x41] + [UInt8](repeating: 0x11, count: 150)
        let sc4: [UInt8] = [0, 0, 0, 1], sc3: [UInt8] = [0, 0, 1]
        var au1: [UInt8] = sc4 + sps
        au1 += sc4 + pps
        au1 += sc3 + idr
        let au2: [UInt8] = sc4 + p1
        let stream = makeStream(accessUnits: [au1, au2, au2], pts: [90_000, 93_000, 96_000])

        var d = MPEGTSDemuxer()
        var got: [H264AccessUnit] = []
        var i = 0
        let sizes = [7, 1316, 500, 188, 3000]   // odd splits, as UDP might deliver
        var k = 0
        while i < stream.count {
            let n = min(sizes[k % sizes.count], stream.count - i)
            got += d.feed(Array(stream[i..<(i + n)])); i += n; k += 1
        }
        if let last = d.flush() { got.append(last) }

        XCTAssertEqual(d.videoPID, 0x100)
        XCTAssertEqual(got.count, 3)
        XCTAssertEqual(got[0].annexB, au1)
        XCTAssertEqual(got[0].pts ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(got[1].pts ?? 0, 93_000.0 / 90_000, accuracy: 1e-9)
        XCTAssertTrue(got[0].isKeyframe)
        XCTAssertFalse(got[1].isKeyframe)
        XCTAssertEqual(got[0].nalUnits.map(H264.nalType), [7, 8, 5])
        XCTAssertEqual(d.discontinuities, 0)
    }

    func testAVCCConversion() {
        let nals: [[UInt8]] = [[0x65, 1, 2], [0x41]]
        XCTAssertEqual(H264.avcc(nals), [0, 0, 0, 3, 0x65, 1, 2, 0, 0, 0, 1, 0x41])
        XCTAssertEqual(H264.splitAnnexB([0, 0, 1, 0x65, 1, 2, 0, 0, 0, 1, 0x41]), nals)
    }

    func testBLECommandsAndResponses() {
        XCTAssertEqual(GoPro.apControl(on: true), [0x03, 0x17, 0x01, 0x01])
        XCTAssertEqual(GoPro.apControl(on: false), [0x03, 0x17, 0x01, 0x00])
        XCTAssertEqual(GoPro.shutter(on: true), [0x03, 0x01, 0x01, 0x01])
        XCTAssertEqual(GoPro.keepAlivePacket, GoPro.commandPacket(id: 0x5B, params: [[66]]))
        XCTAssertEqual(GoPro.parseResponse([0x02, 0x17, 0x00], expecting: 0x17), .success)
        XCTAssertEqual(GoPro.parseResponse([0x02, 0x17, 0x02], expecting: 0x17), .error(2))
        XCTAssertNil(GoPro.parseResponse([0x02, 0x01, 0x00], expecting: 0x17))
        XCTAssertEqual(GoPro.wifiSSID, "b5f90002-aa8d-11e3-9046-0002a5d5c51b")
    }

    func testFeedMonitorStallAndBackoff() {
        var m = GoProFeedMonitor()
        XCTAssertFalse(m.hasFeed)
        m.frameDecoded(at: 10.05, receivedAt: 10.0)
        XCTAssertTrue(m.hasFeed)
        XCTAssertEqual(m.estimatedDelay, 0.26, accuracy: 1e-9)
        XCTAssertFalse(m.tick(at: 11))
        XCTAssertTrue(m.tick(at: 12.5))
        XCTAssertFalse(m.hasFeed, "no feed → suggestions pause")
        XCTAssertEqual([m.nextReconnectDelay(), m.nextReconnectDelay(), m.nextReconnectDelay(), m.nextReconnectDelay(), m.nextReconnectDelay()],
                       [1, 2, 4, 8, 10])
        m.frameDecoded(at: 40, receivedAt: 39.99)
        XCTAssertEqual(m.state, .live)
        XCTAssertEqual(m.nextReconnectDelay(), 1, "back-off resets after a frame")
    }
}
