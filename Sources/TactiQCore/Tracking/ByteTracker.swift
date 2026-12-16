import Foundation

public enum TrackState: String, Codable, Sendable {
    /// Seen in fewer than `minHitsToConfirm` updates; not shown or stored yet.
    case tentative
    /// Matched in the latest update.
    case tracked
    /// Not matched recently; position is a Kalman prediction.
    case lost
}

/// One tracked person. `id` is an anonymous tracker number; it is never a
/// player identity. Linking to a roster player is a coach action stored elsewhere.
public struct Track: Identifiable, Sendable, Equatable {
    public let id: Int
    public internal(set) var state: TrackState
    public internal(set) var label: DetectionClass
    public internal(set) var box: BoundingBox
    /// Pixels per second in the analysed frame.
    public internal(set) var velocity: Point2D
    /// Confidence of the last matched detection.
    public internal(set) var confidence: Double
    public internal(set) var firstSeen: Double
    public internal(set) var lastSeen: Double
    public internal(set) var hits: Int
    /// Recent (time, foot point) samples, bounded.
    public internal(set) var history: [(t: Double, point: Point2D)]

    public static func == (a: Track, b: Track) -> Bool {
        a.id == b.id && a.state == b.state && a.box == b.box && a.lastSeen == b.lastSeen
    }
}

public struct ByteTrackConfig: Sendable, Equatable {
    /// Detections at or above this are "high" and matched first.
    public var highThreshold = 0.5
    /// Detections between low and high are used only to keep existing tracks alive.
    public var lowThreshold = 0.15
    /// A new track needs a detection at least this confident.
    public var newTrackThreshold = 0.6
    /// IoU-distance limits (1 - IoU) for each association stage.
    public var firstMatchMaxDistance = 0.8
    public var secondMatchMaxDistance = 0.5
    public var tentativeMatchMaxDistance = 0.7
    /// Lost tracks are kept this long before removal (tech doc: 2 s).
    public var maxLostSeconds = 2.0
    public var minHitsToConfirm = 2
    public var historyLength = 300

    public init() {}
}

/// ByteTrack (Zhang et al., 2022, MIT licence), re-implemented in Swift with a
/// time-aware Kalman filter. Tracks people only; the ball has `BallTracker`.
public final class ByteTracker {
    public private(set) var config: ByteTrackConfig
    private var tracks: [Int: (track: Track, kf: KalmanBoxFilter)] = [:]
    private var nextID = 1
    private var lastTime: Double?

    public init(config: ByteTrackConfig = ByteTrackConfig()) { self.config = config }

    public func reset() { tracks.removeAll(); nextID = 1; lastTime = nil }

    /// Confirmed tracks (tracked or lost), sorted by id.
    public var activeTracks: [Track] {
        tracks.values.map(\.track).filter { $0.state != .tentative }.sorted { $0.id < $1.id }
    }

    /// Advance to time `t` (seconds) with this frame's detections and return
    /// the confirmed tracks. Ball detections are ignored.
    @discardableResult
    public func update(detections all: [Detection], at t: Double) -> [Track] {
        let dt = lastTime.map { max(0, t - $0) } ?? 0
        lastTime = t
        for id in tracks.keys { tracks[id]!.kf.predict(dt: dt) }

        let people = all.filter { $0.label.isHuman }
        let high = people.filter { $0.confidence >= config.highThreshold }
        let low = people.filter { $0.confidence >= config.lowThreshold && $0.confidence < config.highThreshold }

        let confirmedIDs = tracks.values.filter { $0.track.state != .tentative }.map(\.track.id).sorted()
        let tentativeIDs = tracks.values.filter { $0.track.state == .tentative }.map(\.track.id).sorted()

        // Stage 1: high-confidence detections vs all confirmed tracks (tracked + lost).
        let s1 = associate(trackIDs: confirmedIDs, dets: high, maxDistance: config.firstMatchMaxDistance)
        for (id, d) in s1.matches { apply(d, to: id, at: t) }
        var remainingHigh = s1.unmatchedDets.map { high[$0] }

        // Stage 2: low-confidence detections vs still-unmatched tracks that were tracked last frame.
        let stillTracked = s1.unmatchedTracks.filter { tracks[$0]?.track.state == .tracked }
        let s2 = associate(trackIDs: stillTracked, dets: low, maxDistance: config.secondMatchMaxDistance)
        for (id, d) in s2.matches { apply(d, to: id, at: t) }
        let unmatchedConfirmed = Set(s1.unmatchedTracks).subtracting(s2.matches.map(\.0))
        for id in unmatchedConfirmed { tracks[id]?.track.state = .lost }

        // Stage 3: tentative tracks vs leftover high detections.
        let s3 = associate(trackIDs: tentativeIDs, dets: remainingHigh, maxDistance: config.tentativeMatchMaxDistance)
        for (id, d) in s3.matches { apply(d, to: id, at: t) }
        for id in s3.unmatchedTracks { tracks.removeValue(forKey: id) }  // a tentative miss is discarded
        remainingHigh = s3.unmatchedDets.map { remainingHigh[$0] }

        // New tracks.
        for d in remainingHigh where d.confidence >= config.newTrackThreshold {
            let id = nextID; nextID += 1
            let tr = Track(id: id, state: .tentative, label: d.label, box: d.box, velocity: .zero,
                           confidence: d.confidence, firstSeen: t, lastSeen: t, hits: 1,
                           history: [(t, d.box.footPoint)])
            tracks[id] = (tr, KalmanBoxFilter(box: d.box))
            if config.minHitsToConfirm <= 1 { tracks[id]!.track.state = .tracked }
        }

        // Lost tracks: expose the prediction; remove when stale.
        for (id, entry) in tracks where entry.track.state == .lost {
            if t - entry.track.lastSeen > config.maxLostSeconds {
                tracks.removeValue(forKey: id)
            } else {
                tracks[id]!.track.box = entry.kf.box
                tracks[id]!.track.velocity = entry.kf.velocity
            }
        }
        return activeTracks
    }

    private func apply(_ d: Detection, to id: Int, at t: Double) {
        guard var e = tracks[id] else { return }
        e.kf.update(box: d.box)
        e.track.box = e.kf.box
        e.track.velocity = e.kf.velocity
        e.track.confidence = d.confidence
        e.track.lastSeen = t
        e.track.hits += 1
        // Goalkeeper/referee labels are sticky once seen with high confidence.
        if d.label != e.track.label && d.confidence >= config.highThreshold { e.track.label = d.label }
        e.track.history.append((t, e.kf.box.footPoint))
        if e.track.history.count > config.historyLength { e.track.history.removeFirst() }
        if e.track.state == .tentative {
            e.track.state = e.track.hits >= config.minHitsToConfirm ? .tracked : .tentative
        } else {
            e.track.state = .tracked
        }
        tracks[id] = e
    }

    private func associate(trackIDs: [Int], dets: [Detection], maxDistance: Double)
        -> (matches: [(Int, Detection)], unmatchedTracks: [Int], unmatchedDets: [Int]) {
        guard !trackIDs.isEmpty, !dets.isEmpty else { return ([], trackIDs, Array(dets.indices)) }
        let cost = trackIDs.map { id -> [Double] in
            let predicted = tracks[id]!.kf.box
            return dets.map { 1 - predicted.iou(with: $0.box) }
        }
        let r = LinearAssignment.solve(cost, maxCost: maxDistance)
        return (r.matches.map { (trackIDs[$0.row], dets[$0.col]) },
                r.unmatchedRows.map { trackIDs[$0] }, r.unmatchedCols)
    }
}
