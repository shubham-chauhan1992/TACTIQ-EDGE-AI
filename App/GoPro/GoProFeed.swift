import CoreImage
import CoreMedia
import Foundation
import Network
import QuartzCore
import UIKit
import VideoToolbox
import TactiQCore

/// The GoPro preview stream as an analysis source. The phone must be joined to
/// the GoPro's Wi-Fi. Frames are demuxed (MPEG-TS), decoded with VideoToolbox to
/// BGRA and offered to the same pipeline as the iPhone camera. Nothing is uploaded:
/// the camera's network has no internet.
final class GoProFeed: NSObject, ObservableObject, AnalysisFrameSource, @unchecked Sendable {
    enum Status: Equatable { case idle, starting, live, noFeed(String), reconnecting(Int) }

    @Published private(set) var status: Status = .idle
    @Published private(set) var preview: CGImage?
    @Published private(set) var estimatedDelay: Double?
    @Published private(set) var frameSize: Size2D?
    /// Seconds of feed since analysis started; continues across reconnects (the match timeline in GoPro mode).
    @Published private(set) var timelineSeconds: Double = 0
    /// Analysis timeline running (set by the app at "Start analysis").
    /// Counters for field debugging: UDP bytes, TS packets, frames decoded, decode errors.
    @Published private(set) var diagnostics = "No data yet"
    @Published var isAnalysing = false { didSet { lock.withLock { analysing = isAnalysing } } }

    let analysisFrames = LatestValueSlot<AnalysisFrame>()
    var onAnalysisFrame: (() -> Void)?

    private let queue = DispatchQueue(label: "tactiq.gopro.feed")
    private let lock = NSLock()
    private var analysing = false                 // guarded by lock
    private var listener: NWListener?
    private var demuxer = MPEGTSDemuxer()         // queue-confined
    private var decoder: VTDecompressionSession?  // queue-confined
    private var format: CMVideoFormatDescription? // queue-confined
    private var sps: [UInt8]?, pps: [UInt8]?      // queue-confined
    private var monitor = GoProFeedMonitor()      // queue-confined
    private var timelineBase: Double = 0          // queue-confined
    private var lastFrameClock: Double?           // queue-confined
    private var lastPreview: Double = 0
    private var timer: DispatchSourceTimer?
    private var reconnectAt: Double?           // queue-confined
    private var lastRequest: Double = 0        // queue-confined
    private var lastKeepAlive: Double = 0      // queue-confined
    private var bytesIn = 0, framesOut = 0, decodeErrors = 0   // queue-confined
    private let ci = CIContext()
    private var stillRequest: ((UIImage?, Size2D?) -> Void)?

    // MARK: Start / stop

    func start() {
        guard listener == nil else { return }
        status = .starting
        do {
            let params = NWParameters.udp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: GoPro.previewPort)!)
            l.newConnectionHandler = { [weak self] c in self?.receive(on: c) }
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case let .waiting(err), let .failed(err):
                    DispatchQueue.main.async {
                        self.status = .noFeed("Video port not ready (\(err.localizedDescription)). Allow Local Network for TactiQ in Settings › Privacy, then tap Retry feed.")
                    }
                default: break
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            status = .noFeed("Could not open the video port: \(error.localizedDescription)")
            return
        }
        requestStream()
        queue.async { self.lastRequest = CACurrentMediaTime() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel(); timer = nil
        listener?.cancel(); listener = nil
        get(GoPro.previewStop)
        queue.async { [self] in
            if let d = decoder { VTDecompressionSessionInvalidate(d) }
            decoder = nil; format = nil; demuxer = MPEGTSDemuxer(); monitor = GoProFeedMonitor()
        }
        DispatchQueue.main.async { self.status = .idle; self.preview = nil; self.estimatedDelay = nil }
    }

    func captureStill(completion: @escaping (UIImage?, Size2D?) -> Void) { queue.async { self.stillRequest = completion } }

    var hasFeed: Bool { status == .live }

    private func requestStream() {
        // Stop any half-started stream first, then start it towards our UDP port.
        get(GoPro.previewStop) { [weak self] in self?.get(GoPro.previewStart + "?port=\(GoPro.previewPort)") }
    }

    private func get(_ path: String, then next: (() -> Void)? = nil) {
        guard let url = URL(string: GoPro.baseURL + path) else { return }
        var r = URLRequest(url: url, timeoutInterval: 4)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: r) { [weak self] _, resp, err in
            next?()
            guard let self, path.hasPrefix(GoPro.previewStart) else { return }
            if err != nil || (resp as? HTTPURLResponse)?.statusCode != 200 {
                DispatchQueue.main.async {
                    if self.status != .live {
                        self.status = .noFeed("The GoPro did not answer. Join the GoPro's Wi-Fi in Settings, then try again.")
                    }
                }
            }
        }.resume()
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if now - lastKeepAlive >= 3 { lastKeepAlive = now; get(GoPro.keepAlive) }
        let d = "UDP \(bytesIn / 1024) KB · TS packets \(demuxer.packetsSeen) · video PID \(demuxer.videoPID.map(String.init) ?? "none") · frames \(framesOut) · decode errors \(decodeErrors) · gaps \(demuxer.discontinuities)"
        DispatchQueue.main.async { self.diagnostics = d }
        if monitor.tick(at: now) {
            DispatchQueue.main.async { self.status = .noFeed("Feed lost. Reconnecting…") }
        }
        if let at = reconnectAt {
            if monitor.hasFeed { reconnectAt = nil }
            else if now >= at { reconnectAt = nil; lastRequest = now; requestStream() }
        } else if !monitor.hasFeed && now - lastRequest > 3 {
            // No frames since the last request: try again with back-off.
            let delay = monitor.nextReconnectDelay()
            reconnectAt = now + delay
            if case let .reconnecting(n) = monitor.state { DispatchQueue.main.async { self.status = .reconnecting(n) } }
        }
    }

    // MARK: Receive and demux

    private func receive(on c: NWConnection) {
        c.start(queue: queue)
        func next() {
            c.receiveMessage { [weak self] data, _, _, error in
                guard let self else { return }
                if let data, !data.isEmpty { self.handle([UInt8](data), receivedAt: CACurrentMediaTime()) }
                if error == nil { next() }
            }
        }
        next()
    }

    private func handle(_ bytes: [UInt8], receivedAt: Double) {
        bytesIn += bytes.count
        for au in demuxer.feed(bytes) { decode(au, receivedAt: receivedAt) }
    }

    // MARK: Decode

    private func decode(_ au: H264AccessUnit, receivedAt: Double) {
        var frameNALs: [[UInt8]] = []
        for n in au.nalUnits {
            switch H264.nalType(n) {
            case 7: if sps != n { sps = n; resetDecoder() }
            case 8: if pps != n { pps = n; resetDecoder() }
            case 9, 6: break           // access unit delimiter, SEI
            default: frameNALs.append(n)
            }
        }
        guard !frameNALs.isEmpty, ensureDecoder(), let decoder, let format else { return }
        let bytes = H264.avcc(frameNALs)
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: bytes.count, flags: 0, blockBufferOut: &block) == noErr,
              let block else { return }
        bytes.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) }
        var sample: CMSampleBuffer?
        var size = bytes.count
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(seconds: au.pts ?? receivedAt, preferredTimescale: 90_000),
                                        decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return }
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            guard status == noErr, let image else { self.queue.async { self.decodeErrors += 1 }; return }
            self.queue.async { self.decoded(image, receivedAt: receivedAt) }
        }
    }

    private func resetDecoder() {
        if let d = decoder { VTDecompressionSessionInvalidate(d) }
        decoder = nil; format = nil
    }

    private func ensureDecoder() -> Bool {
        if decoder != nil { return true }
        guard let sps, let pps else { return false }
        var fmt: CMVideoFormatDescription?
        let ok = sps.withUnsafeBufferPointer { s in pps.withUnsafeBufferPointer { p -> OSStatus in
            let ptrs = [s.baseAddress!, p.baseAddress!]
            let sizes = [sps.count, pps.count]
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                                                                      parameterSetPointers: ptrs, parameterSetSizes: sizes,
                                                                      nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
        } }
        guard ok == noErr, let fmt else { return false }
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        var session: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: fmt, decoderSpecification: nil,
                                           imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                           decompressionSessionOut: &session) == noErr, let session else { return false }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = fmt; decoder = session
        return true
    }

    private func decoded(_ pb: CVPixelBuffer, receivedAt: Double) {
        let now = CACurrentMediaTime()
        framesOut += 1
        // Timeline: advance by real elapsed time between frames, capped so a gap doesn't jump far.
        if let last = lastFrameClock { timelineBase += min(now - last, 1) }
        lastFrameClock = now
        monitor.frameDecoded(at: now, receivedAt: receivedAt)
        let t = timelineBase
        let analysingNow = lock.withLock { analysing }
        analysisFrames.offer(AnalysisFrame(pixelBuffer: pb, recordingTime: analysingNow ? t : nil, captureTime: now, orientation: .up))
        onAnalysisFrame?()

        if let req = stillRequest {
            stillRequest = nil
            let img = CIImage(cvPixelBuffer: pb)
            let cg = ci.createCGImage(img, from: img.extent)
            let size = Size2D(width: img.extent.width, height: img.extent.height)
            DispatchQueue.main.async { req(cg.map { UIImage(cgImage: $0) }, cg == nil ? nil : size) }
        }
        let delay = monitor.estimatedDelay
        var cg: CGImage?
        if now - lastPreview >= 1.0 / 15 {
            lastPreview = now
            let img = CIImage(cvPixelBuffer: pb)
            cg = ci.createCGImage(img, from: img.extent)
        }
        let size = Size2D(width: Double(CVPixelBufferGetWidth(pb)), height: Double(CVPixelBufferGetHeight(pb)))
        DispatchQueue.main.async {
            if let cg { self.preview = cg }
            self.status = .live
            self.estimatedDelay = delay
            self.frameSize = size
            self.timelineSeconds = t
        }
    }
}

/// Anything that feeds frames to the analysis pipeline (iPhone camera or GoPro).
protocol AnalysisFrameSource: AnyObject {
    var analysisFrames: LatestValueSlot<AnalysisFrame> { get }
    var onAnalysisFrame: (() -> Void)? { get set }
}

extension CaptureController: AnalysisFrameSource {}
