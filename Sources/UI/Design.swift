import SwiftUI

/// One place for the visual language, so the pill, the history window and the settings
/// sheet read as the same object.
///
/// The HUD is always dark (the panel forces vibrantDark) — a floating overlay that flips
/// with the system theme reads as a document, not as a system affordance.
enum Design {
    // Waveform: a scrolling shift register rather than a symmetric meter, so the bars
    // encode *time* as well as level — you can see the sentence you just said.
    //
    // Sized to read as one object rather than as an instrument. 30 bars over 132pt looked like a
    // spectrum analyser; 20 over 78pt reads as a single gesture, which is all it has to say.
    // Gap wider than the bar. At equal width and gap the row reads as a barcode — a solid
    // hatched block — instead of as a wave; fewer, chunkier, airier bars read as one moving
    // thing. The cost is history: 16 bars is about 0.7s of it.
    static let barCount = 16
    static let barWidth: CGFloat = 2.5
    static let barGap: CGFloat = 3
    static let barMaxHeight: CGFloat = 13
    static var waveformWidth: CGFloat { CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barGap }

    static let pillHeight: CGFloat = 30

    /// The desktop character, sized against the pill rather than by eye.
    ///
    /// Four times the pill's height reads as a companion standing next to it. It started at seven,
    /// where the decoration outweighed the thing carrying the information — and on a laptop screen a
    /// 250pt window in the corner is not a mascot, it is a second app.
    static var characterHeight: CGFloat { pillHeight * 4 }
    /// The character is drawn *smaller* than its window, not fitted to it. Motion overshoots a
    /// silhouette — hair swings, the letter is set down beside the feet — and a figure scaled to the
    /// frame clips the moment it moves.
    static let characterFill: CGFloat = 0.80
    /// The capsule at rest: the waveform plus its padding. What the character stands beside.
    static var pillCollapsedWidth: CGFloat { waveformWidth + pillPadding * 2 }
    /// Between the capsule's end and the character's box. One gap, used by both, so the two are
    /// spaced rather than merely near each other.
    static let characterGap: CGFloat = 14
    static let pillPadding: CGFloat = 12
    /// Transparent room around the pill inside the panel, for the shadow and for growth.
    static let panelInset: CGFloat = 30
    static let textMaxWidth: CGFloat = 380
    /// Low, the way every system HUD sits. At 92 the pill floated in the middle of nothing;
    /// close to the bottom edge it reads as chrome belonging to the screen.
    static let panelBottomMargin: CGFloat = 40

    // Warm, single-hue-family accent. Amber -> coral reads as "live" without the
    // red-alert connotation of pure red.
    static let warm = Color(red: 1.00, green: 0.74, blue: 0.26)
    static let hot = Color(red: 1.00, green: 0.37, blue: 0.31)
    static let calm = Color(red: 0.64, green: 0.68, blue: 0.76)
    static let good = Color(red: 0.36, green: 0.86, blue: 0.60)
    static let bad = Color(red: 1.00, green: 0.46, blue: 0.42)

    static var liveGradient: LinearGradient {
        LinearGradient(colors: [warm, hot], startPoint: .leading, endPoint: .trailing)
    }

    static let bodyFont = Font.system(size: 12, weight: .medium, design: .rounded)
    static let statusFont = Font.system(size: 11.5, weight: .semibold, design: .rounded)
    static let metaFont = Font.system(size: 11, weight: .medium, design: .rounded)

    static let grow = Animation.spring(response: 0.34, dampingFraction: 0.80)
    static let snap = Animation.spring(response: 0.20, dampingFraction: 0.88)
    static let bars = Animation.spring(response: 0.16, dampingFraction: 0.70)
}
