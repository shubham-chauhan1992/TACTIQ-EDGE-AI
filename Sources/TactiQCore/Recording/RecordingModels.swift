import Foundation

/// Recording presets the coach can choose. Bitrates are HEVC targets chosen so
/// a full 90+ minute match fits comfortably on a 128 GB device.
public enum RecordingQuality: String, Codable, CaseIterable, Sendable, Identifiable {
    case hd720p30
    case hd1080p30
    case hd1080p60
    case uhd4k30

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hd720p30: return "720p · 30 fps"
        case .hd1080p30: return "1080p · 30 fps"
        case .hd1080p60: return "1080p · 60 fps"
        case .uhd4k30: return "4K · 30 fps"
        }
    }

    /// Landscape pixel dimensions.
    public var dimensions: (width: Int, height: Int) {
        switch self {
        case .hd720p30: return (1280, 720)
        case .hd1080p30, .hd1080p60: return (1920, 1080)
        case .uhd4k30: return (3840, 2160)
        }
    }

    public var framesPerSecond: Int { self == .hd1080p60 ? 60 : 30 }

    /// Target average video bitrate in bits per second (HEVC).
    public var videoBitrate: Int {
        switch self {
        case .hd720p30: return 4_000_000
        case .hd1080p30: return 8_000_000
        case .hd1080p60: return 12_000_000
        case .uhd4k30: return 25_000_000
        }
    }

    public static let audioBitrate = 96_000

    public var estimatedBytesPerSecond: Double {
        Double(videoBitrate + RecordingQuality.audioBitrate) / 8.0 * 1.02 // container overhead
    }

    /// 1080p30 is the default: whole-pitch footage with enough pixels per
    /// player for detection, without 4K's storage and thermal cost.
    public static let `default`: RecordingQuality = .hd1080p30
}

public enum StorageEstimator {
    /// Minutes of recording that fit in `freeBytes`, keeping `reserveBytes`
    /// free for the OS and the database.
    public static func minutesAvailable(freeBytes: Int64, quality: RecordingQuality,
                                        reserveBytes: Int64 = 2_000_000_000) -> Double {
        let usable = max(0, Double(freeBytes - reserveBytes))
        return usable / quality.estimatedBytesPerSecond / 60
    }

    /// Whether a full match of `matchMinutes` (plus 15 min margin) fits.
    public static func canRecordFullMatch(freeBytes: Int64, quality: RecordingQuality,
                                          matchMinutes: Double = 90) -> Bool {
        minutesAvailable(freeBytes: freeBytes, quality: quality) >= matchMinutes + 15
    }
}

/// Match period state, separate from the video recording clock: a match can be
/// recorded continuously across half-time while the match clock stops.
public enum MatchPeriod: String, Codable, Sendable, CaseIterable {
    case notStarted, firstHalf, halfTime, secondHalf, fullTime
}

/// Match clock driven by coach actions (kick-off, half-time, etc.). All times
/// are passed in explicitly so the clock is deterministic and testable.
public struct MatchClock: Codable, Sendable, Equatable {
    public private(set) var period: MatchPeriod = .notStarted
    public let halfLengthMinutes: Double
    private var periodStartedAt: Double?
    private var accumulatedInPeriod: Double = 0
    public private(set) var isPaused = false

    public init(halfLengthMinutes: Double = 45) { self.halfLengthMinutes = halfLengthMinutes }

    public enum ClockError: Error, Equatable { case invalidTransition(from: MatchPeriod, action: String) }

    public mutating func kickOff(at t: Double) throws {
        switch period {
        case .notStarted: period = .firstHalf
        case .halfTime: period = .secondHalf
        default: throw ClockError.invalidTransition(from: period, action: "kickOff")
        }
        periodStartedAt = t
        accumulatedInPeriod = 0
        isPaused = false
    }

    public mutating func endPeriod(at t: Double) throws {
        switch period {
        case .firstHalf: period = .halfTime
        case .secondHalf: period = .fullTime
        default: throw ClockError.invalidTransition(from: period, action: "endPeriod")
        }
        periodStartedAt = nil
        accumulatedInPeriod = 0
        isPaused = false
    }

    public mutating func pause(at t: Double) {
        guard !isPaused, let start = periodStartedAt else { return }
        accumulatedInPeriod += t - start
        periodStartedAt = nil
        isPaused = true
    }

    public mutating func resume(at t: Double) {
        guard isPaused, period == .firstHalf || period == .secondHalf else { return }
        periodStartedAt = t
        isPaused = false
    }

    /// Seconds played in the current period.
    public func elapsedInPeriod(at t: Double) -> Double {
        accumulatedInPeriod + (periodStartedAt.map { t - $0 } ?? 0)
    }

    /// Match minute display, e.g. "23:41" or "45:00+2:10" in stoppage time.
    public func display(at t: Double) -> String {
        let half = halfLengthMinutes * 60
        let offset: Double
        switch period {
        case .notStarted, .firstHalf, .halfTime: offset = 0
        case .secondHalf, .fullTime: offset = half
        }
        guard period == .firstHalf || period == .secondHalf else {
            switch period {
            case .notStarted: return "00:00"
            case .halfTime: return "HT"
            default: return "FT"
            }
        }
        let e = elapsedInPeriod(at: t)
        if e <= half { return MatchClock.mmss(offset + e) }
        return MatchClock.mmss(offset + half) + "+" + MatchClock.mmss(e - half)
    }

    public static func mmss(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
