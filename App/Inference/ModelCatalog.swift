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
    ///
    /// `source` may be the model itself or a folder that contains it (for example the
    /// folder the Files app makes when it unzips a download). iOS shows an `.mlpackage`
    /// as a plain folder, so the picker lets the coach choose folders too.
    static func importModel(from source: URL) async throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let model = try findModel(in: source)
        // Copy first: the picked file may vanish once access ends. Core ML needs the
        // right extension to recognise the format.
        let ext = model.pathExtension.lowercased() == "mlmodel" ? "mlmodel" : "mlpackage"
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        try FileManager.default.copyItem(at: model, to: staging)
        defer { try? FileManager.default.removeItem(at: staging) }

        let compiled = try await MLModel.compileModel(at: staging)
        let fm = FileManager.default
        if fm.fileExists(atPath: installedURL.path) { try fm.removeItem(at: installedURL) }
        try fm.moveItem(at: compiled, to: installedURL)
        return installedURL
    }

    enum ImportError: LocalizedError {
        case noModelFound
        case zipNotSupported
        var errorDescription: String? {
            switch self {
            case .noModelFound:
                return "No Core ML model found. Choose the .mlpackage folder, or the folder that contains it."
            case .zipNotSupported:
                return "Unzip the file first: tap it in the Files app, then choose the unzipped folder here."
            }
        }
    }

    /// The `.mlpackage` or `.mlmodel` at `url`, or inside it (searched two levels deep).
    static func findModel(in url: URL) throws -> URL {
        let fm = FileManager.default
        if url.pathExtension.lowercased() == "zip" { throw ImportError.zipNotSupported }
        if isModel(url) { return url }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw ImportError.noModelFound
        }
        var level = [url]
        for _ in 0..<2 {
            var next: [URL] = []
            for dir in level {
                let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles])) ?? []
                for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    if isModel(item) { return item }
                    if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { next.append(item) }
                }
            }
            level = next
        }
        throw ImportError.noModelFound
    }

    /// An `.mlmodel` file, an `.mlpackage` folder, or any folder holding a package
    /// manifest (a package whose name lost its extension when it was unzipped).
    private static func isModel(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "mlmodel" || ext == "mlpackage" { return true }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("Manifest.json").path)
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
