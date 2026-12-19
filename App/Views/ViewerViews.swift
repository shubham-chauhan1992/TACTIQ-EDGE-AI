import SwiftUI
import TactiQCore

/// Settings for the second-iPhone viewer, on either phone.
struct ViewerSettingsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var host: ViewerHostService
    @State private var showViewerMode = false
    @State private var now = Date()
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                Toggle("Share live view with a paired iPhone", isOn: $app.viewerHostEnabled)
                if app.viewerHostEnabled {
                    if let pin = host.pin, pin.isLive(at: now.timeIntervalSince1970) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Enter this PIN on the other iPhone").font(.subheadline)
                            Text(String(pin.code.prefix(3)) + " " + String(pin.code.suffix(3)))
                                .font(.system(size: 44, weight: .bold, design: .monospaced))
                            Text("Expires in \(pin.secondsLeft(at: now.timeIntervalSince1970)) s").font(.caption).foregroundStyle(.secondary)
                            Button("Cancel PIN") { host.cancelPIN() }
                        }
                    } else {
                        Button("Pair a viewer") { host.newPIN() }
                    }
                    LabeledContent("Connected now", value: host.connectedNames.isEmpty ? "None" : host.connectedNames.joined(separator: ", "))
                }
            } header: {
                Text("This iPhone records")
            } footer: {
                Text("The viewer gets the formation and shape summary and suggestion cards twice a second, and can Accept or Dismiss cards. No video is sent. Works nearby over Bluetooth and peer-to-peer Wi-Fi, with encryption; nothing goes to the internet.")
            }
            if !host.registry.viewers.isEmpty {
                Section("Paired viewers") {
                    ForEach(host.registry.viewers) { v in
                        VStack(alignment: .leading) {
                            Text(v.name)
                            Text("Paired " + v.pairedAt.formatted(date: .abbreviated, time: .shortened)
                                 + (v.lastSeen.map { " · last seen " + $0.formatted(date: .omitted, time: .shortened) } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .swipeActions { Button("Revoke", role: .destructive) { host.revoke(v.id) } }
                    }
                }
            }
            Section {
                Button("Use this iPhone as a viewer") { showViewerMode = true }
            } header: {
                Text("This iPhone watches")
            } footer: {
                Text("For an assistant or a coach away from the tripod. The recording iPhone stays in charge.")
            }
        }
        .navigationTitle("Second iPhone (Beta)")
        .onReceive(ticker) { now = $0 }
        .fullScreenCover(isPresented: $showViewerMode) { ViewerModeView() }
    }
}

/// Full-screen viewer mode on the second iPhone.
struct ViewerModeView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var client = ViewerClientService()
    @State private var pinText = ""

    var body: some View {
        NavigationStack {
            content
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.background)
                .navigationTitle("Viewer (Beta)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { client.stop(); dismiss() } }
                }
        }
        .onAppear { client.startBrowsing() }
        .onDisappear { client.stop() }
    }

    @ViewBuilder private var content: some View {
        switch client.state {
        case .idle, .browsing:
            VStack(alignment: .leading, spacing: 12) {
                Text("Looking for a recording iPhone nearby…").font(.headline)
                Text("On the recording iPhone: Settings › Second iPhone › Share live view.").font(.subheadline).foregroundStyle(.secondary)
                ForEach(client.hosts) { h in
                    Button { client.connect(h) } label: { Label(h.name, systemImage: "iphone") }
                        .buttonStyle(.bordered)
                }
                ProgressView()
            }
        case let .connecting(name):
            ProgressView("Connecting to \(name)…")
        case let .needsPIN(name):
            VStack(alignment: .leading, spacing: 12) {
                Text("Pair with \(name)").font(.headline)
                Text("On the recording iPhone tap \u{201C}Pair a viewer\u{201D} and type the 6-digit PIN here.").font(.subheadline)
                TextField("PIN", text: $pinText).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .font(.system(size: 32, weight: .bold, design: .monospaced))
                    .onChange(of: pinText) { _, v in pinText = String(v.filter(\.isNumber).prefix(6)) }
                Button("Pair") { client.submitPIN(pinText) }.buttonStyle(.borderedProminent).disabled(pinText.count != 6)
            }
        case let .rejected(reason):
            VStack(alignment: .leading, spacing: 12) {
                UnavailableBanner(title: "Not connected", message: reason)
                Button("Try again") { pinText = ""; client.startBrowsing() }.buttonStyle(.borderedProminent)
            }
        case let .live(name):
            ScrollView { liveView(host: name) }
        }
    }

    @ViewBuilder private func liveView(host: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let s = client.snapshot {
                HStack {
                    VStack(alignment: .leading) {
                        Text(s.matchTitle).font(.headline)
                        Text(s.clock).font(.subheadline.monospacedDigit())
                    }
                    Spacer()
                    if let last = client.lastUpdate, Date().timeIntervalSince(last) > 5 {
                        Text("No update for \(Int(Date().timeIntervalSince(last))) s").font(.caption).foregroundStyle(Theme.warning)
                    }
                }
                Label(s.suggestionStatus, systemImage: "lightbulb").font(.caption)
                if let card = s.openCard {
                    SuggestionCardView(card: card,
                                       onAccept: { client.answer(card.id, accept: true) },
                                       onDismiss: { client.answer(card.id, accept: false) })
                }
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Planned formation", value: s.plannedFormation ?? "Not set")
                    LabeledContent("Lines right now", value: s.observedFormation ?? "Not enough data")
                    metric("Back to front", s.lengthMetres)
                    metric("Width", s.widthMetres)
                    metric("Defence to midfield", s.defenceMidfieldGapMetres)
                    if let t = s.trackedShare { LabeledContent("Your players tracked", value: "\(Int(t * 100))%") }
                }.card()
                if let pitch = s.pitch { ViewerPitch(own: s.own, opponents: s.opponents, pitch: pitch) }
                Text("Connected to \(host). Summaries only, no video.").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView("Waiting for the first update from \(host)…")
            }
        }
    }

    private func metric(_ label: String, _ v: Double?) -> some View {
        LabeledContent(label, value: v.map { String(format: "%.0f m", $0) } ?? "–")
    }
}

/// Dots on a pitch outline; positions are normalised 0...1.
struct ViewerPitch: View {
    let own: [Point2D]
    let opponents: [Point2D]
    let pitch: PitchDimensions

    var body: some View {
        Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
            ctx.fill(Path(roundedRect: r, cornerRadius: 6), with: .color(Theme.pitch))
            ctx.stroke(Path(r), with: .color(.white.opacity(0.6)), lineWidth: 1)
            var mid = Path(); mid.move(to: CGPoint(x: r.midX, y: r.minY)); mid.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            ctx.stroke(mid, with: .color(.white.opacity(0.6)), lineWidth: 1)
            func dot(_ p: Point2D, _ c: Color) {
                let x = r.minX + p.x * r.width, y = r.minY + p.y * r.height
                ctx.fill(Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)), with: .color(c))
            }
            own.forEach { dot($0, Theme.accent) }
            opponents.forEach { dot($0, Theme.danger) }
        }
        .aspectRatio(pitch.length / pitch.width, contentMode: .fit)
    }
}
