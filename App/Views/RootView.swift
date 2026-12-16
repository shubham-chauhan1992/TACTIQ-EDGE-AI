import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        Group {
            switch app.launchState {
            case .starting:
                ProgressView("Opening TactiQ…")
            case let .failed(msg):
                UnavailableBanner(title: "TactiQ could not start", message: msg).padding()
            case .ready:
                TabView {
                    DashboardView().tabItem { Label("Dashboard", systemImage: "square.grid.2x2") }
                    TeamsView().tabItem { Label("Teams", systemImage: "person.3") }
                    RecordView().tabItem { Label("Record", systemImage: "video.circle") }
                    RecordingsView().tabItem { Label("Matches", systemImage: "film.stack") }
                    SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }
                }
                .tint(Theme.accent)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .alert("Something went wrong", isPresented: Binding(
            get: { app.errorMessage != nil }, set: { if !$0 { app.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.errorMessage ?? "")
        }
    }
}
