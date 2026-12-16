import Foundation

/// Minimum-cost assignment (Hungarian / Kuhn–Munkres, O(n³)).
/// Works on rectangular matrices; used by ByteTrack association and later by
/// formation-slot matching.
public enum LinearAssignment {
    /// - Parameters:
    ///   - cost: rows × cols cost matrix.
    ///   - maxCost: pairs whose cost exceeds this are not matched.
    /// - Returns: matched (row, col) pairs, plus unmatched rows and columns.
    public static func solve(_ cost: [[Double]], maxCost: Double = .infinity)
        -> (matches: [(row: Int, col: Int)], unmatchedRows: [Int], unmatchedCols: [Int]) {
        let rows = cost.count
        let cols = rows > 0 ? cost[0].count : 0
        guard rows > 0, cols > 0 else { return ([], Array(0..<rows), Array(0..<cols)) }

        // Pad to square; costs above maxCost are made prohibitive.
        let n = max(rows, cols)
        let big = 1e9
        var a = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n + 1)
        for i in 0..<n {
            for j in 0..<n {
                if i < rows && j < cols {
                    let c = cost[i][j]
                    a[i + 1][j + 1] = (c.isFinite && c <= maxCost) ? c : big
                } else {
                    a[i + 1][j + 1] = big / 2  // dummy pairing, cheaper than a forbidden real pair
                }
            }
        }
        // e-maxx formulation with potentials, 1-indexed.
        var u = [Double](repeating: 0, count: n + 1)
        var v = [Double](repeating: 0, count: n + 1)
        var p = [Int](repeating: 0, count: n + 1)
        var way = [Int](repeating: 0, count: n + 1)
        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = [Double](repeating: .infinity, count: n + 1)
            var used = [Bool](repeating: false, count: n + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Double.infinity
                var j1 = 0
                for j in 1...n where !used[j] {
                    let cur = a[i0][j] - u[i0] - v[j]
                    if cur < minv[j] { minv[j] = cur; way[j] = j0 }
                    if minv[j] < delta { delta = minv[j]; j1 = j }
                }
                for j in 0...n {
                    if used[j] { u[p[j]] += delta; v[j] -= delta } else { minv[j] -= delta }
                }
                j0 = j1
            } while p[j0] != 0
            repeat {
                let j1 = way[j0]
                p[j0] = p[j1]
                j0 = j1
            } while j0 != 0
        }
        var matches: [(row: Int, col: Int)] = []
        var matchedRows = Set<Int>(), matchedCols = Set<Int>()
        for j in 1...n {
            let i = p[j] - 1, c = j - 1
            if i < rows, c < cols, cost[i][c].isFinite, cost[i][c] <= maxCost {
                matches.append((i, c)); matchedRows.insert(i); matchedCols.insert(c)
            }
        }
        matches.sort { $0.row < $1.row }
        return (matches,
                (0..<rows).filter { !matchedRows.contains($0) },
                (0..<cols).filter { !matchedCols.contains($0) })
    }
}
