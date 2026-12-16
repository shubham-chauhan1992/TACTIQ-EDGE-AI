import AVFoundation
import CoreMedia
import TactiQCore

/// Writes camera sample buffers to a QuickTime file with AVAssetWriter.
///
/// Not thread-safe by itself: all calls must come from the capture queue,
/// which is the only queue that touches it. Video is HEVC at the bitrate of
/// the chosen `RecordingQuality`; audio is AAC. `movieFragmentInterval` makes
/// the file playable up to the last fragment even if the app is killed
/// mid-match.
final class MovieWriter {
    enum State: Equatable { case idle, waitingForFirstFrame, writing, finishing, finished, failed(String) }

    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private(set) var state: State = .idle
    private(set) var startPTS: CMTime = .invalid
    private(set) var lastVideoPTS: CMTime = .invalid
    private(set) var videoFramesWritten = 0
    private(set) var videoFramesDropped = 0

    /// - Parameters:
    ///   - width/height: encoded size (sensor-native landscape)
    ///   - rotationDegrees: display rotation stored in the track transform (0 or 180 for landscape)
    init(url: URL, width: Int, height: Int, quality: RecordingQuality, rotationDegrees: Double,
         audioSettings: [String: Any]?, fragmentInterval: Double = 10) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: fragmentInterval, preferredTimescale: 600)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: quality.videoBitrate,
                AVVideoExpectedSourceFrameRateKey: quality.framesPerSecond,
                AVVideoMaxKeyFrameIntervalKey: quality.framesPerSecond * 2,
            ],
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = CGAffineTransform(rotationAngle: rotationDegrees * .pi / 180)
        guard writer.canAdd(videoInput) else { throw RecorderError.writerSetup("cannot add video input") }
        writer.add(videoInput)

        if let audioSettings {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a.expectsMediaDataInRealTime = true
            if writer.canAdd(a) { writer.add(a); audioInput = a } else { audioInput = nil }
        } else {
            audioInput = nil
        }
    }

    func start() throws {
        guard state == .idle else { return }
        guard writer.startWriting() else {
            let msg = writer.error?.localizedDescription ?? "startWriting failed"
            state = .failed(msg)
            throw RecorderError.writerSetup(msg)
        }
        state = .waitingForFirstFrame
    }

    var isReadyForVideo: Bool { videoInput.isReadyForMoreMediaData }

    /// Seconds of video written so far.
    var duration: Double {
        guard startPTS.isValid, lastVideoPTS.isValid else { return 0 }
        return (lastVideoPTS - startPTS).seconds
    }

    func appendVideo(_ sample: CMSampleBuffer) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        if state == .waitingForFirstFrame {
            writer.startSession(atSourceTime: pts)
            startPTS = pts
            state = .writing
        }
        guard state == .writing else { return }
        if writer.status == .failed {
            state = .failed(writer.error?.localizedDescription ?? "writer failed")
            return
        }
        if videoInput.isReadyForMoreMediaData, videoInput.append(sample) {
            videoFramesWritten += 1
            lastVideoPTS = pts
        } else {
            videoFramesDropped += 1
        }
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard state == .writing, let audioInput else { return }
        // Audio captured before the first video frame would extend the file start.
        guard CMSampleBufferGetPresentationTimeStamp(sample) >= startPTS else { return }
        if audioInput.isReadyForMoreMediaData { audioInput.append(sample) }
    }

    func finish(completion: @escaping (Result<URL, Error>) -> Void) {
        switch state {
        case .writing:
            state = .finishing
            videoInput.markAsFinished()
            audioInput?.markAsFinished()
            writer.finishWriting { [writer, url] in
                if writer.status == .completed {
                    completion(.success(url))
                } else {
                    completion(.failure(writer.error ?? RecorderError.writerSetup("finish failed")))
                }
            }
            state = .finished
        case .waitingForFirstFrame:
            writer.cancelWriting()
            state = .failed("no frames were captured")
            completion(.failure(RecorderError.noFrames))
        default:
            completion(.failure(RecorderError.notRecording))
        }
    }
}

enum RecorderError: LocalizedError {
    case writerSetup(String)
    case noFrames
    case notRecording
    case cameraUnavailable
    case permissionDenied(String)
    case configuration(String)

    var errorDescription: String? {
        switch self {
        case let .writerSetup(m): return "Could not set up the video file: \(m)"
        case .noFrames: return "Recording stopped before any video frame arrived."
        case .notRecording: return "No recording is in progress."
        case .cameraUnavailable: return "No back camera is available on this device."
        case let .permissionDenied(what): return "\(what) access was denied. Enable it in Settings > TactiQ."
        case let .configuration(m): return "Camera configuration failed: \(m)"
        }
    }
}
