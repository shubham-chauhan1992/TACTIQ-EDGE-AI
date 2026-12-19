import Foundation

/// Open GoPro constants and BLE message framing (HERO9 and later, including HERO13).
/// Reference: https://gopro.github.io/OpenGoPro/ble
public enum GoPro {
    public static func uuid(_ short: String) -> String { "b5f9\(short)-aa8d-11e3-9046-0002a5d5c51b" }

    public static let controlService = "FEA6"
    public static let wifiService = uuid("0001")
    public static let wifiSSID = uuid("0002")
    public static let wifiPassword = uuid("0003")
    public static let wifiState = uuid("0005")
    public static let command = uuid("0072")
    public static let commandResponse = uuid("0073")
    public static let settings = uuid("0074")
    public static let settingsResponse = uuid("0075")

    /// Camera address on its own Wi-Fi access point.
    public static let baseURL = "http://10.5.5.9:8080"
    public static let previewStart = "/gopro/camera/stream/start"
    public static let previewStop = "/gopro/camera/stream/stop"
    public static let keepAlive = "/gopro/camera/keep_alive"
    /// UDP port the preview stream (H.264 in MPEG-TS) is sent to.
    public static let previewPort: UInt16 = 8554
    /// GoPro's stated minimum preview latency; the app adds its own measured delay on top.
    public static let nominalCameraLatency = 0.21

    /// A short BLE command: one header byte (length), command id, then parameters as (length, value…) pairs.
    public static func commandPacket(id: UInt8, params: [[UInt8]] = []) -> [UInt8] {
        var body: [UInt8] = [id]
        for p in params { body.append(UInt8(p.count)); body += p }
        precondition(body.count <= 19, "short commands only")
        return [UInt8(body.count)] + body
    }

    /// Turn the camera's Wi-Fi access point on or off (command 0x17).
    public static func apControl(on: Bool) -> [UInt8] { commandPacket(id: 0x17, params: [[on ? 1 : 0]]) }
    /// BLE keep-alive (setting 91 = 66); stops the camera sleeping while connected.
    public static let keepAlivePacket: [UInt8] = [0x03, 0x5B, 0x01, 0x42]
    /// Start or stop recording on the GoPro's own card (shutter, command 0x01).
    public static func shutter(on: Bool) -> [UInt8] { commandPacket(id: 0x01, params: [[on ? 1 : 0]]) }

    public enum ResponseStatus: Equatable, Sendable { case success, error(UInt8), incomplete }

    /// Parses a short command response: [length, command id, status, …].
    public static func parseResponse(_ b: [UInt8], expecting id: UInt8) -> ResponseStatus? {
        guard b.count >= 3, b[0] & 0xE0 == 0 else { return b.isEmpty ? nil : .incomplete }
        guard b[1] == id else { return nil }
        return b[2] == 0 ? .success : .error(b[2])
    }
}

/// Live-feed health shown to the coach and used to pause suggestions.
public struct GoProFeedMonitor: Sendable {
    public enum State: Equatable, Sendable { case waiting, live, stalled, reconnecting(attempt: Int) }

    public private(set) var state: State = .waiting
    public private(set) var lastFrameAt: Double?
    /// Measured from datagram arrival to decoded frame (seconds), smoothed.
    public private(set) var localDelay: Double = 0
    public let stallAfter: Double
    private var attempts = 0

    public init(stallAfter: Double = 2) { self.stallAfter = stallAfter }

    /// Estimated delay behind real life: GoPro's minimum plus what this phone adds.
    public var estimatedDelay: Double { GoPro.nominalCameraLatency + localDelay }

    public mutating func frameDecoded(at now: Double, receivedAt: Double) {
        let d = max(0, now - receivedAt)
        localDelay = lastFrameAt == nil ? d : localDelay * 0.9 + d * 0.1
        lastFrameAt = now
        state = .live
        attempts = 0
    }

    /// Call periodically. Returns true when a reconnect should be attempted now.
    public mutating func tick(at now: Double) -> Bool {
        guard let last = lastFrameAt else { return false }
        if case .live = state, now - last > stallAfter { state = .stalled; return true }
        return false
    }

    /// Back-off before the next reconnect attempt: 1, 2, 4, 8, then every 10 s.
    public mutating func nextReconnectDelay() -> Double {
        attempts += 1
        state = .reconnecting(attempt: attempts)
        return min(10, pow(2, Double(attempts - 1)))
    }

    public var hasFeed: Bool { state == .live }
}
