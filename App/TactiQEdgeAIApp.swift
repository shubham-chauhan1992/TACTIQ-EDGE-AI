import SwiftUI

@main
struct TactiQEdgeAIApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.pipeline)
                .environmentObject(app.capture)
                .environmentObject(app.suggestions)
                .environmentObject(app.viewerHost)
                .environmentObject(app.goPro)
                .environmentObject(app.goProBLE)
                .preferredColorScheme(.dark)
                .task { await app.start() }
        }
    }
}
