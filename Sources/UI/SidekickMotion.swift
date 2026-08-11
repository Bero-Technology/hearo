import Foundation
import SwiftUI

/// The physics that makes a character look alive, independent of what it is drawn from.
///
/// Shared by the image-based kits and the built-in drawn one so both move identically — a kit
/// someone installs should not feel different from the character that ships in the app.
///
/// Every value here was tuned in a browser prototype first. Spring constants are found by dragging
/// a slider and watching, and a compile-install-regrant cycle is not a way to watch anything.
/// A reference type on purpose. A `TimelineView` body runs on every frame, and mutating a `@State`
/// *value* from inside a body is discarded — the spring never integrates and the character sits
/// perfectly still, which looks like a rendering bug rather than a state bug. Holding a class in
/// `@State` keeps the reference stable while its fields advance.
final class SidekickMotion {
    /// Smoothed voice level. The raw signal is far too jittery to drive a face: a mouth that
    /// follows it directly chatters, and chattering reads as broken rather than as speech.
    private(set) var voice: CGFloat = 0
    /// Degrees. Lags behind `headAngle` on a spring — see `advance`.
    private(set) var hairAngle: Double = 0
    private(set) var headAngle: Double = 0
    private(set) var breathe: Double = 0
    private(set) var blinking = false

    private var hairVelocity: Double = 0
    private var nextBlink: TimeInterval = 3
    private var clock: TimeInterval = 0

    var stiffness: Double = 90
    var damping: Double = 9
    var liveliness: Double = 1

    /// One step. `level` is the newest sample, 0...1.
    func advance(dt rawDt: TimeInterval, level: CGFloat) {
        let dt = min(0.064, max(0.001, rawDt))
        clock += dt

        // Exponential smoothing, written so the result does not change with frame rate.
        voice += (level - voice) * CGFloat(1 - pow(0.001, dt))

        // Present even in silence. Without it, "listening" is a photograph — and a photograph does
        // not read as something paying attention to you. This is the whole of the listening state.
        breathe = sin(clock * 1.6) * 1.2 * liveliness

        headAngle = (sin(clock * 0.9) * 2.2 + Double(voice) * 2.6) * liveliness

        // The head leads and the hair chases it on a spring. Hair rotated *with* the head reads as
        // a sticker; the lag and the overshoot are the entire effect.
        hairVelocity += ((headAngle - hairAngle) * stiffness - hairVelocity * damping) * dt
        hairAngle += hairVelocity * dt

        if clock >= nextBlink {
            if blinking {
                blinking = false
                nextBlink = clock + Double.random(in: 2...6)
            } else {
                blinking = true
                nextBlink = clock + 0.11
            }
        }
    }

    /// How far the head sits from rest, in points.
    var headOffset: CGFloat { -(voice * 6) * CGFloat(liveliness) + CGFloat(breathe) }
    /// 0...1, how open the mouth is.
    var mouthOpen: CGFloat { voice }
}
