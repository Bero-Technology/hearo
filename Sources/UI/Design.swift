import SwiftUI

/// One place for the visual language, so the pill, the history window and the settings
/// sheet read as the same object.
///
/// The HUD is always dark (the panel forces vibrantDark) — a floating overlay that flips
/// with the system theme reads as a document, not as a system affordance.
enum Design {
    // Waveform: a scrolling shift register rather than a symmetric meter, so the bars
    // encode *time* as well as level — you can see the sentence you just said.
    static let barCount = 30
    static let barWidth: CGFloat = 2
    static let barGap: CGFloat = 2.5
    static let barMaxHeight: CGFloat = 20
    static var waveformWidth: CGFloat { CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barGap }

    static let pillHeight: CGFloat = 42
    static let pillPadding: CGFloat = 13
    /// Transparent room around the pill inside the panel, for the shadow and for growth.
    static let panelInset: CGFloat = 30
    static let textMaxWidth: CGFloat = 380
    static let panelBottomMargin: CGFloat = 92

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

    static let bodyFont = Font.system(size: 13, weight: .medium, design: .rounded)
    static let statusFont = Font.system(size: 12.5, weight: .semibold, design: .rounded)
    static let metaFont = Font.system(size: 11, weight: .medium, design: .rounded)

    static let grow = Animation.spring(response: 0.34, dampingFraction: 0.80)
    static let snap = Animation.spring(response: 0.20, dampingFraction: 0.88)
    static let bars = Animation.spring(response: 0.16, dampingFraction: 0.70)
}
