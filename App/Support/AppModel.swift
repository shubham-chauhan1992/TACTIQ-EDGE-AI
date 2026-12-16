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

    @AppStorage("recordingQuality") var recordingQualityRaw = RecordingQuality.default.rawValue
    @AppStorage("cameraLens") var cameraLensRaw = CameraLens.wide.rawValue
    @AppStorage("recordAudio") var recordAudio = true
    @AppStorage("computeUnits") var computeUnitsRaw = Int(MLComputeUnits.cpuAndNeuralEngine.rawValue)

    let capture = CaptureController()
    let pipeline = AnalysisPipeline()
    private(set) var db: AppDatabase?

    var recordingQuality: RecordingQuality {
        get { RecordingQuality(rawValue: recordingQualityRaw) ?? .default }
        set { recordingQualityRaw = newValue.rawValue }
    }
    var cameraLens: CameraLens {
        get { CameraLens(rawValue: cameraLensRaw) ?? .wide }
        set { cameraLensRaw = newValue.rawValue }
    }
    var computeUnits: MLComputeUnits {
        MLComputeUnits(rawValue: computeUnitsRaw) ?? .cpuAndNeuralEngine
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
                      status: .planned, format: team.format, halfLengthMinutes: team.format == .sevenASide ? 25 : 45)
        await save(m)
        currentMatch = m
        ourTeamCluster = nil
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
        if var match = currentMatch {
            match.status = .completed
            match.updatedAt = Date()
            currentMatch = match
            await save(match)
        }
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
