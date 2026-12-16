import Foundation

/// Measures an event rate (e.g. inference FPS) over a sliding time window.
public struct RollingRateMeter: Sendable {
    public let window: Double
    private var timestamps: [Double] = []

    public init(window: Double = 2.0) { self.window = window }

    public mutating func record(at t: Double) {
        timestamps.append(t)
        let cutoff = t - window
        if let firstKept = timestamps.firstIndex(where: { $0 >= cutoff }), firstKept > 0 {
            timestamps.removeFirst(firstKept)
        }
    }

    /// Events per second across the samples in the window.
    public var rate: Double {
        guard timestamps.count >= 2, let first = timestamps.first, let last = timestamps.last,
              last > first else { return 0 }
        return Double(timestamps.count - 1) / (last - first)
    }
}

/// Latency statistics over the most recent `capacity` samples.
public struct LatencyStats: Sendable, Codable {
    public let capacity: Int
    public private(set) var samples: [Double] = []
    public private(set) var totalCount: Int = 0

    public init(capacity: Int = 300) { self.capacity = capacity }

    public mutating func add(_ ms: Double) {
        samples.append(ms)
        totalCount += 1
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }

    public var mean: Double { samples.isEmpty ? 0 : samples.reduce(0, +) / Double(samples.count) }
    public var p50: Double { percentile(0.5) }
    public var p95: Double { percentile(0.95) }
    public var max: Double { samples.max() ?? 0 }

    public func percentile(_ p: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let s = samples.sorted()
        let idx = Int((Double(s.count - 1) * p).rounded())
        return s[Swift.min(Swift.max(idx, 0), s.count - 1)]
    }
}

/// A one-slot, thread-safe mailbox between the camera thread and the inference
/// worker. The camera always `offer`s the newest frame; if the worker is still
/// busy the previous unconsumed frame is replaced (dropped). This bounds
/// memory, keeps latency to at most one frame of queueing, and guarantees the
/// recording path never waits on inference.
public final class LatestValueSlot<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?
    private var _offered = 0
    private var _dropped = 0
    private var _taken = 0

    public init() {}

    /// Returns true if a previously offered, unconsumed value was dropped.
    @discardableResult
    public func offer(_ v: Value) -> Bool {
        lock.lock(); defer { lock.unlock() }
        _offered += 1
        let dropped = value != nil
        if dropped { _dropped += 1 }
        value = v
        return dropped
    }

    public func take() -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard let v = value else { return nil }
        value = nil
        _taken += 1
        return v
    }

    public struct Counters: Equatable, Sendable { public let offered, dropped, taken: Int }

    public var counters: Counters {
        lock.lock(); defer { lock.unlock() }
        return Counters(offered: _offered, dropped: _dropped, taken: _taken)
    }
}

/// Platform-neutral mirror of `ProcessInfo.ThermalState`.
public enum DeviceThermalState: Int, Codable, Sendable, Comparable {
    case nominal = 0, fair, serious, critical
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Decides how often to run inference given the thermal state and how long
/// inference is actually taking. Recording is never throttled by this policy;
/// only analysis frames are skipped.
public struct AdaptiveInferencePolicy: Sendable, Codable, Equatable {
    /// Target detector rate at nominal temperature (spec: 5-10 FPS).
    public var targetFPS: Double
    public var minimumFPS: Double

    public init(targetFPS: Double = 10, minimumFPS: Double = 2) {
        self.targetFPS = targetFPS; self.minimumFPS = minimumFPS
    }

    public func allowedFPS(thermal: DeviceThermalState, meanInferenceMs: Double) -> Double {
        let thermalCap: Double
        switch thermal {
        case .nominal: thermalCap = targetFPS
        case .fair: thermalCap = targetFPS * 0.75
        case .serious: thermalCap = targetFPS * 0.4
        case .critical: thermalCap = 0 // pause analysis; recording continues
        }
        guard thermalCap > 0 else { return 0 }
        // Never schedule faster than ~80% of what the model can sustain, so the
        // Neural Engine has idle time and the queue does not build up.
        let sustainable = meanInferenceMs > 0 ? 0.8 * 1000 / meanInferenceMs : thermalCap
        return max(minimumFPS, min(thermalCap, sustainable))
    }

    /// Minimum seconds between two frames handed to the detector.
    public func minimumInterval(thermal: DeviceThermalState, meanInferenceMs: Double) -> Double? {
        let fps = allowedFPS(thermal: thermal, meanInferenceMs: meanInferenceMs)
        return fps > 0 ? 1 / fps : nil
    }
}
