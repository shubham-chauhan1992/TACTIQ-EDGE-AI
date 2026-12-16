import CoreML
import CoreVideo
import Foundation
import TactiQCore

/// Description of a loaded detector, shown in the UI and stored in `model_versions`.
struct DetectorInfo: Equatable {
    let url: URL
    let architecture: String
    let version: String
    let license: String
    let classes: [String]
    let inputWidth: Int
    let inputHeight: Int
    let computeUnits: MLComputeUnits
    let isFootballSpecific: Bool
    let loadSeconds: Double
}

enum DetectorError: LocalizedError {
    case noModelInstalled
    case unsupportedModel(String)
    case preprocessingFailed
    case noOutput

    var errorDescription: String? {
        switch self {
        case .noModelInstalled:
            return "No trained detector is installed. Player and ball detection are unavailable."
        case let .unsupportedModel(m): return "This model can't be used as a TactiQ detector: \(m)"
        case .preprocessingFailed: return "Could not prepare the camera frame for the model."
        case .noOutput: return "The model returned no usable output."
        }
    }
}

/// Runs a Core ML object detector on camera frames.
///
/// The model is loaded once (`load`) and reused for every frame. All work
/// happens on the caller's thread; `AnalysisPipeline` calls it from its own
/// serial queue, so this type needs no locking.
final class PlayerDetector {
    let info: DetectorInfo
    private let model: MLModel
    private let inputName: String
    private let outputName: String
    private let decoder: YOLOXDecoder
    private let labelMap: DetectorLabelMap
    private let preprocessor: FramePreprocessor
    var thresholds = DetectionThresholds.default

    private init(info: DetectorInfo, model: MLModel, inputName: String, outputName: String,
                 decoder: YOLOXDecoder, labelMap: DetectorLabelMap, preprocessor: FramePreprocessor) {
        self.info = info; self.model = model; self.inputName = inputName; self.outputName = outputName
        self.decoder = decoder; self.labelMap = labelMap; self.preprocessor = preprocessor
    }

    /// Loads and validates a compiled model. Throws a descriptive error for any
    /// model that does not look like a TactiQ/YOLOX detector, rather than
    /// guessing at its output format.
    static func load(url: URL, computeUnits: MLComputeUnits) async throws -> PlayerDetector {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        let start = CFAbsoluteTimeGetCurrent()
        let model = try await MLModel.load(contentsOf: url, configuration: config)
        let loadSeconds = CFAbsoluteTimeGetCurrent() - start

        let desc = model.modelDescription
        let meta = desc.metadata[.creatorDefinedKey] as? [String: String] ?? [:]

        guard let imageInput = desc.inputDescriptionsByName.first(where: { $0.value.type == .image }),
              let constraint = imageInput.value.imageConstraint else {
            throw DetectorError.unsupportedModel("it has no image input")
        }
        let inputName = imageInput.key
        guard let outputName = desc.outputDescriptionsByName.first(where: { $0.value.type == .multiArray })?.key else {
            throw DetectorError.unsupportedModel("it has no tensor output")
        }
        guard let classesJSON = meta[TactiQModelMetadata.classes],
              let classes = DetectorLabelMap.parseMetadataClasses(classesJSON), !classes.isEmpty else {
            throw DetectorError.unsupportedModel("its metadata has no '\(TactiQModelMetadata.classes)' list. Convert it with ml/convert_yolox_to_coreml.py.")
        }
        let labelMap = DetectorLabelMap(modelLabels: classes)
        guard !labelMap.supportedClasses.isEmpty else {
            throw DetectorError.unsupportedModel("none of its classes (\(classes.joined(separator: ", "))) are players or a ball")
        }

        let w = constraint.pixelsWide, h = constraint.pixelsHigh
        let inputSize = Size2D(width: Double(w), height: Double(h))
        let layout: YOLOXDecoder.Layout = meta[TactiQModelMetadata.layout] == "values_first" ? .valuesFirst : .anchorsFirst
        let decoded = meta[TactiQModelMetadata.boxFormat] != "raw"
        let alignment: LetterboxTransform.Alignment = meta[TactiQModelMetadata.letterbox] == "center" ? .center : .topLeft
        let pad = Double(meta[TactiQModelMetadata.padValue] ?? "114") ?? 114

        let info = DetectorInfo(
            url: url,
            architecture: meta[TactiQModelMetadata.architecture] ?? "Unknown",
            version: meta[TactiQModelMetadata.modelVersion] ?? (desc.metadata[.versionString] as? String ?? "unversioned"),
            license: meta[TactiQModelMetadata.license] ?? (desc.metadata[.license] as? String ?? "Unknown"),
            classes: classes, inputWidth: w, inputHeight: h, computeUnits: computeUnits,
            isFootballSpecific: labelMap.isFootballSpecific, loadSeconds: loadSeconds)

        return PlayerDetector(info: info, model: model, inputName: inputName, outputName: outputName,
                              decoder: YOLOXDecoder(inputSize: inputSize, numClasses: classes.count,
                                                    boxesDecoded: decoded, layout: layout),
                              labelMap: labelMap,
                              preprocessor: FramePreprocessor(inputWidth: w, inputHeight: h,
                                                              alignment: alignment, padValue: pad))
    }

    struct Timing { let preprocessMs: Double; let inferenceMs: Double; let postprocessMs: Double }

    /// Detect objects in one frame. Boxes are returned in the coordinates of
    /// the upright (oriented) frame.
    func detect(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) throws -> ([Detection], Size2D, Timing) {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let pre = preprocessor.process(pixelBuffer, orientation: orientation) else {
            throw DetectorError.preprocessingFailed
        }
        let t1 = CFAbsoluteTimeGetCurrent()
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(pixelBuffer: pre.buffer)])
        let result = try model.prediction(from: provider)
        let t2 = CFAbsoluteTimeGetCurrent()
        guard let array = result.featureValue(for: outputName)?.multiArrayValue else { throw DetectorError.noOutput }
        // Handles Float16 and Float32 outputs and non-contiguous strides.
        let scalars = MLShapedArray<Float>(converting: array).scalars
        let detections = try decoder.decode(output: scalars, labelMap: labelMap,
                                            letterbox: pre.letterbox, thresholds: thresholds)
        let t3 = CFAbsoluteTimeGetCurrent()
        return (detections, pre.letterbox.sourceSize,
                Timing(preprocessMs: (t1 - t0) * 1000, inferenceMs: (t2 - t1) * 1000, postprocessMs: (t3 - t2) * 1000))
    }

    /// Runs `iterations` predictions on a blank frame for a compute-unit benchmark.
    /// Uses a synthetic grey frame: this measures speed only, never accuracy.
    func benchmark(iterations: Int = 30, sourceWidth: Int = 1920, sourceHeight: Int = 1080) throws -> LatencyStats {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, sourceWidth, sourceHeight, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary, &pb)
        guard let pb else { throw DetectorError.preprocessingFailed }
        CVPixelBufferLockBaseAddress(pb, [])
        if let base = CVPixelBufferGetBaseAddress(pb) {
            memset(base, 0x72, CVPixelBufferGetDataSize(pb))
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        var stats = LatencyStats(capacity: iterations)
        _ = try detect(pb, orientation: .up) // warm-up (first run compiles for the ANE)
        for _ in 0..<iterations {
            let (_, _, t) = try detect(pb, orientation: .up)
            stats.add(t.preprocessMs + t.inferenceMs + t.postprocessMs)
        }
        return stats
    }
}
