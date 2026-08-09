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

    /// Smoothed voice level. The raw signal is far too jittery to drive a face: a mouth following
    /// it directly chatters, and chattering reads as broken rather than as speech.
    @State private var voice: CGFloat = 0
    @State private var hairAngle: Double = 0
    @State private var hairVelocity: Double = 0
    @State private var blinking = false
    @State private var nextBlink = Date().addingTimeInterval(3)
    @State private var lastTick = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let _ = advance(to: context.date)
            ZStack {
                ForEach(Array(drawable.enumerated()), id: \.offset) { _, layer in
                    image(for: layer)
                }
            }
            .frame(width: height * CGFloat(kit.manifest.scale),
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
        case .eyesOpen: return !blinking
        case .eyesClosed: return blinking
        case .mouth: return layer.file == currentMouth?.file
        default: return true
        }
    }

    /// The loudest mouth frame the voice has reached. Sorting here rather than assuming file order
    /// means an artist can list frames in any order.
    private var currentMouth: Sidekick.Layer? {
        let frames = kit.manifest.layers.filter { $0.role == .mouth }.sorted { $0.level < $1.level }
        return frames.last { Double(voice) >= $0.level } ?? frames.first
    }

    @ViewBuilder
    private func image(for layer: Sidekick.Layer) -> some View {
        let url = kit.directory.appendingPathComponent(layer.file)
        if let nsImage = NSImage(contentsOf: url) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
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
            return -(voice * CGFloat(layer.amount) - CGFloat(breathe)) * liveliness
        case .none, .sway, .bounce:
            return CGFloat(breathe) * 0.4 * liveliness
        }
    }

    private func rotation(for layer: Sidekick.Layer) -> Double {
        guard layer.motion == .sway else { return 0 }
        return hairAngle * Double(liveliness)
    }

    private func scale(for layer: Sidekick.Layer) -> CGFloat {
        guard layer.motion == .bounce else { return 1 }
        return 1 + voice * CGFloat(layer.amount) * 0.01 * liveliness
    }

    /// One physics step. Called from the timeline rather than from a timer so it stays in step with
    /// what is actually being drawn.
    private func advance(to now: Date) {
        let dt = min(0.064, max(0.001, now.timeIntervalSince(lastTick)))
        lastTick = now

        let target = levels.last ?? 0
        // Exponential smoothing, frame-rate independent.
        voice += (target - voice) * (1 - pow(0.001, dt))

        // The head leads; the hair is a spring chasing it. Hair that rotates *with* the head looks
        // glued on — the lag and the overshoot are the entire effect.
        let head = sin(now.timeIntervalSinceReferenceDate * 0.9) * 2.2 + Double(voice) * 2.6
        let spring = kit.manifest.layers.first { $0.motion == .sway }
        let stiffness = spring?.stiffness ?? 90
        let damping = spring?.damping ?? 9
        hairVelocity += ((head - hairAngle) * stiffness - hairVelocity * damping) * dt
        hairAngle += hairVelocity * dt

        if now >= nextBlink {
            if blinking {
                blinking = false
                nextBlink = now.addingTimeInterval(Double.random(in: 2...6))
            } else {
                blinking = true
                nextBlink = now.addingTimeInterval(0.11)
            }
        }
    }
}
