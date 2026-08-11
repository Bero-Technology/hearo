import AppKit
import SwiftUI

/// The waveform's colours, taken from the character standing next to it.
///
/// The HUD had one fixed amber-to-coral gradient, chosen when the pill was the only thing on
/// screen. Now there is a character beside it, and a fixed accent means the two are next to each
/// other without being related — the bar belongs to the app, the character belongs to whoever drew
/// it. Sampling the art is what makes them one object.
///
/// Only vivid colour counts. A character is mostly skin, hair and cloth in muted tones, and the
/// most *common* colour in almost any picture is a beige or a grey; a gradient built from that is a
/// smudge. So near-transparent, near-grey and near-black pixels are all discarded before anything
/// is counted, and what survives is the colour someone would actually name if you asked them what
/// colour the character is.
@MainActor
enum CharacterPalette {
    /// Nothing under this saturation is a colour for our purposes — it is a shade.
    ///
    /// Found rather than chosen. At 0.30 a character in a dark suit — Haru — yielded nothing at
    /// all and fell back to the app's amber; at 0.22 she yields the plum of her hair against the
    /// blue of her collar, which is what anyone would say her colours are. Below 0.22 the answers
    /// stop changing, so that is the edge rather than a number that felt about right.
    private static let minimumSaturation: CGFloat = 0.22
    /// Nor is anything this dark: a saturated near-black reads as black.
    private static let minimumBrightness: CGFloat = 0.25
    /// Below this many qualifying pixels, the picture has no colour worth borrowing.
    private static let minimumSamples = 40

    /// Two colours for the gradient, or nil to keep the app's own.
    ///
    /// Answered from the cache when there is one. Sampling costs a few milliseconds, which is
    /// nothing once — but it was being paid again on every launch for an answer that cannot have
    /// changed, and "cheap" is not the same as "free enough to repeat for ever".
    static func gradient(for id: String) -> (Color, Color)? {
        switch Cache.read(id) {
        case .colours(let a, let b): return (a, b)
        case .noColour: return nil
        case .unknown: return prepare(id)
        }
    }

    /// Give every character on this machine a colour on record.
    ///
    /// One call, and safe to call again: anything already done is skipped, so running it after
    /// adding five more characters does those five and nothing else. That is the whole feature —
    /// it was previously a side effect of opening the picker, which meant the only way to describe
    /// it was to describe the picker.
    ///
    /// Live2D characters are sampled from their thumbnail, so any that have not been rendered yet
    /// are queued for rendering; each one is sampled as its picture lands.
    @discardableResult
    static func prepareAll() -> (done: Int, skipped: Int, pending: Int) {
        var done = 0, skipped = 0, pending = 0
        for entry in CharacterCatalog.all() {
            if case .unknown = Cache.read(entry.id) {} else { skipped += 1; continue }
            if let model = Builtin.live2dModel(of: entry.id),
               Live2DThumbnails.shared.image(for: model) == nil {
                pending += 1
                continue
            }
            prepare(entry.id)
            done += 1
        }
        if pending > 0 { Live2DThumbnails.shared.ensure(Live2DView.installedModels()) }
        L("colour setup: \(done) done, \(skipped) already known, \(pending) waiting on a thumbnail")
        return (done, skipped, pending)
    }

    /// Sample and remember one character.
    @discardableResult
    static func prepare(_ id: String) -> (Color, Color)? {
        guard let image = artwork(for: id) else {
            Cache.write(id, nil)
            return nil
        }
        let result = extract(from: image)
        Cache.write(id, result)
        return result
    }

    /// Colours on disk, so a restart does not re-derive what it already knew.
    ///
    /// A miss and a "this character has no usable colour" are stored differently on purpose: without
    /// that distinction, every launch would re-sample every muted character to rediscover that they
    /// are still muted.
    private enum Cache {
        private static var url: URL { AppInfo.supportDir.appendingPathComponent("palettes.json") }

        private static var all: [String: [String]] {
            get {
                guard let data = try? Data(contentsOf: url),
                      let raw = try? JSONDecoder().decode([String: [String]].self, from: data)
                else { return [:] }
                return raw
            }
            set {
                guard let data = try? JSONEncoder().encode(newValue) else { return }
                writePrivately(data, to: url)
            }
        }

        /// Three states, not two. "Never looked" and "looked, and there is nothing worth using"
        /// have to be distinguishable, or every launch re-samples every muted character to
        /// rediscover that it is still muted.
        enum Entry {
            case unknown
            case noColour
            case colours(Color, Color)
        }

        static func read(_ id: String) -> Entry {
            guard let entry = all[id] else { return .unknown }
            guard entry.count == 2, let a = color(entry[0]), let b = color(entry[1]) else {
                return .noColour
            }
            return .colours(a, b)
        }

        static func write(_ id: String, _ colors: (Color, Color)?) {
            var table = all
            table[id] = colors.map { [hex($0.0), hex($0.1)] } ?? []
            all = table
        }

        private static func hex(_ color: Color) -> String {
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
            return String(format: "#%02X%02X%02X", Int(ns.redComponent * 255),
                          Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
        }

        private static func color(_ text: String) -> Color? {
            var value: UInt64 = 0
            let cleaned = text.hasPrefix("#") ? String(text.dropFirst()) : text
            guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&value) else { return nil }
            return Color(
                red: Double((value >> 16) & 0xFF) / 255,
                green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255
            )
        }
    }

    /// Where to find a picture of this character.
    private static func artwork(for id: String) -> CGImage? {
        if let model = Builtin.live2dModel(of: id) {
            // The thumbnail the picker already renders — no reason to render a second one.
            return Live2DThumbnails.shared.image(for: model)?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        if let kit = SidekickStore.shared.kits.first(where: { $0.id == id }),
           let layer = kit.manifest.layers.first {
            let url = kit.directory.appendingPathComponent(layer.file)
            return NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return nil
    }

    /// A grey ramp taken from how light the artwork is.
    ///
    /// Floored well above black: the capsule it sits on is nearly black, and a dark bar on a dark
    /// bar is not a colour choice, it is an invisible waveform. A dark character therefore gets a
    /// light neutral rather than its own literal value — the ramp says "monochrome", which is true,
    /// without saying "unlit", which would be useless.
    private static func neutral(from pixels: [UInt8]) -> (Color, Color)? {
        var sum: CGFloat = 0
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = CGFloat(pixels[i + 3]) / 255
            guard a > 0.5 else { continue }
            let r = CGFloat(pixels[i]) / 255 / a
            let g = CGFloat(pixels[i + 1]) / 255 / a
            let b = CGFloat(pixels[i + 2]) / 255 / a
            sum += 0.299 * min(1, r) + 0.587 * min(1, g) + 0.114 * min(1, b)
            count += 1
        }
        guard count >= minimumSamples else { return nil }
        let mean = sum / CGFloat(count)
        // Light art keeps its lightness; dark art is lifted to where it can still be seen.
        let bright = max(0.72, min(0.96, mean + 0.25))
        return (
            Color(hue: 0.58, saturation: 0.04, brightness: Double(bright)),
            Color(hue: 0.58, saturation: 0.07, brightness: Double(max(0.45, bright - 0.28)))
        )
    }

    // MARK: - Sampling

    private static func extract(from image: CGImage) -> (Color, Color)? {
        // Downsampled hard. A thumbnail is already small and this is a question about broad areas
        // of colour, not about detail — 64x64 is 4096 samples, which is plenty and instant.
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        // Hue histogram, weighted by how colourful each pixel is: a strong red counts for more than
        // a washed-out one, which is what stops a large pale area outvoting a small vivid one.
        let buckets = 24
        var weight = [CGFloat](repeating: 0, count: buckets)
        var sumSat = [CGFloat](repeating: 0, count: buckets)
        var sumBright = [CGFloat](repeating: 0, count: buckets)
        var count = [Int](repeating: 0, count: buckets)
        var counted = 0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = CGFloat(pixels[i + 3]) / 255
            guard a > 0.5 else { continue }
            // Premultiplied: undo it, or every semi-transparent edge reads as darker than it is.
            let r = CGFloat(pixels[i]) / 255 / a
            let g = CGFloat(pixels[i + 1]) / 255 / a
            let b = CGFloat(pixels[i + 2]) / 255 / a
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
            NSColor(srgbRed: min(1, r), green: min(1, g), blue: min(1, b), alpha: 1)
                .getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            guard s >= minimumSaturation, v >= minimumBrightness else { continue }
            let bucket = min(buckets - 1, Int(h * CGFloat(buckets)))
            weight[bucket] += s * v
            sumSat[bucket] += s
            sumBright[bucket] += v
            count[bucket] += 1
            counted += 1
        }
        // No hue survived — a white cat, a black cat, someone in a grey suit. Their colour is not
        // amber, which is the *app's* colour; it is their own lightness. A neutral built from that
        // still says "this is the character standing next to the bar", where falling back to the
        // house accent says the opposite.
        guard counted >= minimumSamples else {
            return neutral(from: pixels)
        }

        let ranked = weight.indices.sorted { weight[$0] > weight[$1] }
        guard let first = ranked.first, weight[first] > 0 else { return nil }

        /// Lift a colour until it can actually be seen on the capsule.
        ///
        /// The neutral ramp got a floor for this reason and the chromatic path did not, which was an
        /// oversight with a visible cost: Shizuku samples to a dark red whose luminance is 82 against
        /// a capsule around 40, and the older half of the bars is drawn at 30% opacity on top of
        /// that. The waveform was there and unreadable.
        ///
        /// Floored on *luminance*, not on HSB brightness. They are not the same thing: #9E303D sits
        /// at brightness 0.62 and still disappears, because brightness knows nothing about how
        /// little the eye gets from a saturated red.
        func lifted(_ color: Color) -> Color {
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
            func luminance(_ c: NSColor) -> CGFloat {
                0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
            }
            var h: CGFloat = 0, sat: CGFloat = 0, v: CGFloat = 0
            ns.getHue(&h, saturation: &sat, brightness: &v, alpha: nil)
            var result = ns
            // Raised in small steps rather than solved for: the relationship runs through the hue,
            // and a step loop is honest about that where a formula would only look precise.
            while luminance(result) < 0.47, v < 1 || sat > 0.35 {
                v = min(1, v + 0.04)
                if v >= 1 { sat = max(0.35, sat - 0.05) }
                result = NSColor(hue: h, saturation: sat, brightness: v, alpha: 1)
                    .usingColorSpace(.sRGB) ?? result
            }
            return Color(nsColor: result)
        }

        func colour(_ bucket: Int) -> Color {
            let n = CGFloat(max(1, count[bucket]))
            let hue = (CGFloat(bucket) + 0.5) / CGFloat(buckets)
            // Floors, not the raw averages. A HUD accent that comes out dusty is technically the
            // character's colour and visibly a mistake — the bar has to read as lit.
            let sat = max(0.45, min(1, sumSat[bucket] / n))
            let bright = max(0.62, min(1, sumBright[bucket] / n))
            return lifted(Color(hue: Double(hue), saturation: Double(sat), brightness: Double(bright)))
        }

        // A second hue far enough away to read as a gradient rather than as a flat fill. Adjacent
        // buckets are the same colour twice, which is a solid bar with extra steps.
        let second = ranked.dropFirst().first { abs($0 - first) >= 4 && weight[$0] > 0 }
        guard let second else {
            // One hue only: make the gradient out of its own light and dark, so there is still
            // motion across the bar.
            let base = colour(first)
            return (base, base.opacity(0.55))
        }
        return (colour(first), colour(second))
    }
}
