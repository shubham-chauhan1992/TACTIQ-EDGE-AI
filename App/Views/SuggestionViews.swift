import SwiftUI
import TactiQCore

/// A live suggestion card on the Record screen. Large buttons for use on a touchline.
struct SuggestionCardView: View {
    let card: LiveSuggestionCard
    let onAccept: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("BETA").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Theme.warning.opacity(0.3), in: Capsule())
                Text(card.type.rawValue).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                ConfidenceBadge(confidence: card.confidence)
            }
            Text(card.title).font(.headline)
            Text(card.observation).font(.subheadline)
            Text("Suggestion: " + card.suggestedAction).font(.subheadline.bold()).foregroundStyle(Theme.accent)
            Text("Trade-off: " + card.tradeoff).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(action: onDismiss) { Text("Dismiss").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large)
                Button(action: onAccept) { Text("Accept").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding(12)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.6)))
        .accessibilityElement(children: .contain)
    }
}

struct ConfidenceBadge: View {
    let confidence: SuggestionConfidence
    var body: some View {
        Text(confidence.rawValue.capitalized + " confidence")
            .font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.3), in: Capsule())
    }
    private var color: Color {
        switch confidence { case .high: return Theme.accent; case .medium: return Theme.warning; case .low: return .gray }
    }
}

/// One line saying whether suggestions are running, and if not, why.
struct SuggestionStatusPill: View {
    @EnvironmentObject var suggestions: LiveSuggestionController
    var body: some View {
        if let text = suggestions.blocker ?? suggestions.status.message {
            Label(text, systemImage: "lightbulb")
                .font(.caption).padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.6), in: Capsule())
        } else {
            Label("Suggestions on", systemImage: "lightbulb.fill")
                .font(.caption).foregroundStyle(Theme.accent).padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.6), in: Capsule())
        }
    }
}

struct LiveSuggestionSettingsView: View {
    @EnvironmentObject var suggestions: LiveSuggestionController

    var body: some View {
        Form {
            Section {
                Toggle("Vibrate on a new card", isOn: $suggestions.settings.vibrate)
            } footer: {
                Text("Cards come only from tracked positions held for several minutes. At most one card every 3 minutes, none in the first 5 minutes of each half, and a dismissed card stays quiet for 10 minutes. Suggestions pause when fewer than 70% of players are tracked or the camera has moved.")
            }
            ForEach(SuggestionType.allCases) { type in
                Section {
                    Toggle(type.displayName, isOn: Binding(
                        get: { suggestions.settings.isEnabled(type) },
                        set: { suggestions.settings.enabled[type] = $0 }))
                    Picker("Sensitivity", selection: Binding(
                        get: { suggestions.settings.sensitivity(type) },
                        set: { suggestions.settings.sensitivity[type] = $0 })) {
                        Text("Low").tag(SuggestionSensitivity.low)
                        Text("Normal").tag(SuggestionSensitivity.normal)
                        Text("High").tag(SuggestionSensitivity.high)
                    }
                    .pickerStyle(.segmented)
                    .disabled(!suggestions.settings.isEnabled(type))
                } header: {
                    Text(type.rawValue)
                } footer: {
                    Text(Self.explanation(type))
                }
            }
        }
        .navigationTitle("Live suggestions (Beta)")
    }

    static func explanation(_ t: SuggestionType) -> String {
        switch t {
        case .formationNotAsPlanned: return "Your lines differ from the planned formation for 5 of the last 8 minutes. Needs a match plan."
        case .stretched: return "Back line to front line more than 45 m apart for 3 minutes (scaled to your pitch)."
        case .defenceMidfieldGap: return "More than 20 m between defence and midfield for 3 minutes (scaled). Not used for 5-a-side."
        case .narrow: return "Team width under 45% of the pitch width for 4 minutes."
        case .playerOutOfPosition: return "A player you linked is more than 12 m from their planned position, relative to the team, for 4 minutes."
        case .positionSwap: return "Two linked players would be more than 8 m nearer the plan if they swapped roles, for 5 minutes."
        case .outnumberedInThird: return "The opponent has 2 or more extra outfield players in one third for 3 minutes."
        }
    }
}

/// Report section listing the cards raised during the match and the coach's answers.
struct ReportSuggestionsSection: View {
    let cards: [LiveSuggestionCard]
    var body: some View {
        Section {
            if cards.isEmpty {
                Text("No live suggestions were raised in this match.").foregroundStyle(.secondary)
            }
            ForEach(cards) { c in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text((c.half == 2 ? "2nd half " : "1st half ") + MatchClock.mmss(c.t)).font(.caption.monospacedDigit())
                        Text(c.type.rawValue).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        Text(statusText(c.status)).font(.caption.bold())
                            .foregroundStyle(c.status == .confirmed ? Theme.accent : c.status == .dismissed ? .secondary : Theme.warning)
                    }
                    Text(c.title).font(.headline)
                    Text(c.observation).font(.footnote)
                    Text("Suggestion: " + c.suggestedAction).font(.footnote.bold())
                    ConfidenceBadge(confidence: c.confidence)
                }
            }
        } header: {
            Text("Live suggestions (Beta)")
        } footer: {
            Text("Times are recording time.")
        }
    }

    private func statusText(_ s: SuggestionStatus) -> String {
        switch s { case .open: return "Not answered"; case .confirmed: return "Accepted"; case .dismissed: return "Dismissed" }
    }
}
