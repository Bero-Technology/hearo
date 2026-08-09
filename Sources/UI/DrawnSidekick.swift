import SwiftUI

/// The character that ships in the app, drawn entirely in code.
///
extension GraphicsContext {
    /// Rotate about a point. `rotate(by:)` only turns about the origin, and hair has to pivot at
    /// the neck or it swings like a pendulum hung from the top of the frame.
    mutating func rotateAround(_ point: CGPoint, degrees: Double) {
        translateBy(x: point.x, y: point.y)
        rotate(by: .degrees(degrees))
        translateBy(x: -point.x, y: -point.y)
    }
}

/// Being code rather than art is not a placeholder decision, it is the right one for a *built-in*:
///
///   * No image files, so the bundle stays the size the README claims.
///   * No provenance to defend — nothing generated, licensed, bought or borrowed.
///   * It can be the app's own face rather than a picture that happens to be lying around.
///
/// Anime characters are supposed to arrive through the workshop, where the person installing one
/// chooses what they install. That separation is what keeps the repository clean and the feature
/// unlimited at the same time.
struct DrawnSidekick: View {
    let levels: [CGFloat]
    var height: CGFloat = 44

    @State private var motion = SidekickMotion()
    @State private var lastTick = Date()

    // Warm end of the app's palette, so the character belongs to the same object as the waveform.
    private let hairBack = Color(red: 0.79, green: 0.38, blue: 0.25)
    private let hairFront = Color(red: 0.88, green: 0.48, blue: 0.31)
    private let highlight = Color(red: 0.94, green: 0.62, blue: 0.15)
    private let skin = Color(red: 0.96, green: 0.86, blue: 0.78)
    private let ink = Color(red: 0.17, green: 0.17, blue: 0.16)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let _ = tick(context.date)
            Canvas { ctx, size in draw(&ctx, size) }
                .frame(width: height * 0.95, height: height)
        }
    }

    private func tick(_ now: Date) {
        motion.advance(dt: now.timeIntervalSince(lastTick), level: levels.last ?? 0)
        lastTick = now
    }

    /// One Canvas rather than stacked views: a dozen shapes redrawing at 60fps is cheaper as
    /// immediate-mode drawing, and the pill is already a transparent floating panel.
    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        let headY = motion.headOffset * (h / 44)
        // Everything is expressed as a fraction of the frame so the character survives any height.
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: w * x, y: h * y + headY) }

        // Back hair, swaying on the spring — drawn first so it sits behind everything.
        ctx.drawLayer { layer in
            layer.rotateAround(p(0.5, 0.95), degrees: motion.hairAngle)
            layer.fill(
                Path(ellipseIn: CGRect(x: w * 0.10, y: h * 0.06 + headY, width: w * 0.80, height: h * 0.74)),
                with: .color(hairBack)
            )
            // Side tufts, the part that most reads as motion.
            for side in [0.06, 0.72] {
                layer.fill(
                    Path(roundedRect: CGRect(x: w * side, y: h * 0.34 + headY, width: w * 0.22, height: h * 0.56),
                         cornerRadius: w * 0.11),
                    with: .color(hairBack)
                )
            }
        }

        // Shoulders.
        var body = Path()
        body.move(to: p(0.18, 1.02))
        body.addQuadCurve(to: p(0.82, 1.02), control: p(0.5, 0.70))
        body.closeSubpath()
        ctx.fill(body, with: .color(ink.opacity(0.92)))

        // Head.
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.16, y: h * 0.14 + headY, width: w * 0.68, height: h * 0.66)),
            with: .color(skin)
        )
        for cheek in [0.26, 0.60] {
            ctx.fill(
                Path(ellipseIn: CGRect(x: w * cheek, y: h * 0.56 + headY, width: w * 0.14, height: h * 0.07)),
                with: .color(hairFront.opacity(0.35))
            )
        }

        // Eyes. A blink is a squash, not a disappearance — the lid should feel like it closes.
        let open = motion.blinking ? 0.12 : 1.0
        for eye in [0.30, 0.56] {
            let full = h * 0.15
            let tall = full * open
            let rect = CGRect(x: w * eye, y: h * 0.42 + headY + (full - tall) / 2, width: w * 0.14, height: tall)
            ctx.fill(Path(ellipseIn: rect), with: .color(ink))
            if !motion.blinking {
                ctx.fill(
                    Path(ellipseIn: CGRect(x: rect.minX + rect.width * 0.22, y: rect.minY + rect.height * 0.14,
                                           width: rect.width * 0.34, height: rect.height * 0.3)),
                    with: .color(.white.opacity(0.9))
                )
            }
        }

        // Mouth, opening with the voice. This is the whole of lip sync at this size.
        let mouthH = h * (0.02 + motion.mouthOpen * 0.13)
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.44, y: h * 0.64 + headY, width: w * 0.12, height: mouthH)),
            with: .color(Color(red: 0.56, green: 0.23, blue: 0.18))
        )

        // Front hair, on the same spring as the back so the whole head of hair moves as one.
        ctx.drawLayer { layer in
            layer.rotateAround(p(0.5, 0.95), degrees: motion.hairAngle)
            var fringe = Path()
            fringe.move(to: p(0.14, 0.40))
            fringe.addQuadCurve(to: p(0.86, 0.40), control: p(0.5, -0.06))
            fringe.addQuadCurve(to: p(0.14, 0.40), control: p(0.5, 0.24))
            layer.fill(fringe, with: .color(hairFront))
            var streak = Path()
            streak.move(to: p(0.46, 0.02))
            streak.addQuadCurve(to: p(0.34, 0.40), control: p(0.30, 0.16))
            streak.addQuadCurve(to: p(0.46, 0.02), control: p(0.44, 0.20))
            layer.fill(streak, with: .color(highlight))
        }
    }
}
