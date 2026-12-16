import Accelerate
import CoreVideo
import Foundation
import ImageIO
import TactiQCore

/// Letterboxes a camera frame into the detector's input size exactly the way
/// YOLOX was trained: aspect ratio kept, image at the top-left (or centred),
/// the rest filled with grey 114. Uses vImage on the CPU so the pixel layout
/// is explicit (no coordinate-system flips) and reuses its buffers.
final class FramePreprocessor {
    let inputSize: Size2D
    let alignment: LetterboxTransform.Alignment
    let padValue: UInt8
    private var pool: CVPixelBufferPool?
    private var scratch: UnsafeMutableRawPointer?
    private var scratchBytes = 0

    init(inputWidth: Int, inputHeight: Int, alignment: LetterboxTransform.Alignment, padValue: Double = 114) {
        inputSize = Size2D(width: Double(inputWidth), height: Double(inputHeight))
        self.alignment = alignment
        self.padValue = UInt8(max(0, min(255, padValue.rounded())))
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: inputWidth,
            kCVPixelBufferHeightKey as String: inputHeight,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    deinit { scratch?.deallocate() }

    struct Output {
        let buffer: CVPixelBuffer
        let letterbox: LetterboxTransform
    }

    /// Supports `.up` and `.down` (the two landscape holds); the camera
    /// pipeline never produces other orientations for analysis.
    func process(_ src: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> Output? {
        guard let pool, CVPixelBufferGetPixelFormatType(src) == kCVPixelFormatType_32BGRA else { return nil }
        let sw = CVPixelBufferGetWidth(src), sh = CVPixelBufferGetHeight(src)
        let lb = LetterboxTransform(sourceSize: Size2D(width: Double(sw), height: Double(sh)),
                                    inputSize: inputSize, alignment: alignment)
        let dw = Int(inputSize.width), dh = Int(inputSize.height)
        let tw = min(dw, Int((Double(sw) * lb.scale).rounded())), th = min(dh, Int((Double(sh) * lb.scale).rounded()))
        let ox = Int(lb.padX.rounded()), oy = Int(lb.padY.rounded())

        var outOpt: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outOpt)
        guard let out = outOpt else { return nil }
        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(out, [])
        defer {
            CVPixelBufferUnlockBaseAddress(out, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        guard let sBase = CVPixelBufferGetBaseAddress(src), let dBase = CVPixelBufferGetBaseAddress(out) else { return nil }
        let dRow = CVPixelBufferGetBytesPerRow(out)
        var srcBuf = vImage_Buffer(data: sBase, height: vImagePixelCount(sh), width: vImagePixelCount(sw),
                                   rowBytes: CVPixelBufferGetBytesPerRow(src))
        var dstBuf = vImage_Buffer(data: dBase, height: vImagePixelCount(dh), width: vImagePixelCount(dw), rowBytes: dRow)
        let p = padValue
        let fill: Pixel_8888 = (p, p, p, 255)   // BGRA bytes: grey, opaque
        withUnsafePointer(to: fill) { _ = vImageBufferFill_ARGB8888(&dstBuf, $0, vImage_Flags(kvImageNoFlags)) }

        var region = vImage_Buffer(data: dBase + oy * dRow + ox * 4, height: vImagePixelCount(th),
                                   width: vImagePixelCount(tw), rowBytes: dRow)
        if orientation == .down {
            let need = tw * th * 4
            if scratchBytes < need {
                scratch?.deallocate()
                scratch = UnsafeMutableRawPointer.allocate(byteCount: need, alignment: 64)
                scratchBytes = need
            }
            var tmp = vImage_Buffer(data: scratch, height: vImagePixelCount(th), width: vImagePixelCount(tw), rowBytes: tw * 4)
            guard vImageScale_ARGB8888(&srcBuf, &tmp, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
            guard withUnsafePointer(to: fill, { vImageRotate90_ARGB8888(&tmp, &region, UInt8(kRotate180DegreesClockwise), $0,
                                                                        vImage_Flags(kvImageNoFlags)) }) == kvImageNoError else { return nil }
        } else {
            guard vImageScale_ARGB8888(&srcBuf, &region, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
        }
        return Output(buffer: out, letterbox: lb)
    }
}
