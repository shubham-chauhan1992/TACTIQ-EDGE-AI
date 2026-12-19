import Combine
import CoreML
import Foundation
import SwiftUI
import TactiQCore

/// App-wide state. Owns the database, camera and analysis pipeline.
@MainActor
final class AppModel: ObservableObject {
    enum LaunchState: Equatable { case starting, ready, failed(String) }

    @Published private(set) var launchState: LaunchState = .starting
    @Published private(set) var teams: [Team] = []
    @Published private(set) var playerCount = 0
    @Published private(set) var matches: [Match] = []
    @Published private(set) var recordings: [MatchRecording] = []
    @Published var errorMessage: String?
    /// The match being recorded/analysed. Recording requires one so that every
    /// video and track is attached to a match.
    @Published var currentMatch: Match?
    @Published var ourTeamCluster: TeamCluster? { didSet { pipeline.setOurTeam(ourTeamCluster) } }
    /// Coach's statement of which way their team attacks in the first half (set during calibration).
    @Published var attacksRightFirstHalf = true

    @AppStorage("recordingQuality") var recordingQualityRaw = RecordingQuality.default.rawValue
    @AppStorage("cameraLens") var cameraLensRaw = CameraLens.wide.rawValue
    @AppStorage("recordAudio") var recordAudio = true
    // Default "All": fastest on iPhone 16 Pro in the 19 Dec benchmark (13.8 ms vs 17.9 ms CPU+NE).
    @AppStorage("computeUnits") var computeUnitsRaw = Int(MLComputeUnits.all.rawValue)

    let capture = CaptureController()
    let pipeline = AnalysisPipeline()
    let suggestions = LiveSuggestionController()
    let viewerHost = ViewerHostService()
    let goProBLE = GoProBLE()
    let goPro = GoProFeed()
    /// GoPro HERO13 as the analysis camera (Beta). The iPhone camera is not used meanwhile.
    @Published var useGoPro = false {
        didSet {
            guard useGoPro != oldValue else { return }
            if useGoPro {
                capture.stopSession(); pipeline.attach(to: goPro); goPro.start()
            } else {
                goPro.stop(); goPro.isAnalysing = false; pipeline.attach(to: capture)
            }
        }
    }
    @Published private(set) var isGoProAnalysing = false

    /// Seconds on the match timeline: the iPhone recording, or the GoPro feed in GoPro mode.
    var matchTime: Double { useGoPro ? goPro.timelineSeconds : capture.timelineSeconds }
    @AppStorage("viewerHostEnabled") var viewerHostEnabled = false {
        didSet { viewerHostEnabled ? viewerHost.start() : viewerHost.stop() }
    }
    private var viewerTimer: AnyCancellable?
    private(set) var db: AppDatabase?
    private var snapshotFeed: AnyCancellable?

    var recordingQuality: RecordingQuality {
        get { RecordingQuality(rawValue: recordingQualityRaw) ?? .default }
        set { recordingQualityRaw = newValue.rawValue }
    }
    var cameraLens: CameraLens {
        get { CameraLens(rawValue: cameraLensRaw) ?? .wide }
        set { cameraLensRaw = newValue.rawValue }
    }
    var computeUnits: MLComputeUnits {
        MLComputeUnits(rawValue: computeUnitsRaw) ?? .all
    }

    func start() async {
        guard launchState == .starting else { return }
        do {
            try AppPaths.prepare()
            let db = try AppDatabase(path: AppPaths.database)
            self.db = db
            _ = try await db.markStaleRecordingsInterrupted()
            capture.onSegmentStarted = { [weak self] seg in self?.persist(seg) }
            capture.onSegmentFinished = { [weak self] seg in self?.persist(seg) }
            pipeline.attach(to: capture)
            snapshotFeed = pipeline.$snapshot.compactMap { $0 }.sink { [weak self] snap in self?.feedSuggestions(snap) }
            startViewerHost()
            await reload()
            launchState = .ready
            await reloadDetector()
        } catch {
            launchState = .failed(error.localizedDescription)
        }
    }

    func reload() async {
        guard let db else { return }
        do {
            teams = try await db.teams()
            playerCount = try await db.playerCount()
            matches = try await db.matches()
            recordings = try await db.recordings()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Teams & players

    func save(_ team: Team) async {
        await perform { try await $0.save(team) }
    }

    func deleteTeam(_ id: UUID) async {
        await perform { try await $0.deleteTeam(id) }
    }

    func players(of team: Team) async -> [Player] {
        (try? await db?.players(teamID: team.id)) ?? []
    }

    func save(_ player: Player) async {
        await perform { try await $0.save(player) }
    }

    func deletePlayer(_ id: UUID) async {
        await perform { try await $0.deletePlayer(id) }
    }

    func latestRatings(for player: Player) async -> [String: AttributeRating] {
        (try? await db?.latestRatings(playerID: player.id)) ?? [:]
    }

    func addRating(_ r: AttributeRating) async {
        await perform { try await $0.add(r) }
    }

    func save(_ match: Match) async {
        await perform { try await $0.save(match) }
    }

    // MARK: Match recording

    func prepareMatch(team: Team, opponent: String, venue: String?) async {
        let m = Match(teamID: team.id, opponent: opponent, venue: venue, kickoffAt: Date(),
                      status: .planned, format: team.format, halfLengthMinutes: team.format.defaultHalfLengthMinutes)
        await save(m)
        currentMatch = m
        ourTeamCluster = nil
        pipeline.resetPitchCheck()
    }

    func startRecording() async {
        guard var match = currentMatch, let db else { return }
        capture.startRecording(matchID: match.id, quality: recordingQuality)
        match.status = .live
        match.updatedAt = Date()
        currentMatch = match
        await save(match)
        if pipeline.status.isReady {
            await pipeline.beginSession(matchID: match.id, db: db, computeUnits: computeUnits.displayName)
        }
    }

    func stopRecording() async {
        capture.stopRecording()
        if let db { pipeline.endSession(db: db) }
        suggestions.endHalf()
        if var match = currentMatch {
            match.status = .completed
            match.updatedAt = Date()
            currentMatch = match
            await save(match)
        }
    }

    // MARK: Match plan, events, calibration, reports

    func formation(id: UUID) async -> SavedFormation? { try? await db?.formation(id: id) }

    func matchPlan(for match: Match) async -> (formationID: UUID?, attacking: String?, defensive: String?, lineup: [LineupEntry])? {
        try? await db?.matchPlan(matchID: match.id)
    }

    func saveMatchPlan(match: Match, template: FormationTemplate, attacking: String?, defensive: String?,
                       lineup: [LineupEntry]) async -> Bool {
        guard let db else { return false }
        do {
            let fid = try await db.saveFormation(teamID: match.teamID, template: template)
            try await db.saveMatchPlan(matchID: match.id, formationID: fid, attacking: attacking, defensive: defensive,
                                       lineup: lineup, format: match.format)
            return true
        } catch {
            errorMessage = String(describing: error)
            return false
        }
    }

    func logEvent(_ kind: String, clock: String?) async {
        guard let m = currentMatch, let db else { return }
        let t = matchTime
        try? await db.addMatchEvent(matchID: m.id, t: t, kind: kind, clock: clock)
        switch kind {
        case "kickOff":
            await prepareSuggestions(for: m)
            startSuggestionHalf(1, at: t)
        case "secondHalfKickOff": startSuggestionHalf(2, at: t)
        case "halfTime", "fullTime": suggestions.endHalf()
        default: break
        }
    }

    // MARK: Second-iPhone viewer (Beta)

    private func startViewerHost() {
        viewerHost.onCardAnswer = { [weak self] id, accept in
            guard let self else { return }
            let t = self.matchTime
            accept ? self.suggestions.accept(id, at: t) : self.suggestions.dismiss(id, at: t)
        }
        if viewerHostEnabled { viewerHost.start() }
        // 2 Hz summaries, only while a paired viewer is connected.
        viewerTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self else { return }
            if self.useGoPro && self.isGoProAnalysing && !self.goPro.hasFeed { self.suggestions.markNoFeed() }
            guard self.viewerHost.hasViewers else { return }
            self.viewerHost.broadcast(self.viewerSnapshot())
        }
    }

    /// Summary for the viewer, from measured data only.
    func viewerSnapshot() -> ViewerSnapshot {
        let sample = suggestions.latestSample
        let dims = pipeline.calibration?.dimensions
        var own: [Point2D] = [], opp: [Point2D] = []
        if let snap = pipeline.snapshot, let dims, let ours = ourTeamCluster {
            for p in snap.people where !p.isPredicted && p.label != .ball && p.label != .referee {
                guard let pos = p.pitch, dims.contains(pos), let team = p.team else { continue }
                let n = Point2D(x: pos.x / dims.length, y: pos.y / dims.width)
                if team == ours { own.append(n) } else { opp.append(n) }
            }
        }
        let recording = capture.status == .recording || isGoProAnalysing
        let half = suggestions.half
        let clock = recording ? (useGoPro ? "GoPro " : "REC ") + MatchClock.mmss(matchTime) + (half > 0 ? (half == 1 ? " · 1st half" : " · 2nd half") : "")
                              : "Not recording"
        return ViewerSnapshot(
            t: matchTime, matchTitle: currentMatch.map { "vs \($0.opponent)" } ?? "No match set up",
            clock: clock, isRecording: recording,
            suggestionStatus: suggestions.blocker ?? suggestions.status.message ?? "Suggestions on",
            plannedFormation: suggestions.plannedFormationName, observedFormation: sample?.observedName,
            lengthMetres: sample?.length, widthMetres: sample?.width, defenceMidfieldGapMetres: sample?.defenceMidfieldGap,
            trackedShare: sample?.trackedShare, own: own, opponents: opp, pitch: dims, openCard: suggestions.current)
    }

    // MARK: GoPro (Beta)

    /// Starts match analysis on the GoPro feed. The GoPro records video on its own card.
    func startGoProAnalysis(alsoRecordOnGoPro: Bool) async {
        guard var match = currentMatch, let db else { return }
        goPro.isAnalysing = true
        isGoProAnalysing = true
        if alsoRecordOnGoPro { goProBLE.shutter(true) }
        match.status = .live; match.updatedAt = Date(); currentMatch = match
        await save(match)
        if pipeline.status.isReady {
            await pipeline.beginSession(matchID: match.id, db: db, computeUnits: computeUnits.displayName + " · GoPro feed")
        }
    }

    func stopGoProAnalysis(stopGoProRecording: Bool) async {
        if stopGoProRecording { goProBLE.shutter(false) }
        goPro.isAnalysing = false
        isGoProAnalysing = false
        if let db { pipeline.endSession(db: db) }
        suggestions.endHalf()
        if var match = currentMatch {
            match.status = .completed; match.updatedAt = Date(); currentMatch = match
            await save(match)
        }
    }

    /// A still from whichever camera is in use, for calibration.
    func captureStill(completion: @escaping (UIImage?, Size2D?) -> Void) {
        if useGoPro { goPro.captureStill(completion: completion) } else { capture.captureStill(completion: completion) }
    }

    // MARK: Live suggestions (Beta)

    private func prepareSuggestions(for m: Match) async {
        guard let db else { return }
        let plan = try? await db.matchPlan(matchID: m.id)
        var intended: FormationTemplate?
        if let fid = plan?.formationID { intended = try? await db.formation(id: fid)?.template }
        var names: [UUID: String] = [:]
        for p in (try? await db.players(teamID: m.teamID)) ?? [] { names[p.id] = p.displayName }
        suggestions.prepare(match: m, db: db, intended: intended, lineup: plan?.lineup.filter { $0.role == .starter } ?? [],
                            names: names)
    }

    private func startSuggestionHalf(_ half: Int, at t: Double) {
        let dims = pipeline.calibration?.dimensions ?? PitchDimensions.default(for: currentMatch?.format ?? .elevenASide)
        suggestions.startHalf(half, at: t, attacksRight: half == 1 ? attacksRightFirstHalf : !attacksRightFirstHalf, dims: dims)
    }

    /// Only snapshots from recorded frames are used, so times match the match timeline.
    private func feedSuggestions(_ snap: TrackingSnapshot) {
        guard capture.status == .recording || (useGoPro && isGoProAnalysing) else { return }
        suggestions.ingest(snap, ourTeam: ourTeamCluster, calibration: pipeline.calibration,
                           cameraMoved: pipeline.needsRecalibration, pitchInView: pipeline.pitchInView)
    }

    func saveCalibration(_ c: PitchCalibration) async {
        pipeline.applyCalibration(c)
        guard let m = currentMatch, let db else { return }
        do { try await db.saveCalibration(c, matchID: m.id, fromT: matchTime) } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Builds the post-match report from stored tracking data only.
    func generateReport(for match: Match, attacksRightFirstHalf: Bool) async -> PostMatchReport? {
        guard let db else { return nil }
        do {
            let samples = try await db.pitchSamples(matchID: match.id)
            let events = try await db.matchEvents(matchID: match.id)
            let plan = try await db.matchPlan(matchID: match.id)
            var intended: FormationTemplate?
            if let fid = plan.formationID { intended = try await db.formation(id: fid)?.template }
            let team = teams.first { $0.id == match.teamID }
            var names: [UUID: String] = [:]
            if let team { for p in try await db.players(teamID: team.id) { names[p.id] = p.displayName } }
            let dims = PitchDimensions.default(for: match.format)
            let secondHalf = events.first { $0.kind == "secondHalfKickOff" }?.tVideo
            let cards = try await db.suggestions(matchID: match.id)
            let report = PostMatchReportBuilder.build(.init(
                samples: samples, dimensions: pipeline.calibration?.dimensions ?? dims, format: match.format,
                attacksRightFirstHalf: attacksRightFirstHalf, secondHalfStart: secondHalf,
                intended: intended, playerNames: names, suggestions: cards))
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            try await db.saveReport(matchID: match.id, kind: "fullTime", content: enc.encode(report))
            return report
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func savedReport(for match: Match) async -> PostMatchReport? {
        guard let data = try? await db?.latestReport(matchID: match.id, kind: "fullTime") else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(PostMatchReport.self, from: data)
    }

    // MARK: Recordings

    private func persist(_ seg: MatchRecording) {
        Task { await perform { try await $0.save(seg) } }
    }

    func deleteRecording(_ rec: MatchRecording) async {
        try? FileManager.default.removeItem(at: AppPaths.recordingURL(relativePath: rec.relativePath))
        await perform { try await $0.deleteRecording(rec.id) }
    }

    // MARK: Models

    func reloadDetector() async {
        guard let info = await pipeline.loadDetector(computeUnits: computeUnits) else { return }
        let record = ModelVersionRecord(name: "TactiQDetector", version: info.version, kind: .playerDetector,
                                        architecture: info.architecture, license: info.license,
                                        classes: info.classes, inputWidth: info.inputWidth,
                                        inputHeight: info.inputHeight, precision: nil)
        await perform { try await $0.register(record) }
    }

    func importModel(from url: URL) async {
        do {
            _ = try await ModelCatalog.importModel(from: url)
            await reloadDetector()
        } catch {
            errorMessage = "Model import failed: \(error.localizedDescription)"
        }
    }

    func removeImportedModel() async {
        do {
            try ModelCatalog.removeImportedModel()
            pipeline.unloadDetector()
            await reloadDetector() // falls back to a bundled model if one exists
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Privacy

    func exportData() async -> URL? {
        guard let db else { return nil }
        do {
            let data = try await db.exportAllJSON()
            try FileManager.default.createDirectory(at: AppPaths.exports, withIntermediateDirectories: true)
            let url = AppPaths.exports.appendingPathComponent("TactiQ-export-\(Int(Date().timeIntervalSince1970)).json")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Deletes every team, player, match, report and all recorded video.
    func deleteAllData() async {
        guard let db else { return }
        do {
            try await db.deleteAllData()
            try? FileManager.default.removeItem(at: AppPaths.recordings)
            try AppPaths.prepare()
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func perform(_ op: (AppDatabase) async throws -> Void) async {
        guard let db else { return }
        do {
            try await op(db)
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

