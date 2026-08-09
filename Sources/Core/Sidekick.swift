import CoreGraphics
import Foundation

/// A character that reacts to your voice while you dictate.
///
/// The format is deliberately the smallest thing that lets an artist ship a living character
/// **without being able to animate**. Everything moves because code moves it: the artist supplies
/// flat images, one per part, and says which part is hair and which part is a mouth.
///
/// That constraint is what makes a workshop possible at all. A format built on authored animation
/// (sprite sheets, Live2D rigs) means only people who own animation tools can make characters; a
/// format built on flat layers means anyone who can draw — or export a PSD — can.
///
/// The floor is one PNG. Everything else is optional and adds life:
///
/// ```
/// 小铃.hearokit
/// ├── kit.json            name, author, version, licence, layers
/// ├── preview.png         the workshop listing's cover
/// ├── body.png  head.png  hair.png
/// ├── eyes_open.png  eyes_closed.png
/// └── mouth_closed.png  mouth_half.png  mouth_open.png
/// ```
struct Sidekick: Equatable, Identifiable {
    /// Stable across renames: it is the folder the kit lives in.
    var id: String { directory.lastPathComponent }

    var manifest: Manifest
    var directory: URL
    /// Shipped inside the app rather than installed by the user, so it cannot be deleted.
    var isBuiltIn = false

    var previewURL: URL? {
        manifest.preview.map { directory.appendingPathComponent($0) }
    }

    // MARK: - Manifest

    struct Manifest: Codable, Equatable {
        /// Bumped only when a change would make an old kit render wrong. Readers must accept
        /// anything they understand and ignore fields they do not — a kit made for a later
        /// version should degrade, not fail.
        var schema = 1
        var name: String
        var author: String?
        var version: String?
        var license: String?
        var preview: String?
        var layers: [Layer] = []

        /// How large the character draws, as a multiple of the pill's height.
        var scale: Double = 1.0
        /// Which part of the art to show, as fractions of the image: `[x, y, width, height]`.
        ///
        /// Exists because most character art in the wild is full-length, and a full-length figure
        /// in a HUD is a person two inches tall with a four-pixel face. Rather than telling artists
        /// their art is the wrong shape, the kit says which part of it to frame.
        var crop: [Double]?
        /// Overall motion damping, for artists who want a calmer or livelier character without
        /// touching every layer.
        var liveliness: Double = 1.0

        enum CodingKeys: String, CodingKey {
            case schema, name, author, version, license, preview, layers, scale, crop, liveliness
        }

        init(name: String, layers: [Layer] = []) {
            self.name = name
            self.layers = layers
        }

        // Hand-rolled for the same reason AppConfig is: a kit written against a different version
        // of this format must still load. A stranger's file failing to parse because it carries one
        // unfamiliar field is the worst possible first experience of a workshop.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名"
            author = try c.decodeIfPresent(String.self, forKey: .author)
            version = try c.decodeIfPresent(String.self, forKey: .version)
            license = try c.decodeIfPresent(String.self, forKey: .license)
            preview = try c.decodeIfPresent(String.self, forKey: .preview)
            layers = try c.decodeIfPresent([Layer].self, forKey: .layers) ?? []
            scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0
            // Four numbers or nothing; a malformed crop shows the whole image rather than a sliver.
            let raw = try c.decodeIfPresent([Double].self, forKey: .crop)
            crop = (raw?.count == 4) ? raw : nil
            liveliness = try c.decodeIfPresent(Double.self, forKey: .liveliness) ?? 1.0
        }
    }

    // MARK: - Layers

    /// One flat image, plus what the engine should do with it.
    struct Layer: Codable, Equatable {
        var file: String
        /// Draw order, back to front. Ties fall back to the order in the file.
        var z: Int = 0
        var role: Role = .decoration
        var motion: Motion = .none
        /// How far this layer moves, in points at full voice.
        var amount: Double = 4
        /// Spring stiffness for `.sway`. Higher is snappier hair.
        var stiffness: Double = 90
        /// Spring damping for `.sway`. Lower overshoots more.
        var damping: Double = 9
        /// For `.mouth` frames: the voice level at which this frame takes over.
        var level: Double = 0

        enum CodingKeys: String, CodingKey {
            case file, z, role, motion, amount, stiffness, damping, level
        }

        init(file: String, role: Role = .decoration, motion: Motion = .none, z: Int = 0) {
            self.file = file
            self.role = role
            self.motion = motion
            self.z = z
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            file = try c.decode(String.self, forKey: .file)
            z = try c.decodeIfPresent(Int.self, forKey: .z) ?? 0
            // An unknown role or motion from a newer kit becomes an inert layer rather than a
            // parse failure: the character still draws, it just moves less.
            role = (try? c.decodeIfPresent(Role.self, forKey: .role)) as? Role ?? .decoration
            motion = (try? c.decodeIfPresent(Motion.self, forKey: .motion)) as? Motion ?? .none
            amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 4
            stiffness = try c.decodeIfPresent(Double.self, forKey: .stiffness) ?? 90
            damping = try c.decodeIfPresent(Double.self, forKey: .damping) ?? 9
            level = try c.decodeIfPresent(Double.self, forKey: .level) ?? 0
        }
    }

    /// What a layer *is*, which is what lets the engine animate it without the artist saying how.
    enum Role: String, Codable, CaseIterable {
        case decoration
        case body
        case head
        case hair
        /// Swapped out during a blink.
        case eyesOpen = "eyes_open"
        case eyesClosed = "eyes_closed"
        /// One of several frames chosen by voice level — the whole of lip sync.
        case mouth
    }

    enum Motion: String, Codable, CaseIterable {
        case none
        /// Up and down with the voice.
        case bob
        /// Rotates on a spring that lags behind the head. This is the one that reads as "alive"
        /// rather than "a sticker" — hair that turns exactly with the head looks pasted on.
        case sway
        /// Scales with the voice.
        case bounce
    }

    // MARK: - The floor

    /// A kit made of a single image, for someone who dropped one PNG in and expects it to work.
    static func singleImage(named name: String, file: String, directory: URL) -> Sidekick {
        var manifest = Manifest(name: name)
        manifest.layers = [Layer(file: file, role: .body, motion: .bounce)]
        return Sidekick(manifest: manifest, directory: directory)
    }
}
