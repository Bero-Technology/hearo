import CoreGraphics
import Foundation

/// The little play the pet puts on around one dictation.
///
/// A cat digs up out of the ground when you start talking, listens while you do, drops a letter
/// when the words land, and walks off. The letter is the point: it *is* the text going into your
/// input field, which makes this the first animation in the app that means something rather than
/// decorating something. A pet that merely idles on the desktop is a toy; a pet that delivers your
/// sentence is the app telling you what just happened.
///
/// Separate from `PetBehavior` on purpose. That one is Shimeji's contribution — free roaming,
/// gravity, random ideas, no idea what the app does. This one is scored to the dictation and knows
/// nothing about walls or falling. Mixing them would give a character that wanders off mid-sentence.
///
/// No AppKit and no clock of its own, for the same reason as everything else here: a performance
/// you can only check by watching it is a performance nobody can check.
struct PetPerformance: Equatable {
    enum Beat: Equatable {
        /// Underground. Nothing drawn.
        case hidden
        /// Digging up out of the floor.
        case emerging
        /// Up, listening, reacting to the voice.
        case attending
        /// Putting the letter down.
        case delivering
        /// Walking off, letter left behind.
        case leaving
    }

    enum Cue {
        /// Dictation started.
        case begin
        /// The text landed — deliver the letter, then go.
        case deliver
        /// Nothing to deliver: just leave. A failed session should not mime handing you a letter
        /// that does not exist.
        case dismiss
    }

    /// The three states the animation is scored to.
    ///
    /// The beats above are the *frames* of the play; these are the three moments a user can name:
    /// nothing is happening, I am talking, I have stopped. Keeping both is not duplication — the
    /// beats are what the renderer needs and the stage is what a person needs, and collapsing them
    /// would mean either a state machine with no animation or an animation with no vocabulary.
    enum Stage: Equatable {
        /// Nothing is happening. Visible or not, depending on `restsInView`.
        case idle
        /// From the key going down until it comes back up.
        case recording
        /// After recording: hand over the letter, leave.
        case finished
    }

    var stage: Stage {
        switch beat {
        case .hidden: return .idle
        case .emerging, .attending: return .recording
        case .delivering, .leaving: return .finished
        }
    }

    /// Whether the character stays on the desk between dictations, or only shows up for one.
    ///
    /// A resident pet is company; a pet that surfaces only when you speak is a piece of feedback.
    /// Both are defensible and the difference is entirely taste, so it is a setting rather than a
    /// decision made on the user's behalf.
    var restsInView = false

    private(set) var beat: Beat = .hidden
    /// Progress through the current beat, 0…1.
    private(set) var t: Double = 0

    // Durations. These sequence the beats; they do not shape the motion — that is SwiftUI's spring,
    // the same one the pill grows with. Set to roughly how long that spring takes to settle, so the
    // cat is finished arriving at the moment the beat says it has arrived.
    static let emergeTime = 0.50
    static let deliverTime = 0.55
    static let leaveTime = 1.10

    /// Target, not a curve: 0 = buried, 1 = out of the ground.
    ///
    /// The interpolation deliberately does not happen here. The pill arrives on
    /// `Animation.spring(response: 0.34, dampingFraction: 0.80)` and the cat used to arrive on a
    /// hand-rolled cubic ease — two different curves cannot echo each other no matter how the
    /// durations are tuned. Emitting a target and letting the view animate it with the *same*
    /// spring is what makes them one gesture instead of two things that happen at once.
    var rise: Double {
        switch beat {
        case .hidden: return restsInView ? 1 : 0
        case .emerging, .attending, .delivering, .leaving: return 1
        }
    }

    /// Target for the exit: 0 = present, 1 = gone. Same reasoning as `rise`.
    var exit: Double {
        beat == .leaving ? 1 : 0
    }

    /// The letter's own progress, 0…1, or nil when there is no letter in this performance.
    private(set) var letter: Double?

    var isVisible: Bool { beat != .hidden || restsInView }

    mutating func cue(_ cue: Cue) {
        switch cue {
        case .begin:
            // Already above ground — whether from resting there or from a play still running —
            // means there is nothing to dig out of. Re-emerging would make the cat duck into the
            // floor and climb back out every time you pressed the key.
            beat = (beat == .hidden && !restsInView) ? .emerging : .attending
            t = 0
            letter = nil
        case .deliver:
            guard beat != .hidden else { return }
            beat = .delivering
            t = 0
            letter = 0
        case .dismiss:
            guard beat != .hidden else { return }
            beat = .leaving
            t = 0
        }
    }

    mutating func advance(dt rawDt: Double) {
        // Same reason as everywhere else: a slept-through frame must not fast-forward the play to
        // its end and leave a letter on the floor nobody saw.
        let dt = min(0.05, max(0.0005, rawDt))
        switch beat {
        case .hidden:
            return
        case .emerging:
            t += dt / Self.emergeTime
            if t >= 1 { beat = .attending; t = 0 }
        case .attending:
            // Held until something cues it. The pet waits as long as you talk.
            t += dt
        case .delivering:
            t += dt / Self.deliverTime
            // The letter is a target too — it is set down on the same spring everything else moves on.
            letter = 1
            if t >= 1 { beat = .leaving; t = 0 }
        case .leaving:
            t += dt / Self.leaveTime
            if t >= 1 { beat = .hidden; t = 0; letter = nil }
        }
    }

}
