import CoreML
import Foundation
import TactiQCore

/// Metadata keys written by ml/convert_yolox_to_coreml.py.
enum TactiQModelMetadata {
    static let classes = "tactiq.classes"           // JSON array of class names
    static let boxFormat = "tactiq.box_format"      // "decoded" | "raw"
    static let layout = "tactiq.layout"             // "anchors_first" | "values_first"
    static let letterbox = "tactiq.letterbox"       // "top_left" | "center"
    static let padValue = "tactiq.pad_value"        // e.g. "114"
    static let architecture = "tactiq.architecture" // e.g. "YOLOX-Tiny"
    static let modelVersion = "tactiq.version"
    static let license = "tactiq.license"
    static let trainingData = "tactiq.training_data"
}

/// Where detector models come from. The app ships with NO detector: a model
/// appears only when (a) a compiled model named `TactiQDetector` is bundled at
/// build time, or (b) the coach imports a `.mlpackage`/`.mlmodel` produced by
/// the conversion scripts. Without one, detection is shown as unavailable.
enum ModelCatalog {
    static let bundledName = "TactiQDetector"
    static let installedName = "TactiQDetector.mlmodelc"

    static var installedURL: URL { AppPaths.models.appendingPathComponent(installedName) }

    /// The model to use: an imported model wins over a bundled one.
    static func locateDetector() -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: installedURL.path) { return installedURL }
        return Bundle.main.url(forResource: bundledName, withExtension: "mlmodelc")
    }

    /// Compiles an imported `.mlpackage` / `.mlmodel` on-device and installs it,
    /// replacing any previous import. Runs off the main thread.
    static func importModel(from source: URL) async throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        // Copy first: the picked file may vanish once access ends.
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(source.pathExtension)
        try FileManager.default.copyItem(at: source, to: staging)
        defer { try? FileManager.default.removeItem(at: staging) }

        let compiled = try await MLModel.compileModel(at: staging)
        let fm = FileManager.default
        if fm.fileExists(atPath: installedURL.path) { try fm.removeItem(at: installedURL) }
        try fm.moveItem(at: compiled, to: installedURL)
        return installedURL
    }

    static func removeImportedModel() throws {
        if FileManager.default.fileExists(atPath: installedURL.path) {
            try FileManager.default.removeItem(at: installedURL)
        }
    }
}

extension MLComputeUnits {
    static let benchmarkOptions: [(MLComputeUnits, String)] = [
        (.cpuAndNeuralEngine, "CPU + Neural Engine"),
        (.cpuAndGPU, "CPU + GPU"),
        (.all, "All"),
        (.cpuOnly, "CPU only"),
    ]

    var displayName: String {
        Self.benchmarkOptions.first { $0.0 == self }?.1 ?? "Unknown"
    }
}
