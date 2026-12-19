import Foundation

/// How a report value was obtained. Shown next to every number in the app.
public enum Certainty: String, Codable, Sendable {
    /// Directly measured from tracked positions.
    case observed
    /// Derived with assumptions that can be wrong (e.g. distance from noisy tracks).
    case estimated
}

public struct ReportValue: Codable, Sendable, Equatable {
    public let value: Double
    public let unit: String
    public let certainty: Certainty
}

public struct HalfAnalysis: Codable, Sendable, Equatable {
    public let half: Int
    public let secondsAnalysed: Double
    public let snapshots: Int
    public let observedFormation: String?
    /// Share of snapshots showing that formation (0...1).
    public let formationShare: Double?
    public let closestPreset: String?
    public let width: ReportValue?
    public let depth: ReportValue?
    public let compactnessArea: ReportValue?
    public let lineGaps: [ReportValue]
    public let intendedDeviation: ReportValue?
}

public struct PlayerReport: Codable, Sendable, Equatable {
    public let playerID: UUID
    public let name: String
    public let samples: Int
    public let averagePosition: Point2D
    public let heatmap: Heatmap
    public let distance: ReportValue?
}

public struct PostMatchReport: Codable, Sendable, Equatable {
    public static let engineVersion = "tactiq-report-1"
    public let generatedAt: Date
    public let engineVersion: String
    public let pitch: PitchDimensions
    public let trackedSeconds: Double
    public let teamHeatmap: Heatmap
    public let opponentHeatmap: Heatmap
    public let halves: [HalfAnalysis]
    public let players: [PlayerReport]
    public let unlinkedTrackCount: Int
    /// Plain statements of what the report could not cover.
    public let limitations: [String]
    /// Live suggestion cards raised during the match, with the coach's answer (nil in older reports).
    public var suggestions: [LiveSuggestionCard]? = nil
}

public enum PostMatchReportBuilder {
    public struct Input {
        public var samples: [PitchSample]
        public var dimensions: PitchDimensions
        public var format: TeamFormat
        /// Whether the coach's team attacks towards x = length in the first half.
        public var attacksRightFirstHalf: Bool
        /// Video time at which the second half starts; nil if unknown/not reached.
        public var secondHalfStart: Double?
        public var intended: FormationTemplate?
        public var playerNames: [UUID: String]
        public var suggestions: [LiveSuggestionCard]

        public init(samples: [PitchSample], dimensions: PitchDimensions, format: TeamFormat, attacksRightFirstHalf: Bool,
                    secondHalfStart: Double?, intended: FormationTemplate?, playerNames: [UUID: String],
                    suggestions: [LiveSuggestionCard] = []) {
            self.suggestions = suggestions
            self.samples = samples; self.dimensions = dimensions; self.format = format
            self.attacksRightFirstHalf = attacksRightFirstHalf; self.secondHalfStart = secondHalfStart
            self.intended = intended; self.playerNames = playerNames
        }
    }

    public static func build(_ input: Input, now: Date = Date()) -> PostMatchReport {
        let d = input.dimensions
        var teamHeat = Heatmap(dimensions: d), oppHeat = Heatmap(dimensions: d)
        var limitations: [String] = []
        let home = input.samples.filter { $0.side == .home }
        teamHeat.add(contentsOf: home.map(\.position))
        oppHeat.add(contentsOf: input.samples.filter { $0.side == .away }.map(\.position))
        if home.isEmpty {
            limitations.append("No tracked positions were assigned to your team, so team analysis is unavailable. Choose your kit colour (Team A/B) during recording.")
        }
        let times = input.samples.map(\.t)
        let tracked = (times.max() ?? 0) - (times.min() ?? 0)

        // Halves
        var halves: [HalfAnalysis] = []
        let split = input.secondHalfStart ?? .infinity
        for half in [1, 2] {
            let inHalf = home.filter { half == 1 ? $0.t < split : $0.t >= split }
            guard !inHalf.isEmpty else {
                if half == 2 && input.secondHalfStart == nil { limitations.append("Second half was not marked, so all data is treated as first half.") }
                continue
            }
            let attacksRight = half == 1 ? input.attacksRightFirstHalf : !input.attacksRightFirstHalf
            halves.append(analyseHalf(half, samples: inHalf, frame: AttackFrame(dimensions: d, attacksRight: attacksRight),
                                      format: input.format, intended: input.intended))
        }

        // Players (only coach-linked tracks).
        var players: [PlayerReport] = []
        let byPlayer = Dictionary(grouping: input.samples.filter { $0.playerID != nil }, by: { $0.playerID! })
        for (pid, ss) in byPlayer.sorted(by: { (input.playerNames[$0.key] ?? "") < (input.playerNames[$1.key] ?? "") }) {
            var h = Heatmap(dimensions: d)
            h.add(contentsOf: ss.map(\.position))
            let avg = Point2D(x: ss.reduce(0) { $0 + $1.position.x } / Double(ss.count),
                              y: ss.reduce(0) { $0 + $1.position.y } / Double(ss.count))
            players.append(PlayerReport(playerID: pid, name: input.playerNames[pid] ?? "Unknown player", samples: ss.count,
                                        averagePosition: avg, heatmap: h, distance: estimatedDistance(ss)))
        }
        let unlinked = Set(home.filter { $0.playerID == nil }.map(\.trackID)).count
        if players.isEmpty && !home.isEmpty {
            limitations.append("No tracks were linked to players, so there are no individual player sections. Tap a player during the match to link them.")
        }
        limitations.append("Ball position and possession are not used in this report version.")
        return PostMatchReport(generatedAt: now, engineVersion: PostMatchReport.engineVersion, pitch: d, trackedSeconds: tracked,
                               teamHeatmap: teamHeat, opponentHeatmap: oppHeat, halves: halves, players: players,
                               unlinkedTrackCount: unlinked, limitations: limitations,
                               suggestions: input.suggestions.sorted { $0.t < $1.t })
    }

    static func analyseHalf(_ half: Int, samples: [PitchSample], frame: AttackFrame, format: TeamFormat,
                            intended: FormationTemplate?) -> HalfAnalysis {
        let d = frame.dimensions
        let minOutfield = format == .sevenASide ? 4 : 7
        // One snapshot per second: the latest position of each track in that second.
        let buckets = Dictionary(grouping: samples, by: { Int($0.t.rounded(.down)) })
        var smoother = FormationSmoother(window: .max)
        var last: (name: String, share: Double)?
        var widths: [Double] = [], depths: [Double] = [], areas: [Double] = [], gaps: [[Double]] = [], devs: [Double] = []
        var closest: [String: Int] = [:]
        var used = 0
        for key in buckets.keys.sorted() {
            var latest: [UUID: PitchSample] = [:]
            for s in buckets[key]! { if (latest[s.trackID]?.t ?? -.infinity) < s.t { latest[s.trackID] = s } }
            var norm = latest.values.map { frame.normalise($0.position) }.sorted { $0.x < $1.x }
            // Drop a goalkeeper: the deepest player when clearly behind the rest, near own goal.
            if norm.count > 1, norm[0].x < 0.2, norm[1].x - norm[0].x > 0.06 { norm.removeFirst() }
            guard norm.count >= minOutfield else { continue }
            used += 1
            let metres = norm.map { Point2D(x: $0.x * d.length, y: $0.y * d.width) }
            if let shape = TeamShape.measure(metres, maxLines: format == .sevenASide ? 3 : 4) {
                widths.append(shape.width); depths.append(shape.depth); areas.append(shape.compactnessArea)
                gaps.append(shape.lineGaps)
            }
            if let obs = FormationObservation.analyse(positions: norm, dims: d, format: format, intended: intended) {
                last = smoother.add(obs.observedName)
                if let c = obs.closestPreset { closest[c, default: 0] += 1 }
                if let dev = obs.intendedMeanDeviation { devs.append(dev) }
            }
        }
        func med(_ a: [Double]) -> Double? {
            guard !a.isEmpty else { return nil }
            let s = a.sorted(); return s[s.count / 2]
        }
        // Gaps: median per position where all snapshots had the same number of lines.
        let gapCount = gaps.map(\.count).max() ?? 0
        let gapValues: [ReportValue] = (0..<gapCount).compactMap { i in
            med(gaps.filter { $0.count == gapCount }.map { $0[i] }).map { ReportValue(value: $0, unit: "m", certainty: .observed) }
        }
        let times = samples.map(\.t)
        return HalfAnalysis(
            half: half, secondsAnalysed: (times.max() ?? 0) - (times.min() ?? 0), snapshots: used,
            observedFormation: last?.name, formationShare: last?.share,
            closestPreset: closest.max { $0.value < $1.value }?.key,
            width: med(widths).map { ReportValue(value: $0, unit: "m", certainty: .observed) },
            depth: med(depths).map { ReportValue(value: $0, unit: "m", certainty: .observed) },
            compactnessArea: med(areas).map { ReportValue(value: $0, unit: "m²", certainty: .observed) },
            lineGaps: gapValues,
            intendedDeviation: med(devs).map { ReportValue(value: $0, unit: "m", certainty: .observed) })
    }

    /// Path length from consecutive samples, skipping gaps > 1.5 s and jumps
    /// faster than 10 m/s (tracking errors). Labelled estimated: tracking
    /// noise inflates it and untracked periods are missing.
    static func estimatedDistance(_ ss: [PitchSample]) -> ReportValue? {
        let s = ss.sorted { $0.t < $1.t }
        guard s.count >= 2 else { return nil }
        var total = 0.0, covered = 0.0
        for (a, b) in zip(s, s.dropFirst()) {
            let dt = b.t - a.t
            guard dt > 0, dt <= 1.5 else { continue }
            let dist = a.position.distance(to: b.position)
            guard dist / dt <= 10 else { continue }
            total += dist; covered += dt
        }
        return covered > 0 ? ReportValue(value: total, unit: "m", certainty: .estimated) : nil
    }
}
