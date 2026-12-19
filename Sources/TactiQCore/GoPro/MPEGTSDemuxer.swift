import Foundation

/// One H.264 access unit (Annex B bytes) taken out of the transport stream.
public struct H264AccessUnit: Sendable, Equatable {
    public let pts: Double?          // seconds (90 kHz clock / 90 000)
    public let annexB: [UInt8]
    public var nalUnits: [[UInt8]] { H264.splitAnnexB(annexB) }
    public var isKeyframe: Bool { nalUnits.contains { H264.nalType($0) == 5 } }
}

/// Minimal MPEG-2 transport stream demuxer for the GoPro preview stream:
/// reads PAT and PMT, follows the first H.264 elementary stream (stream_type 0x1B)
/// and returns complete PES payloads as access units. Feed it UDP datagrams as they arrive.
public struct MPEGTSDemuxer: Sendable {
    public static let packetSize = 188
    private var pmtPID: Int?
    public private(set) var videoPID: Int?
    private var pes: [UInt8] = []
    private var pesPTS: Double?
    private var collecting = false
    private var lastCC: Int?
    private var carry: [UInt8] = []
    public private(set) var packetsSeen = 0
    public private(set) var discontinuities = 0

    public init() {}

    /// Feeds raw bytes (any multiple or fragment of 188-byte packets); returns finished access units.
    public mutating func feed(_ bytes: [UInt8]) -> [H264AccessUnit] {
        var data = carry + bytes
        carry = []
        var out: [H264AccessUnit] = []
        var i = 0
        while i + Self.packetSize <= data.count {
            guard data[i] == 0x47 else { i += 1; continue }   // resync on the sync byte
            if let au = packet(data[i..<(i + Self.packetSize)]) { out.append(au) }
            i += Self.packetSize
        }
        if i < data.count { carry = Array(data[i...]) }
        data.removeAll()
        return out
    }

    /// Returns whatever PES is buffered (e.g. when the stream stops).
    public mutating func flush() -> H264AccessUnit? {
        defer { pes = []; collecting = false }
        return collecting && !pes.isEmpty ? H264AccessUnit(pts: pesPTS, annexB: pes) : nil
    }

    private mutating func packet(_ p: ArraySlice<UInt8>) -> H264AccessUnit? {
        packetsSeen += 1
        let b = Array(p)
        let pusi = b[1] & 0x40 != 0
        let pid = (Int(b[1] & 0x1F) << 8) | Int(b[2])
        let afc = (b[3] >> 4) & 0x3
        let cc = Int(b[3] & 0x0F)
        var offset = 4
        if afc == 2 || afc == 3 { offset += 1 + Int(b[4]) }
        guard afc == 1 || afc == 3, offset < Self.packetSize else { return nil }
        let payload = Array(b[offset...])

        if pid == 0 { parsePAT(payload, pusi: pusi); return nil }
        if pid == pmtPID { parsePMT(payload, pusi: pusi); return nil }
        guard pid == videoPID else { return nil }

        if let last = lastCC, (last + 1) & 0xF != cc { discontinuities += 1 }
        lastCC = cc

        var finished: H264AccessUnit?
        if pusi {
            if collecting && !pes.isEmpty { finished = H264AccessUnit(pts: pesPTS, annexB: pes) }
            pes = []; pesPTS = nil; collecting = false
            // PES header: 00 00 01 stream_id len(2) flags(2) header_len
            guard payload.count >= 9, payload[0] == 0, payload[1] == 0, payload[2] == 1 else { return finished }
            let ptsFlags = payload[7] >> 6
            let headerLen = Int(payload[8])
            if ptsFlags & 0x2 != 0, payload.count >= 14 { pesPTS = Self.timestamp(payload[9...13]) }
            let start = 9 + headerLen
            guard start <= payload.count else { return finished }
            pes = Array(payload[start...])
            collecting = true
        } else if collecting {
            pes += payload
        }
        return finished
    }

    static func timestamp(_ s: ArraySlice<UInt8>) -> Double {
        let a = Array(s)
        let v = (UInt64(a[0] >> 1) & 0x07) << 30 | UInt64(a[1]) << 22 | (UInt64(a[2] >> 1)) << 15
            | UInt64(a[3]) << 7 | UInt64(a[4] >> 1)
        return Double(v) / 90_000
    }

    private func section(_ payload: [UInt8], pusi: Bool) -> [UInt8]? {
        guard pusi, let first = payload.first else { return nil }
        let start = 1 + Int(first)                       // pointer field
        guard payload.count >= start + 3 else { return nil }
        let len = (Int(payload[start + 1] & 0x0F) << 8) | Int(payload[start + 2])
        guard payload.count >= start + 3 + len else { return nil }
        return Array(payload[start..<(start + 3 + len)])
    }

    private mutating func parsePAT(_ payload: [UInt8], pusi: Bool) {
        guard let s = section(payload, pusi: pusi), s.count >= 12, s[0] == 0x00 else { return }
        var i = 8
        while i + 4 <= s.count - 4 {                     // last 4 bytes are CRC
            let program = (Int(s[i]) << 8) | Int(s[i + 1])
            let pid = (Int(s[i + 2] & 0x1F) << 8) | Int(s[i + 3])
            if program != 0 { pmtPID = pid; return }
            i += 4
        }
    }

    private mutating func parsePMT(_ payload: [UInt8], pusi: Bool) {
        guard let s = section(payload, pusi: pusi), s.count >= 16, s[0] == 0x02 else { return }
        let infoLen = (Int(s[10] & 0x0F) << 8) | Int(s[11])
        var i = 12 + infoLen
        while i + 5 <= s.count - 4 {
            let type = s[i]
            let pid = (Int(s[i + 1] & 0x1F) << 8) | Int(s[i + 2])
            let esLen = (Int(s[i + 3] & 0x0F) << 8) | Int(s[i + 4])
            if type == 0x1B { if videoPID != pid { videoPID = pid; lastCC = nil }; return }
            i += 5 + esLen
        }
    }
}

public enum H264 {
    /// Splits Annex B bytes into NAL units (without start codes).
    public static func splitAnnexB(_ b: [UInt8]) -> [[UInt8]] {
        var starts: [(Int, Int)] = []   // (start code index, payload index)
        var i = 0
        while i + 3 <= b.count {
            if b[i] == 0, b[i + 1] == 0 {
                if b[i + 2] == 1 { starts.append((i, i + 3)); i += 3; continue }
                if i + 4 <= b.count, b[i + 2] == 0, b[i + 3] == 1 { starts.append((i, i + 4)); i += 4; continue }
            }
            i += 1
        }
        return starts.enumerated().compactMap { k, s in
            let end = k + 1 < starts.count ? starts[k + 1].0 : b.count
            return end > s.1 ? Array(b[s.1..<end]) : nil
        }
    }

    public static func nalType(_ nal: [UInt8]) -> Int { nal.first.map { Int($0 & 0x1F) } ?? -1 }

    /// NAL units as 4-byte big-endian length-prefixed (AVCC), the form VideoToolbox decodes.
    public static func avcc(_ nals: [[UInt8]]) -> [UInt8] {
        var out: [UInt8] = []
        for n in nals {
            let l = UInt32(n.count)
            out += [UInt8(l >> 24), UInt8((l >> 16) & 0xFF), UInt8((l >> 8) & 0xFF), UInt8(l & 0xFF)]
            out += n
        }
        return out
    }
}
