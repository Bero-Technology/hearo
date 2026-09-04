import SwiftUI

/// The floating capsule. Compact while listening in silence, grows to the right as words
/// arrive, collapses to a checkmark when the text lands.
struct PillView: View {
    @ObservedObject var engine: DictationEngine
    /// Observed so changing the setting takes effect on a pill that is already on screen.
    @ObservedObject private var store = ConfigStore.shared

    var body: some View {
        Group {
            if showsCapsule { capsule }
        }
        .animation(Design.grow, value: displayText ?? "")
        .animation(Design.snap, value: engine.phase)
    }

    private var capsule: some View {
        HStack(spacing: 8) {
            leading
            if let text = displayText {
                transcriptText(text)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            if engine.mode == .toggle, engine.isActive {
                Text(HotkeyHint.current)
                    .font(Design.metaFont)
                    .foregroundStyle(.white.opacity(0.42))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Design.pillPadding)
        .frame(height: Design.pillHeight)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                // Guarantees legible contrast over bright wallpapers/windows.
                Rectangle().fill(Color.black.opacity(0.32))
            }
        }
        .clipShape(Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
        }
        // Scaled to the object: a 16pt shadow under a 30pt capsule reads as a smudge.
        .shadow(color: .black.opacity(0.38), radius: 10, y: 3)
    }

    private var usesAvatar: Bool {
        store.config.pillStyle == .avatar && CharacterView.exists(store.config.sidekick)
    }

    /// In avatar mode the character *is* the "I am listening" readout, so a capsule with the
    /// waveform taken out of it is a nub of frosted glass parked under the character for no reason.
    /// Collapse it and let the character stand alone — it comes straight back the moment the pill
    /// has something you actually have to read.
    private var showsCapsule: Bool {
        guard usesAvatar else { return true }
        switch engine.phase {
        case .done, .failed, .polishing: return true
        default: return displayText != nil
        }
    }

    // MARK: - Leading glyph / waveform

    @ViewBuilder private var leading: some View {
        switch engine.phase {
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Design.good)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Design.bad)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        case .finalizing:
            if !usesAvatar { Waveform(levels: engine.levels, state: .settling) }
        case .polishing:
            // A spinner rather than a waveform: the mic is already closed, and the bars would
            // read as "still listening".
            ProgressView()
                .controlSize(.small)
                .transition(.opacity)
        case .listening:
            if !usesAvatar { Waveform(levels: engine.levels, state: .live) }
        case .connecting, .idle:
            if !usesAvatar { Waveform(levels: engine.levels, state: .waking) }
        }
    }

    // MARK: - Text

    /// `nil` means "stay compact".
    private var displayText: String? {
        switch engine.phase {
        case .done, .failed:
            // Always shown: this is the line that tells you it landed, or that you need to press
            // ⌘V yourself. Hiding it to keep the pill small would hide the one thing you must read.
            return engine.message
        case .connecting, .listening, .finalizing, .polishing:
            // A refused press answers here, ahead of the transcript and regardless of the detail
            // setting: it is the one thing on this pill the user is waiting for an answer to.
            if !engine.message.isEmpty { return engine.message }
            guard detail != .hidden else { return nil }
            let text = engine.transcript
            return text.isEmpty ? nil : text
        case .idle:
            return nil
        }
    }

    private var detail: PillDetail { store.config.pillDetail }

    @ViewBuilder private func transcriptText(_ text: String) -> some View {
        switch engine.phase {
        case .done:
            Text(text)
                .font(Design.statusFont)
                .foregroundStyle(Design.good.opacity(0.95))
        case .failed:
            Text(text)
                .font(Design.statusFont)
                .foregroundStyle(.white.opacity(0.9))
        default:
            if !engine.message.isEmpty {
                // Dimmer than a result and dimmer than the transcript. This is an aside, not news.
                Text(engine.message)
                    .font(Design.statusFont)
                    .foregroundStyle(.white.opacity(0.62))
            } else {
            // Confirmed tokens at full strength, the still-changing tail dimmed: the pill
            // shows you what the model has actually committed to.
            (Text(engine.finalText).foregroundColor(.white.opacity(0.95))
                + Text(engine.partialText).foregroundColor(.white.opacity(0.5)))
                .font(Design.bodyFont)
                .lineLimit(1)
                // Keeps the newest words visible as the sentence outgrows the pill — which at
                // `.glimpse` width is almost immediately, and is the point.
                .truncationMode(.head)
                .frame(maxWidth: detail.textWidth, alignment: .trailing)
            }
        }
    }
}

// MARK: - Waveform

struct Waveform: View {
    /// The bar wears the character's colours, so the two read as one object rather than as an app
    /// accent that happens to be standing next to somebody else's artwork.
    @ObservedObject private var palette = PaletteStore.shared

    enum State {
        case waking
        case live
        case settling
    }

    let levels: [CGFloat]
    let state: State

    var body: some View {
        Group {
            switch state {
            case .live:
                // Alive while listening, even in a pause. At rest every bar falls to `barWidth`,
                // 2.5pt, with the older half faded to 30% — so a breath between sentences turned the
                // row into a line of dots you cannot see, and silence read as "it stopped" rather
                // than "it is listening". A slow travelling ripple says the difference. It is not a
                // fake signal: the moment there is real level the ripple gets out of the way.
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    bars(breathing(levels, at: context.date), tint: AnyShapeStyle(palette.gradient))
                }
                    .animation(Design.bars, value: levels)
            case .settling:
                bars(levels, tint: AnyShapeStyle(Design.warm.opacity(0.55)))
                    .animation(Design.bars, value: levels)
            case .waking:
                // A slow breathing sine while the socket opens: alive, but clearly not yet
                // reacting to the room.
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    bars(Self.idleLevels(at: t), tint: AnyShapeStyle(Design.calm.opacity(0.55)))
                }
            }
        }
        .frame(width: Design.waveformWidth, height: Design.barMaxHeight)
    }

    private func bars(_ values: [CGFloat], tint: AnyShapeStyle) -> some View {
        // Gradient painted once across the whole waveform and masked by the bars, so the
        // colour ramp belongs to the shape rather than to each bar.
        Rectangle()
            .fill(tint)
            .frame(width: Design.waveformWidth, height: Design.barMaxHeight)
            .mask {
                HStack(alignment: .center, spacing: Design.barGap) {
                    ForEach(values.indices, id: \.self) { index in
                        Capsule()
                            .frame(width: Design.barWidth, height: height(values[index]))
                            // Older samples fade: a motion cue for "this scrolls".
                            //
                            // The floor is 0.55, not 0.30. A cue does not have to reach invisible
                            // to be read as a fade, and 0.30 did: the capsule is near-black, so the
                            // oldest third of the row disappeared into it and the bar looked like it
                            // had stopped drawing. Photographed before believing it — the window was
                            // on screen, at the right place, painting bars nobody could see, which
                            // is why every earlier round of this went looking at the window instead
                            // of at the paint.
                            .opacity(0.55 + 0.45 * Double(index) / Double(max(values.count - 1, 1)))
                    }
                }
                .frame(width: Design.waveformWidth, height: Design.barMaxHeight)
            }
    }

    /// A small ripple that only shows through where the voice is not.
    private func breathing(_ values: [CGFloat], at date: Date) -> [CGFloat] {
        let now = date.timeIntervalSinceReferenceDate
        return values.enumerated().map { index, level in
            let phase = now * 2.1 - Double(index) * 0.45
            let ripple = 0.13 * (0.5 + 0.5 * sin(phase))
            // Fades out as soon as there is anything real to show, so a quiet voice is still drawn
            // as a quiet voice rather than being propped up to the idle height.
            let room = max(0, 1 - level * 5)
            return max(level, CGFloat(ripple) * room)
        }
    }

    private func height(_ level: CGFloat) -> CGFloat {
        Design.barWidth + max(0, min(1, level)) * (Design.barMaxHeight - Design.barWidth)
    }

    private static func idleLevels(at time: TimeInterval) -> [CGFloat] {
        (0..<Design.barCount).map { i in
            let wave: Double = sin(time * 2.6 + Double(i) * 0.52) * 0.5 + 0.5
            return CGFloat(0.10 + 0.09 * wave)
        }
    }
}

/// Shown inside the pill in hands-free mode so the way out is always visible.
enum HotkeyHint {
    @MainActor static var current: String {
        // The hands-free key ends it; so does any hold key, which is the only way out when no
        // hands-free key is set (a session started from the menu).
        let config = ConfigStore.shared.config
        guard let key = (config.toggleHotkeys + config.holdHotkeys).first else { return "点菜单栏结束" }
        return "\(key.display) 结束"
    }
}
