import Foundation

public enum BallState: String, Codable, Sendable { case detected, predicted, lost }

public struct BallObservation: Sendable, Equatable {
    public let t: Double
    public let state: BallState
    /// Centre in frame pixels; nil when lost.
    public let position: Point2D?
    public let box: BoundingBox?
    /// Detector confidence when detected; decays while predicted; 0 when lost.
    public let confidence: Double
}

/// Tracks the single match ball. A detection is accepted only above the ball
/// threshold (enforced by the decoder) and, once tracking, only inside a gate
/// around the prediction. When the ball is not detected its position is
/// predicted for at most `maxPredictSeconds` and explicitly labelled
/// `.predicted`; after that it is `.lost` and no position is given.
public struct BallTracker: Sendable {
    public var maxPredictSeconds = 1.0
    /// Max distance (px) between prediction and a new detection, per second elapsed, plus a base.
    public var gateBase = 80.0
    public var gatePerSecond = 1500.0

    private var position: Point2D?
    private var velocity = Point2D.zero
    private var lastDetected: Double?
    private var lastTime: Double?
    private var lastBox: BoundingBox?
    private var lastDetectedPosition: Point2D?
    private var hasVelocity = false
    private var lastConfidence = 0.0

    public init() {}

    public mutating func update(balls: [Detection], at t: Double) -> BallObservation {
        let dt = lastTime.map { max(0, t - $0) } ?? 0
        lastTime = t
        let predicted = position.map { Point2D(x: $0.x + velocity.x * dt, y: $0.y + velocity.y * dt) }

        var candidates = balls.filter { $0.label == .ball }
        if let predicted, let since = lastDetected, t - since <= maxPredictSeconds {
            let gate = gateBase + gatePerSecond * (t - since)
            candidates = candidates.filter { $0.box.center.distance(to: predicted) <= gate }
            candidates.sort { $0.box.center.distance(to: predicted) < $1.box.center.distance(to: predicted) }
        } else {
            candidates.sort { $0.confidence > $1.confidence }
        }

        if let best = candidates.first {
            let c = best.box.center
            if let p = lastDetectedPosition, let ld = lastDetected, t - ld > 0, t - ld <= maxPredictSeconds {
                let inst = Point2D(x: (c.x - p.x) / (t - ld), y: (c.y - p.y) / (t - ld))
                // Light smoothing; the ball changes direction abruptly.
                velocity = hasVelocity
                    ? Point2D(x: 0.6 * inst.x + 0.4 * velocity.x, y: 0.6 * inst.y + 0.4 * velocity.y)
                    : inst
                hasVelocity = true
            } else {
                velocity = .zero
                hasVelocity = false
            }
            position = c
            lastDetectedPosition = c
            lastDetected = t
            lastBox = best.box
            lastConfidence = best.confidence
            return BallObservation(t: t, state: .detected, position: c, box: best.box, confidence: best.confidence)
        }

        if let predicted, let since = lastDetected, t - since <= maxPredictSeconds {
            position = predicted
            let decay = 1 - (t - since) / maxPredictSeconds
            let box = lastBox.map { BoundingBox(centerX: predicted.x, centerY: predicted.y, width: $0.width, height: $0.height) }
            return BallObservation(t: t, state: .predicted, position: predicted, box: box,
                                   confidence: lastConfidence * max(0, decay))
        }
        position = nil
        velocity = .zero
        hasVelocity = false
        return BallObservation(t: t, state: .lost, position: nil, box: nil, confidence: 0)
    }
}
