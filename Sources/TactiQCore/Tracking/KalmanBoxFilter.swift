import Foundation

/// Small dense matrix helpers (8×8 at most); plain Swift so the tracker runs
/// and tests on Linux. At ~25 tracks × 10 Hz this is far below a millisecond.
struct Mat: Equatable {
    var r: Int, c: Int
    var a: [Double]

    init(_ r: Int, _ c: Int, _ a: [Double]? = nil) {
        self.r = r; self.c = c; self.a = a ?? [Double](repeating: 0, count: r * c)
    }
    static func identity(_ n: Int) -> Mat {
        var m = Mat(n, n); for i in 0..<n { m[i, i] = 1 }; return m
    }
    static func diag(_ d: [Double]) -> Mat {
        var m = Mat(d.count, d.count); for (i, v) in d.enumerated() { m[i, i] = v }; return m
    }
    subscript(i: Int, j: Int) -> Double {
        get { a[i * c + j] }
        set { a[i * c + j] = newValue }
    }
    var t: Mat {
        var m = Mat(c, r); for i in 0..<r { for j in 0..<c { m[j, i] = self[i, j] } }; return m
    }
    static func * (x: Mat, y: Mat) -> Mat {
        precondition(x.c == y.r)
        var m = Mat(x.r, y.c)
        for i in 0..<x.r { for k in 0..<x.c { let v = x[i, k]; if v == 0 { continue }
            for j in 0..<y.c { m[i, j] += v * y[k, j] } } }
        return m
    }
    static func + (x: Mat, y: Mat) -> Mat { Mat(x.r, x.c, zip(x.a, y.a).map(+)) }
    static func - (x: Mat, y: Mat) -> Mat { Mat(x.r, x.c, zip(x.a, y.a).map(-)) }

    /// Inverse by Gauss–Jordan with partial pivoting (small SPD matrices).
    func inverse() -> Mat? {
        precondition(r == c)
        let n = r
        var m = self, inv = Mat.identity(n)
        for col in 0..<n {
            var piv = col
            for i in col..<n where abs(m[i, col]) > abs(m[piv, col]) { piv = i }
            guard abs(m[piv, col]) > 1e-12 else { return nil }
            if piv != col {
                for j in 0..<n { m.a.swapAt(col * n + j, piv * n + j); inv.a.swapAt(col * n + j, piv * n + j) }
            }
            let d = m[col, col]
            for j in 0..<n { m[col, j] /= d; inv[col, j] /= d }
            for i in 0..<n where i != col {
                let f = m[i, col]; if f == 0 { continue }
                for j in 0..<n { m[i, j] -= f * m[col, j]; inv[i, j] -= f * inv[col, j] }
            }
        }
        return inv
    }
}

/// Constant-velocity Kalman filter over (cx, cy, aspect, height) and their
/// velocities, as in ByteTrack/DeepSORT, but with an explicit time step so it
/// stays correct when the detector rate changes under thermal throttling.
/// Velocities are in pixels (or aspect units) per second.
public struct KalmanBoxFilter: Sendable {
    public private(set) var x: [Double]   // 8
    var P: Mat
    static let stdPos = 1.0 / 20, stdVel = 1.0 / 160

    public init(box: BoundingBox) {
        let h = max(box.height, 1)
        x = [box.center.x, box.center.y, box.width / h, h, 0, 0, 0, 0]
        let sp = 2 * Self.stdPos * h, sv = 10 * Self.stdVel * h
        P = .diag([sp * sp, sp * sp, 1e-4, sp * sp, sv * sv * 900, sv * sv * 900, 1e-10, sv * sv * 900])
    }

    public var box: BoundingBox {
        let h = max(x[3], 1e-3), w = x[2] * h
        return BoundingBox(centerX: x[0], centerY: x[1], width: w, height: h)
    }
    public var velocity: Point2D { Point2D(x: x[4], y: x[5]) }

    public mutating func predict(dt: Double) {
        guard dt > 0 else { return }
        var F = Mat.identity(8)
        for i in 0..<4 { F[i, i + 4] = dt }
        let h = max(x[3], 1)
        // Noise scaled per second (reference values assume 30 fps frames).
        let sp = Self.stdPos * h, sv = Self.stdVel * h * 30
        let q = Mat.diag([sp * sp, sp * sp, 1e-4, sp * sp, sv * sv, sv * sv, 1e-10, sv * sv]
                            .map { $0 * dt * 30 })
        let xm = F * Mat(8, 1, x)
        x = xm.a
        P = F * P * F.t + q
        if x[3] < 1 { x[3] = 1 }
    }

    public mutating func update(box: BoundingBox) {
        let h = max(box.height, 1)
        let z = Mat(4, 1, [box.center.x, box.center.y, box.width / h, h])
        var H = Mat(4, 8); for i in 0..<4 { H[i, i] = 1 }
        let sp = Self.stdPos * x[3]
        let R = Mat.diag([sp * sp, sp * sp, 1e-2, sp * sp])
        let S = H * P * H.t + R
        guard let Si = S.inverse() else { return }
        let K = P * H.t * Si
        let y = z - H * Mat(8, 1, x)
        x = (Mat(8, 1, x) + K * y).a
        P = (Mat.identity(8) - K * H) * P
    }
}
