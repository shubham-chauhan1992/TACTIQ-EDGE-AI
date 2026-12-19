import Foundation

// Second-iPhone viewer (Beta, D-019). The recording iPhone is the host and the
// source of truth; a paired viewer iPhone nearby receives 2 Hz summaries and
// cards, and sends Accept/Dismiss back. No video is ever sent.

/// What the viewer shows. Built on the host from measured data only.
public struct ViewerSnapshot: Codable, Sendable, Equatable {
    public var t: Double
    public var matchTitle: String
    /// Match clock as shown on the host, e.g. "23:14 1st half".
    public var clock: String
    public var isRecording: Bool
    /// One line: suggestions running, paused (and why), or not started.
    public var suggestionStatus: String
    public var plannedFormation: String?
    public var observedFormation: String?
    public var lengthMetres: Double?
    public var widthMetres: Double?
    public var defenceMidfieldGapMetres: Double?
    public var trackedShare: Double?
    /// Your players and opponents on the pitch, normalised 0...1 (x along the pitch as seen from the camera).
    public var own: [Point2D]
    public var opponents: [Point2D]
    public var pitch: PitchDimensions?
    /// The card waiting for an answer, if any.
    public var openCard: LiveSuggestionCard?

    public init(t: Double, matchTitle: String, clock: String, isRecording: Bool, suggestionStatus: String,
                plannedFormation: String? = nil, observedFormation: String? = nil, lengthMetres: Double? = nil,
                widthMetres: Double? = nil, defenceMidfieldGapMetres: Double? = nil, trackedShare: Double? = nil,
                own: [Point2D] = [], opponents: [Point2D] = [], pitch: PitchDimensions? = nil, openCard: LiveSuggestionCard? = nil) {
        self.t = t; self.matchTitle = matchTitle; self.clock = clock; self.isRecording = isRecording
        self.suggestionStatus = suggestionStatus; self.plannedFormation = plannedFormation
        self.observedFormation = observedFormation; self.lengthMetres = lengthMetres; self.widthMetres = widthMetres
        self.defenceMidfieldGapMetres = defenceMidfieldGapMetres; self.trackedShare = trackedShare
        self.own = own; self.opponents = opponents; self.pitch = pitch; self.openCard = openCard
    }
}

public enum ViewerMessage: Codable, Sendable, Equatable {
    // Viewer → host
    /// First message from a viewer that paired before.
    case hello(deviceID: UUID, deviceName: String, token: String)
    /// First message from a new viewer: the PIN shown on the host.
    case pairRequest(deviceID: UUID, deviceName: String, pin: String)
    case cardAnswer(cardID: UUID, accept: Bool)
    // Host → viewer
    case paired(token: String, hostName: String)
    case rejected(reason: String)
    case snapshot(ViewerSnapshot)

    public static let protocolVersion = 1

    public func encoded() throws -> Data {
        try JSONEncoder().encode(Envelope(v: Self.protocolVersion, message: self))
    }

    public static func decode(_ data: Data) throws -> ViewerMessage {
        let e = try JSONDecoder().decode(Envelope.self, from: data)
        guard e.v == protocolVersion else { throw ViewerProtocolError.unsupportedVersion(e.v) }
        return e.message
    }

    struct Envelope: Codable { var v: Int; var message: ViewerMessage }
}

public enum ViewerProtocolError: Error, Equatable { case unsupportedVersion(Int) }

/// A 6-digit PIN shown on the host for 2 minutes. Five wrong tries end it.
public struct PairingPIN: Sendable, Equatable {
    public let code: String
    public let expiresAt: Double
    public private(set) var failedAttempts = 0
    public static let lifetime: Double = 120
    public static let maxAttempts = 5

    public init(now: Double, code: String? = nil) {
        var rng = SystemRandomNumberGenerator()
        self.code = code ?? String(format: "%06d", Int.random(in: 0...999_999, using: &rng))
        expiresAt = now + Self.lifetime
    }

    public func isLive(at now: Double) -> Bool { now < expiresAt && failedAttempts < Self.maxAttempts }
    public func secondsLeft(at now: Double) -> Int { max(0, Int((expiresAt - now).rounded(.up))) }

    /// Constant-time comparison; counts failures.
    public mutating func verify(_ attempt: String, at now: Double) -> Bool {
        guard isLive(at: now) else { return false }
        let a = Array(attempt.utf8), b = Array(code.utf8)
        var diff = a.count ^ b.count
        for i in 0..<min(a.count, b.count) { diff |= Int(a[i] ^ b[i]) }
        if diff == 0 { return true }
        failedAttempts += 1
        return false
    }
}

/// A viewer the host has paired with. The token is what the viewer presents later.
public struct PairedViewer: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID          // viewer's device id
    public var name: String
    public var token: String
    public var pairedAt: Date
    public var lastSeen: Date?

    public init(id: UUID, name: String, token: String, pairedAt: Date, lastSeen: Date? = nil) {
        self.id = id; self.name = name; self.token = token; self.pairedAt = pairedAt; self.lastSeen = lastSeen
    }
}

/// Host-side pairing rules. Persisted by the app (Keychain); pure logic here.
public struct ViewerPairingRegistry: Codable, Sendable, Equatable {
    public private(set) var viewers: [PairedViewer] = []
    public init(viewers: [PairedViewer] = []) { self.viewers = viewers }

    public static func newToken() -> String {
        var rng = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &rng)) }.joined()
    }

    /// Handles a viewer's first message. Returns the reply to send and whether the viewer may receive data.
    public mutating func handle(_ m: ViewerMessage, pin: inout PairingPIN?, now: Double, date: Date = Date(),
                                hostName: String) -> (reply: ViewerMessage, authorised: UUID?) {
        switch m {
        case let .hello(id, name, token):
            guard let i = viewers.firstIndex(where: { $0.id == id }), Self.equal(viewers[i].token, token) else {
                return (.rejected(reason: "This iPhone is not paired. Pair again with a PIN from the recording iPhone."), nil)
            }
            viewers[i].lastSeen = date; viewers[i].name = name
            return (.paired(token: token, hostName: hostName), id)
        case let .pairRequest(id, name, attempt):
            guard var p = pin, p.isLive(at: now) else {
                return (.rejected(reason: "No pairing PIN is showing. Tap \u{201C}Pair a viewer\u{201D} on the recording iPhone."), nil)
            }
            let ok = p.verify(attempt, at: now)
            pin = ok ? nil : p          // a PIN pairs one viewer only
            guard ok else { return (.rejected(reason: "Wrong PIN."), nil) }
            let token = Self.newToken()
            viewers.removeAll { $0.id == id }
            viewers.append(PairedViewer(id: id, name: name, token: token, pairedAt: date, lastSeen: date))
            return (.paired(token: token, hostName: hostName), id)
        default:
            return (.rejected(reason: "Pair first."), nil)
        }
    }

    public mutating func revoke(_ id: UUID) { viewers.removeAll { $0.id == id } }

    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var d = x.count ^ y.count
        for i in 0..<min(x.count, y.count) { d |= Int(x[i] ^ y[i]) }
        return d == 0
    }
}
