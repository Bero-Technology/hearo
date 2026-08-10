import AppKit
import Foundation

/// Turns a Shimeji character set into a `.hearokit` manifest.
///
/// Shimeji is a fifteen-year-old Java desktop mascot with thousands of user-made character sets
/// already in the wild — which is the entire point of reading it. A character format with no
/// characters in it is a spec, not a workshop, and no amount of drawing circles in `Canvas` closes
/// that gap.
///
/// What we take is deliberately narrow. A Shimeji set is a folder of numbered PNGs plus XML that
/// describes walking, climbing and throwing your windows around; none of that applies to a 30pt HUD
/// that only ever sits still and reacts to a voice. The XML is not read at all — which also means
/// none of it is executed, parsed, or trusted. Only the images come across, and only by the names
/// the convention fixed long ago.
///
/// Frame numbering comes from Shimeji-ee's own `conf/actions.xml`, not from guesswork:
/// `shime1.png` is the plain standing pose used by Stand, Walk, Run and Dash; `shime11.png` is the
/// Sit pose; `shime2`/`shime3` are the rest of the walk cycle.
enum ShimejiImport {
    /// The standing pose. Every set has one, and it is the only frame whose meaning is guaranteed.
    private static let standing = "shime1.png"
    /// The sitting pose — a better fit for a HUD than a full-length standing figure, when present.
    private static let sitting = "shime11.png"

    /// Does this directory look like a Shimeji set rather than a kit?
    static func looksLikeShimeji(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(standing).path)
    }

    /// Build a manifest for an already-extracted Shimeji set.
    ///
    /// Returns nil rather than a broken kit: a set without the one frame whose meaning is fixed is
    /// not something we can place with any confidence.
    static func manifest(for directory: URL, name: String) -> Sidekick.Manifest? {
        let fm = FileManager.default
        let sit = directory.appendingPathComponent(sitting)
        // Prefer the seated pose. Shimeji art is full-length and drawn to stand on a taskbar; a
        // standing figure cropped to its head is a face with no body, while a seated one fills the
        // frame the way a desk pet should.
        let file = fm.fileExists(atPath: sit.path) ? sitting : standing
        guard fm.fileExists(atPath: directory.appendingPathComponent(file).path) else { return nil }

        var manifest = Sidekick.Manifest(name: name)
        manifest.author = "Shimeji 角色集"
        manifest.license = "随原角色集"
        manifest.layers = [
            Sidekick.Layer(file: file, role: .body, motion: .bob, z: 0)
        ]
        manifest.crop = crop(forImageAt: directory.appendingPathComponent(file))
        return manifest
    }

    /// Frame the character from where the pixels actually are.
    ///
    /// Shimeji art sits inside a generous transparent canvas, and the figure is full-length. Fitting
    /// that whole canvas into the HUD gives you a two-inch person with a four-pixel face, and a
    /// fixed guess at the crop gives you a different wrong answer for every set. Measuring the
    /// opaque bounding box and keeping its upper portion is the only version that works on art
    /// nobody has seen.
    ///
    /// Returns nil when the image cannot be read, which simply leaves the kit uncropped.
    static func crop(forImageAt url: URL) -> [Double]? {
        guard let source = NSImage(contentsOf: url),
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let box = opaqueBounds(cg) else { return nil }

        return cropRect(around: box, imageWidth: Double(cg.width), imageHeight: Double(cg.height))
    }

    /// The crop rectangle for a figure occupying `box` inside an image of the given size.
    ///
    /// Split out from the pixel scan so the framing rule can be tested without a bitmap: everything
    /// interesting here is the arithmetic, and everything slow is the scan.
    static func cropRect(around box: CGRect, imageWidth w: Double, imageHeight h: Double) -> [Double]? {
        guard w > 0, h > 0, box.width > 0, box.height > 0 else { return nil }
        // Keep the top 62% of the figure: head, shoulders and enough torso that it reads as a
        // character rather than a portrait. Widened slightly so a swaying limb does not clip.
        let keep = box.height * 0.62
        let pad = box.width * 0.08
        let x = max(0, box.minX - pad)
        let width = min(w - x, box.width + pad * 2)
        return [x / w, box.minY / h, width / w, keep / h]
    }

    /// The bounding box of everything that is not fully transparent.
    private static func opaqueBounds(_ image: CGImage) -> CGRect? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w * h <= 8_000_000 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w {
                // Anything above a whisper of alpha counts. Shimeji art is often anti-aliased down
                // to a 1-2 alpha fringe, and treating that as opaque grows the box by a few useless
                // pixels on every side.
                guard pixels[row + x * 4 + 3] > 8 else { continue }
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // A bitmap context stores its rows top-down regardless of the drawing coordinate system,
        // so row 0 is the top of the image — the same direction the crop rectangle is expressed in.
        return CGRect(x: Double(minX), y: Double(minY),
                      width: Double(maxX - minX + 1), height: Double(maxY - minY + 1))
    }
}
