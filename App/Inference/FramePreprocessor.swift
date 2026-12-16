import CoreImage
import CoreVideo
import Foundation
import TactiQCore

/// Letterboxes a camera frame into the detector's input size exactly the way
/// YOLOX was trained (aspect preserved, image at the top-left, padding with
/// grey 114), using a Metal-backed Core Image context and a reusable buffer pool.
final class FramePreprocessor {
    let inputSize: Size2D
    let alignment: LetterboxTransform.Alignment
    let padValue: CGFloat
    private let context: CIContext
    private var pool: CVPixelBufferPool?

    init(inputWidth: Int, inputHeight: Int, alignment: LetterboxTransform.Alignment, padValue: Double = 114) {
        inputSize = Size2D(width: Double(inputWidth), height: Double(inputHeight))
        self.alignment = alignment
        self.padValue = CGFloat(padValue / 255.0)
        context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: inputWidth,
            kCVPixelBufferHeightKey as String: inputHeight,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    struct Output {
        let buffer: CVPixelBuffer
        let letterbox: LetterboxTransform
    }

    func process(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> Output? {
        guard let pool else { return nil }
        // Camera BGRA alpha is not meaningful: force opaque so padding never shows through.
        let raw = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        let image = raw.settingAlphaOne(in: raw.extent).cropped(to: raw.extent)
        let src = Size2D(width: image.extent.width, height: image.extent.height)
        let lb = LetterboxTransform(sourceSize: src, inputSize: inputSize, alignment: alignment)
        let scaledH = src.height * lb.scale
        // Core Image's origin is bottom-left; the letterbox maths is top-left.
        let ty = inputSize.height - scaledH - lb.padY
        let placed = image
            .transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: lb.scale, y: lb.scale))
            .transformed(by: CGAffineTransform(translationX: lb.padX, y: ty))
        let canvas = CGRect(x: 0, y: 0, width: inputSize.width, height: inputSize.height)
        let background = CIImage(color: CIColor(red: padValue, green: padValue, blue: padValue)).cropped(to: canvas)
        let composed = placed.composited(over: background).cropped(to: canvas)

        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return nil }
        context.render(composed, to: out, bounds: canvas, colorSpace: nil)
        return Output(buffer: out, letterbox: lb)
    }
}
