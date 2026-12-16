import Foundation

/// Thresholds applied after the network runs. Ball detections get their own
/// threshold: the spec requires that a ball is never reported when confidence
/// is low, so the default ball threshold is deliberately higher than the
/// player threshold relative to how hard the class is.
public struct DetectionThresholds: Codable, Sendable, Equatable {
    public var player: Double
    public var ball: Double
    public var referee: Double
    public var nmsIoU: Double
    public var maxDetections: Int

    public init(player: Double = 0.35, ball: Double = 0.45, referee: Double = 0.4,
                nmsIoU: Double = 0.5, maxDetections: Int = 60) {
        self.player = player; self.ball = ball; self.referee = referee
        self.nmsIoU = nmsIoU; self.maxDetections = maxDetections
    }

    public static let `default` = DetectionThresholds()

    public func threshold(for label: DetectionClass) -> Double {
        switch label {
        case .ball: return ball
        case .referee: return referee
        case .player, .goalkeeper, .person: return player
        }
    }
}

/// Decodes the raw output tensor of a YOLOX-family detector exported to Core ML
/// (see `ml/convert_yolox_to_coreml.py`).
///
/// Output layout: `[numAnchors, 5 + numClasses]` per row
/// `cx, cy, w, h, objectness, class_0 ... class_{C-1}`.
/// Objectness and class scores are already sigmoid-activated in YOLOX export.
///
/// If the model was exported with `decode_in_inference=True` (our default),
/// box values are already in model-input pixels. Otherwise the raw regression
/// is decoded here using the standard YOLOX grid/stride scheme.
public struct YOLOXDecoder: Sendable {
    public enum Layout: String, Codable, Sendable {
        /// Shape `[1, anchors, values]` (YOLOX default).
        case anchorsFirst
        /// Shape `[1, values, anchors]` (transposed exports).
        case valuesFirst
    }

    public let inputSize: Size2D
    public let numClasses: Int
    public let boxesDecoded: Bool
    public let strides: [Int]
    public let layout: Layout

    public init(inputSize: Size2D, numClasses: Int, boxesDecoded: Bool = true,
                strides: [Int] = [8, 16, 32], layout: Layout = .anchorsFirst) {
        self.inputSize = inputSize
        self.numClasses = numClasses
        self.boxesDecoded = boxesDecoded
        self.strides = strides
        self.layout = layout
    }

    public var valuesPerAnchor: Int { 5 + numClasses }

    /// Number of anchors YOLOX produces for this input size (sum over strides
    /// of (H/s)*(W/s)). Used to validate the model output shape.
    public var expectedAnchorCount: Int {
        strides.reduce(0) { $0 + (Int(inputSize.width) / $1) * (Int(inputSize.height) / $1) }
    }

    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case unexpectedSize(got: Int, expectedMultipleOf: Int)
        case anchorCountMismatch(got: Int, expected: Int)

        public var description: String {
            switch self {
            case let .unexpectedSize(got, m):
                return "Model output has \(got) values, which is not a multiple of \(m) (5 + classes)."
            case let .anchorCountMismatch(got, expected):
                return "Model output has \(got) anchors but this input size needs \(expected)."
            }
        }
    }

    /// Decode, threshold, map to source coordinates and apply class-wise NMS.
    public func decode(output: [Float],
                       labelMap: DetectorLabelMap,
                       letterbox: LetterboxTransform,
                       thresholds: DetectionThresholds = .default) throws -> [Detection] {
        let v = valuesPerAnchor
        guard output.count % v == 0 else {
            throw DecodeError.unexpectedSize(got: output.count, expectedMultipleOf: v)
        }
        let anchors = output.count / v
        if !boxesDecoded && anchors != expectedAnchorCount {
            throw DecodeError.anchorCountMismatch(got: anchors, expected: expectedAnchorCount)
        }
        let grid = boxesDecoded ? [] : makeGrid()
        // Lowest threshold across classes: a cheap early-out before the class loop.
        let minThreshold = min(thresholds.player, thresholds.ball, thresholds.referee)

        @inline(__always) func value(_ a: Int, _ k: Int) -> Double {
            switch layout {
            case .anchorsFirst: return Double(output[a * v + k])
            case .valuesFirst: return Double(output[k * anchors + a])
            }
        }

        var candidates: [Detection] = []
        candidates.reserveCapacity(128)
        for a in 0..<anchors {
            let obj = value(a, 4)
            if obj < minThreshold { continue }
            var bestClass = -1
            var bestScore = 0.0
            for c in 0..<numClasses {
                let s = value(a, 5 + c)
                if s > bestScore { bestScore = s; bestClass = c }
            }
            guard bestClass >= 0, let label = labelMap.label(forIndex: bestClass) else { continue }
            let score = obj * bestScore
            guard score >= thresholds.threshold(for: label) else { continue }

            var cx = value(a, 0), cy = value(a, 1), w = value(a, 2), h = value(a, 3)
            if !boxesDecoded {
                let g = grid[a]
                cx = (cx + g.gx) * g.stride
                cy = (cy + g.gy) * g.stride
                w = exp(w) * g.stride
                h = exp(h) * g.stride
            }
            let inputBox = BoundingBox(centerX: cx, centerY: cy, width: w, height: h)
            guard let srcBox = letterbox.toSource(inputBox).clamped(to: letterbox.sourceSize) else { continue }
            candidates.append(Detection(box: srcBox, label: label, confidence: score, modelClassIndex: bestClass))
        }
        return NonMaximumSuppression.apply(candidates, iouThreshold: thresholds.nmsIoU,
                                           maxDetections: thresholds.maxDetections)
    }

    struct GridCell { let gx: Double; let gy: Double; let stride: Double }

    func makeGrid() -> [GridCell] {
        var cells: [GridCell] = []
        cells.reserveCapacity(expectedAnchorCount)
        for s in strides {
            let hs = Int(inputSize.height) / s, ws = Int(inputSize.width) / s
            for y in 0..<hs {
                for x in 0..<ws {
                    cells.append(GridCell(gx: Double(x), gy: Double(y), stride: Double(s)))
                }
            }
        }
        return cells
    }
}

public enum NonMaximumSuppression {
    /// Greedy per-class NMS. Results are sorted by descending confidence.
    public static func apply(_ detections: [Detection], iouThreshold: Double,
                             maxDetections: Int = .max) -> [Detection] {
        let sorted = detections.sorted { $0.confidence > $1.confidence }
        var kept: [Detection] = []
        kept.reserveCapacity(min(sorted.count, maxDetections))
        for d in sorted {
            if kept.count >= maxDetections { break }
            let suppressed = kept.contains { k in
                sameNMSGroup(k.label, d.label) && k.box.iou(with: d.box) > iouThreshold
            }
            if !suppressed { kept.append(d) }
        }
        return kept
    }

    /// Players and goalkeepers share a group: one person should not come out as
    /// both. The ball and referees are suppressed only within their own class.
    static func sameNMSGroup(_ a: DetectionClass, _ b: DetectionClass) -> Bool {
        func group(_ c: DetectionClass) -> Int {
            switch c {
            case .player, .goalkeeper, .person: return 0
            case .referee: return 1
            case .ball: return 2
            }
        }
        return group(a) == group(b)
    }
}
