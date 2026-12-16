import Foundation
import TactiQCore

/// Serialises database work off the main thread.
actor AppDatabase {
    let store: TactiQStore

    init(path: URL) throws {
        store = try TactiQStore.open(at: path.path)
        try? FileManager.default.setAttributes([.protectionKey: AppPaths.protection], ofItemAtPath: path.path)
    }

    func teams() throws -> [Team] { try store.teams() }
    func save(_ t: Team) throws { try store.save(t) }
    func deleteTeam(_ id: UUID) throws { try store.deleteTeam(id) }
    func players(teamID: UUID) throws -> [Player] { try store.players(teamID: teamID) }
    func save(_ p: Player) throws { try store.save(p) }
    func deletePlayer(_ id: UUID) throws { try store.deletePlayer(id) }
    func playerCount() throws -> Int { try store.playerCount() }
    func add(_ r: AttributeRating) throws { try store.add(r) }
    func latestRatings(playerID: UUID) throws -> [String: AttributeRating] { try store.latestRatings(playerID: playerID) }
    func matches() throws -> [Match] { try store.matches() }
    func save(_ m: Match) throws { try store.save(m) }
    func recordings() throws -> [MatchRecording] { try store.recordings() }
    func save(_ r: MatchRecording) throws { try store.save(r) }
    func deleteRecording(_ id: UUID) throws { try store.deleteRecording(id) }
    func markStaleRecordingsInterrupted() throws -> Int { try store.markStaleRecordingsInterrupted() }
    func register(_ m: ModelVersionRecord) throws { try store.register(m) }
    func exportAllJSON() throws -> Data { try store.exportAllJSON() }
    func deleteAllData() throws { try store.deleteAllData() }
}
