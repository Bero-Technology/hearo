import SwiftUI

/// A cat, assembled from primitives, on the same physics as every other character.
///
/// It exists because the honest answer to "I want an anime character" is that a good one is art,
/// not code — and waiting for art means the mode has nothing to show. A cat made of circles is a
/// thing a few dozen lines can do *well*, which a drawn person is not: nobody expects a cat to have
/// a particular face, so the shapes are allowed to be shapes.
///
/// It shares `SidekickMotion` with the installed kits deliberately. The whole premise of the format
/// is that motion is computed rather than authored, so the built-in character has to be driven by
/// exactly the same numbers a downloaded one is — otherwise the built-in is a demo of something the
/// format cannot actually do.
struct DrawnCat: View {
    /// Newest sample last — the same array the waveform draws.
    let levels: [CGFloat]
    var height: CGFloat = 44

    @State private var motion = SidekickMotion()
    @State private var lastTick = Date()

    // Warm end of the app's palette, so the cat belongs to the same object as the waveform.
    private let fur = Color(red: 0.90, green: 0.55, blue: 0.28)
    private let furDark = Color(red: 0.80, green: 0.43, blue: 0.20)
    private let belly = Color(red: 0.98, green: 0.92, blue: 0.84)
    private let pink = Color(red: 0.95, green: 0.62, blue: 0.62)
    private let ink = Color(red: 0.16, green: 0.15, blue: 0.14)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let _ = tick(context.date)
            Canvas { ctx, size in draw(&ctx, size) }
                .frame(width: height, height: height)
        }
    }

    private func tick(_ now: Date) {
        motion.advance(dt: now.timeIntervalSince(lastTick), level: levels.last ?? 0)
        lastTick = now
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        let headY = motion.headOffset * (h / 44)
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: w * x, y: h * y) }

        // MARK: Tail — drawn first, so it sits behind the body
        // On the same spring the hair uses, and swung harder: a tail is the one part of a cat that
        // is *expected* to overshoot, so it is where the physics is most legible.
        ctx.drawLayer { layer in
            layer.rotateAround(p(0.72, 0.94), degrees: motion.hairAngle * 1.8)
            var tail = Path()
            tail.move(to: p(0.66, 0.96))
            tail.addQuadCurve(to: p(0.96, 0.60), control: p(0.94, 0.94))
            tail.addQuadCurve(to: p(0.80, 0.62), control: p(0.86, 0.66))
            tail.addQuadCurve(to: p(0.66, 0.96), control: p(0.80, 0.82))
            layer.fill(tail, with: .color(furDark))
        }

        // MARK: Body
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.22, y: h * 0.62, width: w * 0.56, height: h * 0.42)),
            with: .color(fur)
        )
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.36, y: h * 0.74, width: w * 0.28, height: h * 0.28)),
            with: .color(belly)
        )
        // Front paws. Two small circles are enough to stop the body reading as a sack.
        for paw in [0.31, 0.57] {
            ctx.fill(
                Path(ellipseIn: CGRect(x: w * paw, y: h * 0.90, width: w * 0.12, height: h * 0.09)),
                with: .color(belly)
            )
        }

        // MARK: Ears — they perk up when you talk
        // Rotated about their own base rather than the head's centre, so they pivot the way an ear
        // does instead of sliding across the skull.
        let perk = motion.voice * 9
        for (side, sign) in [(0.20, -1.0), (0.62, 1.0)] {
            ctx.drawLayer { layer in
                layer.rotateAround(p(side + 0.09, 0.36 + motion.headOffset / 44), degrees: perk * sign)
                var ear = Path()
                ear.move(to: p(side, 0.40 + motion.headOffset / 44))
                ear.addLine(to: p(side + 0.06, 0.08 + motion.headOffset / 44))
                ear.addLine(to: p(side + 0.20, 0.30 + motion.headOffset / 44))
                ear.closeSubpath()
                layer.fill(ear, with: .color(fur))

                var inner = Path()
                inner.move(to: p(side + 0.05, 0.35 + motion.headOffset / 44))
                inner.addLine(to: p(side + 0.08, 0.16 + motion.headOffset / 44))
                inner.addLine(to: p(side + 0.15, 0.30 + motion.headOffset / 44))
                inner.closeSubpath()
                layer.fill(inner, with: .color(pink.opacity(0.8)))
            }
        }

        // MARK: Head
        let head = CGRect(x: w * 0.16, y: h * 0.26 + headY, width: w * 0.68, height: h * 0.52)
        ctx.fill(Path(ellipseIn: head), with: .color(fur))
        // Forehead stripes: the cheapest mark that turns a circle into a specific cat.
        for stripe in [0.40, 0.52] {
            var mark = Path()
            mark.move(to: CGPoint(x: w * stripe, y: head.minY + h * 0.03))
            mark.addQuadCurve(
                to: CGPoint(x: w * (stripe + 0.03), y: head.minY + h * 0.13),
                control: CGPoint(x: w * (stripe + 0.05), y: head.minY + h * 0.07)
            )
            ctx.stroke(mark, with: .color(furDark), lineWidth: max(1, w * 0.022))
        }
        // Muzzle.
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.33, y: h * 0.56 + headY, width: w * 0.34, height: h * 0.18)),
            with: .color(belly)
        )

        // MARK: Whiskers
        for (x0, x1) in [(0.34, 0.06), (0.66, 0.94)] {
            for (i, y) in [0.60, 0.645, 0.69].enumerated() {
                var whisker = Path()
                whisker.move(to: p(x0, y + motion.headOffset / 44))
                whisker.addQuadCurve(
                    to: p(x1, y - 0.03 + Double(i) * 0.03 + motion.headOffset / 44),
                    control: p((x0 + x1) / 2, y - 0.01 + motion.headOffset / 44)
                )
                ctx.stroke(whisker, with: .color(ink.opacity(0.45)), lineWidth: max(0.7, w * 0.012))
            }
        }

        // MARK: Eyes — a blink is a squash, not a disappearance
        let open = motion.blinking ? 0.10 : 1.0
        for eye in [0.29, 0.57] {
            let full = h * 0.13
            let tall = full * open
            let rect = CGRect(x: w * eye, y: h * 0.44 + headY + (full - tall) / 2,
                              width: w * 0.14, height: tall)
            ctx.fill(Path(ellipseIn: rect), with: .color(ink))
            if !motion.blinking {
                ctx.fill(
                    Path(ellipseIn: CGRect(x: rect.minX + rect.width * 0.24, y: rect.minY + rect.height * 0.16,
                                           width: rect.width * 0.32, height: rect.height * 0.30)),
                    with: .color(.white.opacity(0.92))
                )
            }
        }

        // MARK: Nose and mouth
        var nose = Path()
        nose.move(to: p(0.455, 0.585 + motion.headOffset / 44))
        nose.addLine(to: p(0.545, 0.585 + motion.headOffset / 44))
        nose.addLine(to: p(0.50, 0.625 + motion.headOffset / 44))
        nose.closeSubpath()
        ctx.fill(nose, with: .color(pink))

        // The whole of lip sync at this size: the mouth is a shape that grows with the voice.
        let mouthH = h * (0.012 + motion.mouthOpen * 0.10)
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.445, y: h * 0.635 + headY, width: w * 0.11, height: mouthH)),
            with: .color(Color(red: 0.52, green: 0.20, blue: 0.20))
        )
    }
}
