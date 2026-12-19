import Foundation

/// Team shape measurements from one snapshot of outfield player positions
/// (pitch metres). All values are direct geometric measurements.
public struct TeamShape: Sendable, Equatable, Codable {
    public let playerCount: Int
    /// Spread across the pitch (touchline to touchline direction), metres.
    public let width: Double
    /// Spread along the pitch (goal to goal direction), metres.
    public let depth: Double
    /// Convex hull area of outfield players, m².
    public let compactnessArea: Double
    /// Mean x (attacking direction, metres from own goal) of each detected line, back to front.
    public let lineDepths: [Double]
    public let lineCounts: [Int]

    /// Distances between consecutive lines (e.g. defence→midfield, midfield→attack).
    public var lineGaps: [Double] { zip(lineDepths.dropFirst(), lineDepths).map { $0 - $1 } }

    /// - Parameter positions: outfield players only, in attacking coordinates
    ///   (metres; x from own goal line, y from left touchline).
    public static func measure(_ positions: [Point2D], maxLines: Int = 4) -> TeamShape? {
        guard positions.count >= 3 else { return nil }
        let xs = positions.map(\.x), ys = positions.map(\.y)
        let lines = LineClustering.bestLines(depths: xs, maxLines: maxLines)
        return TeamShape(playerCount: positions.count,
                         width: ys.max()! - ys.min()!, depth: xs.max()! - xs.min()!,
                         compactnessArea: ConvexHull.area(positions),
                         lineDepths: lines.means, lineCounts: lines.counts)
    }
}

public enum ConvexHull {
    /// Andrew's monotone chain.
    public static func hull(_ pts: [Point2D]) -> [Point2D] {
        let p = pts.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard p.count >= 3 else { return p }
        func cross(_ o: Point2D, _ a: Point2D, _ b: Point2D) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var lower: [Point2D] = [], upper: [Point2D] = []
        for q in p { while lower.count >= 2 && cross(lower[lower.count - 2], lower.last!, q) <= 0 { lower.removeLast() }; lower.append(q) }
        for q in p.reversed() { while upper.count >= 2 && cross(upper[upper.count - 2], upper.last!, q) <= 0 { upper.removeLast() }; upper.append(q) }
        return Array(lower.dropLast() + upper.dropLast())
    }

    public static func area(_ pts: [Point2D]) -> Double {
        let h = hull(pts)
        guard h.count >= 3 else { return 0 }
        var s = 0.0
        for i in 0..<h.count { let a = h[i], b = h[(i + 1) % h.count]; s += a.x * b.y - b.x * a.y }
        return abs(s) / 2
    }
}

/// Optimal 1-D clustering of player depths into lines (exact dynamic programming).
public enum LineClustering {
    public struct Result: Equatable, Sendable { public let counts: [Int]; public let means: [Double]; public let cost: Double }

    /// Exact k-segment clustering of sorted values minimising within-line variance.
    public static func cluster(_ values: [Double], k: Int) -> Result? {
        let v = values.sorted(), n = v.count
        guard k >= 1, n >= k else { return nil }
        var pre = [0.0], pre2 = [0.0]
        for x in v { pre.append(pre.last! + x); pre2.append(pre2.last! + x * x) }
        func sse(_ i: Int, _ j: Int) -> Double { // [i, j)
            let c = Double(j - i), s = pre[j] - pre[i]
            return (pre2[j] - pre2[i]) - s * s / c
        }
        var dp = [[Double]](repeating: [Double](repeating: .infinity, count: n + 1), count: k + 1)
        var cut = [[Int]](repeating: [Int](repeating: 0, count: n + 1), count: k + 1)
        dp[0][0] = 0
        for g in 1...k {
            for j in g...n {
                for i in (g - 1)..<j where dp[g - 1][i].isFinite {
                    let c = dp[g - 1][i] + sse(i, j)
                    if c < dp[g][j] { dp[g][j] = c; cut[g][j] = i }
                }
            }
        }
        var bounds: [(Int, Int)] = [], j = n
        for g in stride(from: k, to: 0, by: -1) { let i = cut[g][j]; bounds.append((i, j)); j = i }
        bounds.reverse()
        return Result(counts: bounds.map { $0.1 - $0.0 },
                      means: bounds.map { (pre[$0.1] - pre[$0.0]) / Double($0.1 - $0.0) },
                      cost: dp[k][n])
    }

    /// Chooses 3 or 4 lines (or 2 for very small sides): an extra line must
    /// reduce the spread enough to be worth it.
    public static func bestLines(depths: [Double], maxLines: Int = 4) -> Result {
        let n = depths.count
        let minLines = min(n <= 4 ? 2 : 3, max(maxLines, 1))
        var best = cluster(depths, k: min(minLines, n))!
        if maxLines > minLines {
            for k in (minLines + 1)...maxLines where k <= n {
                guard let r = cluster(depths, k: k) else { continue }
                // Accept a further split only if it removes at least half the remaining spread
                // and the new lines are at least 4 m apart.
                let gaps = zip(r.means.dropFirst(), r.means).map { $0 - $1 }
                if r.cost < best.cost * 0.5 && (gaps.min() ?? 0) >= 4 { best = r }
            }
        }
        return best
    }
}

/// Observed formation, matched against the coach's intended formation.
public struct FormationObservation: Sendable, Equatable, Codable {
    /// e.g. "4-4-2" from the measured lines.
    public let observedName: String
    public let lineCounts: [Int]
    /// Closest preset by Hungarian slot matching, with mean slot distance in metres.
    public let closestPreset: String?
    public let closestPresetDistance: Double?
    /// Distance of each player from their assigned slot in the intended formation (metres).
    public let intendedSlotDeviation: [Int: Double]
    public let intendedMeanDeviation: Double?

    /// - Parameters:
    ///   - positions: outfield players, normalised attacking coordinates (0...1).
    ///   - dims: pitch size, to report distances in metres.
    ///   - intended: the coach's formation for this match, if set.
    public static func analyse(positions: [Point2D], dims: PitchDimensions, format: TeamFormat,
                               intended: FormationTemplate?) -> FormationObservation? {
        guard positions.count >= 3 else { return nil }
        let metres = positions.map { Point2D(x: $0.x * dims.length, y: $0.y * dims.width) }
        let lines = LineClustering.bestLines(depths: metres.map(\.x), maxLines: format.maxFormationLines)
        let name = lines.counts.map(String.init).joined(separator: "-")

        // Compare shapes independent of where the block sits: centre both on their centroid.
        func centred(_ p: [Point2D]) -> [Point2D] {
            let cx = p.reduce(0) { $0 + $1.x } / Double(p.count), cy = p.reduce(0) { $0 + $1.y } / Double(p.count)
            return p.map { Point2D(x: $0.x - cx, y: $0.y - cy) }
        }
        let obs = centred(metres)
        var best: (String, Double)?
        for t in FormationTemplate.presets(for: format) {
            let outfield = t.slots.filter { $0.role != "GK" }.map { Point2D(x: $0.x * dims.length * 0.6, y: $0.y * dims.width) }
            guard outfield.count >= obs.count else { continue }
            let d = matchCost(obs, centred(outfield))
            if best == nil || d < best!.1 { best = (t.name, d) }
        }

        var deviations: [Int: Double] = [:]
        if let intended {
            let slots = intended.slots.filter { $0.role != "GK" }
            let slotPts = slots.map { Point2D(x: $0.x * dims.length, y: $0.y * dims.width) }
            let cost = metres.map { p in slotPts.map { p.distance(to: $0) } }
            for m in LinearAssignment.solve(cost).matches { deviations[slots[m.col].index] = cost[m.row][m.col] }
        }
        return FormationObservation(
            observedName: name, lineCounts: lines.counts,
            closestPreset: best?.0, closestPresetDistance: best?.1,
            intendedSlotDeviation: deviations,
            intendedMeanDeviation: deviations.isEmpty ? nil : deviations.values.reduce(0, +) / Double(deviations.count))
    }

    static func matchCost(_ a: [Point2D], _ b: [Point2D]) -> Double {
        let cost = a.map { p in b.map { p.distance(to: $0) } }
        let r = LinearAssignment.solve(cost)
        guard !r.matches.isEmpty else { return .infinity }
        return r.matches.reduce(0) { $0 + cost[$1.row][$1.col] } / Double(r.matches.count)
    }
}

/// Rolling majority over recent observations so one noisy snapshot does not
/// change the reported formation.
public struct FormationSmoother: Sendable {
    public let window: Int
    private var recent: [String] = []
    public init(window: Int = 20) { self.window = window }

    public mutating func add(_ name: String) -> (name: String, share: Double) {
        recent.append(name)
        if recent.count > window { recent.removeFirst() }
        let counts = Dictionary(grouping: recent, by: { $0 }).mapValues(\.count)
        let top = counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }!
        return (top.key, Double(top.value) / Double(recent.count))
    }
}

/// 2-D occupancy histogram over the pitch. Values are counts of observed samples.
public struct Heatmap: Sendable, Equatable, Codable {
    public let columns: Int, rows: Int
    public let dimensions: PitchDimensions
    public private(set) var counts: [Int]
    public private(set) var total = 0

    public init(dimensions: PitchDimensions, columns: Int = 21, rows: Int = 14) {
        self.dimensions = dimensions; self.columns = columns; self.rows = rows
        counts = [Int](repeating: 0, count: columns * rows)
    }

    public mutating func add(_ p: Point2D) {
        guard dimensions.contains(p, margin: 0) else { return }
        let c = min(columns - 1, max(0, Int(p.x / dimensions.length * Double(columns))))
        let r = min(rows - 1, max(0, Int(p.y / dimensions.width * Double(rows))))
        counts[r * columns + c] += 1
        total += 1
    }

    public mutating func add(contentsOf ps: [Point2D]) { ps.forEach { add($0) } }

    /// Value in 0...1 relative to the busiest cell.
    public func intensity(column c: Int, row r: Int) -> Double {
        let m = counts.max() ?? 0
        return m > 0 ? Double(counts[r * columns + c]) / Double(m) : 0
    }

    /// Share of samples in each third of the pitch along its length (left, middle, right as seen by the camera).
    public var thirds: [Double] {
        guard total > 0 else { return [0, 0, 0] }
        var t = [0, 0, 0]
        for r in 0..<rows { for c in 0..<columns { t[min(2, c * 3 / columns)] += counts[r * columns + c] } }
        return t.map { Double($0) / Double(total) }
    }
}
