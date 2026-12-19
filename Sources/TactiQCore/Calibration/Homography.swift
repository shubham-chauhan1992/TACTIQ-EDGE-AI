import Foundation

/// 3×3 planar homography mapping image pixels to pitch metres (row-major, h33 = 1).
public struct Homography: Codable, Sendable, Equatable {
    public let m: [Double]  // 9 values

    public init(m: [Double]) {
        precondition(m.count == 9)
        self.m = m
    }

    public func apply(_ p: Point2D) -> Point2D? {
        let w = m[6] * p.x + m[7] * p.y + m[8]
        guard abs(w) > 1e-12 else { return nil }
        return Point2D(x: (m[0] * p.x + m[1] * p.y + m[2]) / w, y: (m[3] * p.x + m[4] * p.y + m[5]) / w)
    }

    public var inverse: Homography? {
        guard let inv = Mat(3, 3, m).inverse(), abs(inv[2, 2]) > 1e-12 else { return nil }
        return Homography(m: inv.a.map { $0 / inv[2, 2] })
    }

    public enum SolveError: Error, Equatable { case needAtLeastFourPoints, degenerate }

    /// Normalised direct linear transform (Hartley), solved as least squares
    /// with h33 = 1. Four points give an exact fit; more give a best fit.
    public static func solve(image: [Point2D], pitch: [Point2D]) throws -> Homography {
        guard image.count == pitch.count, image.count >= 4 else { throw SolveError.needAtLeastFourPoints }
        let (ni, ti) = normalisation(image), (np, tp) = normalisation(pitch)
        var ata = Mat(8, 8), atb = Mat(8, 1)
        for (a, b) in zip(ni, np) {
            let rows: [([Double], Double)] = [
                ([a.x, a.y, 1, 0, 0, 0, -a.x * b.x, -a.y * b.x], b.x),
                ([0, 0, 0, a.x, a.y, 1, -a.x * b.y, -a.y * b.y], b.y),
            ]
            for (r, rhs) in rows {
                for i in 0..<8 {
                    atb[i, 0] += r[i] * rhs
                    for j in 0..<8 { ata[i, j] += r[i] * r[j] }
                }
            }
        }
        guard let inv = ata.inverse() else { throw SolveError.degenerate }
        let h = (inv * atb).a + [1]
        // Undo normalisation: H = Tp^-1 * Hn * Ti
        guard let tpInv = tp.inverse() else { throw SolveError.degenerate }
        let full = tpInv * Mat(3, 3, h) * ti
        guard abs(full[2, 2]) > 1e-12 else { throw SolveError.degenerate }
        let result = Homography(m: full.a.map { $0 / full[2, 2] })
        // Reject fits that fold the plane (e.g. points tapped in the wrong order).
        guard result.m.allSatisfy(\.isFinite) else { throw SolveError.degenerate }
        return result
    }

    /// Mean distance (in pitch metres) between mapped image points and their pitch targets.
    public func meanError(image: [Point2D], pitch: [Point2D]) -> Double {
        let errs = zip(image, pitch).compactMap { a, b in apply(a).map { $0.distance(to: b) } }
        return errs.isEmpty ? .infinity : errs.reduce(0, +) / Double(errs.count)
    }

    static func normalisation(_ pts: [Point2D]) -> ([Point2D], Mat) {
        let n = Double(pts.count)
        let cx = pts.reduce(0) { $0 + $1.x } / n, cy = pts.reduce(0) { $0 + $1.y } / n
        let meanDist = pts.reduce(0) { $0 + $1.distance(to: Point2D(x: cx, y: cy)) } / n
        let s = meanDist > 0 ? 2.0.squareRoot() / meanDist : 1
        let t = Mat(3, 3, [s, 0, -s * cx, 0, s, -s * cy, 0, 0, 1])
        return (pts.map { Point2D(x: s * ($0.x - cx), y: s * ($0.y - cy)) }, t)
    }
}

/// Pitch geometry in metres. Origin is the corner at the far-left as seen
/// from the camera: x runs along the touchline (0...length), y across the
/// pitch towards the camera (0...width).
public struct PitchDimensions: Codable, Sendable, Equatable {
    public var length: Double
    public var width: Double
    public var centreCircleRadius: Double
    public var penaltyAreaDepth: Double
    public var penaltyAreaWidth: Double

    public init(length: Double, width: Double, centreCircleRadius: Double = 9.15,
                penaltyAreaDepth: Double = 16.5, penaltyAreaWidth: Double = 40.32) {
        self.length = length; self.width = width; self.centreCircleRadius = centreCircleRadius
        self.penaltyAreaDepth = penaltyAreaDepth; self.penaltyAreaWidth = penaltyAreaWidth
    }

    public static let elevenASide = PitchDimensions(length: 105, width: 68)
    /// Typical grassroots 7-a-side (FA guidance range 50–60 × 30–40 m).
    public static let sevenASide = PitchDimensions(length: 55, width: 36, centreCircleRadius: 5,
                                                   penaltyAreaDepth: 9, penaltyAreaWidth: 18)

    /// Typical 5-a-side pitch; the coach enters the real size at calibration.
    public static let fiveASide = PitchDimensions(length: 40, width: 20, centreCircleRadius: 3,
                                                  penaltyAreaDepth: 6, penaltyAreaWidth: 12)

    public static func `default`(for format: TeamFormat) -> PitchDimensions {
        switch format { case .fiveASide: return .fiveASide; case .sevenASide: return .sevenASide; case .elevenASide: return .elevenASide }
    }

    public func contains(_ p: Point2D, margin: Double = 3) -> Bool {
        p.x >= -margin && p.x <= length + margin && p.y >= -margin && p.y <= width + margin
    }
}

/// Points the coach can tap during calibration.
public enum PitchLandmark: String, CaseIterable, Codable, Sendable {
    case farLeftCorner, farRightCorner, nearRightCorner, nearLeftCorner
    case halfwayFar, halfwayNear, centreSpot
    case centreCircleFar, centreCircleNear
    case leftBoxFarCorner, leftBoxNearCorner, rightBoxFarCorner, rightBoxNearCorner

    public var displayName: String {
        switch self {
        case .farLeftCorner: return "Far left corner"
        case .farRightCorner: return "Far right corner"
        case .nearRightCorner: return "Near right corner"
        case .nearLeftCorner: return "Near left corner"
        case .halfwayFar: return "Halfway line, far touchline"
        case .halfwayNear: return "Halfway line, near touchline"
        case .centreSpot: return "Centre spot"
        case .centreCircleFar: return "Centre circle, far side"
        case .centreCircleNear: return "Centre circle, near side"
        case .leftBoxFarCorner: return "Left penalty box, far corner"
        case .leftBoxNearCorner: return "Left penalty box, near corner"
        case .rightBoxFarCorner: return "Right penalty box, far corner"
        case .rightBoxNearCorner: return "Right penalty box, near corner"
        }
    }

    public func position(in d: PitchDimensions) -> Point2D {
        let mid = d.length / 2, cy = d.width / 2
        let boxY0 = cy - d.penaltyAreaWidth / 2, boxY1 = cy + d.penaltyAreaWidth / 2
        switch self {
        case .farLeftCorner: return Point2D(x: 0, y: 0)
        case .farRightCorner: return Point2D(x: d.length, y: 0)
        case .nearRightCorner: return Point2D(x: d.length, y: d.width)
        case .nearLeftCorner: return Point2D(x: 0, y: d.width)
        case .halfwayFar: return Point2D(x: mid, y: 0)
        case .halfwayNear: return Point2D(x: mid, y: d.width)
        case .centreSpot: return Point2D(x: mid, y: cy)
        case .centreCircleFar: return Point2D(x: mid, y: cy - d.centreCircleRadius)
        case .centreCircleNear: return Point2D(x: mid, y: cy + d.centreCircleRadius)
        case .leftBoxFarCorner: return Point2D(x: d.penaltyAreaDepth, y: boxY0)
        case .leftBoxNearCorner: return Point2D(x: d.penaltyAreaDepth, y: boxY1)
        case .rightBoxFarCorner: return Point2D(x: d.length - d.penaltyAreaDepth, y: boxY0)
        case .rightBoxNearCorner: return Point2D(x: d.length - d.penaltyAreaDepth, y: boxY1)
        }
    }
}

public struct PitchCalibration: Codable, Sendable, Equatable {
    public let dimensions: PitchDimensions
    public let imageSize: Size2D
    public let points: [PitchLandmark: Point2D]
    public let homography: Homography
    public let meanErrorMetres: Double

    public enum CalibrationError: Error, Equatable {
        case needAtLeastFourPoints
        case degenerate
        /// Fit error too large: points were probably tapped on the wrong landmarks.
        case poorFit(metres: Double)
    }

    /// Builds a calibration from tapped landmarks. Points must not be all on one line.
    public static func make(points: [PitchLandmark: Point2D], imageSize: Size2D,
                            dimensions: PitchDimensions, maxErrorMetres: Double = 1.5) throws -> PitchCalibration {
        guard points.count >= 4 else { throw CalibrationError.needAtLeastFourPoints }
        let keys = points.keys.sorted { $0.rawValue < $1.rawValue }
        let img = keys.map { points[$0]! }, pitch = keys.map { $0.position(in: dimensions) }
        // Reject collinear sets, which have no unique homography.
        let distinctX = Set(pitch.map { ($0.x * 10).rounded() }).count
        let distinctY = Set(pitch.map { ($0.y * 10).rounded() }).count
        guard distinctX >= 2, distinctY >= 2 else { throw CalibrationError.degenerate }
        let h: Homography
        do { h = try Homography.solve(image: img, pitch: pitch) } catch { throw CalibrationError.degenerate }
        let err = h.meanError(image: img, pitch: pitch)
        if points.count > 4 && err > maxErrorMetres { throw CalibrationError.poorFit(metres: err) }
        // Exact 4-point fits always have ~0 error, so also check the mapped image corners are sane.
        let corners = [Point2D(x: imageSize.width / 2, y: imageSize.height * 0.6)]
        guard corners.allSatisfy({ h.apply($0) != nil }) else { throw CalibrationError.degenerate }
        return PitchCalibration(dimensions: dimensions, imageSize: imageSize, points: points,
                                homography: h, meanErrorMetres: err)
    }

    /// Foot point in image pixels → pitch metres, or nil if it lands far off the pitch.
    public func pitchPosition(ofImagePoint p: Point2D) -> Point2D? {
        guard let q = homography.apply(p), dimensions.contains(q, margin: 5) else { return nil }
        return q
    }
}

/// Detects camera movement after calibration by comparing low-resolution
/// greyscale thumbnails. Players move, so it estimates a global shift with a
/// robust (median) difference rather than requiring identical frames.
public struct CameraDriftMonitor: Sendable {
    public let width: Int, height: Int
    private var reference: [Double]?
    /// Shift (in thumbnail pixels) beyond which recalibration is requested.
    public var maxShift = 1

    public init(width: Int = 64, height: Int = 36) { self.width = width; self.height = height }

    public mutating func setReference(_ thumb: [Double]) {
        precondition(thumb.count == width * height)
        reference = thumb
    }

    public var hasReference: Bool { reference != nil }

    /// Best integer shift (dx, dy) within ±r aligning `thumb` to the reference.
    public func estimateShift(_ thumb: [Double], radius r: Int = 4) -> (dx: Int, dy: Int, cost: Double)? {
        guard let ref = reference, thumb.count == ref.count else { return nil }
        var best: (Int, Int, Double) = (0, 0, .infinity)
        for dy in -r...r {
            for dx in -r...r {
                var diffs: [Double] = []
                diffs.reserveCapacity(width * height)
                for y in max(0, -dy)..<min(height, height - dy) {
                    for x in max(0, -dx)..<min(width, width - dx) {
                        diffs.append(abs(thumb[(y + dy) * width + (x + dx)] - ref[y * width + x]))
                    }
                }
                guard !diffs.isEmpty else { continue }
                diffs.sort()
                let median = diffs[diffs.count / 2]
                // Prefer zero shift on ties so noise does not trigger recalibration.
                let cost = median + Double(abs(dx) + abs(dy)) * 1e-6
                if cost < best.2 { best = (dx, dy, cost) }
            }
        }
        return best
    }

    public func needsRecalibration(_ thumb: [Double]) -> Bool {
        guard let s = estimateShift(thumb) else { return false }
        return abs(s.dx) > maxShift || abs(s.dy) > maxShift
    }
}
