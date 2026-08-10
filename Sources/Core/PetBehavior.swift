import CoreGraphics
import Foundation

/// Where the desktop pet is and what it is doing.
///
/// Shimeji's contribution is not its art — it is fifteen years of a behaviour system: the character
/// stands somewhere, walks, falls when there is nothing under it, sits, and picks its next idea at
/// random. That layer is completely independent of how the character is drawn, which is why it can
/// be built now against a `Canvas` cat and keep working unchanged when a Live2D model replaces it.
///
/// Deliberately free of AppKit, and randomness is injected rather than called. A behaviour you can
/// only observe by staring at the screen is a behaviour nobody can test, and "it looked fine when I
/// watched it" is not a claim about gravity — it is a claim about the ten seconds you watched.
struct PetBehavior: Equatable {
    enum Action: Equatable {
        case falling
        case standing
        /// Walking; the sign of `dx` is the facing direction.
        case walking(dx: Double)
        case sitting
    }

    /// Bottom-centre of the character, in screen points, y measured up from the bottom.
    var position: CGPoint
    var action: Action = .falling
    /// Downward speed while falling, points per second.
    var fallSpeed: Double = 0
    /// Seconds left before the current idea is reconsidered.
    var timeLeft: Double = 0
    /// True while the mouse is holding it. Gravity and ideas both wait.
    var isHeld = false

    // Tuned to read as a small animal rather than a physics demo: real gravity at this scale looks
    // like a dropped brick.
    static let gravity: Double = 1400
    static let terminalSpeed: Double = 900
    static let walkSpeed: Double = 46

    init(position: CGPoint) {
        self.position = position
    }

    /// One step.
    ///
    /// `bounds` is the area the pet may occupy — screen `visibleFrame`, so it stands above the Dock
    /// rather than behind it. `roll` returns 0..<1 and is the only source of randomness; tests pass
    /// a fixed sequence and get a fixed pet.
    mutating func advance(dt rawDt: Double, in bounds: CGRect, roll: () -> Double) {
        // A dt this large means the machine was asleep or the run loop stalled. Integrating it
        // would teleport the pet through the floor and out of the world.
        let dt = min(0.05, max(0.0005, rawDt))

        guard !isHeld else {
            fallSpeed = 0
            return
        }

        let floor = bounds.minY
        let onGround = position.y <= floor + 0.5

        switch action {
        case .falling:
            fallSpeed = min(Self.terminalSpeed, fallSpeed + Self.gravity * dt)
            position.y -= fallSpeed * dt
            if position.y <= floor {
                position.y = floor
                fallSpeed = 0
                // Landing is its own moment, not a seamless transition into a stroll.
                action = .standing
                timeLeft = 0.4 + roll() * 0.8
            }
        case .standing, .sitting:
            if !onGround { startFalling(); break }
            timeLeft -= dt
            if timeLeft <= 0 { pickNextIdea(roll: roll) }
        case .walking(let dx):
            if !onGround { startFalling(); break }
            position.x += dx * Self.walkSpeed * dt
            // Turn at the edge rather than stopping: a pet that piles up against the wall reads as
            // stuck, and stuck reads as broken.
            if position.x < bounds.minX {
                position.x = bounds.minX
                action = .walking(dx: abs(dx))
            } else if position.x > bounds.maxX {
                position.x = bounds.maxX
                action = .walking(dx: -abs(dx))
            }
            timeLeft -= dt
            if timeLeft <= 0 { pickNextIdea(roll: roll) }
        }
    }

    mutating func startFalling() {
        action = .falling
        fallSpeed = 0
    }

    /// Weighted, and weighted toward stillness on purpose. A pet that is always moving is not a
    /// companion, it is a distraction sitting on top of the window you are trying to work in.
    private mutating func pickNextIdea(roll: () -> Double) {
        let r = roll()
        switch r {
        case ..<0.42:
            action = .standing
            timeLeft = 1.5 + roll() * 3.5
        case ..<0.70:
            action = .sitting
            timeLeft = 2.5 + roll() * 5.0
        default:
            action = .walking(dx: roll() < 0.5 ? -1 : 1)
            timeLeft = 1.5 + roll() * 3.0
        }
    }

    /// Which way the art should face. Walking left mirrors it; everything else keeps the last
    /// direction rather than snapping back to the right the moment the pet stops.
    func facing(previous: Double) -> Double {
        if case .walking(let dx) = action { return dx < 0 ? -1 : 1 }
        return previous
    }
}
