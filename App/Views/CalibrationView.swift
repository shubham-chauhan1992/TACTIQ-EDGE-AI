import SwiftUI
import TactiQCore

/// Pitch calibration (Module G): the coach taps known pitch landmarks on a
/// still frame; a homography maps image pixels to pitch metres.
struct CalibrationView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var capture: CaptureController
    @Environment(\.dismiss) private var dismiss

    @State private var image: UIImage?
    @State private var imageSize: Size2D?
    @State private var taps: [PitchLandmark: Point2D] = [:]
    @State private var current: PitchLandmark = .farLeftCorner
    @State private var length = 105.0
    @State private var width = 68.0
    @State private var attacksRight = true
    @State private var result: Result<PitchCalibration, Error>?

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                still
                controls.frame(width: 300)
            }
            .navigationTitle("Calibrate pitch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use calibration") {
                        if case let .success(c)? = result {
                            app.attacksRightFirstHalf = attacksRight
                            Task { await app.saveCalibration(c); dismiss() }
                        }
                    }.disabled(!isSuccess)
                }
            }
            .onAppear {
                let d = PitchDimensions.default(for: app.currentMatch?.format ?? .elevenASide)
                length = d.length; width = d.width
                attacksRight = app.attacksRightFirstHalf
                capture.captureStill { image = $0; imageSize = $1 }
            }
        }
    }

    private var isSuccess: Bool { if case .success? = result { return true } else { return false } }

    private var still: some View {
        GeometryReader { geo in
            if let image, let size = imageSize {
                let fit = FitTransform(source: size, view: geo.size)
                ZStack {
                    Image(uiImage: image).resizable().scaledToFit().frame(width: geo.size.width, height: geo.size.height)
                    Canvas { ctx, _ in
                        for (l, p) in taps {
                            let c = fit.point(p)
                            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)),
                                       with: .color(l == current ? Theme.ball : Theme.accent), lineWidth: 2)
                            ctx.draw(Text(String(l.displayName.prefix(14))).font(.system(size: 9)).foregroundColor(.white),
                                     at: CGPoint(x: c.x, y: c.y - 14))
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { loc in
                        taps[current] = fit.toSource(loc)
                        advance()
                        recompute()
                    }
                }
            } else {
                ProgressView("Capturing frame…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(.black)
    }

    private var controls: some View {
        Form {
            Section("Tap this point") {
                Picker("Landmark", selection: $current) {
                    ForEach(PitchLandmark.allCases, id: \.self) { l in
                        Text((taps[l] != nil ? "✓ " : "") + l.displayName).tag(l)
                    }
                }
                Button("Skip (not visible)") { advance() }
                if taps[current] != nil { Button("Clear this point", role: .destructive) { taps[current] = nil; recompute() } }
            }
            Section("Pitch size (m)") {
                Stepper("Length \(Int(length))", value: $length, in: 30...120, step: 1).onChange(of: length) { _ in recompute() }
                Stepper("Width \(Int(width))", value: $width, in: 20...90, step: 1).onChange(of: width) { _ in recompute() }
            }
            Section("Direction") {
                Picker("Your team attacks (1st half)", selection: $attacksRight) {
                    Text("Left → right").tag(true)
                    Text("Right → left").tag(false)
                }
            }
            Section("Result") {
                switch result {
                case nil: Text("Tap at least 4 points, not all on one line. Corners plus halfway ends work best.")
                case let .success(c)?:
                    Label(String(format: "Calibrated with %d points · fit error %.2f m", c.points.count, c.meanErrorMetres),
                          systemImage: "checkmark.circle").foregroundStyle(Theme.accent)
                case let .failure(e)?:
                    Label(Self.describe(e), systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                }
                Button("Retake still") { capture.captureStill { image = $0; imageSize = $1 }; taps = [:]; result = nil }
            }
        }
    }

    private func advance() {
        let all = PitchLandmark.allCases
        if let i = all.firstIndex(of: current), let next = all[(i + 1)...].first(where: { taps[$0] == nil }) ?? all.first(where: { taps[$0] == nil }) {
            current = next
        }
    }

    private func recompute() {
        guard taps.count >= 4, let size = imageSize else { result = nil; return }
        let base = PitchDimensions.default(for: app.currentMatch?.format ?? .elevenASide)
        let dims = PitchDimensions(length: length, width: width, centreCircleRadius: base.centreCircleRadius,
                                   penaltyAreaDepth: base.penaltyAreaDepth, penaltyAreaWidth: base.penaltyAreaWidth)
        result = Result { try PitchCalibration.make(points: taps, imageSize: size, dimensions: dims) }
    }

    static func describe(_ e: Error) -> String {
        switch e as? PitchCalibration.CalibrationError {
        case .needAtLeastFourPoints?: return "Tap at least 4 points."
        case .degenerate?: return "These points are on one line or in an impossible order. Check each tap matches its landmark."
        case let .poorFit(m)?: return String(format: "Points disagree by %.1f m on average. One tap is probably on the wrong landmark.", m)
        case nil: return e.localizedDescription
        }
    }
}
