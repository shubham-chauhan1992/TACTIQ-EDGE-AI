import AVFoundation
import CoreMedia
import XCTest
@testable import TactiQEdgeAI
import TactiQCore

/// Integration tests for the recording and inference plumbing that run in the
/// simulator (no camera needed). Camera capture itself is covered by the
/// on-device checklist in docs/DEVICE_TESTING.md.
final class MovieWriterIntegrationTests: XCTestCase {
    func makeSample(width: Int, height: Int, frame: Int, fps: Int32) throws -> CMSampleBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary, &pb)
        let pixelBuffer = try XCTUnwrap(pb)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        memset(CVPixelBufferGetBaseAddress(pixelBuffer)!, Int32(frame % 255), CVPixelBufferGetDataSize(pixelBuffer))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: fps),
                                        presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: fps),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                                                 formatDescription: try XCTUnwrap(format),
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    func testWritesPlayableHEVCFile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MovieWriter(url: url, width: 640, height: 360, quality: .hd720p30,
                                     rotationDegrees: 0, audioSettings: nil, fragmentInterval: 1)
        try writer.start()
        for i in 0..<60 {  // 2 seconds at 30 fps
            let deadline = Date().addingTimeInterval(1)
            while i > 0 && !writer.isReadyForVideo && Date() < deadline { try await Task.sleep(nanoseconds: 2_000_000) }
            writer.appendVideo(try makeSample(width: 640, height: 360, frame: i, fps: 30))
        }
        XCTAssertEqual(writer.videoFramesDropped, 0)
        let finished: URL = try await withCheckedThrowingContinuation { cont in
            writer.finish { cont.resume(with: $0) }
        }
        let asset = AVURLAsset(url: finished)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 59.0 / 30.0, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
    }

    func testFinishWithoutFramesFails() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        let writer = try MovieWriter(url: url, width: 640, height: 360, quality: .hd720p30,
                                     rotationDegrees: 0, audioSettings: nil)
        try writer.start()
        let exp = expectation(description: "finish")
        writer.finish { result in
            if case .failure = result { exp.fulfill() }
        }
        wait(for: [exp], timeout: 5)
    }

    func testPreprocessorLetterboxesToModelInput() throws {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary, &pb)
        let src = try XCTUnwrap(pb)
        CVPixelBufferLockBaseAddress(src, [])
        memset(CVPixelBufferGetBaseAddress(src)!, 0, CVPixelBufferGetDataSize(src))   // opaque-agnostic black frame
        CVPixelBufferUnlockBaseAddress(src, [])
        let pre = FramePreprocessor(inputWidth: 640, inputHeight: 640, alignment: .topLeft)
        let out = try XCTUnwrap(pre.process(src, orientation: .up))
        XCTAssertEqual(CVPixelBufferGetWidth(out.buffer), 640)
        XCTAssertEqual(CVPixelBufferGetHeight(out.buffer), 640)
        XCTAssertEqual(out.letterbox.scale, 1.0 / 3.0, accuracy: 1e-9)
        // Bottom rows are padding (grey 114), top rows are the (black) image.
        CVPixelBufferLockBaseAddress(out.buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(out.buffer, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(out.buffer)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(out.buffer)
        XCTAssertEqual(Int(base[639 * rowBytes]), 114, accuracy: 2)
        XCTAssertEqual(Int(base[10 * rowBytes]), 0, accuracy: 2)
        XCTAssertEqual(Int(base[359 * rowBytes]), 0, accuracy: 2)
        XCTAssertEqual(Int(base[361 * rowBytes]), 114, accuracy: 2)
        let flipped = try XCTUnwrap(pre.process(src, orientation: .down))
        XCTAssertEqual(flipped.letterbox, out.letterbox)
    }

    func testNoModelMeansDetectionUnavailable() async throws {
        try? ModelCatalog.removeImportedModel()
        // The app target ships without a detector, so nothing must be found
        // and the pipeline must report `.notInstalled`, never fake output.
        XCTAssertNil(ModelCatalog.locateDetector())
        let pipeline = AnalysisPipeline()
        let info = await pipeline.loadDetector()
        XCTAssertNil(info)
        let status = await MainActor.run { pipeline.status }
        XCTAssertEqual(status, .notInstalled)
    }
}
