import CoreML
import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var pipeline: AnalysisPipeline
    @State private var importing = false
    @State private var benchmarking = false
    @State private var results: [AnalysisPipeline.BenchmarkResult] = []

    var body: some View {
        List {
            Section("Player and ball detector") {
                switch pipeline.status {
                case let .ready(info):
                    LabeledContent("Architecture", value: info.architecture)
                    LabeledContent("Version", value: info.version)
                    LabeledContent("Input", value: "\(info.inputWidth)×\(info.inputHeight)")
                    LabeledContent("Classes", value: info.classes.joined(separator: ", "))
                    LabeledContent("License", value: info.license)
                    LabeledContent("Compute units", value: info.computeUnits.displayName)
                    LabeledContent("Load time", value: String(format: "%.2f s", info.loadSeconds))
                    if !info.isFootballSpecific {
                        Text("This is a generic model (no football classes). Detections are 'person' only.")
                            .font(.footnote).foregroundStyle(Theme.warning)
                    }
                case .loading:
                    ProgressView("Loading…")
                case .notInstalled:
                    Text("No detector is installed, so detection is unavailable. Import a .mlpackage made with ml/convert_yolox_to_coreml.py (see docs/MODELS.md).")
                        .foregroundStyle(.secondary)
                case let .failed(msg):
                    Text(msg).foregroundStyle(Theme.danger)
                }
                Button("Import model (.mlpackage folder)") { importing = true }
                if ModelCatalog.locateDetector() == ModelCatalog.installedURL {
                    Button("Remove imported model", role: .destructive) { Task { await app.removeImportedModel() } }
                }
            }

            Section("Compute units") {
                Picker("Run on", selection: Binding(
                    get: { app.computeUnitsRaw },
                    set: { app.computeUnitsRaw = $0; Task { await app.reloadDetector() } })) {
                    ForEach(MLComputeUnits.benchmarkOptions, id: \.1) { opt in
                        Text(opt.1).tag(opt.0.rawValue)
                    }
                }
            }

            Section {
                Button(benchmarking ? "Benchmarking…" : "Benchmark all compute units") {
                    benchmarking = true
                    Task {
                        results = await pipeline.benchmarkAllComputeUnits()
                        benchmarking = false
                    }
                }
                .disabled(!pipeline.status.isReady || benchmarking)
                ForEach(results) { r in
                    VStack(alignment: .leading) {
                        Text(r.computeUnits).font(.headline)
                        Text(String(format: "mean %.1f ms · p95 %.1f ms · %.1f fps · load %.2f s",
                                    r.meanMs, r.p95Ms, r.fps, r.loadSeconds))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Benchmark")
            } footer: {
                Text("Measures speed only (preprocessing + model + decoding) on a blank 1080p frame, 30 runs after a warm-up. It says nothing about accuracy.")
            }
        }
        .navigationTitle("AI models")
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.folder, .package, .zip,
                                            UTType(filenameExtension: "mlpackage") ?? .package,
                                            UTType(filenameExtension: "mlmodel") ?? .data],
                      allowsMultipleSelection: false) { result in
            if case let .success(urls) = result, let url = urls.first {
                Task { await app.importModel(from: url) }
            }
        }
    }
}
