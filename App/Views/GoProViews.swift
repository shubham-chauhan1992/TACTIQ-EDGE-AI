import SwiftUI
import TactiQCore

/// Record screen when the GoPro HERO13 is the camera (Beta).
struct GoProRecordView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var pipeline: AnalysisPipeline
    @EnvironmentObject var goPro: GoProFeed
    @EnvironmentObject var ble: GoProBLE
    @EnvironmentObject var suggestions: LiveSuggestionController
    @State private var clock = MatchClock()
    @State private var now = Date()
    @State private var showCalibration = false
    @State private var showPlan = false
    @State private var showMatchSetup = false
    @State private var showStopConfirm = false
    @State private var selectedTrack: TrackedPerson?
    @State private var recordOnGoPro = true
    private let ticker = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let img = goPro.preview {
                Image(decorative: img, scale: 1).resizable().scaledToFit().ignoresSafeArea()
                if let snap = pipeline.snapshot, pipeline.status.isReady {
                    TrackingOverlay(snapshot: snap) { selectedTrack = $0 }.ignoresSafeArea()
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                topBar
                if goPro.status != .live { GoProConnectPanel().frame(maxWidth: 520) }
                if pipeline.status.isReady && !pipeline.pitchInView && goPro.status == .live {
                    HStack(spacing: 12) {
                        Label("No pitch in view. Shape and suggestions are paused.", systemImage: "eye.slash")
                        Button("Use anyway") { pipeline.usePitchAnyway() }.buttonStyle(.borderedProminent)
                    }
                    .padding(10).background(Theme.warning.opacity(0.9), in: RoundedRectangle(cornerRadius: 10)).foregroundStyle(.black)
                }
                Spacer()
                if app.isGoProAnalysing {
                    if let card = suggestions.current {
                        SuggestionCardView(card: card, onAccept: { suggestions.accept(card.id, at: app.matchTime) },
                                           onDismiss: { suggestions.dismiss(card.id, at: app.matchTime) })
                    }
                    SuggestionStatusPill()
                }
                bottomBar
            }
            .padding()
        }
        .onReceive(ticker) { now = $0 }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .confirmationDialog("Stop match analysis?", isPresented: $showStopConfirm) {
            Button("Stop analysis" + (recordOnGoPro ? " and GoPro recording" : ""), role: .destructive) {
                Task { await app.stopGoProAnalysis(stopGoProRecording: recordOnGoPro) }
            }
        }
        .sheet(isPresented: $showMatchSetup) { MatchSetupView() }
        .fullScreenCover(isPresented: $showCalibration) { CalibrationView() }
        .sheet(isPresented: $showPlan) { if let m = app.currentMatch { MatchPlanView(match: m) } }
        .sheet(item: $selectedTrack) { TrackCorrectionView(person: $0) }
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Circle().fill(app.isGoProAnalysing ? Theme.danger : .gray).frame(width: 12, height: 12)
                    Text(app.isGoProAnalysing ? "GoPro " + MatchClock.mmss(app.matchTime) : "GoPro (Beta)").font(.headline.monospacedDigit())
                }
                Button { if !app.isGoProAnalysing { showMatchSetup = true } } label: {
                    Text(app.currentMatch.map { "vs \($0.opponent)" } ?? "Set up match ›").font(.subheadline.bold())
                }
                Text("Match " + clock.display(at: now.timeIntervalSince1970)).font(.title2.monospacedDigit().bold())
                feedLine
            }
            .padding(10).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            Spacer()
            PerformanceHUD(status: pipeline.status, stats: pipeline.stats, latest: pipeline.latest)
        }
    }

    @ViewBuilder private var feedLine: some View {
        switch goPro.status {
        case .live:
            Text(goPro.diagnostics).font(.caption2.monospaced()).foregroundStyle(.secondary)
            let size = goPro.frameSize.map { "\(Int($0.width))×\(Int($0.height)) · " } ?? ""
            Text(size + String(format: "Feed delay ≈ %.1f s (estimated)", goPro.estimatedDelay ?? 0)).font(.caption).foregroundStyle(.secondary)
        case .idle: Text("Feed off").font(.caption)
        case .starting: Text("Waiting for video…").font(.caption)
        case let .noFeed(m): Text("No feed: " + m).font(.caption).foregroundStyle(Theme.warning)
        case let .reconnecting(n): Text("No feed. Reconnecting (attempt \(n))…").font(.caption).foregroundStyle(Theme.warning)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            Button("iPhone camera") { app.useGoPro = false }.buttonStyle(.bordered).disabled(app.isGoProAnalysing)
            Button(clockTitle) { advanceClock() }.buttonStyle(.bordered).disabled(clock.period == .fullTime)
            Button { showCalibration = true } label: { Label(pipeline.calibration == nil ? "Calibrate" : "Recalibrate", systemImage: "scope") }
                .buttonStyle(.bordered).disabled(goPro.status != .live)
            Button { showPlan = true } label: { Label("Plan", systemImage: "rectangle.3.group") }
                .buttonStyle(.bordered).disabled(app.currentMatch == nil)
            if !app.isGoProAnalysing { Toggle("Record on GoPro", isOn: $recordOnGoPro).fixedSize() }
            Spacer()
            Button {
                if app.isGoProAnalysing { showStopConfirm = true }
                else if app.currentMatch == nil { showMatchSetup = true }
                else { Task { await app.startGoProAnalysis(alsoRecordOnGoPro: recordOnGoPro) } }
            } label: {
                Text(app.isGoProAnalysing ? "Stop analysis" : "Start analysis").bold().padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent).tint(app.isGoProAnalysing ? Theme.danger : Theme.accent)
            .disabled(!app.isGoProAnalysing && goPro.status != .live)
        }
        .padding(10).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }

    private var clockTitle: String {
        switch clock.period {
        case .notStarted: return "Kick-off"
        case .firstHalf: return "Half-time"
        case .halfTime: return "2nd half"
        case .secondHalf: return "Full-time"
        case .fullTime: return "Finished"
        }
    }

    private func advanceClock() {
        let t = Date().timeIntervalSince1970
        let display = clock.display(at: t)
        let event: String
        switch clock.period {
        case .notStarted: event = "kickOff"; try? clock.kickOff(at: t)
        case .halfTime: event = "secondHalfKickOff"; try? clock.kickOff(at: t)
        case .firstHalf: event = "halfTime"; try? clock.endPeriod(at: t)
        case .secondHalf: event = "fullTime"; try? clock.endPeriod(at: t)
        case .fullTime: return
        }
        Task { await app.logEvent(event, clock: display) }
    }
}

/// Step-by-step connection: Bluetooth, then the GoPro's Wi-Fi, then the video feed.
struct GoProConnectPanel: View {
    @EnvironmentObject var goPro: GoProFeed
    @EnvironmentObject var ble: GoProBLE

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect the GoPro (Beta)").font(.headline)
            Text("1. On the GoPro: set the lens to Linear, then turn on pairing (Preferences › Wireless Connections › Connect Device).")
                .font(.caption)
            switch ble.state {
            case .off, .failed, .unauthorised:
                if case let .failed(m) = ble.state { Text(m).font(.caption).foregroundStyle(Theme.warning) }
                if case .unauthorised = ble.state { Text("Allow Bluetooth for TactiQ in Settings.").font(.caption).foregroundStyle(Theme.warning) }
                Button("Find GoPro over Bluetooth") { ble.scan() }.buttonStyle(.borderedProminent)
            case .scanning:
                HStack { ProgressView(); Text("Looking for cameras…").font(.caption) }
                ForEach(ble.found, id: \.identifier) { p in
                    Button(p.name ?? "GoPro") { ble.connect(p) }.buttonStyle(.bordered)
                }
            case let .connecting(n): Text("Connecting to \(n)…").font(.caption)
            case let .connected(n): Text("Connected to \(n). Accept the pairing prompt if iOS shows one.").font(.caption)
            case let .apOn(ssid, password):
                Text("2. In iPhone Settings › Wi-Fi, join \u{201C}\(ssid)\u{201D}, then come back here.").font(.caption)
                HStack {
                    Text("Password: \(password)").font(.caption.monospaced())
                    Button("Copy") { UIPasteboard.general.string = password }.font(.caption)
                }
            }
            Text("3. The feed starts by itself once the iPhone is on the GoPro's Wi-Fi.").font(.caption)
            Text(goPro.diagnostics).font(.caption2.monospaced()).foregroundStyle(.secondary)
            HStack {
                Button("Retry feed") { goPro.stop(); goPro.start() }.buttonStyle(.bordered)
                if case let .noFeed(m) = goPro.status { Text(m).font(.caption).foregroundStyle(Theme.warning) }
            }
        }
        .padding(12).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
    }
}
