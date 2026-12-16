import Foundation

/// A 2-D point in an arbitrary coordinate space (image pixels, model input
/// pixels or pitch metres, depending on context). Kept independent from
/// CoreGraphics so the engine compiles on Linux for unit testing.
public struct Point2D: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    public static let zero = Point2D(x: 0, y: 0)

    public func distance(to other: Point2D) -> Double {
        let dx = x - other.x, dy = y - other.y
        return (dx * dx + dy * dy).squareRoot()
    }
}

public struct Size2D: Hashable, Codable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
    public var area: Double { width * height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
}

/// Axis-aligned box stored as min corner + size, in pixels of whichever image
/// it refers to.
public struct BoundingBox: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public init(centerX: Double, centerY: Double, width: Double, height: Double) {
        self.init(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height)
    }

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var center: Point2D { Point2D(x: x + width / 2, y: y + height / 2) }
    /// Bottom-centre: the point where a standing player touches the ground.
    /// This is the point that gets projected onto the pitch plane.
    public var footPoint: Point2D { Point2D(x: x + width / 2, y: y + height) }
    public var area: Double { max(0, width) * max(0, height) }

    public func intersection(with other: BoundingBox) -> BoundingBox? {
        let x0 = max(minX, other.minX), y0 = max(minY, other.minY)
        let x1 = min(maxX, other.maxX), y1 = min(maxY, other.maxY)
        guard x1 > x0, y1 > y0 else { return nil }
        return BoundingBox(minX: x0, minY: y0, maxX: x1, maxY: y1)
    }

    /// Intersection-over-union in [0, 1].
    public func iou(with other: BoundingBox) -> Double {
        guard let inter = intersection(with: other) else { return 0 }
        let union = area + other.area - inter.area
        return union > 0 ? inter.area / union : 0
    }

    /// Clamp the box to an image of the given size. Returns nil if nothing remains.
    public func clamped(to size: Size2D) -> BoundingBox? {
        let x0 = min(max(minX, 0), size.width), y0 = min(max(minY, 0), size.height)
        let x1 = min(max(maxX, 0), size.width), y1 = min(max(maxY, 0), size.height)
        guard x1 > x0, y1 > y0 else { return nil }
        return BoundingBox(minX: x0, minY: y0, maxX: x1, maxY: y1)
    }

    /// Convert to coordinates normalised by an image size (0...1 on both axes).
    public func normalized(in size: Size2D) -> BoundingBox {
        BoundingBox(x: x / size.width, y: y / size.height,
                    width: width / size.width, height: height / size.height)
    }
}

/// Describes how a source frame was resized into a square (or rectangular)
/// model input while preserving aspect ratio, padding the remainder. YOLOX and
/// RTMDet are trained on letterboxed inputs, so boxes predicted in model-input
/// pixels must be mapped back with the inverse of this transform.
public struct LetterboxTransform: Hashable, Codable, Sendable {
    public let sourceSize: Size2D
    public let inputSize: Size2D
    public let scale: Double
    public let padX: Double
    public let padY: Double

    public enum Alignment: String, Codable, Sendable {
        /// Image placed at the top-left, padding right/bottom (YOLOX reference preprocessing).
        case topLeft
        /// Image centred, padding split on both sides (Vision `.scaleFit`).
        case center
    }

    public init(sourceSize: Size2D, inputSize: Size2D, alignment: Alignment) {
        precondition(!sourceSize.isEmpty && !inputSize.isEmpty, "sizes must be positive")
        self.sourceSize = sourceSize
        self.inputSize = inputSize
        let s = min(inputSize.width / sourceSize.width, inputSize.height / sourceSize.height)
        self.scale = s
        switch alignment {
        case .topLeft:
            padX = 0; padY = 0
        case .center:
            padX = (inputSize.width - sourceSize.width * s) / 2
            padY = (inputSize.height - sourceSize.height * s) / 2
        }
    }

    public func toSource(_ p: Point2D) -> Point2D {
        Point2D(x: (p.x - padX) / scale, y: (p.y - padY) / scale)
    }

    public func toInput(_ p: Point2D) -> Point2D {
        Point2D(x: p.x * scale + padX, y: p.y * scale + padY)
    }

    public func toSource(_ box: BoundingBox) -> BoundingBox {
        BoundingBox(x: (box.x - padX) / scale, y: (box.y - padY) / scale,
                    width: box.width / scale, height: box.height / scale)
    }
}
