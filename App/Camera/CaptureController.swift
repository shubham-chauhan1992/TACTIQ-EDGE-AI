import AVFoundation
import Combine
import CoreImage
import ImageIO
import TactiQCore
import UIKit

/// A frame handed from the camera to the analysis pipeline. Holding it retains
/// one camera buffer, so the pipeline keeps at most one waiting and one in flight.
struct AnalysisFrame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    /// Seconds on the match video timeline (continuous across segments), or nil when not recording.
    let recordingTime: Double?
    /// Monotonic capture time in seconds.
    let captureTime: Double
    /// Orientation that makes the frame upright (landscape) for analysis.
    let orientation: CGImagePropertyOrientation
}

enum CameraLens: String, CaseIterable, Identifiable {
    case wide, ultraWide
    var id: String { rawValue }
    var displayName: String { self == .wide ? "Wide (1x)" : "Ultra Wide (0.5x)" }
    var deviceType: AVCaptureDevice.DeviceType {
        self == .wide ? .builtInWideAngleCamera : .builtInUltraWideCamera
    }
}

/// Owns the AVCaptureSession and the recording.
///
/// Threading:
/// * `sessionQueue` configures and starts/stops the session (blocking calls).
/// * `captureQueue` receives video and audio sample buffers and is the only
///   queue that touches the `MovieWriter`. Every video frame is appended to the
///   file first; only then is it offered to analysis through a one-slot mailbox
///   that drops stale frames. Analysis can therefore never stall recording.
/// * Published UI state is updated on the main thread.
final class CaptureController: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle, configuring, running, recording, interrupted(String), failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var recordingSeconds: Double = 0
    /// Seconds on the match video timeline (continuous across segments).
    @Published private(set) var timelineSeconds: Double = 0
    @Published private(set) var isLandscape = true
    @Published private(set) var activeDimensions: (width: Int, height: Int)?
    @Published private(set) var activeFPS: Double = 0
    @Published private(set) var writerDroppedFrames = 0
    @Published private(set) var microphoneAvailable = false
    @Published var lastError: String?

    let session = AVCaptureSession()
    let analysisFrames = LatestValueSlot<AnalysisFrame>()
    /// Called on the capture queue after a frame is placed in `analysisFrames`.
    var onAnalysisFrame: (() -> Void)?
    /// Recording segment lifecycle, delivered on the main thread for persistence.
    var onSegmentStarted: ((MatchRecording) -> Void)?
    var onSegmentFinished: ((MatchRecording) -> Void)?

    private let sessionQueue = DispatchQueue(label: "tactiq.camera.session")
    private let captureQueue = DispatchQueue(label: "tactiq.camera.capture", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoDevice: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var notificationTokens: [NSObjectProtocol] = []
    private var isConfigured = false

    // Capture-queue state
    private var writer: MovieWriter?
    private var currentSegment: MatchRecording?
    private var segmentCounter = 0
    /// Match-timeline seconds covered by earlier segments of this recording.
    private var timelineOffset: Double = 0
    private var pendingMatchID: UUID?
    private var pendingQuality: RecordingQuality = .default
    private var captureAngle: CGFloat = 0
    private var resumeAfterInterruption = false
    private var lastUIUpdate: Double = 0
    /// Pending request for a still; served from the next camera frame, so no
    /// camera buffer is held back from the capture pool.
    private var stillRequest: ((UIImage?, Size2D?) -> Void)?   // capture-queue only

    /// The next camera frame as an upright image, for the calibration screen.
    /// Completion is called on the main thread (nil if the camera is not running).
    func captureStill(completion: @escaping (UIImage?, Size2D?) -> Void) {
        captureQueue.async { self.stillRequest = completion }
    }

    private func serveStill(_ pb: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        guard let completion = stillRequest else { return }
        stillRequest = nil
        let ci = CIImage(cvPixelBuffer: pb).oriented(orientation)
        let cg = CIContext().createCGImage(ci, from: ci.extent)
        let size = Size2D(width: ci.extent.width, height: ci.extent.height)
        DispatchQueue.main.async { completion(cg.map { UIImage(cgImage: $0) }, cg == nil ? nil : size) }
    }

    // MARK: - Configuration

    func configure(lens: CameraLens, quality: RecordingQuality, includeAudio: Bool) {
        DispatchQueue.main.async { self.status = .configuring }
        sessionQueue.async { [self] in
            do {
                try configureSession(lens: lens, quality: quality, includeAudio: includeAudio)
                if !session.isRunning { session.startRunning() }
                DispatchQueue.main.async { self.status = self.session.isRunning ? .running : .failed("Camera did not start") }
            } catch {
                DispatchQueue.main.async {
                    self.status = .failed(error.localizedDescription)
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    private func configureSession(lens: CameraLens, quality: RecordingQuality, includeAudio: Bool) throws {
        guard let device = AVCaptureDevice.default(lens.deviceType, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw RecorderError.cameraUnavailable
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority

        for input in session.inputs { session.removeInput(input) }
        let videoInput = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(videoInput) else { throw RecorderError.configuration("cannot add camera input") }
        session.addInput(videoInput)
        videoDevice = device
        try apply(quality: quality, to: device)

        var micOK = false
        if includeAudio, CameraPermissions.audio == .authorized,
           let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
            session.addInput(micInput)
            micOK = true
        }

        if !isConfigured {
            videoOutput.alwaysDiscardsLateVideoFrames = true
            // BGRA keeps the analysis path simple (Core Image + Core ML image input).
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOutput.setSampleBufferDelegate(self, queue: captureQueue)
            audioOutput.setSampleBufferDelegate(self, queue: captureQueue)
            guard session.canAddOutput(videoOutput) else { throw RecorderError.configuration("cannot add video output") }
            session.addOutput(videoOutput)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
            observeSessionNotifications()
            isConfigured = true
        }
        if let c = videoOutput.connection(with: .video), c.isVideoStabilizationSupported {
            // Tripod-mounted: stabilisation would crop and shift the pitch,
            // breaking calibration, so it is turned off.
            c.preferredVideoStabilizationMode = .off
        }

        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let fps = 1 / device.activeVideoMinFrameDuration.seconds
        DispatchQueue.main.async {
            self.setupRotation(device: device)
            self.activeDimensions = (Int(dims.width), Int(dims.height))
            self.activeFPS = fps
            self.microphoneAvailable = micOK
        }
    }

    /// Picks the device format matching the preset's resolution and frame rate.
    private func apply(quality: RecordingQuality, to device: AVCaptureDevice) throws {
        let want = quality.dimensions
        let fps = Double(quality.framesPerSecond)
        let candidates = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(d.width) == want.width && Int(d.height) == want.height
                && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= fps && $0.minFrameRate <= fps }
        }
        // Among matching formats, prefer the widest field of view: the whole pitch must fit.
        guard let format = candidates.max(by: { $0.videoFieldOfView < $1.videoFieldOfView }) else {
            throw RecorderError.configuration("\(quality.displayName) is not supported by this camera")
        }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = format
        let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
    }

    /// Attach the preview layer so rotation can be tracked. Call on main.
    func attachPreview(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        sessionQueue.async { [self] in
            guard let device = videoDevice else { return } // configureSession will call back
            DispatchQueue.main.async { self.setupRotation(device: device) }
        }
    }

    private weak var previewLayer: AVCaptureVideoPreviewLayer?

    /// Main thread. Tracks device orientation with the iOS 17 RotationCoordinator.
    private func setupRotation(device: AVCaptureDevice) {
        guard let layer = previewLayer else { return }
        if let existing = rotationCoordinator, existing.device == device { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        rotationCoordinator = coordinator
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture,
                                                  options: [.initial, .new]) { [weak self, weak layer] c, _ in
            let angle = c.videoRotationAngleForHorizonLevelCapture
            let previewAngle = c.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async {
                layer?.connection?.videoRotationAngle = previewAngle
                // The back camera sensor is landscape: 0° or 180° means the phone is held landscape.
                self?.isLandscape = angle == 0 || angle == 180
            }
            self?.captureQueue.async { self?.captureAngle = angle }
        }
    }

    func stopSession() {
        sessionQueue.async { [self] in
            if session.isRunning { session.stopRunning() }
            DispatchQueue.main.async { if self.status != .recording { self.status = .idle } }
        }
    }

    // MARK: - Recording

    func startRecording(matchID: UUID?, quality: RecordingQuality) {
        captureQueue.async { [self] in
            pendingMatchID = matchID
            pendingQuality = quality
            segmentCounter = 0
            timelineOffset = 0
            beginSegment()
        }
    }

    func stopRecording() {
        captureQueue.async { [self] in
            resumeAfterInterruption = false
            endSegment(status: .finished)
        }
    }

    /// Capture queue only.
    private func beginSegment() {
        guard writer == nil, let device = videoDevice else { return }
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let id = UUID()
        do {
            let (url, rel) = try AppPaths.newRecordingURL(id: id)
            let audioSettings = audioOutput.connections.isEmpty ? nil
                : audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any]
            let w = try MovieWriter(url: url, width: Int(dims.width), height: Int(dims.height),
                                    quality: pendingQuality, rotationDegrees: Double(captureAngle),
                                    audioSettings: audioSettings)
            try w.start()
            writer = w
            let seg = MatchRecording(id: id, matchID: pendingMatchID, relativePath: rel,
                                     segmentIndex: segmentCounter, matchOffsetSeconds: timelineOffset,
                                     startedAt: Date(),
                                     width: Int(dims.width), height: Int(dims.height),
                                     fps: 1 / device.activeVideoMinFrameDuration.seconds,
                                     codec: "hevc", quality: pendingQuality, status: .recording)
            currentSegment = seg
            segmentCounter += 1
            DispatchQueue.main.async {
                self.status = .recording
                self.recordingSeconds = 0
                self.onSegmentStarted?(seg)
            }
        } catch {
            DispatchQueue.main.async {
                self.lastError = error.localizedDescription
                self.status = .failed(error.localizedDescription)
            }
        }
    }

    /// Capture queue only.
    private func endSegment(status final: RecordingStatus) {
        guard let w = writer, var seg = currentSegment else { return }
        writer = nil
        currentSegment = nil
        timelineOffset += w.duration
        let dropped = w.videoFramesDropped
        w.finish { [weak self] result in
            seg.durationSeconds = w.duration
            switch result {
            case let .success(url):
                seg.status = final
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                seg.fileSizeBytes = size
                if dropped > 0 { seg.error = "\(dropped) frames dropped by the encoder" }
            case let .failure(err):
                seg.status = .failed
                seg.error = err.localizedDescription
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.onSegmentFinished?(seg)
                if case .recording = self.status {
                    self.status = self.session.isRunning ? .running : .idle
                }
                if seg.status == .failed { self.lastError = seg.error }
            }
        }
    }

    // MARK: - Interruptions

    private func observeSessionNotifications() {
        let nc = NotificationCenter.default
        notificationTokens.append(nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                                 object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            let reasonValue = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let reason = reasonValue.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            let text = Self.describe(reason)
            self.captureQueue.async {
                if self.writer != nil {
                    // Close the file cleanly so everything up to now is kept,
                    // then start a new segment when the camera comes back.
                    self.resumeAfterInterruption = true
                    self.endSegment(status: .interrupted)
                }
            }
            DispatchQueue.main.async { self.status = .interrupted(text) }
        })
        notificationTokens.append(nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
                                                 object: session, queue: nil) { [weak self] _ in
            guard let self else { return }
            DispatchQueue.main.async { self.status = .running }
            self.captureQueue.async {
                if self.resumeAfterInterruption {
                    self.resumeAfterInterruption = false
                    self.beginSegment()
                }
            }
        })
        notificationTokens.append(nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                                 object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            let err = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            self.captureQueue.async {
                if self.writer != nil {
                    self.resumeAfterInterruption = true
                    self.endSegment(status: .interrupted)
                }
            }
            if err?.code == .mediaServicesWereReset {
                self.sessionQueue.async { self.session.startRunning() }
            } else {
                DispatchQueue.main.async {
                    self.status = .failed(err?.localizedDescription ?? "Camera error")
                    self.lastError = err?.localizedDescription
                }
            }
        })
    }

    static func describe(_ reason: AVCaptureSession.InterruptionReason?) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground: return "Camera paused: the app went to the background."
        case .audioDeviceInUseByAnotherClient: return "Microphone in use by another app."
        case .videoDeviceInUseByAnotherClient: return "Camera in use by another app."
        case .videoDeviceNotAvailableWithMultipleForegroundApps: return "Camera unavailable while multitasking."
        case .videoDeviceNotAvailableDueToSystemPressure: return "Camera stopped: the phone is too hot."
        default: return "Camera interrupted."
        }
    }

    deinit {
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
    }
}

extension CaptureController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === audioOutput {
            writer?.appendAudio(sampleBuffer)
            return
        }
        // 1. Recording first. Nothing below can delay this.
        writer?.appendVideo(sampleBuffer)

        // 2. Offer to analysis (replaces any frame the pipeline has not picked up yet).
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        var recTime: Double?
        if let w = writer, w.startPTS.isValid { recTime = timelineOffset + (pts - w.startPTS).seconds }
        // Sensor buffers are landscape; 180° capture angle means the phone is
        // upside-down landscape, so the analysis image must be rotated.
        let orientation: CGImagePropertyOrientation = captureAngle == 180 ? .down : .up
        analysisFrames.offer(AnalysisFrame(pixelBuffer: pixelBuffer, recordingTime: recTime,
                                           captureTime: pts.seconds, orientation: orientation))
        onAnalysisFrame?()

        // 3. Throttled UI update (4 Hz). Also keeps one recent frame for calibration stills.
        let now = pts.seconds
        if stillRequest != nil { serveStill(pixelBuffer, orientation: orientation) }
        if now - lastUIUpdate > 0.25, let w = writer {
            lastUIUpdate = now
            let d = w.duration, dropped = w.videoFramesDropped, offset = timelineOffset
            DispatchQueue.main.async {
                self.recordingSeconds = d
                self.timelineSeconds = offset + d
                self.writerDroppedFrames = dropped
            }
        }
    }
}
