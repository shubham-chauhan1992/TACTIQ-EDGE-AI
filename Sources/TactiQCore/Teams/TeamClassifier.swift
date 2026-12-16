import Foundation

/// Jersey-colour feature for one person box: a normalised histogram of
/// 12 hue bins (chromatic pixels) + 3 brightness bins (black/grey/white kits),
/// from the torso region, with grass-green pixels removed.
public struct ColorFeature: Sendable, Equatable {
    public static let hueBins = 12, greyBins = 3
    public static let dimension = hueBins + greyBins
    /// Hellinger-transformed (square-rooted) L1-normalised histogram.
    public let values: [Double]
    public let sampleCount: Int

    public init(values: [Double], sampleCount: Int) { self.values = values; self.sampleCount = sampleCount }

    public func distance(to o: ColorFeature) -> Double {
        var s = 0.0
        for i in 0..<values.count { let d = values[i] - o.values[i]; s += d * d }
        return s.squareRoot()
    }

    /// Torso region of a standing player: middle half of the width, 15–50% of the height.
    public static func torso(of box: BoundingBox) -> BoundingBox {
        BoundingBox(x: box.x + box.width * 0.25, y: box.y + box.height * 0.15,
                    width: box.width * 0.5, height: box.height * 0.35)
    }

    /// Extracts the feature by sampling up to `grid`×`grid` pixels through `pixel`,
    /// which returns 8-bit RGB at integer image coordinates. Returns nil when
    /// too few non-grass pixels remain (e.g. tiny or fully occluded boxes).
    public static func extract(box: BoundingBox, imageSize: Size2D, grid: Int = 16, minSamples: Int = 20,
                               pixel: (Int, Int) -> (r: UInt8, g: UInt8, b: UInt8)) -> ColorFeature? {
        guard let region = torso(of: box).clamped(to: imageSize), region.width >= 2, region.height >= 2 else { return nil }
        var hist = [Double](repeating: 0, count: dimension)
        var n = 0
        let stepX = region.width / Double(grid), stepY = region.height / Double(grid)
        for gy in 0..<grid {
            for gx in 0..<grid {
                let px = Int(region.x + (Double(gx) + 0.5) * stepX)
                let py = Int(region.y + (Double(gy) + 0.5) * stepY)
                let (r, g, b) = pixel(min(px, Int(imageSize.width) - 1), min(py, Int(imageSize.height) - 1))
                let (h, s, v) = hsv(r, g, b)
                if isGrass(h: h, s: s, v: v) { continue }
                if s < 0.22 || v < 0.18 {
                    let bin = v < 0.3 ? 0 : (v < 0.7 ? 1 : 2)
                    hist[hueBins + bin] += 1
                } else {
                    hist[min(hueBins - 1, Int(h / 360 * Double(hueBins)))] += 1
                }
                n += 1
            }
        }
        guard n >= minSamples else { return nil }
        return ColorFeature(values: hist.map { ($0 / Double(n)).squareRoot() }, sampleCount: n)
    }

    /// Hue in degrees [0, 360), saturation and value in [0, 1].
    public static func hsv(_ r8: UInt8, _ g8: UInt8, _ b8: UInt8) -> (Double, Double, Double) {
        let r = Double(r8) / 255, g = Double(g8) / 255, b = Double(b8) / 255
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 1e-9 {
            if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = 60 * ((b - r) / d + 2) }
            else { h = 60 * ((r - g) / d + 4) }
        }
        if h < 0 { h += 360 }
        return (h, mx > 0 ? d / mx : 0, mx)
    }

    static func isGrass(h: Double, s: Double, v: Double) -> Bool {
        h >= 65 && h <= 165 && s >= 0.25 && v >= 0.15
    }
}

/// Deterministic k-means (farthest-point seeding) on colour features.
public enum KMeans {
    public static func cluster(_ pts: [[Double]], k: Int, iterations: Int = 25) -> (centroids: [[Double]], labels: [Int]) {
        guard pts.count >= k, k > 0 else { return ([], []) }
        func d2(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }
        let dim = pts[0].count
        let mean = (0..<dim).map { i in pts.reduce(0) { $0 + $1[i] } / Double(pts.count) }
        var centroids = [pts.max { d2($0, mean) < d2($1, mean) }!]
        while centroids.count < k {
            centroids.append(pts.max { a, b in
                centroids.map { d2(a, $0) }.min()! < centroids.map { d2(b, $0) }.min()!
            }!)
        }
        var labels = [Int](repeating: 0, count: pts.count)
        for _ in 0..<iterations {
            var changed = false
            for (i, p) in pts.enumerated() {
                let l = (0..<k).min { d2(p, centroids[$0]) < d2(p, centroids[$1]) }!
                if l != labels[i] { labels[i] = l; changed = true }
            }
            for c in 0..<k {
                let members = pts.indices.filter { labels[$0] == c }
                guard !members.isEmpty else { continue }
                centroids[c] = (0..<dim).map { i in members.reduce(0) { $0 + pts[$1][i] } / Double(members.count) }
            }
            if !changed { break }
        }
        return (centroids, labels)
    }
}

public enum TeamCluster: String, Codable, Sendable { case teamA, teamB, other }

public struct TeamAssignment: Sendable, Equatable {
    public let cluster: TeamCluster
    /// 0...1. Margin between the nearest and second-nearest centroid.
    public let confidence: Double
}

/// Learns the two kit colours from the first seconds of play, then assigns
/// every person box to team A, team B or "other" (goalkeepers, referees and
/// anything that matches neither kit). Which of A/B is the coach's own team
/// is chosen by the coach; the classifier never guesses that.
public struct TeamColorModel: Sendable, Equatable {
    public let centroidA: ColorFeature
    public let centroidB: ColorFeature
    /// Distances beyond this from both centroids are "other".
    public let outlierDistance: Double

    public enum FitError: Error, Equatable { case notEnoughSamples(Int), kitsTooSimilar(Double) }

    /// - Parameter minSamples: ~30 s of play gives hundreds of samples; 40 is the floor.
    public static func fit(_ samples: [ColorFeature], minSamples: Int = 40,
                           minSeparation: Double = 0.35) throws -> TeamColorModel {
        guard samples.count >= minSamples else { throw FitError.notEnoughSamples(samples.count) }
        // Two-pass: fit 3 clusters so goalkeepers/referees form their own group, keep the two
        // largest as the teams. Small "other" clusters are common; large ones are teams.
        let k = samples.count >= 3 * minSamples / 2 ? 3 : 2
        let (centroids, labels) = KMeans.cluster(samples.map(\.values), k: k)
        let sizes = (0..<k).map { c in labels.filter { $0 == c }.count }
        let order = (0..<k).sorted { sizes[$0] > sizes[$1] }
        let a = ColorFeature(values: centroids[order[0]], sampleCount: sizes[order[0]])
        let b = ColorFeature(values: centroids[order[1]], sampleCount: sizes[order[1]])
        let sep = a.distance(to: b)
        guard sep >= minSeparation else { throw FitError.kitsTooSimilar(sep) }
        // Within-team spread sets the outlier limit.
        var dists: [Double] = []
        for (i, s) in samples.enumerated() where labels[i] == order[0] || labels[i] == order[1] {
            dists.append(min(s.distance(to: a), s.distance(to: b)))
        }
        dists.sort()
        let p90 = dists.isEmpty ? sep / 2 : dists[min(dists.count - 1, Int(Double(dists.count) * 0.9))]
        // Order A/B deterministically by hue content so A/B does not flip between runs.
        let (first, second) = a.values.lexicographicallyPrecedes(b.values) ? (a, b) : (b, a)
        return TeamColorModel(centroidA: first, centroidB: second, outlierDistance: max(p90 * 1.5, sep * 0.5))
    }

    public func assign(_ f: ColorFeature) -> TeamAssignment {
        let da = f.distance(to: centroidA), db = f.distance(to: centroidB)
        let near = min(da, db), far = max(da, db)
        if near > outlierDistance {
            return TeamAssignment(cluster: .other, confidence: min(1, (near - outlierDistance) / outlierDistance))
        }
        let margin = far + near > 0 ? (far - near) / (far + near) : 0
        return TeamAssignment(cluster: da <= db ? .teamA : .teamB, confidence: margin)
    }
}

/// Per-track majority vote over recent frame-level assignments, with coach
/// corrections taking precedence.
public struct TrackTeamVoter: Sendable {
    public var window = 30
    private var votes: [Int: [TeamAssignment]] = [:]
    private var overrides: [Int: TeamCluster] = [:]

    public init(window: Int = 30) { self.window = window }

    public mutating func add(_ a: TeamAssignment, trackID: Int) {
        votes[trackID, default: []].append(a)
        if votes[trackID]!.count > window { votes[trackID]!.removeFirst() }
    }

    /// Coach correction; nil removes it.
    public mutating func setOverride(_ c: TeamCluster?, trackID: Int) { overrides[trackID] = c }

    public struct Result: Sendable, Equatable {
        public let cluster: TeamCluster?
        public let confidence: Double
        public let source: Source
        public enum Source: String, Sendable { case coach, model, none }
    }

    public func team(for trackID: Int) -> Result {
        if let o = overrides[trackID] { return Result(cluster: o, confidence: 1, source: .coach) }
        guard let v = votes[trackID], !v.isEmpty else { return Result(cluster: nil, confidence: 0, source: .none) }
        var weight: [TeamCluster: Double] = [:]
        for a in v { weight[a.cluster, default: 0] += 0.25 + a.confidence }
        let total = weight.values.reduce(0, +)
        let best = weight.max { $0.value < $1.value }!
        // Confidence: share of weighted votes, damped until the window fills.
        let fill = min(1, Double(v.count) / Double(min(window, 10)))
        return Result(cluster: best.key, confidence: best.value / total * fill, source: .model)
    }

    public mutating func forget(trackID: Int) { votes[trackID] = nil; overrides[trackID] = nil }
}
