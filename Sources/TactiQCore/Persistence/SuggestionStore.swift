import Foundation

extension TactiQStore {
    // MARK: Live suggestion cards (recommendations table)

    public func saveSuggestion(_ c: LiveSuggestionCard, matchID: UUID) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        func json<T: Encodable>(_ v: T) -> String { (try? enc.encode(v)).flatMap { String(data: $0, encoding: .utf8) } ?? "null" }
        var evidence = c.evidence
        evidence["half"] = Double(c.half)
        try db.run("""
            INSERT INTO recommendations (id, match_id, rule_id, observation, evidence, timestamps, confidence, severity,
                players_involved, suggested_action, tradeoff, status, created_at, resolved_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET status = excluded.status, resolved_at = excluded.resolved_at
            """, [c.id, matchID, c.type.rawValue, json(SuggestionText(title: c.title, observation: c.observation, subject: c.subject)),
                  json(evidence), json([c.evidenceFrom, c.evidenceTo, c.t]), c.confidence.score, c.severity,
                  json(c.playersInvolved), c.suggestedAction, c.tradeoff, c.status.rawValue, Date(), c.resolvedAt])
    }

    public func updateSuggestionStatus(id: UUID, status: SuggestionStatus, resolvedAt: Double?) throws {
        try db.run("UPDATE recommendations SET status = ?, resolved_at = ? WHERE id = ?", [status.rawValue, resolvedAt, id])
    }

    public func suggestions(matchID: UUID) throws -> [LiveSuggestionCard] {
        let dec = JSONDecoder()
        return try db.query("SELECT * FROM recommendations WHERE match_id = ? ORDER BY created_at", [matchID]).compactMap { r in
            guard let id = r.uuid("id"), let type = r.string("rule_id").flatMap(SuggestionType.init(rawValue:)),
                  let text = r.string("observation").flatMap({ try? dec.decode(SuggestionText.self, from: Data($0.utf8)) }),
                  let times = r.string("timestamps").flatMap({ try? dec.decode([Double].self, from: Data($0.utf8)) }), times.count == 3,
                  let status = r.string("status").flatMap(SuggestionStatus.init(rawValue:))
            else { return nil }
            var evidence = r.string("evidence").flatMap { try? dec.decode([String: Double].self, from: Data($0.utf8)) } ?? [:]
            let half = Int(evidence.removeValue(forKey: "half") ?? 0)
            let players = r.string("players_involved").flatMap { try? dec.decode([UUID].self, from: Data($0.utf8)) } ?? []
            return LiveSuggestionCard(id: id, type: type, t: times[2], half: half, title: text.title, observation: text.observation,
                                      suggestedAction: r.string("suggested_action") ?? "", tradeoff: r.string("tradeoff") ?? "",
                                      confidence: SuggestionConfidence(score: r.double("confidence") ?? 0), subject: text.subject,
                                      playersInvolved: players, evidenceFrom: times[0], evidenceTo: times[1], evidence: evidence,
                                      status: status, resolvedAt: r.double("resolved_at"))
        }
    }
}

struct SuggestionText: Codable { var title: String; var observation: String; var subject: String }
