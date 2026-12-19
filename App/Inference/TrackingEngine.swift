import CoreVideo
import ImageIO
import Foundation
import TactiQCore

/// A tracked person as shown to the coach. `trackID` is anonymous; `playerID`
/// is set only when the coach links the track to a roster player.
struct TrackedPerson: Identifiable, Equatable, Codable {
    let trackID: Int
    let box: BoundingBox
    /// Foot point on the pitch in metres, when the pitch is calibrated.
    let pitch: Point2D?
    let velocity: Point2D
    let label: DetectionClass
    let isPredicted: Bool
    let confidence: Double
    let team: TeamCluster?
    let teamConfidence: Double
    let teamByCoach: Bool
    let playerID: UUID?
    var id: Int { trackID }
}

enum TeamModelState: Equatable, Codable {
    case learning(samples: Int, needed: Int)
    case ready
    /// Kits could not be separated by colour; the coach assigns teams manually.
    case failed(String)
}

/// Immutable result of one analysed frame. Codable so it can later be
/// streamed to a second device on the local network (requirement pending in
/// the technical documentation).
struct TrackingSnapshot: Equatable, Codable {
    let t: Double
    let sourceSize: Size2D
    let people: [TrackedPerson]
    let ball: BallObservationDTO
    let teamModel: TeamModelState
    let ourTeam: TeamCluster?
}

struct BallObservationDTO: Equatable, Codable {
    let state: BallState
    let position: Point2D?
    let pitch: Point2D?
    let confidence: Double
    init(_ o: BallObservation, pitch: Point2D?) {
        state = o.state; position = o.position; self.pitch = pitch; confidence = o.confidence
    }
}

/// Tracking, ball tracking and team classification for one analysis stream.
/// Confined to the analysis queue (no locking inside).
final class TrackingEngine {
    private let tracker = ByteTracker()
    private var ball = BallTracker()
    private var voter = TrackTeamVoter(window: 30)
    private var calibrationSamples: [ColorFeature] = []
    private var calibrationStart: Double?
    private(set) var teamModel: TeamColorModel?
    private(set) var teamModelState: TeamModelState = .learning(samples: 0, needed: TrackingEngine.samplesNeeded)
    private var playerLinks: [Int: UUID] = [:]
    /// Which colour cluster is the coach's own team (coach's choice).
    var ourTeam: TeamCluster?

    static let samplesNeeded = 300          // ~30 s of play with 10+ visible players at 1 Hz+
    static let calibrationTimeout = 90.0    // seconds before giving up on automatic kit learning

    func reset() {
        tracker.reset(); ball = BallTracker(); voter = TrackTeamVoter(window: 30)
        calibrationSamples = []; calibrationStart = nil; teamModel = nil
        teamModelState = .learning(samples: 0, needed: Self.samplesNeeded)
        playerLinks = [:]
    }

    func setTeamOverride(_ c: TeamCluster?, trackID: Int) { voter.setOverride(c, trackID: trackID) }
    func linkPlayer(_ playerID: UUID?, trackID: Int) { playerLinks[trackID] = playerID }

    func process(detections: [Detection], sourceSize: Size2D, t: Double,
                 pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                 toPitch: ((Point2D) -> Point2D?)?) -> TrackingSnapshot {
        let tracks = tracker.update(detections: detections, at: t)
        let ballObs = ball.update(balls: detections.filter { $0.label == .ball }, at: t)

        // Colour features only for boxes matched this frame (predicted boxes may be off the player).
        let observed = tracks.filter { $0.state == .tracked && $0.lastSeen == t }
        let features = PixelSampler.withSampler(pixelBuffer, orientation: orientation) { sample -> [Int: ColorFeature] in
            var out: [Int: ColorFeature] = [:]
            for tr in observed where tr.label != .ball {
                if let f = ColorFeature.extract(box: tr.box, imageSize: sourceSize, pixel: sample) { out[tr.id] = f }
            }
            return out
        } ?? [:]

        if let model = teamModel {
            for (id, f) in features { voter.add(model.assign(f), trackID: id) }
        } else if case .learning = teamModelState {
            learn(from: tracks, features: features, t: t)
        }

        let people = tracks.map { tr -> TrackedPerson in
            let team = voter.team(for: tr.id)
            return TrackedPerson(trackID: tr.id, box: tr.box, pitch: toPitch?(tr.box.footPoint), velocity: tr.velocity, label: tr.label, isPredicted: tr.state == .lost,
                                 confidence: tr.confidence, team: team.cluster, teamConfidence: team.confidence,
                                 teamByCoach: team.source == .coach, playerID: playerLinks[tr.id])
        }
        return TrackingSnapshot(t: t, sourceSize: sourceSize, people: people, ball: BallObservationDTO(ballObs, pitch: ballObs.position.flatMap { toPitch?($0) }),
                                teamModel: teamModelState, ourTeam: ourTeam)
    }

    private func learn(from tracks: [Track], features: [Int: ColorFeature], t: Double) {
        if calibrationStart == nil { calibrationStart = t }
        // Outfield players only; goalkeepers and referees would blur the kit clusters.
        for tr in tracks where tr.label == .player || tr.label == .person {
            if let f = features[tr.id] { calibrationSamples.append(f) }
        }
        if calibrationSamples.count >= Self.samplesNeeded {
            do {
                teamModel = try TeamColorModel.fit(calibrationSamples)
                teamModelState = .ready
            } catch TeamColorModel.FitError.kitsTooSimilar {
                teamModelState = .failed("The two kits look too similar in colour. Assign teams by tapping players.")
            } catch {
                teamModelState = .failed("Could not learn kit colours: \(error)")
            }
            calibrationSamples = []
        } else if let s = calibrationStart, t - s > Self.calibrationTimeout {
            teamModelState = .failed("Not enough clear views of players to learn kit colours. Assign teams by tapping players.")
        } else {
            teamModelState = .learning(samples: calibrationSamples.count, needed: Self.samplesNeeded)
        }
    }
}

/// Reads 8-bit RGB from a locked BGRA pixel buffer in upright (oriented) coordinates.
enum PixelSampler {
    static func withSampler<T>(_ pb: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                               _ body: ((Int, Int) -> (r: UInt8, g: UInt8, b: UInt8)) -> T) -> T? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let flip = orientation == .down
        return body { x, y in
            let bx = flip ? w - 1 - x : x, by = flip ? h - 1 - y : y
            guard bx >= 0, bx < w, by >= 0, by < h else { return (0, 0, 0) }
            let p = base + by * rowBytes + bx * 4
            return (p[2], p[1], p[0])
        }
    }
}

/// Low-resolution greyscale thumbnail (box-sampled) for camera-drift checks.
enum Thumbnail {
    /// Point-sampled packed RGB, upright, for the pitch-in-view check.
    static func rgb(_ pb: CVPixelBuffer, orientation: CGImagePropertyOrientation, width: Int, height: Int) -> [UInt8]? {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        return PixelSampler.withSampler(pb, orientation: orientation) { sample in
            var out = [UInt8](repeating: 0, count: width * height * 3)
            for ty in 0..<height {
                for tx in 0..<width {
                    let (r, g, b) = sample((tx * 2 + 1) * w / (width * 2), (ty * 2 + 1) * h / (height * 2))
                    let i = (ty * width + tx) * 3
                    out[i] = r; out[i + 1] = g; out[i + 2] = b
                }
            }
            return out
        }
    }

    static func grey(_ pb: CVPixelBuffer, orientation: CGImagePropertyOrientation, width: Int, height: Int) -> [Double]? {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        return PixelSampler.withSampler(pb, orientation: orientation) { sample in
            var out = [Double](repeating: 0, count: width * height)
            for ty in 0..<height {
                for tx in 0..<width {
                    var acc = 0.0
                    for sy in 0..<3 { for sx in 0..<3 {
                        let x = (tx * 3 + sx) * w / (width * 3), y = (ty * 3 + sy) * h / (height * 3)
                        let (r, g, b) = sample(x, y)
                        acc += 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)
                    } }
                    out[ty * width + tx] = acc / 9
                }
            }
            return out
        }
    }
}
