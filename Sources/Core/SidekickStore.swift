import AppKit
import Foundation

/// Finds, installs and validates characters.
///
/// The whole point of a `.hearokit` is that you get one from someone you do not know. That makes
/// this file a security boundary, not a convenience: **a kit may contain images and one JSON file,
/// and nothing else, ever.** No scripts, no HTML, no nested archives, no symlinks, no executables.
/// A character format that can carry code is a malware distribution channel with a cute face on it,
/// and the appeal of a workshop is exactly what would make it an effective one.
///
/// The rule is enforced by construction rather than by blocklist: extraction goes to a scratch
/// directory, and the installer then *copies out* only the files it recognises, by basename. A
/// crafted archive can contain whatever it likes; nothing but PNGs and one manifest ever reaches
/// the install directory.
@MainActor
final class SidekickStore: ObservableObject {
    static let shared = SidekickStore()

    @Published private(set) var kits: [Sidekick] = []

    /// Installed kits live beside the user's other data, not inside the app bundle, so they
    /// survive a reinstall.
    private var installRoot: URL {
        AppInfo.supportDir.appendingPathComponent("Sidekicks", isDirectory: true)
    }

    /// One JSON manifest, plus images. Nothing here is executable and nothing here is a container
    /// that could hold something executable.
    private static let allowedExtensions: Set<String> = ["png", "json"]
    private static let manifestName = "kit.json"
    /// Generous for a character sheet, mean for a delivery mechanism.
    private static let maxFileBytes = 8 * 1024 * 1024
    private static let maxFiles = 64
    private static let maxKitBytes = 32 * 1024 * 1024

    private init() {
        reload()
    }

    // MARK: - Reading

    func reload() {
        var found = builtIns()
        let fm = FileManager.default
        try? fm.createDirectory(at: installRoot, withIntermediateDirectories: true)
        let entries = (try? fm.contentsOfDirectory(
            at: installRoot, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for entry in entries {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let kit = load(from: entry) else { continue }
            found.append(kit)
        }
        kits = found
        L("sidekicks: \(found.count) available")
    }

    /// Reads one installed folder. Tolerant on purpose: a folder holding nothing but `art.png` is
    /// a valid character.
    func load(from directory: URL, isBuiltIn: Bool = false) -> Sidekick? {
        let fm = FileManager.default
        let manifestURL = directory.appendingPathComponent(Self.manifestName)
        if let data = try? Data(contentsOf: manifestURL),
           var manifest = try? JSONDecoder().decode(Sidekick.Manifest.self, from: data) {
            // Drop any layer whose image is missing rather than refusing the whole character.
            manifest.layers = manifest.layers.filter {
                fm.fileExists(atPath: directory.appendingPathComponent($0.file).path)
            }
            guard !manifest.layers.isEmpty else { return nil }
            return Sidekick(manifest: manifest, directory: directory, isBuiltIn: isBuiltIn)
        }
        // No manifest: fall back to a single image, so "drop a PNG in a folder" works.
        let images = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.lowercased().hasSuffix(".png") }
            .sorted()
        guard let first = images.first else { return nil }
        var kit = Sidekick.singleImage(
            named: directory.lastPathComponent, file: first, directory: directory
        )
        kit.isBuiltIn = isBuiltIn
        return kit
    }

    private func builtIns() -> [Sidekick] {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("Sidekicks") else { return [] }
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        return entries.compactMap { load(from: $0, isBuiltIn: true) }
    }

    // MARK: - Installing

    enum InstallError: LocalizedError {
        case notAnArchive
        case tooLarge
        case noImages
        case alreadyExists(String)

        var errorDescription: String? {
            switch self {
            case .notAnArchive: return "这个文件打不开，可能不是一个 kit"
            case .tooLarge: return "这个 kit 太大了"
            case .noImages: return "里面没有找到任何图片"
            case .alreadyExists(let name): return "已经装过「\(name)」了"
            }
        }
    }

    /// Installs a `.hearokit` (a zip) or a plain folder of images.
    @discardableResult
    func install(from source: URL, replacing: Bool = false) throws -> Sidekick {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory
            .appendingPathComponent("hearokit-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }

        var payload = source
        var isDirectory: ObjCBool = false
        fm.fileExists(atPath: source.path, isDirectory: &isDirectory)
        if !isDirectory.boolValue {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            try Self.unzip(source, into: scratch)
            payload = scratch
        }

        let name = source.deletingPathExtension().lastPathComponent
        let destination = installRoot.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: destination.path) {
            guard replacing else { throw InstallError.alreadyExists(name) }
            try? fm.removeItem(at: destination)
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        // The security boundary. Walk whatever came out of the archive, and copy out only files
        // that pass every check — by *basename*, so a path like `../../evil.png` lands as
        // `evil.png` inside the destination and can go nowhere else.
        var copied = 0
        var totalBytes = 0
        var sawImage = false
        let walker = fm.enumerator(
            at: payload, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        while let url = walker?.nextObject() as? URL {
            guard copied < Self.maxFiles, totalBytes < Self.maxKitBytes else { throw InstallError.tooLarge }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            // A symlink in a downloaded archive has no legitimate purpose here and several
            // illegitimate ones.
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
            let ext = url.pathExtension.lowercased()
            guard Self.allowedExtensions.contains(ext) else { continue }
            let size = values?.fileSize ?? 0
            guard size <= Self.maxFileBytes else { throw InstallError.tooLarge }
            // Only the manifest may be JSON; a kit has no reason to carry other JSON files, and
            // allowing them invites parsers we have not written.
            let base = url.lastPathComponent
            if ext == "json", base.lowercased() != Self.manifestName { continue }
            if ext == "png" {
                guard isRealPNG(url) else { continue }
                sawImage = true
            }
            try? fm.removeItem(at: destination.appendingPathComponent(base))
            try fm.copyItem(at: url, to: destination.appendingPathComponent(base))
            copied += 1
            totalBytes += size
        }

        guard sawImage else {
            try? fm.removeItem(at: destination)
            throw InstallError.noImages
        }

        // A Shimeji set brings thousands of existing characters and none of our manifest. Write one
        // rather than leaning on the "first PNG alphabetically" fallback: that picks shime1.png by
        // luck of string sorting, and it would place a full-length figure uncropped.
        if !fm.fileExists(atPath: destination.appendingPathComponent(Self.manifestName).path),
           ShimejiImport.looksLikeShimeji(destination),
           let generated = ShimejiImport.manifest(for: destination, name: name),
           let data = try? JSONEncoder().encode(generated) {
            writePrivately(data, to: destination.appendingPathComponent(Self.manifestName))
            L("read \(name) as a Shimeji set — generated a manifest, crop \(generated.crop ?? [])")
        }
        guard let kit = load(from: destination) else {
            try? fm.removeItem(at: destination)
            throw InstallError.noImages
        }
        reload()
        L("installed sidekick \"\(kit.manifest.name)\" (\(copied) files)")
        return kit
    }

    func remove(_ kit: Sidekick) {
        guard !kit.isBuiltIn else { return }
        try? FileManager.default.removeItem(at: kit.directory)
        reload()
    }

    func revealInFinder() {
        try? FileManager.default.createDirectory(at: installRoot, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([installRoot])
    }

    // MARK: - Plumbing

    /// `ditto` rather than a zip library: it ships with macOS, it is what build.sh already uses to
    /// make archives, and it keeps this file free of a dependency the project does not have.
    /// Shared with the Live2D importer, which extracts the same kind of archive under the same
    /// rule: `ditto --noqtn` and nothing that can follow a link out of the destination.
    static func unzip(_ archive: URL, into directory: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = ["-x", "-k", "--noqtn", archive.path, directory.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw InstallError.notAnArchive }
    }

    /// Checks the file really is a PNG rather than something wearing the extension. Cheap, and it
    /// keeps anything that is not an image out of the install directory entirely.
    private func isRealPNG(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard let head = try? handle.read(upToCount: signature.count) else { return false }
        return Array(head) == signature
    }
}
