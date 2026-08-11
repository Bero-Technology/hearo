import SwiftUI

/// Draws a character and keeps it alive from the voice level alone.
///
/// Every motion here is computed, never authored — see Sidekick for why that is the whole premise.
/// The parameters were tuned in a browser prototype before being written here, because iterating on
/// spring constants through a compile-install-grant cycle is not iterating.
struct SidekickView: View {
    let kit: Sidekick
    /// Newest sample last — the same array the waveform draws.
    let levels: [CGFloat]
    /// Height of the character in points.
    var height: CGFloat = 44
    /// Width of the box. Nil means square, which is right for the pill; character art is portrait,
    /// so a desktop pet needs to say otherwise or the sides get cut.
    var width: CGFloat?
    /// Apply the manifest's crop.
    ///
    /// The crop exists to frame a bust for a 30pt HUD, where a full-length figure is a person two
    /// inches tall. A desktop pet is the opposite situation: it has room, and cutting the character
    /// off at the chest is exactly what makes it look like a sticker instead of someone standing
    /// on your desk.
    var cropped: Bool = true

    /// Smoothed voice level. The raw signal is far too jittery to drive a face: a mouth following
    /// it directly chatters, and chattering reads as broken rather than as speech.
    @State private var motion = SidekickMotion()
    @State private var lastTick = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let _ = advance(to: context.date)
            ZStack {
                ForEach(Array(drawable.enumerated()), id: \.offset) { _, layer in
                    image(for: layer)
                }
            }
            .frame(width: width ?? height * CGFloat(kit.manifest.scale),
                   height: height * CGFloat(kit.manifest.scale))
        }
    }

    // MARK: - Which layers draw

    /// Back to front, with the frames that are swapped rather than stacked already resolved.
    private var drawable: [Sidekick.Layer] {
        kit.manifest.layers
            .filter { keep($0) }
            .sorted { $0.z < $1.z }
    }

    private func keep(_ layer: Sidekick.Layer) -> Bool {
        switch layer.role {
        case .eyesOpen: return !motion.blinking
        case .eyesClosed: return motion.blinking
        case .mouth: return layer.file == currentMouth?.file
        default: return true
        }
    }

    /// The loudest mouth frame the voice has reached. Sorting here rather than assuming file order
    /// means an artist can list frames in any order.
    private var currentMouth: Sidekick.Layer? {
        let frames = kit.manifest.layers.filter { $0.role == .mouth }.sorted { $0.level < $1.level }
        return frames.last { Double(motion.voice) >= $0.level } ?? frames.first
    }

    @ViewBuilder
    private func image(for layer: Sidekick.Layer) -> some View {
        let url = kit.directory.appendingPathComponent(layer.file)
        if let nsImage = NSImage(contentsOf: url) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .modifier(CropTo(cropped ? kit.manifest.crop : nil))
                .offset(y: offsetY(for: layer))
                .rotationEffect(.degrees(rotation(for: layer)), anchor: .bottom)
                .scaleEffect(scale(for: layer), anchor: .bottom)
        }
    }

    // MARK: - Motion

    private var liveliness: CGFloat { CGFloat(kit.manifest.liveliness) }

    private func offsetY(for layer: Sidekick.Layer) -> CGFloat {
        // Breathing runs even in silence. Without it, "listening" is a photograph, and a
        // photograph does not read as something that is paying attention to you.
        let breathe = sin(Date().timeIntervalSinceReferenceDate * 1.6) * 1.2
        switch layer.motion {
        case .bob:
            return -(motion.voice * CGFloat(layer.amount) - CGFloat(breathe)) * liveliness
        case .none, .sway, .bounce:
            return CGFloat(breathe) * 0.4 * liveliness
        }
    }

    private func rotation(for layer: Sidekick.Layer) -> Double {
        guard layer.motion == .sway else { return 0 }
        return motion.hairAngle
    }

    private func scale(for layer: Sidekick.Layer) -> CGFloat {
        guard layer.motion == .bounce else { return 1 }
        return 1 + motion.voice * CGFloat(layer.amount) * 0.01 * liveliness
    }

    /// One physics step. Called from the timeline rather than from a timer so it stays in step with
    /// what is actually being drawn.
    private func advance(to now: Date) {
        // Spring constants come from the kit, so an artist can make hair that is heavy or springy
        // without anyone writing code for their character.
        if let spring = kit.manifest.layers.first(where: { $0.motion == .sway }) {
            motion.stiffness = spring.stiffness
            motion.damping = spring.damping
        }
        motion.liveliness = kit.manifest.liveliness
        motion.advance(dt: now.timeIntervalSince(lastTick), level: levels.last ?? 0)
        lastTick = now
    }
}


/// Frames a region of the art instead of the whole image.
///
/// Applied per layer rather than to the finished character so that layered kits stay aligned:
/// every layer is the same canvas, so cropping each one identically keeps hair on top of the head.
private struct CropTo: ViewModifier {
    let rect: [Double]?

    init(_ rect: [Double]?) { self.rect = rect }

    func body(content: Content) -> some View {
        guard let r = rect, r.count == 4, r[2] > 0, r[3] > 0 else { return AnyView(content) }
        let anchor = UnitPoint(x: r[0] + r[2] / 2, y: r[1] + r[3] / 2)
        // Scaled by the *larger* side. The frame is square and the zoom is uniform, so dividing by
        // the height alone silently makes the crop's width mean nothing: a character wider than it
        // is tall gets both sides sliced off, which on the official Shimeji mascot — who is almost
        // entirely head — cut the head in half and looked like a rendering bug rather than a
        // framing one. Fitting the longer side guarantees the whole box is inside the frame.
        return AnyView(
            content
                .scaleEffect(1 / max(r[2], r[3]), anchor: anchor)
                .clipped()
        )
    }
}
