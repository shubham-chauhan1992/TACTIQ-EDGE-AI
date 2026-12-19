import Foundation

/// Decides whether the camera is looking at a pitch, from a small RGB thumbnail
/// taken about once a second. Used to stop shape, formation, heatmaps and
/// suggestions from being fed when the phone points elsewhere. Recording is never affected.
public struct PitchSceneCheck: Sendable {
    public struct Measurement: Sendable, Equatable {
        /// Share of grass/turf-coloured pixels in the lower two thirds of the frame.
        public let turfShare: Double
        /// Rows containing a long run of white pixels (painted lines).
        public let whiteLineRows: Int
        public init(turfShare: Double, whiteLineRows: Int) { self.turfShare = turfShare; self.whiteLineRows = whiteLineRows }
        public var looksLikePitch: Bool { turfShare >= 0.35 || (turfShare >= 0.2 && whiteLineRows >= 2) }
    }

    /// Seconds a new answer must persist before it is reported.
    public var debounce: Double = 5
    /// Coach tapped "Use anyway": treat the view as a pitch for the rest of the match.
    public var overridden = false
    public private(set) var pitchInView = true
    private var pendingSince: Double?

    public init() {}

    /// - Parameter rgb: packed 8-bit RGB, `width * height * 3` bytes, upright.
    public static func measure(rgb: [UInt8], width: Int, height: Int) -> Measurement {
        guard width > 0, height > 0, rgb.count >= width * height * 3 else { return Measurement(turfShare: 0, whiteLineRows: 0) }
        let top = height / 3
        var turf = 0, total = 0, lineRows = 0
        let minRun = max(4, width / 8)
        for y in top..<height {
            var run = 0, longest = 0
            for x in 0..<width {
                let i = (y * width + x) * 3
                let (h, s, v) = hsv(rgb[i], rgb[i + 1], rgb[i + 2])
                total += 1
                // Natural grass and artificial turf: green hues, some saturation, not too dark.
                if h >= 60 && h <= 170 && s >= 0.18 && v >= 0.12 { turf += 1 }
                if s < 0.2 && v > 0.72 { run += 1; longest = max(longest, run) } else { run = 0 }
            }
            if longest >= minRun { lineRows += 1 }
        }
        return Measurement(turfShare: total > 0 ? Double(turf) / Double(total) : 0, whiteLineRows: lineRows)
    }

    /// Feeds one measurement; returns whether the pitch is in view after debouncing.
    @discardableResult
    public mutating func update(_ m: Measurement, at t: Double) -> Bool {
        if overridden { pitchInView = true; pendingSince = nil; return true }
        if m.looksLikePitch == pitchInView { pendingSince = nil; return pitchInView }
        if let since = pendingSince {
            if t - since >= debounce { pitchInView = m.looksLikePitch; pendingSince = nil }
        } else {
            pendingSince = t
        }
        return pitchInView
    }

    /// Hue in degrees, saturation and value in 0...1.
    static func hsv(_ r8: UInt8, _ g8: UInt8, _ b8: UInt8) -> (Double, Double, Double) {
        let r = Double(r8) / 255, g = Double(g8) / 255, b = Double(b8) / 255
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 0 {
            if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = 60 * ((b - r) / d + 2) }
            else { h = 60 * ((r - g) / d + 4) }
        }
        if h < 0 { h += 360 }
        return (h, mx > 0 ? d / mx : 0, mx)
    }
}
