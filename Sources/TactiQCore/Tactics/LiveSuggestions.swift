import Foundation

// MARK: - Types and settings

/// The seven live suggestion rules (tech doc, "Live suggestions engine").
/// Every card comes from measured positions held over minutes; nothing is invented.
public enum SuggestionType: String, CaseIterable, Codable, Sendable, Identifiable {
    case formationNotAsPlanned = "LS-01"
    case stretched = "LS-02"
    case defenceMidfieldGap = "LS-03"
    case narrow = "LS-04"
    case playerOutOfPosition = "LS-05"
    case positionSwap = "LS-06"
    case outnumberedInThird = "LS-07"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .formationNotAsPlanned: return "Formation not as planned"
        case .stretched: return "Team stretched"
        case .defenceMidfieldGap: return "Gap between defence and midfield"
        case .narrow: return "Team narrow"
        case .playerOutOfPosition: return "Player away from planned position"
        case .positionSwap: return "Two players could swap"
        case .outnumberedInThird: return "Outnumbered in a third"
        }
    }

    /// Rules that need the coach's planned formation.
    public var needsPlan: Bool { [.formationNotAsPlanned, .playerOutOfPosition, .positionSwap].contains(self) }
    /// Rules that need tracks linked to players in the lineup.
    public var needsLinkedPlayers: Bool { [.playerOutOfPosition, .positionSwap].contains(self) }
}

public enum SuggestionSensitivity: String, CaseIterable, Codable, Sendable {
    case low, normal, high

    /// Multiplier on distance thresholds (low sensitivity needs a bigger problem).
    var distanceFactor: Double { switch self { case .low: return 1.15; case .normal: return 1; case .high: return 0.87 } }
    /// Multiplier on how long a condition must hold.
    var durationFactor: Double { switch self { case .low: return 1.33; case .normal: return 1; case .high: return 0.75 } }
}

public struct SuggestionSettings: Codable, Sendable, Equatable {
    public var enabled: [SuggestionType: Bool]
    public var sensitivity: [SuggestionType: SuggestionSensitivity]
    public var vibrate: Bool

    public init(enabled: [SuggestionType: Bool] = [:], sensitivity: [SuggestionType: SuggestionSensitivity] = [:], vibrate: Bool = true) {
        self.enabled = enabled; self.sensitivity = sensitivity; self.vibrate = vibrate
    }

    public func isEnabled(_ t: SuggestionType) -> Bool { enabled[t] ?? true }
    public func sensitivity(_ t: SuggestionType) -> SuggestionSensitivity { sensitivity[t] ?? .normal }
}

/// Gate and window timings. Defaults are the R1 values.
public struct SuggestionTimings: Sendable, Equatable {
    public var snapshotInterval: Double = 2
    public var window: Double = 600
    public var minGapBetweenCards: Double = 180
    public var quietStartOfHalf: Double = 300
    public var dismissCooldown: Double = 600
    /// The same rule about the same subject is not raised again sooner than this, even if not dismissed.
    public var repeatCooldown: Double = 360
    public var minTrackedShare: Double = 0.7
    public init() {}
}

/// Thresholds for one pitch size. The base values are for 105 x 68 m and scale with the pitch.
public struct SuggestionThresholds: Sendable, Equatable {
    public var formationHeldMinutes = 5.0, formationWindowMinutes = 8.0
    public var stretchedLength = 45.0, stretchedMinutes = 3.0
    public var gapDistance = 20.0, gapMinutes = 3.0
    public var narrowWidthShare = 0.45, narrowMinutes = 4.0
    public var slotDistance = 12.0, slotMinutes = 4.0
    public var swapSaving = 8.0, swapMinutes = 5.0
    public var outnumberedBy = 2, outnumberedMinutes = 3.0

    public init() {}

    public static func scaled(for d: PitchDimensions) -> SuggestionThresholds {
        var t = SuggestionThresholds()
        let ls = d.length / 105, area = (d.length * d.width / (105 * 68)).squareRoot()
        t.stretchedLength *= ls
        t.gapDistance *= ls
        t.slotDistance *= area
        t.swapSaving *= area
        return t
    }
}

// MARK: - Snapshot input

/// One player in a snapshot. Positions are pitch metres in the coach's team's
/// attacking frame: x from own goal line, y from the left touchline when attacking.
public struct SnapshotPlayer: Sendable, Equatable {
    public var trackID: Int
    public var position: Point2D
    /// Set only for tracks the coach linked to a player.
    public var playerID: UUID?
    public var name: String?
    /// The player's slot in the match plan (FormationSlot.index), if linked and in the lineup.
    public var plannedSlot: Int?

    public init(trackID: Int, position: Point2D, playerID: UUID? = nil, name: String? = nil, plannedSlot: Int? = nil) {
        self.trackID = trackID; self.position = position; self.playerID = playerID; self.name = name; self.plannedSlot = plannedSlot
    }
}

public struct ShapeSnapshot: Sendable {
    /// Match timeline seconds.
    public var t: Double
    public var own: [SnapshotPlayer]
    /// Opponent positions in the same frame as `own`.
    public var opponents: [Point2D]
    /// Share of expected players currently tracked with a pitch position (0...1).
    public var trackedShare: Double
    public var cameraMoved: Bool
    public var pitchInView: Bool

    public init(t: Double, own: [SnapshotPlayer], opponents: [Point2D], trackedShare: Double,
                cameraMoved: Bool = false, pitchInView: Bool = true) {
        self.t = t; self.own = own; self.opponents = opponents; self.trackedShare = trackedShare
        self.cameraMoved = cameraMoved; self.pitchInView = pitchInView
    }
}

// MARK: - Measured sample

/// Measurements from one accepted snapshot. Paused snapshots keep `valid == false`
/// so that they count against "held for N minutes".
public struct ShapeSample: Sendable {
    public let t: Double
    public let valid: Bool
    public let trackedShare: Double
    public let lineCounts: [Int]
    public let lineDepths: [Double]
    public let width: Double?
    /// Distance from each linked player's planned slot, block-relative (metres), keyed by player.
    public let slotDistance: [UUID: Double]
    /// For each pair of linked players (sorted ids), metres saved if they swapped planned slots.
    public let swapSaving: [PlayerPair: Double]
    /// Own minus opponent outfield players in each third (defensive, middle, attacking).
    public let thirdBalance: [Int]
    /// Own outfield players split into the plan's number of lines (only when at most one player is missing).
    public var planReading: [Int]? = nil
    /// Whether that reading matches the plan (allowing for one missing player); nil when not measurable.
    public var planMatches: Bool? = nil

    public var observedName: String? { lineCounts.isEmpty ? nil : lineCounts.map(String.init).joined(separator: "-") }
    public var length: Double? { lineDepths.count >= 2 ? lineDepths.last! - lineDepths.first! : nil }
    public var defenceMidfieldGap: Double? { lineDepths.count >= 3 ? lineDepths[1] - lineDepths[0] : nil }

    static func invalid(_ t: Double, share: Double) -> ShapeSample {
        ShapeSample(t: t, valid: false, trackedShare: share, lineCounts: [], lineDepths: [], width: nil,
                    slotDistance: [:], swapSaving: [:], thirdBalance: [])
    }
}

public struct PlayerPair: Hashable, Sendable, Codable {
    public let a: UUID, b: UUID
    public init(_ x: UUID, _ y: UUID) { if x.uuidString < y.uuidString { a = x; b = y } else { a = y; b = x } }
}

// MARK: - Cards

public enum SuggestionConfidence: String, Codable, Sendable {
    case high, medium, low
    public var score: Double { switch self { case .high: return 0.9; case .medium: return 0.7; case .low: return 0.5 } }
    public init(score: Double) { self = score >= 0.85 ? .high : score >= 0.65 ? .medium : .low }
}

public enum SuggestionStatus: String, Codable, Sendable {
    /// Shown, not answered yet.
    case open
    /// Coach tapped Accept.
    case confirmed
    case dismissed
}

public struct LiveSuggestionCard: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var type: SuggestionType
    /// Match time the card was raised.
    public var t: Double
    public var half: Int
    public var title: String
    /// What was measured, with numbers.
    public var observation: String
    public var suggestedAction: String
    public var tradeoff: String
    public var confidence: SuggestionConfidence
    /// The thing the card is about (a line, a player, a pair, a third). Used for cooldowns.
    public var subject: String
    public var playersInvolved: [UUID]
    /// Start and end of the evidence period (match time).
    public var evidenceFrom: Double
    public var evidenceTo: Double
    public var evidence: [String: Double]
    public var status: SuggestionStatus
    public var resolvedAt: Double?

    public var severity: String { type == .outnumberedInThird || type == .defenceMidfieldGap ? "high" : "medium" }
}

public enum SuggestionPauseReason: String, Codable, Sendable {
    case lowTracking, cameraMoved, noPitch, noFeed

    public var message: String {
        switch self {
        case .lowTracking: return "Paused: fewer than 70% of players are tracked."
        case .cameraMoved: return "Paused: the camera has moved. Recalibrate to resume."
        case .noPitch: return "Paused: no pitch in view."
        case .noFeed: return "Paused: no video from the GoPro."
        }
    }
}

public enum LiveSuggestionStatus: Equatable, Sendable {
    case notStarted
    case warmingUp(secondsLeft: Double)
    case active
    case paused(SuggestionPauseReason)
}

// MARK: - Engine

/// Turns 2-second shape snapshots into at most one suggestion card every 3 minutes.
public struct LiveSuggestionEngine: Sendable {
    public let format: TeamFormat
    public let dimensions: PitchDimensions
    public let intended: FormationTemplate?
    public var settings: SuggestionSettings
    public let timings: SuggestionTimings
    public let thresholds: SuggestionThresholds

    public private(set) var samples: [ShapeSample] = []
    public private(set) var cards: [LiveSuggestionCard] = []
    public private(set) var status: LiveSuggestionStatus = .notStarted
    public private(set) var half = 0
    private var halfStart: Double?
    private var lastCardTime: Double?
    /// "type|subject" → time before which the rule may not fire again for that subject.
    private var cooldownUntil: [String: Double] = [:]
    /// "type|subject" → only evidence after this time counts (no repeat on the same evidence).
    private var evidenceAfter: [String: Double] = [:]
    private let intendedLineCounts: [Int]?

    public init(format: TeamFormat, dimensions: PitchDimensions, intended: FormationTemplate?,
                settings: SuggestionSettings = SuggestionSettings(), timings: SuggestionTimings = SuggestionTimings()) {
        self.format = format; self.dimensions = dimensions; self.intended = intended
        self.settings = settings; self.timings = timings
        self.thresholds = .scaled(for: dimensions)
        if let intended {
            let xs = intended.slots.filter { $0.role != "GK" }.map { $0.x * dimensions.length }
            // The plan's own lines ("2-1-1") when its name describes them, else read from slot depths.
            if !intended.lines.isEmpty && intended.lines.reduce(0, +) == xs.count {
                intendedLineCounts = intended.lines
            } else {
                intendedLineCounts = xs.count >= 2 ? LineClustering.bestLines(depths: xs, maxLines: Self.maxLines(format)).counts : nil
            }
        } else { intendedLineCounts = nil }
    }

    static func maxLines(_ f: TeamFormat) -> Int {
        f.maxFormationLines
    }

    /// Call at kick-off of each half. Cards are held back for the first 5 minutes.
    public mutating func startHalf(_ half: Int, at t: Double) {
        self.half = half; halfStart = t
        samples.removeAll()
        status = .warmingUp(secondsLeft: timings.quietStartOfHalf)
    }

    /// Half-time or full-time: nothing is raised until the next `startHalf`.
    public mutating func endHalf() {
        halfStart = nil
        samples.removeAll()
        status = .notStarted
    }

    /// Feed a snapshot. Snapshots closer than 2 s to the last one are ignored.
    /// Returns a new card when every gate allows one.
    public mutating func ingest(_ s: ShapeSnapshot) -> LiveSuggestionCard? {
        guard let halfStart else { return nil }
        if let last = samples.last, s.t - last.t < timings.snapshotInterval * 0.9 { return nil }

        let pause: SuggestionPauseReason? = !s.pitchInView ? .noPitch : s.cameraMoved ? .cameraMoved
            : s.trackedShare < timings.minTrackedShare ? .lowTracking : nil
        let sample = pause == nil ? measure(s) : .invalid(s.t, share: s.trackedShare)
        samples.append(sample)
        samples.removeAll { s.t - $0.t > timings.window }

        let sinceStart = s.t - halfStart
        if let pause { status = .paused(pause); return nil }
        if sinceStart < timings.quietStartOfHalf {
            status = .warmingUp(secondsLeft: timings.quietStartOfHalf - sinceStart); return nil
        }
        status = .active
        if let lastCardTime, s.t - lastCardTime < timings.minGapBetweenCards { return nil }

        // Rules that have waited longest since their last card go first, so one persistent
        // problem cannot crowd out the others; ties follow the urgency order.
        let lastFired = Dictionary(cards.map { ($0.type, $0.t) }, uniquingKeysWith: max)
        let order = Self.priority.enumerated().sorted {
            let a = lastFired[$0.element] ?? -.infinity, b = lastFired[$1.element] ?? -.infinity
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
        for type in order where settings.isEnabled(type) {
            if var card = evaluate(type, at: s.t) {
                card.half = half
                lastCardTime = s.t
                evidenceAfter[key(type, card.subject)] = s.t
                cooldownUntil[key(type, card.subject)] = s.t + timings.repeatCooldown
                cards.append(card)
                return card
            }
        }
        return nil
    }

    /// Most urgent first.
    static let priority: [SuggestionType] = [.outnumberedInThird, .defenceMidfieldGap, .stretched,
                                             .formationNotAsPlanned, .playerOutOfPosition, .positionSwap, .narrow]

    public mutating func accept(_ id: UUID, at t: Double) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[i].status = .confirmed; cards[i].resolvedAt = t
    }

    public mutating func dismiss(_ id: UUID, at t: Double) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[i].status = .dismissed; cards[i].resolvedAt = t
        let k = key(cards[i].type, cards[i].subject)
        cooldownUntil[k] = max(cooldownUntil[k] ?? 0, t + timings.dismissCooldown)
    }

    /// Why a type can't produce cards in this match, or nil if it can.
    public func unavailableReason(_ type: SuggestionType, linkedPlayers: Int) -> String? {
        if type.needsPlan && intended == nil { return "Needs a planned formation for this match." }
        if type == .playerOutOfPosition && linkedPlayers < 1 { return "Needs at least one player linked to a tracked player." }
        if type == .positionSwap && linkedPlayers < 2 { return "Needs at least two players linked to tracked players." }
        if type == .defenceMidfieldGap && format == .fiveASide { return "5-a-side is read as two lines, so there is no midfield line." }
        return nil
    }

    private func key(_ t: SuggestionType, _ subject: String) -> String { t.rawValue + "|" + subject }

    // MARK: Measuring

    func measure(_ s: ShapeSnapshot) -> ShapeSample {
        let L = dimensions.length, W = dimensions.width
        let own = Self.removeGoalkeeper(s.own, at: \.position, ownGoalAtZero: true, length: L)
        let opp = Self.removeGoalkeeper(s.opponents, at: { $0 }, ownGoalAtZero: false, length: L)
        guard own.count >= 3 else { return .invalid(s.t, share: s.trackedShare) }

        let lines = LineClustering.bestLines(depths: own.map(\.position.x), maxLines: Self.maxLines(format))
        let ys = own.map(\.position.y)

        // Thirds along the pitch, own minus opponent.
        func thirds(_ xs: [Double]) -> [Int] {
            var c = [0, 0, 0]; for x in xs { c[min(2, max(0, Int(x / L * 3)))] += 1 }; return c
        }
        let balance = zip(thirds(own.map(\.position.x)), thirds(opp.map(\.x))).map { $0 - $1 }

        // Block-relative slot distances for linked players.
        var slotDistance: [UUID: Double] = [:], swaps: [PlayerPair: Double] = [:]
        if let intended {
            // Block-relative: centre the plan on the team's centroid and stretch it to the team's
            // current spread, so that the whole team moving, stretching or narrowing (which other
            // rules cover) does not make every player look out of position.
            let outfield = intended.slots.filter { $0.role != "GK" }
            let planPts = outfield.map { Point2D(x: $0.x * L, y: $0.y * W) }
            let ownPts = own.map(\.position)
            let (pc, ps) = Self.centroidAndSpread(planPts), (oc, os) = Self.centroidAndSpread(ownPts)
            let sx = ps.x > 0 ? min(1.5, max(0.4, os.x / ps.x)) : 1
            let sy = ps.y > 0 ? min(1.5, max(0.4, os.y / ps.y)) : 1
            var slotPos: [Int: Point2D] = [:]
            for (sl, p) in zip(outfield, planPts) {
                slotPos[sl.index] = Point2D(x: oc.x + (p.x - pc.x) * sx, y: oc.y + (p.y - pc.y) * sy)
            }
            let linked = own.compactMap { p -> (UUID, Point2D, Point2D)? in
                guard let id = p.playerID, let si = p.plannedSlot, let sp = slotPos[si] else { return nil }
                return (id, p.position, sp)
            }
            for (id, pos, sp) in linked { slotDistance[id] = pos.distance(to: sp) }
            for i in 0..<linked.count { for j in (i + 1)..<max(linked.count, i + 1) {
                let a = linked[i], b = linked[j]
                let now = a.1.distance(to: a.2) + b.1.distance(to: b.2)
                let swapped = a.1.distance(to: b.2) + b.1.distance(to: a.2)
                swaps[PlayerPair(a.0, b.0)] = now - swapped
            } }
        }
        var sample = ShapeSample(t: s.t, valid: true, trackedShare: s.trackedShare, lineCounts: lines.counts, lineDepths: lines.means,
                                 width: ys.max()! - ys.min()!, slotDistance: slotDistance, swapSaving: swaps, thirdBalance: balance)
        // Formation check: split into the plan's number of lines and compare counts.
        if let planned = intendedLineCounts {
            let total = planned.reduce(0, +), n = own.count
            if n == total || n == total - 1, let r = LineClustering.cluster(own.map(\.position.x), k: planned.count) {
                let variants = n == total ? [planned]
                    : planned.indices.map { i -> [Int] in var v = planned; v[i] -= 1; return v }
                // Forcing k lines always "finds" k lines; they only count if they are really apart.
                let minGap = max(2, 4 * dimensions.length / 105)
                let gaps = zip(r.means.dropFirst(), r.means).map { $0 - $1 }
                if gaps.allSatisfy({ $0 >= minGap }) {
                    sample.planReading = r.counts
                    sample.planMatches = variants.contains(r.counts)
                } else {
                    sample.planReading = lines.counts
                    sample.planMatches = false
                }
            }
        }
        return sample
    }

    /// Centroid and standard deviation along each axis.
    static func centroidAndSpread(_ p: [Point2D]) -> (Point2D, Point2D) {
        guard !p.isEmpty else { return (Point2D(x: 0, y: 0), Point2D(x: 0, y: 0)) }
        let n = Double(p.count)
        let cx = p.map(\.x).reduce(0, +) / n, cy = p.map(\.y).reduce(0, +) / n
        let vx = p.map { ($0.x - cx) * ($0.x - cx) }.reduce(0, +) / n
        let vy = p.map { ($0.y - cy) * ($0.y - cy) }.reduce(0, +) / n
        return (Point2D(x: cx, y: cy), Point2D(x: vx.squareRoot(), y: vy.squareRoot()))
    }

    /// Drops the deepest player if they are within 20% of the length from their own goal
    /// and at least 4 m behind the next player: that is almost always the goalkeeper.
    static func removeGoalkeeper<T>(_ ps: [T], at pos: (T) -> Point2D, ownGoalAtZero: Bool, length: Double) -> [T] {
        guard ps.count >= 4 else { return ps }
        let sorted = ps.map { (item: $0, depth: ownGoalAtZero ? pos($0).x : length - pos($0).x) }.sorted { $0.depth < $1.depth }
        if sorted[0].depth < 0.2 * length && sorted[1].depth - sorted[0].depth >= 4 { return sorted.dropFirst().map(\.item) }
        return ps
    }

    // MARK: Holding

    /// Seconds within the last `minutes` during which `cond` was true, counting
    /// only samples after `after`. Each sample stands for one snapshot interval.
    func heldSeconds(lastMinutes minutes: Double, now: Double, after: Double?, _ cond: (ShapeSample) -> Bool) -> (held: Double, from: Double, share: Double) {
        let start = max(now - minutes * 60, after ?? -.infinity)
        let window = samples.filter { $0.t > start && $0.t <= now }
        let hits = window.filter { $0.valid && cond($0) }
        let share = hits.isEmpty ? 0 : hits.map(\.trackedShare).reduce(0, +) / Double(hits.count)
        return (Double(hits.count) * timings.snapshotInterval, hits.first?.t ?? now, share)
    }

    /// Held for `minutes` out of the last `within` minutes. A continuous rule
    /// (minutes == within) tolerates 15% of dropped or noisy snapshots.
    func held(_ type: SuggestionType, subject: String, minutes: Double, within: Double? = nil, now: Double,
              _ cond: (ShapeSample) -> Bool) -> (from: Double, confidence: SuggestionConfidence)? {
        let k = key(type, subject)
        if let until = cooldownUntil[k], now < until { return nil }
        let f = settings.sensitivity(type).durationFactor
        let need = minutes * 60 * f, span = (within ?? minutes) * f
        let r = heldSeconds(lastMinutes: span, now: now, after: evidenceAfter[k], cond)
        let required = within == nil ? need * 0.85 : need
        guard r.held >= required else { return nil }
        let consistency = min(1, r.held / (span * 60))
        return (r.from, SuggestionConfidence(score: min(r.share, 1) * 0.5 + consistency * 0.5))
    }

    // MARK: Rules

    func evaluate(_ type: SuggestionType, at now: Double) -> LiveSuggestionCard? {
        guard let last = samples.last, last.valid else { return nil }
        let th = thresholds, dist = settings.sensitivity(type).distanceFactor
        func card(_ subject: String, _ from: Double, _ conf: SuggestionConfidence, title: String, obs: String, action: String,
                  tradeoff: String, players: [UUID] = [], evidence: [String: Double]) -> LiveSuggestionCard {
            LiveSuggestionCard(id: UUID(), type: type, t: now, half: half, title: title, observation: obs, suggestedAction: action,
                               tradeoff: tradeoff, confidence: conf, subject: subject, playersInvolved: players,
                               evidenceFrom: from, evidenceTo: now, evidence: evidence, status: .open, resolvedAt: nil)
        }
        func mins(_ a: Double) -> String { String(format: "%.0f", max(1, (now - a) / 60)) }
        let lineNames = Self.lineNames(count: last.lineCounts.count)

        switch type {
        case .formationNotAsPlanned:
            guard let intended, let planned = intendedLineCounts else { return nil }
            let plannedName = planned.map(String.init).joined(separator: "-")
            guard let h = held(type, subject: "team", minutes: th.formationHeldMinutes, within: th.formationWindowMinutes, now: now,
                               { $0.planMatches == false }) else { return nil }
            let total = planned.reduce(0, +)
            let off = samples.filter { $0.valid && $0.t >= h.from && $0.planMatches == false }.compactMap(\.planReading)
            let full = off.filter { $0.reduce(0, +) == total }
            let names = (full.isEmpty ? off : full).map { $0.map(String.init).joined(separator: "-") }
            let common = Dictionary(grouping: names, by: { $0 }).max { $0.value.count == $1.value.count ? $0.key > $1.key : $0.value.count < $1.value.count }?.key ?? "?"
            return card("team", h.from, h.confidence, title: "Playing \(common), not the planned \(intended.name)",
                        obs: "Your outfield players have lined up as \(common) for most of the last \(mins(h.from)) minutes. The plan reads as \(plannedName).",
                        action: "Remind the team of the \(intended.name) shape, or accept \(common) if it is working.",
                        tradeoff: "Changing shape mid-game takes a few minutes to settle.",
                        evidence: ["plannedLines": Double(planned.count), "observedLines": Double(common.split(separator: "-").count)])

        case .stretched:
            let limit = th.stretchedLength * dist
            guard let h = held(type, subject: "team", minutes: th.stretchedMinutes, now: now, { ($0.length ?? 0) > limit }) else { return nil }
            let len = average(from: h.from, \.length)
            return card("team", h.from, h.confidence, title: "Team stretched",
                        obs: String(format: "Your %@ and %@ have been about %.0f m apart for %@ minutes (alert above %.0f m).",
                                    lineNames.first!, lineNames.last!, len, mins(h.from), limit),
                        action: "Ask the back line to step up or the front line to drop in, to bring the team closer together.",
                        tradeoff: "A higher back line leaves more space behind it.",
                        evidence: ["length": len, "threshold": limit])

        case .defenceMidfieldGap:
            guard format != .fiveASide else { return nil }
            let limit = th.gapDistance * dist
            guard let h = held(type, subject: "defence-midfield", minutes: th.gapMinutes, now: now,
                               { ($0.defenceMidfieldGap ?? 0) > limit }) else { return nil }
            let gap = average(from: h.from, \.defenceMidfieldGap)
            return card("defence-midfield", h.from, h.confidence, title: "Gap between defence and midfield",
                        obs: String(format: "The space between your defence and midfield has averaged %.0f m for %@ minutes (alert above %.0f m).",
                                    gap, mins(h.from), limit),
                        action: "Ask a midfielder to drop deeper or the defence to push up.",
                        tradeoff: "A deeper midfielder means one fewer player supporting attacks.",
                        evidence: ["gap": gap, "threshold": limit])

        case .narrow:
            let share = min(0.6, th.narrowWidthShare / dist)
            let limit = dimensions.width * share
            guard let h = held(type, subject: "team", minutes: th.narrowMinutes, now: now, { ($0.width ?? .infinity) < limit }) else { return nil }
            let w = average(from: h.from, \.width)
            return card("team", h.from, h.confidence, title: "Team narrow",
                        obs: String(format: "Your outfield players have covered only %.0f m of the %.0f m width (%.0f%%) for %@ minutes.",
                                    w, dimensions.width, w / dimensions.width * 100, mins(h.from)),
                        action: "Ask the wide players to hold the touchlines when you have the ball.",
                        tradeoff: "Width in possession leaves the centre less protected if the ball is lost.",
                        evidence: ["width": w, "threshold": limit])

        case .playerOutOfPosition:
            guard intended != nil else { return nil }
            let limit = th.slotDistance * dist
            // Players currently over the limit, worst first.
            for (pid, _) in last.slotDistance.filter({ $0.value > limit }).sorted(by: { $0.value > $1.value }) {
                guard let h = held(type, subject: pid.uuidString, minutes: th.slotMinutes, now: now,
                                   { ($0.slotDistance[pid] ?? 0) > limit }) else { continue }
                let d = average(from: h.from) { $0.slotDistance[pid] }
                let name = playerName(pid)
                return card(pid.uuidString, h.from, h.confidence, title: "\(name) away from planned position",
                            obs: String(format: "%@ has been about %.0f m from their planned position, measured against where the team is, for %@ minutes.",
                                        name, d, mins(h.from)),
                            action: "Check whether \(name) should return to their position, or whether the move is on purpose.",
                            tradeoff: "If the move is on purpose, the space they left may need covering.",
                            players: [pid], evidence: ["distance": d, "threshold": limit])
            }
            return nil

        case .positionSwap:
            guard intended != nil else { return nil }
            let limit = th.swapSaving * dist
            for (pair, _) in last.swapSaving.filter({ $0.value > limit }).sorted(by: { $0.value > $1.value }) {
                let subject = pair.a.uuidString + "+" + pair.b.uuidString
                guard let h = held(type, subject: subject, minutes: th.swapMinutes, now: now,
                                   { ($0.swapSaving[pair] ?? 0) > limit }) else { continue }
                let saving = average(from: h.from) { $0.swapSaving[pair] }
                let a = playerName(pair.a), b = playerName(pair.b)
                return card(subject, h.from, h.confidence, title: "\(a) and \(b) are in each other's positions",
                            obs: String(format: "For %@ minutes, %@ and %@ have each been closer to the other's planned position. Swapping roles would put them about %.0f m nearer the plan in total.",
                                        mins(h.from), a, b, saving),
                            action: "Swap their roles on paper, or ask both to return to their planned positions.",
                            tradeoff: "Swapping roles changes their defensive duties too.",
                            players: [pair.a, pair.b], evidence: ["saving": saving, "threshold": limit])
            }
            return nil

        case .outnumberedInThird:
            let need = th.outnumberedBy + (settings.sensitivity(type) == .low ? 1 : 0)
            let names = ["defensive third", "middle third", "attacking third"]
            for third in 0..<3 where (last.thirdBalance.count == 3 && last.thirdBalance[third] <= -need) {
                guard let h = held(type, subject: "third\(third)", minutes: th.outnumberedMinutes, now: now,
                                   { $0.thirdBalance.count == 3 && $0.thirdBalance[third] <= -need }) else { continue }
                let deficit = -average(from: h.from) { $0.thirdBalance.count == 3 ? Double($0.thirdBalance[third]) : nil }
                return card("third\(third)", h.from, h.confidence, title: "Outnumbered in the \(names[third])",
                            obs: String(format: "The opponent has had about %.0f more outfield players than you in your %@ for %@ minutes.",
                                        deficit, names[third], mins(h.from)),
                            action: third == 0 ? "Bring a midfielder back to help defend." :
                                third == 1 ? "Ask a forward or defender to step into midfield." : "Push a midfielder up to support the attack.",
                            tradeoff: "The player who moves leaves fewer players where they came from.",
                            evidence: ["deficit": deficit, "third": Double(third)])
            }
            return nil
        }
    }

    private func average(from: Double, _ f: (ShapeSample) -> Double?) -> Double {
        let v = samples.filter { $0.valid && $0.t >= from }.compactMap(f)
        return v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count)
    }

    private var playerNames: [UUID: String] = [:]
    private func playerName(_ id: UUID) -> String { playerNames[id] ?? "A linked player" }

    /// Remember names for linked players (only coach-linked tracks are ever named).
    public mutating func setPlayerNames(_ names: [UUID: String]) { playerNames = names }

    static func lineNames(count: Int) -> [String] {
        switch count {
        case ..<2: return ["back line", "front line"]
        case 2: return ["back line", "front line"]
        case 3: return ["defence", "midfield", "attack"]
        default: return ["defence"] + Array(repeating: "midfield", count: count - 2) + ["attack"]
        }
    }
}
