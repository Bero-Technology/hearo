import SwiftUI

/// A silver mink spotted tabby Bengal, assembled from primitives, on the same physics as every
/// other character.
///
/// A *specific* breed rather than a generic cat, because generic is what made the first attempt
/// look like clip art. A Bengal has traits that are drawable at this size and unmistakable when you
/// get them right: a cool silver base rather than a warm one, charcoal **rosettes** — a dark ring
/// with a lighter middle, which is what separates a Bengal from any other spotted cat — warm sepia
/// points on the ears, mask and tail from the mink gene, and the aqua eyes that only mink Bengals
/// have. Get those four and it reads as that cat; miss them and it is an orange blob again.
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

    // Silver base: cool, near-white, deliberately *not* the app's warm palette. A silver Bengal
    // that shares its hue with the waveform stops being silver.
    private let silver = Color(red: 0.87, green: 0.88, blue: 0.90)
    private let silverShade = Color(red: 0.71, green: 0.73, blue: 0.77)
    /// The mink gene's warm sepia, on the points only — ears, mask, tail.
    private let mink = Color(red: 0.54, green: 0.45, blue: 0.41)
    private let minkDeep = Color(red: 0.42, green: 0.34, blue: 0.32)
    private let charcoal = Color(red: 0.21, green: 0.20, blue: 0.22)
    /// The tell. Mink Bengals have aqua eyes; no other Bengal colour does.
    private let aqua = Color(red: 0.35, green: 0.78, blue: 0.79)
    private let rose = Color(red: 0.86, green: 0.56, blue: 0.56)
    private let ink = Color(red: 0.13, green: 0.13, blue: 0.15)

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

        /// A rosette: a ring of charcoal with a lighter middle. A filled dot would be an Egyptian
        /// Mau or an ocicat — the open centre is the whole point of the marking.
        func rosette(_ ctx: inout GraphicsContext, x: Double, y: Double, r: Double, open: Bool = true) {
            let rect = CGRect(x: w * (x - r), y: h * (y - r), width: w * r * 2, height: h * r * 2)
            if open {
                ctx.stroke(Path(ellipseIn: rect), with: .color(charcoal.opacity(0.72)),
                           lineWidth: max(0.8, w * 0.016))
                ctx.fill(Path(ellipseIn: rect.insetBy(dx: w * r * 0.42, dy: h * r * 0.42)),
                         with: .color(mink.opacity(0.38)))
            } else {
                ctx.fill(Path(ellipseIn: rect), with: .color(charcoal))
            }
        }

        // MARK: Tail — thick, ringed, and on the spring
        // Drawn first so it sits behind the body. Swung harder than the hair spring: a tail is the
        // one part of a cat that is *expected* to overshoot, so it is where the physics shows.
        ctx.drawLayer { layer in
            layer.rotateAround(p(0.70, 0.95), degrees: motion.hairAngle * 1.8)
            var tail = Path()
            tail.move(to: p(0.63, 0.97))
            tail.addQuadCurve(to: p(0.97, 0.56), control: p(0.97, 0.95))
            tail.addQuadCurve(to: p(0.79, 0.60), control: p(0.87, 0.62))
            tail.addQuadCurve(to: p(0.63, 0.97), control: p(0.79, 0.80))
            layer.fill(tail, with: .color(silverShade))
            // Rings, darkening toward a sepia tip — mink points.
            for (i, t) in [0.62, 0.72, 0.82].enumerated() {
                layer.fill(
                    Path(ellipseIn: CGRect(x: w * (0.80 + Double(i) * 0.045), y: h * t,
                                           width: w * 0.075, height: h * 0.055)),
                    with: .color(mink.opacity(0.85))
                )
            }
            layer.fill(
                Path(ellipseIn: CGRect(x: w * 0.885, y: h * 0.555, width: w * 0.085, height: h * 0.075)),
                with: .color(minkDeep)
            )
        }

        // MARK: Body — silver, rosetted
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.23, y: h * 0.60, width: w * 0.54, height: h * 0.44)),
            with: .color(silver)
        )
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.37, y: h * 0.74, width: w * 0.26, height: h * 0.30)),
            with: .color(.white.opacity(0.75))
        )
        rosette(&ctx, x: 0.30, y: 0.71, r: 0.042)
        rosette(&ctx, x: 0.69, y: 0.73, r: 0.038)
        rosette(&ctx, x: 0.28, y: 0.83, r: 0.032)
        rosette(&ctx, x: 0.71, y: 0.85, r: 0.030)
        rosette(&ctx, x: 0.36, y: 0.65, r: 0.028)
        // Front paws.
        for paw in [0.30, 0.58] {
            ctx.fill(
                Path(ellipseIn: CGRect(x: w * paw, y: h * 0.90, width: w * 0.13, height: h * 0.09)),
                with: .color(.white.opacity(0.9))
            )
        }

        // MARK: Ears — small, rounded, set wide, sepia on the back
        // Rotated about their own base so they pivot the way an ear does instead of sliding across
        // the skull. Bengal ears are notably *small* for the head; making them tall reads as a fox.
        let perk = motion.voice * 8
        for (side, sign) in [(0.16, -1.0), (0.64, 1.0)] {
            ctx.drawLayer { layer in
                layer.rotateAround(p(side + 0.10, 0.38 + motion.headOffset / 44), degrees: perk * sign)
                let base = 0.40 + motion.headOffset / 44
                var ear = Path()
                ear.move(to: p(side, base))
                ear.addQuadCurve(to: p(side + 0.11, base - 0.24), control: p(side + 0.01, base - 0.19))
                ear.addQuadCurve(to: p(side + 0.20, base - 0.06), control: p(side + 0.19, base - 0.20))
                ear.closeSubpath()
                layer.fill(ear, with: .color(mink))
                var inner = Path()
                inner.move(to: p(side + 0.05, base - 0.03))
                inner.addQuadCurve(to: p(side + 0.11, base - 0.18), control: p(side + 0.06, base - 0.15))
                inner.addQuadCurve(to: p(side + 0.16, base - 0.06), control: p(side + 0.15, base - 0.16))
                inner.closeSubpath()
                layer.fill(inner, with: .color(rose.opacity(0.65)))
            }
        }

        // MARK: Head
        let head = CGRect(x: w * 0.15, y: h * 0.28 + headY, width: w * 0.70, height: h * 0.50)
        ctx.fill(Path(ellipseIn: head), with: .color(silver))
        // The mink mask: warmth pooled around the eyes and muzzle, fading out. This is what stops
        // the face reading as a flat grey oval.
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.24, y: h * 0.40 + headY, width: w * 0.52, height: h * 0.34)),
            with: .color(mink.opacity(0.22))
        )
        // Tabby "M" on the forehead — three strokes, the mark every tabby carries.
        for (x, lean) in [(0.38, -0.02), (0.50, 0.0), (0.62, 0.02)] {
            var mark = Path()
            mark.move(to: CGPoint(x: w * x, y: head.minY + h * 0.02))
            mark.addQuadCurve(
                to: CGPoint(x: w * (x + lean), y: head.minY + h * 0.12),
                control: CGPoint(x: w * (x + lean * 2.5), y: head.minY + h * 0.07)
            )
            ctx.stroke(mark, with: .color(charcoal.opacity(0.85)), lineWidth: max(1, w * 0.024))
        }
        // Mascara lines, not rosettes. A Bengal's cheeks carry horizontal stripes running back from
        // the eye; putting spots there was borrowing the body's marking for a place it never appears.
        for (x0, x1, y) in [(0.20, 0.30, 0.500), (0.19, 0.29, 0.545), (0.70, 0.80, 0.500), (0.71, 0.81, 0.545)] {
            var line = Path()
            line.move(to: p(x0, y + motion.headOffset / 44))
            line.addQuadCurve(to: p(x1, y - 0.015 + motion.headOffset / 44),
                              control: p((x0 + x1) / 2, y - 0.02 + motion.headOffset / 44))
            ctx.stroke(line, with: .color(minkDeep.opacity(0.55)), lineWidth: max(0.8, w * 0.018))
        }
        // Whisker pads: full and wide. A Bengal muzzle is broad — a narrow one reads as a Siamese.
        for pad in [0.32, 0.50] {
            ctx.fill(
                Path(ellipseIn: CGRect(x: w * pad, y: h * 0.585 + headY, width: w * 0.18, height: h * 0.13)),
                with: .color(.white.opacity(0.82))
            )
        }

        // MARK: Whiskers — white, because they sit on a dark mask
        // Two per side, not three, and stopping well short of the frame edge. Whiskers drawn out to
        // the full width read as a moustache pasted across the picture rather than as hair on a
        // face — and at this size they collided with the mascara lines above them.
        for (x0, x1) in [(0.33, 0.11), (0.67, 0.89)] {
            for (i, y) in [0.640, 0.685].enumerated() {
                var whisker = Path()
                whisker.move(to: p(x0, y + motion.headOffset / 44))
                whisker.addQuadCurve(
                    to: p(x1, y - 0.03 + Double(i) * 0.045 + motion.headOffset / 44),
                    control: p((x0 + x1) / 2, y - 0.012 + motion.headOffset / 44)
                )
                ctx.stroke(whisker, with: .color(.white.opacity(0.85)), lineWidth: max(0.6, w * 0.009))
            }
        }

        // MARK: Eyes — aqua, the mink tell
        // A blink is a squash, not a disappearance: the lid should feel like it closes.
        let open = motion.blinking ? 0.10 : 1.0
        for eye in [0.285, 0.572] {
            let full = h * 0.125
            let tall = full * open
            let rect = CGRect(x: w * eye, y: h * 0.462 + headY + (full - tall) / 2,
                              width: w * 0.145, height: tall)
            ctx.fill(Path(ellipseIn: rect), with: .color(aqua))
            if !motion.blinking {
                // Pupil and rim only when open — at 10% height they would just be a dark smear.
                ctx.fill(
                    Path(ellipseIn: rect.insetBy(dx: rect.width * 0.30, dy: rect.height * 0.12)),
                    with: .color(ink)
                )
                ctx.fill(
                    Path(ellipseIn: CGRect(x: rect.minX + rect.width * 0.26, y: rect.minY + rect.height * 0.16,
                                           width: rect.width * 0.24, height: rect.height * 0.24)),
                    with: .color(.white.opacity(0.95))
                )
            }
            ctx.stroke(Path(ellipseIn: rect), with: .color(minkDeep.opacity(0.9)),
                       lineWidth: max(0.8, w * 0.016))
        }

        // MARK: Nose and mouth — a Bengal nose is large and brick-coloured
        let nose = CGRect(x: w * 0.452, y: h * 0.612 + headY, width: w * 0.096, height: h * 0.055)
        ctx.fill(Path(roundedRect: nose, cornerRadius: w * 0.024), with: .color(rose.opacity(0.85)))
        ctx.stroke(Path(roundedRect: nose, cornerRadius: w * 0.024),
                   with: .color(minkDeep.opacity(0.55)), lineWidth: max(0.6, w * 0.010))

        // The whole of lip sync at this size: a shape that grows with the voice.
        let mouthH = h * (0.012 + motion.mouthOpen * 0.10)
        ctx.fill(
            Path(ellipseIn: CGRect(x: w * 0.458, y: h * 0.672 + headY, width: w * 0.084, height: mouthH)),
            with: .color(Color(red: 0.48, green: 0.22, blue: 0.24))
        )
    }
}
