import CoreML
import Foundation
import TactiQCore

/// Detector availability, always visible to the coach.
enum DetectorStatus: Equatable {
    case notInstalled
    case loading
    case ready(DetectorInfo)
    case failed(String)

    var isReady: Bool { if case .ready = self { return true } else { return false } }
}

/// Live performance numbers measured on the device (never estimated).
struct PipelineStats: Equatable {
    var detectorFPS: Double = 0
    var meanLatencyMs: Double = 0
    var p95LatencyMs: Double = 0
    var meanInferenceMs: Double = 0
    var framesOffered = 0
    var framesDropped = 0
    var framesAnalysed = 0
    var thermal: DeviceThermalState = .nominal
    var allowedFPS: Double = 0
}

/// Pulls the newest camera frame from `CaptureController.analysisFrames`,
/// runs the detector at a rate set by `AdaptiveInferencePolicy`, and publishes
/// results. It never blocks the camera: if it is busy, newer frames simply
/// replace older ones in the one-slot mailbox.
final class AnalysisPipeline: ObservableObject {
    @Published private(set) var status: DetectorStatus = .notInstalled
    @Published private(set) var latest: FrameDetections?
    @Published private(set) var stats = PipelineStats()
    @Published var isEnabled = true

    var policy = AdaptiveInferencePolicy(targetFPS: 10, minimumFPS: 2)
    private let queue = DispatchQueue(label: "tactiq.analysis", qos: .userInitiated)
    private var detector: PlayerDetector?          // queue-confined
    private var busy = false                        // queue-confined
    private var lastStart: Double = 0               // queue-confined
    private var latency = LatencyStats(capacity: 120)
    private var inference = LatencyStats(capacity: 120)
    private var rate = RollingRateMeter(window: 3)
    private weak var source: CaptureController?

    // MARK: Model lifecycle

    /// Loads the installed detector once. Called at launch, after an import,
    /// and when the coach changes compute units.
    func loadDetector(computeUnits: MLComputeUnits = .cpuAndNeuralEngine) async -> DetectorInfo? {
        guard let url = ModelCatalog.locateDetector() else {
            queue.sync { detector = nil }
            await MainActor.run { status = .notInstalled; latest = nil }
            return nil
        }
        await MainActor.run { status = .loading }
        do {
            let d = try await PlayerDetector.load(url: url, computeUnits: computeUnits)
            queue.sync { detector = d }
            await MainActor.run { status = .ready(d.info) }
            return d.info
        } catch {
            queue.sync { detector = nil }
            await MainActor.run { status = .failed(error.localizedDescription) }
            return nil
        }
    }

    func unloadDetector() {
        queue.async { self.detector = nil }
        DispatchQueue.main.async { self.status = .notInstalled; self.latest = nil }
    }

    // MARK: Frame flow

    func attach(to capture: CaptureController) {
        source = capture
        capture.onAnalysisFrame = { [weak self] in self?.frameAvailable() }
    }

    /// Called from the capture queue for every frame; must be cheap.
    private func frameAvailable() {
        queue.async { [self] in
            guard !busy, isEnabled, detector != nil, let source else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let thermal = Self.currentThermalState()
            guard let interval = policy.minimumInterval(thermal: thermal, meanInferenceMs: inference.mean),
                  now - lastStart >= interval,
                  let frame = source.analysisFrames.take() else { return }
            busy = true
            lastStart = now
            run(frame, thermal: thermal)
            busy = false
        }
    }

    private func run(_ frame: AnalysisFrame, thermal: DeviceThermalState) {
        guard let detector else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            let (dets, size, timing) = try detector.detect(frame.pixelBuffer, orientation: frame.orientation)
            let total = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            latency.add(total)
            inference.add(timing.inferenceMs)
            rate.record(at: t0)
            let result = FrameDetections(frameTimestamp: frame.recordingTime ?? frame.captureTime,
                                         sourceSize: size, detections: dets,
                                         inferenceMilliseconds: timing.inferenceMs,
                                         modelIdentifier: "\(detector.info.architecture) \(detector.info.version)")
            let counters = source?.analysisFrames.counters
            let s = PipelineStats(detectorFPS: rate.rate, meanLatencyMs: latency.mean, p95LatencyMs: latency.p95,
                                  meanInferenceMs: inference.mean,
                                  framesOffered: counters?.offered ?? 0, framesDropped: counters?.dropped ?? 0,
                                  framesAnalysed: latency.totalCount, thermal: thermal,
                                  allowedFPS: policy.allowedFPS(thermal: thermal, meanInferenceMs: inference.mean))
            DispatchQueue.main.async {
                self.latest = result
                self.stats = s
            }
        } catch {
            let msg = error.localizedDescription
            DispatchQueue.main.async { self.status = .failed(msg) }
            self.detector = nil
        }
    }

    // MARK: Benchmark

    struct BenchmarkResult: Identifiable {
        let id = UUID()
        let computeUnits: String
        let meanMs: Double
        let p95Ms: Double
        let fps: Double
        let loadSeconds: Double
    }

    /// Loads the model separately for each compute-unit setting and times it.
    /// Pauses live analysis while it runs.
    func benchmarkAllComputeUnits(iterations: Int = 30) async -> [BenchmarkResult] {
        guard let url = ModelCatalog.locateDetector() else { return [] }
        let wasEnabled = isEnabled
        await MainActor.run { isEnabled = false }
        var results: [BenchmarkResult] = []
        for (units, name) in MLComputeUnits.benchmarkOptions {
            guard let d = try? await PlayerDetector.load(url: url, computeUnits: units) else { continue }
            let stats: LatencyStats? = await withCheckedContinuation { cont in
                queue.async { cont.resume(returning: try? d.benchmark(iterations: iterations)) }
            }
            if let stats {
                results.append(BenchmarkResult(computeUnits: name, meanMs: stats.mean, p95Ms: stats.p95,
                                               fps: stats.mean > 0 ? 1000 / stats.mean : 0,
                                               loadSeconds: d.info.loadSeconds))
            }
        }
        await MainActor.run { isEnabled = wasEnabled }
        return results
    }

    static func currentThermalState() -> DeviceThermalState {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }
}
