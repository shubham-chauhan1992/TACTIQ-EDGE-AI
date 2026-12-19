import SwiftUI
import TactiQCore

/// Camera setup and match recording. Designed for a phone on a tripod in
/// landscape: large controls, minimal distractions.
struct RecordView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var capture: CaptureController
    @EnvironmentObject var pipeline: AnalysisPipeline
    @EnvironmentObject var suggestions: LiveSuggestionController
    @State private var permission: PermissionState = CameraPermissions.video
    @State private var showOverlay = true
    @State private var showStopConfirm = false
    @State private var showMatchSetup = false
    @State private var selectedTrack: TrackedPerson?
    @State private var showCalibration = false
    @State private var showPlan = false
    @State private var clock = MatchClock()
    @State private var now = Date()
    private let ticker = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        if app.useGoPro { GoProRecordView() } else { phoneCamera }
    }

    private var phoneCamera: some View {
        Group {
            switch permission {
            case .authorized: cameraScreen
            case .notDetermined:
                VStack(spacing: 16) {
                    Text("TactiQ needs the camera to record matches. Video never leaves this iPhone.")
                        .multilineTextAlignment(.center)
                    Button("Allow camera") {
                        Task { permission = await CameraPermissions.request().video; startCamera() }
                    }.buttonStyle(.borderedProminent)
                }.padding()
            case .denied, .restricted:
                VStack(spacing: 16) {
                    UnavailableBanner(title: "Camera access is off",
                                      message: "Turn on Camera for TactiQ in Settings to record matches.")
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }.padding()
            }
        }
        .onAppear { if permission == .authorized { startCamera() } }
        .onDisappear { if capture.status != .recording { capture.stopSession() } }
        .onReceive(ticker) { now = $0 }
    }

    private func startCamera() {
        UIApplication.shared.isIdleTimerDisabled = true
        capture.configure(lens: app.cameraLens, quality: app.recordingQuality, includeAudio: app.recordAudio)
    }

    private var isRecording: Bool { capture.status == .recording }

    private var cameraScreen: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreviewView(controller: capture).ignoresSafeArea()
            if showOverlay, let snap = pipeline.snapshot, pipeline.status.isReady {
                TrackingOverlay(snapshot: snap) { selectedTrack = $0 }.ignoresSafeArea()
            }
            VStack {
                topBar
                if pipeline.status.isReady, let snap = pipeline.snapshot {
                    HStack(alignment: .top) {
                        TeamSetupBanner(state: snap.teamModel, ourTeam: app.ourTeamCluster) { app.ourTeamCluster = $0 }
                        Spacer()
                        if let cal = pipeline.calibration {
                            TacticalPitchView(snapshot: snap, dims: cal.dimensions)
                        }
                    }
                }
                if pipeline.status.isReady && !pipeline.pitchInView {
                    HStack(spacing: 12) {
                        Label("No pitch in view. Boxes are for reference only; shape and suggestions are paused. Recording continues.",
                              systemImage: "eye.slash")
                        Button("Use anyway") { pipeline.usePitchAnyway() }.buttonStyle(.borderedProminent)
                    }
                    .padding(10).background(Theme.warning.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.black)
                }
                if pipeline.needsRecalibration {
                    Button { showCalibration = true } label: {
                        Label("The camera seems to have moved. Recalibrate the pitch.", systemImage: "scope")
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.warning)
                }
                Spacer()
                if isRecording {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let card = suggestions.current {
                                SuggestionCardView(card: card,
                                                   onAccept: { suggestions.accept(card.id, at: app.matchTime) },
                                                   onDismiss: { suggestions.dismiss(card.id, at: app.matchTime) })
                            }
                            SuggestionStatusPill()
                        }
                        Spacer()
                    }
                }
                if !capture.isLandscape {
                    Label("Rotate the iPhone to landscape to record the whole pitch", systemImage: "rotate.right")
                        .padding().background(.black.opacity(0.7), in: Capsule())
                }
                if case let .interrupted(msg) = capture.status {
                    Text(msg + " Recording resumes automatically in a new segment.")
                        .padding().background(Theme.warning.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.black)
                }
                bottomBar
            }
            .padding()
        }
        .confirmationDialog("Stop recording?", isPresented: $showStopConfirm) {
            Button("Stop recording", role: .destructive) { Task { await app.stopRecording() } }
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
                    Circle().fill(isRecording ? Theme.danger : .gray).frame(width: 12, height: 12)
                    Text(isRecording ? "REC " + MatchClock.mmss(capture.recordingSeconds) : statusText)
                        .font(.headline.monospacedDigit())
                }
                Button {
                    if !isRecording { showMatchSetup = true }
                } label: {
                    Text(app.currentMatch.map { "vs \($0.opponent)" } ?? "Set up match ›")
                        .font(.subheadline.bold())
                }
                Text("Match " + clock.display(at: now.timeIntervalSince1970))
                    .font(.title2.monospacedDigit().bold())
                if let d = capture.activeDimensions {
                    Text("\(d.width)×\(d.height) @ \(Int(capture.activeFPS)) fps · \(app.cameraLens.displayName)"
                         + (capture.microphoneAvailable ? "" : " · no audio"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if capture.writerDroppedFrames > 0 {
                    Text("Encoder dropped \(capture.writerDroppedFrames) frames").font(.caption).foregroundStyle(Theme.warning)
                }
            }
            .padding(10).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            Spacer()
            PerformanceHUD(status: pipeline.status, stats: pipeline.stats, latest: pipeline.latest)
        }
    }

    private var statusText: String {
        switch capture.status {
        case .idle: return "Camera off"
        case .configuring: return "Starting camera…"
        case .running: return "Ready"
        case .recording: return "Recording"
        case .interrupted: return "Interrupted"
        case let .failed(m): return "Camera error: \(m)"
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            if !isRecording {
                Button("GoPro (Beta)") { app.useGoPro = true }.buttonStyle(.bordered)
            }
            Toggle(isOn: $showOverlay) { Text("Boxes") }
                .toggleStyle(.button).disabled(!pipeline.status.isReady)
            Button(clockButtonTitle) { advanceClock() }
                .buttonStyle(.bordered).disabled(clock.period == .fullTime)
            Button { showCalibration = true } label: {
                Label(pipeline.calibration == nil ? "Calibrate" : "Recalibrate", systemImage: "scope")
            }
            .buttonStyle(.bordered).disabled(capture.status != .running && !isRecording)
            Button { showPlan = true } label: { Label("Plan", systemImage: "rectangle.3.group") }
                .buttonStyle(.bordered).disabled(app.currentMatch == nil)
            Spacer()
            Button {
                if isRecording { showStopConfirm = true }
                else if app.currentMatch == nil { showMatchSetup = true }
                else { Task { await app.startRecording() } }
            } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 76, height: 76)
                    if isRecording {
                        RoundedRectangle(cornerRadius: 6).fill(Theme.danger).frame(width: 32, height: 32)
                    } else {
                        Circle().fill(Theme.danger).frame(width: 62, height: 62)
                    }
                }
            }
            .disabled(!(capture.status == .running || isRecording) || (!capture.isLandscape && !isRecording))
            .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
        }
        .padding(10).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }

    private var clockButtonTitle: String {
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

/// Live, measured performance. Shows the detector state honestly: when no
/// model is installed it says so instead of showing zeros that look like data.
struct PerformanceHUD: View {
    let status: DetectorStatus
    let stats: PipelineStats
    let latest: FrameDetections?

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            switch status {
            case .ready:
                Text(String(format: "Detector %.1f fps (cap %.1f)", stats.detectorFPS, stats.allowedFPS))
                Text(String(format: "Latency %.0f ms · p95 %.0f · model %.0f ms",
                            stats.meanLatencyMs, stats.p95LatencyMs, stats.meanInferenceMs))
                if let l = latest {
                    Text("\(l.players.count) people detected · ball " + (l.balls.isEmpty ? "not detected" : "detected"))
                }
                Text("Frames analysed \(stats.framesAnalysed) · skipped \(stats.framesDropped)")
                Text("Thermal: \(String(describing: stats.thermal))")
                    .foregroundStyle(stats.thermal >= .serious ? Theme.warning : .secondary)
            case .notInstalled:
                Text("Detection unavailable").bold()
                Text("No trained model installed")
            case .loading:
                Text("Loading detector…")
            case let .failed(m):
                Text("Detector error").bold()
                Text(m).lineLimit(2)
            }
        }
        .font(.caption.monospacedDigit())
        .padding(10).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: 320, alignment: .trailing)
    }
}

/// Draws detector boxes over the aspect-fit preview. Labels show class and
/// confidence; nothing here implies identity or team (later milestones).
struct DetectionOverlay: View {
    let frame: FrameDetections

    var body: some View {
        Canvas { ctx, size in
            let src = frame.sourceSize
            guard src.width > 0, src.height > 0 else { return }
            let scale = min(size.width / src.width, size.height / src.height)
            let ox = (size.width - src.width * scale) / 2
            let oy = (size.height - src.height * scale) / 2
            for d in frame.detections {
                let r = CGRect(x: ox + d.box.x * scale, y: oy + d.box.y * scale,
                               width: d.box.width * scale, height: d.box.height * scale)
                let color = Self.color(d.label)
                ctx.stroke(d.label == .ball ? Path(ellipseIn: r) : Path(r),
                           with: .color(color), lineWidth: d.label == .ball ? 3 : 2)
                let text = Text("\(d.label.rawValue) \(Int(d.confidence * 100))%")
                    .font(.system(size: 10, weight: .semibold)).foregroundColor(color)
                ctx.draw(text, at: CGPoint(x: r.minX, y: r.minY - 7), anchor: .leading)
            }
        }
    }

    static func color(_ c: DetectionClass) -> Color {
        switch c {
        case .ball: return Theme.ball
        case .referee: return Theme.referee
        case .goalkeeper: return .orange
        case .player, .person: return Theme.accent
        }
    }
}
