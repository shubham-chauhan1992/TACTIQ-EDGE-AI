import SwiftUI

enum Theme {
    static let background = Color(red: 0.05, green: 0.07, blue: 0.09)
    static let card = Color(red: 0.10, green: 0.13, blue: 0.16)
    static let pitch = Color(red: 0.11, green: 0.36, blue: 0.20)
    static let accent = Color(red: 0.20, green: 0.90, blue: 0.55)
    static let warning = Color(red: 1.0, green: 0.72, blue: 0.20)
    static let danger = Color(red: 1.0, green: 0.33, blue: 0.33)
    static let ball = Color(red: 1.0, green: 0.95, blue: 0.30)
    static let referee = Color(red: 0.75, green: 0.55, blue: 1.0)
}

struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

extension View {
    func card() -> some View { modifier(CardStyle()) }
}

/// A labelled availability banner. Used everywhere a capability is missing,
/// so the app never silently pretends a feature works.
struct UnavailableBanner: View {
    let title: String
    let message: String
    var systemImage = "exclamationmark.triangle.fill"

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage).foregroundStyle(Theme.warning).font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .card()
    }
}

struct StatTile: View {
    let value: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: 28, weight: .bold, design: .rounded))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .card()
    }
}
