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
    @Published private(set) var snapshot: TrackingSnapshot?
    @Published private(set) var isRecordingSession = false
    @Published var isEnabled = true { didSet { let v = isEnabled; queue.async { self.enabledOnQueue = v } } }
    private var enabledOnQueue = true                // queue-confined mirror of isEnabled
    private let tracking = TrackingEngine()          // queue-confined
    private var recorder: TrackRecorder?             // queue-confined
    /// Image → pitch metres mapping, set by calibration (Milestone 4). Queue-confined.
    private var pitchMapper: ((Point2D) -> Point2D?)?

    var policy = AdaptiveInferencePolicy(targetFPS: 10, minimumFPS: 2)
    private let queue = DispatchQueue(label: "tactiq.analysis", qos: .userInitiated)
    private var detector: PlayerDetector?          // queue-confined
    private var busy = false                        // queue-confined
    private var lastStart: Double = 0               // queue-confined
    private var latency = LatencyStats(capacity: 120)
    private var inference = LatencyStats(capacity: 120)
    private var rate = RollingRateMeter(window: 3)
    private weak var source: AnalysisFrameSource?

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
            // Keep low-confidence people for ByteTrack's second association stage;
            // only confirmed tracks are drawn, so these never appear on their own.
            d.thresholds.player = 0.15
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

    func attach(to source: AnalysisFrameSource) {
        queue.async { [weak self] in
            guard let self else { return }
            self.source?.onAnalysisFrame = nil
            self.source = source
            source.onAnalysisFrame = { [weak self] in self?.frameAvailable() }
        }
    }

    /// Called from the capture queue for every frame; must be cheap.
    private func frameAvailable() {
        queue.async { [self] in
            guard !busy, enabledOnQueue, detector != nil, let source else { return }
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
            let t = frame.recordingTime ?? frame.captureTime
            let pitchVisible = checkScene(frame, now: t0)
            // With no pitch in view, boxes are still drawn but nothing is mapped onto the pitch,
            // so shape, formation, heatmaps and suggestions are not fed.
            let snap = tracking.process(detections: dets, sourceSize: size, t: t,
                                        pixelBuffer: frame.pixelBuffer, orientation: frame.orientation,
                                        toPitch: pitchVisible ? pitchMapper : nil)
            if frame.recordingTime != nil, let recorder { recorder.record(snap) }
            checkDrift(frame, now: t0)
            DispatchQueue.main.async {
                self.latest = result
                self.snapshot = snap
                self.stats = s
            }
        } catch {
            let msg = error.localizedDescription
            DispatchQueue.main.async { self.status = .failed(msg) }
            self.detector = nil
        }
    }

    // MARK: Match sessions

    /// Starts persisting tracks for a match (called when recording starts).
    func beginSession(matchID: UUID, db: AppDatabase, computeUnits: String) async {
        guard let id = try? await db.createAnalysisSession(matchID: matchID, computeUnits: computeUnits) else { return }
        queue.async {
            self.tracking.reset()
            self.recorder = TrackRecorder(sessionID: id, db: db)
        }
        await MainActor.run { isRecordingSession = true }
    }

    func endSession(db: AppDatabase) {
        queue.async { [self] in
            guard let r = recorder else { return }
            r.flush()
            recorder = nil
            let counters = source?.analysisFrames.counters
            let analysed = latency.totalCount, mean = inference.mean, p95 = inference.p95
            Task.detached {
                try? await db.finishAnalysisSession(r.sessionID, offered: counters?.offered ?? 0,
                                                    analysed: analysed, meanMs: mean, p95Ms: p95)
            }
        }
        DispatchQueue.main.async { self.isRecordingSession = false }
    }

    // MARK: Coach corrections (never automatic)

    func setTeam(_ cluster: TeamCluster?, forTrack id: Int, ourTeam: TeamCluster?) {
        queue.async { [self] in
            tracking.setTeamOverride(cluster, trackID: id)
            if let cluster, let side = TrackRecorder.side(cluster, ours: ourTeam, label: .player) {
                recorder?.coachSetTeam(trackID: id, side: side)
            }
        }
    }

    func setOurTeam(_ cluster: TeamCluster?) { queue.async { self.tracking.ourTeam = cluster } }

    func link(trackID: Int, toPlayer playerID: UUID?) {
        queue.async { [self] in
            tracking.linkPlayer(playerID, trackID: trackID)
            recorder?.coachLink(trackID: trackID, playerID: playerID)
        }
    }

    func setPitchMapper(_ mapper: ((Point2D) -> Point2D?)?) { queue.async { self.pitchMapper = mapper } }

    // MARK: Calibration and camera drift

    @Published private(set) var calibration: PitchCalibration?
    @Published private(set) var needsRecalibration = false
    private var drift = CameraDriftMonitor(width: 64, height: 36)   // queue-confined
    private var driftReferencePending = false                        // queue-confined
    private var lastDriftCheck: Double = 0                           // queue-confined

    /// Applies a calibration: pitch positions start flowing and the current
    /// view becomes the reference for camera-movement detection.
    func applyCalibration(_ c: PitchCalibration?) {
        calibration = c
        needsRecalibration = false
        queue.async { [self] in
            pitchMapper = c.map { cal in { cal.pitchPosition(ofImagePoint: $0) } }
            drift = CameraDriftMonitor(width: 64, height: 36)
            driftReferencePending = c != nil
            lastDriftCheck = 0
        }
    }

    private func checkDrift(_ frame: AnalysisFrame, now: Double) {
        guard pitchMapper != nil else { return }
        if driftReferencePending {
            if let thumb = Thumbnail.grey(frame.pixelBuffer, orientation: frame.orientation, width: 64, height: 36) {
                drift.setReference(thumb); driftReferencePending = false; lastDriftCheck = now
            }
            return
        }
        guard now - lastDriftCheck >= 10,
              let thumb = Thumbnail.grey(frame.pixelBuffer, orientation: frame.orientation, width: 64, height: 36) else { return }
        lastDriftCheck = now
        if drift.needsRecalibration(thumb) {
            DispatchQueue.main.async { self.needsRecalibration = true }
        }
    }

    // MARK: Pitch in view

    @Published private(set) var pitchInView = true
    @Published private(set) var pitchOverride = false
    private var scene = PitchSceneCheck()       // queue-confined
    private var lastSceneCheck: Double = 0      // queue-confined

    /// About once a second, checks the frame still shows a pitch (debounced ~5 s).
    private func checkScene(_ frame: AnalysisFrame, now: Double) -> Bool {
        guard now - lastSceneCheck >= 1 else { return scene.pitchInView }
        lastSceneCheck = now
        guard let rgb = Thumbnail.rgb(frame.pixelBuffer, orientation: frame.orientation, width: 64, height: 36) else {
            return scene.pitchInView
        }
        let before = scene.pitchInView
        let visible = scene.update(PitchSceneCheck.measure(rgb: rgb, width: 64, height: 36), at: now)
        if visible != before { DispatchQueue.main.async { self.pitchInView = visible } }
        return visible
    }

    /// Coach override for this match: treat the view as a pitch.
    func usePitchAnyway() {
        pitchOverride = true; pitchInView = true
        queue.async { self.scene.overridden = true; _ = self.scene.update(.init(turfShare: 1, whiteLineRows: 0), at: 0) }
    }

    /// New match: forget the override.
    func resetPitchCheck() {
        pitchOverride = false; pitchInView = true
        queue.async { self.scene = PitchSceneCheck() }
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
