import SwiftUI
import TactiQCore

/// Draws a football pitch (top-down) in a given rect, with helpers to map
/// pitch metres to view points.
struct PitchGeometry {
    let dims: PitchDimensions
    let rect: CGRect

    init(dims: PitchDimensions, in size: CGSize, inset: CGFloat = 8) {
        self.dims = dims
        let avail = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let s = min(avail.width / dims.length, avail.height / dims.width)
        let w = dims.length * s, h = dims.width * s
        rect = CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h)
    }

    func point(_ p: Point2D) -> CGPoint {
        CGPoint(x: rect.minX + p.x / dims.length * rect.width, y: rect.minY + p.y / dims.width * rect.height)
    }

    func pitch(_ v: CGPoint) -> Point2D {
        Point2D(x: (v.x - rect.minX) / rect.width * dims.length, y: (v.y - rect.minY) / rect.height * dims.width)
    }

    func draw(in ctx: inout GraphicsContext) {
        ctx.fill(Path(rect), with: .color(Theme.pitch))
        let line = GraphicsContext.Shading.color(.white.opacity(0.7))
        ctx.stroke(Path(rect), with: line, lineWidth: 1.5)
        var mid = Path(); mid.move(to: point(Point2D(x: dims.length / 2, y: 0))); mid.addLine(to: point(Point2D(x: dims.length / 2, y: dims.width)))
        ctx.stroke(mid, with: line, lineWidth: 1.5)
        let c = point(Point2D(x: dims.length / 2, y: dims.width / 2))
        let r = dims.centreCircleRadius / dims.length * rect.width
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: line, lineWidth: 1.5)
        for left in [true, false] {
            let x0 = left ? 0 : dims.length - dims.penaltyAreaDepth
            let y0 = (dims.width - dims.penaltyAreaWidth) / 2
            let a = point(Point2D(x: x0, y: y0)), b = point(Point2D(x: x0 + dims.penaltyAreaDepth, y: y0 + dims.penaltyAreaWidth))
            ctx.stroke(Path(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)), with: line, lineWidth: 1.5)
        }
    }
}

/// Live top-down view of tracked players on the calibrated pitch.
struct TacticalPitchView: View {
    let snapshot: TrackingSnapshot
    let dims: PitchDimensions

    var body: some View {
        Canvas { ctx, size in
            let g = PitchGeometry(dims: dims, in: size, inset: 4)
            g.draw(in: &ctx)
            for p in snapshot.people {
                guard let pos = p.pitch else { continue }
                let c = g.point(pos)
                let r: CGFloat = 5
                let color = p.team?.color ?? .white
                let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                if p.isPredicted { ctx.stroke(dot, with: .color(color), lineWidth: 1.5) } else { ctx.fill(dot, with: .color(color)) }
            }
            if let b = snapshot.ball.pitch {
                let c = g.point(b)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(Theme.ball))
            }
        }
        .frame(width: 260, height: 170)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct HeatmapView: View {
    let heatmap: Heatmap
    var tint: Color = Theme.danger

    var body: some View {
        Canvas { ctx, size in
            let g = PitchGeometry(dims: heatmap.dimensions, in: size, inset: 4)
            g.draw(in: &ctx)
            let cw = g.rect.width / CGFloat(heatmap.columns), ch = g.rect.height / CGFloat(heatmap.rows)
            for r in 0..<heatmap.rows {
                for c in 0..<heatmap.columns {
                    let v = heatmap.intensity(column: c, row: r)
                    guard v > 0 else { continue }
                    let cell = CGRect(x: g.rect.minX + CGFloat(c) * cw, y: g.rect.minY + CGFloat(r) * ch, width: cw, height: ch)
                    ctx.fill(Path(cell), with: .color(tint.opacity(0.15 + 0.7 * v)))
                }
            }
        }
        .aspectRatio(heatmap.dimensions.length / heatmap.dimensions.width, contentMode: .fit)
    }
}
