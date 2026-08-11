import Foundation

/// Bring a character in from a folder or an archive someone downloaded.
///
/// Two kinds arrive through the same door because a person choosing "导入角色…" does not think of
/// themselves as choosing a *format*: a Live2D model is a folder with a `.model3.json` in it, and a
/// `.hearokit` is images plus a manifest. Which one it is, is something the file can answer.
///
/// The same rule as the kit installer applies, for the same reason: a character comes from someone
/// you do not know. Only files that are recognised by extension are copied out, and only into a
/// directory named after the model — an archive can contain whatever it likes and nothing but the
/// pieces of a character will ever land.
@MainActor
enum CharacterImport {
    enum Failure: LocalizedError {
        case unreadable
        case notACharacter
        case alreadyThere(String)

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return "这个文件打不开。"
            case .notACharacter:
                return "里面没找到 Live2D 模型（*.model3.json），也不像一个角色包。"
            case .alreadyThere(let name):
                return "已经有一个叫「\(name)」的角色了。先在角色目录里删掉它，或者换个文件夹名。"
            }
        }
    }

    /// Live2D models and their pieces. Motion and physics files come along because a model that
    /// loads without them renders as a statue.
    private static let allowed: Set<String> = [
        "model3", "moc3", "png", "json", "motion3", "physics3", "pose3", "cdi3", "userdata3", "exp3",
        // Cubism 2: a different mesh extension and a different set of sidecars.
        "model", "mtn", "exp", "physics", "pose",
    ]
    private static let maxFileBytes = 32 * 1024 * 1024
    private static let maxTotalBytes = 256 * 1024 * 1024

    /// Download an official sample and install it.
    ///
    /// Same door as a local file once the bytes are here: the only difference between "I downloaded
    /// this" and "the app downloaded it" is who waited.
    static func download(_ entry: Live2DCatalog.Entry) async throws -> String {
        var request = URLRequest(url: entry.url)
        request.timeoutInterval = 120
        let (temp, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure.unreadable
        }
        // Renamed before unpacking: the archive's own name is what the installed character ends up
        // being called when the model inside has no better one.
        let named = temp.deletingLastPathComponent().appendingPathComponent("\(entry.id).zip")
        try? FileManager.default.removeItem(at: named)
        try FileManager.default.moveItem(at: temp, to: named)
        defer { try? FileManager.default.removeItem(at: named) }
        return try install(from: named)
    }

    /// Returns the id to select, i.e. `live2d:Name` or the kit's own id.
    @discardableResult
    static func install(from source: URL) throws -> String {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory
            .appendingPathComponent("hearo-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }

        var payload = source
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory) else { throw Failure.unreadable }
        if !isDirectory.boolValue {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            try SidekickStore.unzip(source, into: scratch)
            payload = scratch
        }

        // Every model in there, not the first one. Live2D ships Tororo and Hijiki — two cats — in
        // one archive, and Epsilon comes as a free and a pro version side by side; taking only the
        // first would quietly throw away half of what someone downloaded.
        let manifests = findModel3(in: payload)
        if !manifests.isEmpty {
            var installed: [String] = []
            for manifest in manifests {
                if let id = try? installLive2D(manifest: manifest) { installed.append(id) }
            }
            guard let first = installed.first else { throw Failure.alreadyThere(manifests[0].lastPathComponent) }
            if installed.count > 1 { L("imported \(installed.count) characters from one archive") }
            return first
        }
        // Otherwise let the kit installer decide; it has its own, stricter rules.
        let kit = try SidekickStore.shared.install(from: source)
        return kit.id
    }

    private static func findModel3(in root: URL) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                   options: [.skipsHiddenFiles])
        while let url = walker?.nextObject() as? URL {
            let name = url.lastPathComponent.lowercased()
            // Both generations. A Cubism 2 model is `x.model.json`, and `.model3.json` also ends in
            // `.model.json` if you are careless about it — hence the explicit exclusion.
            if name.hasSuffix(".model3.json")
                || (name.hasSuffix(".model.json") && !name.hasSuffix(".model3.json")) {
                found.append(url)
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func installLive2D(manifest: URL) throws -> String {
        let fm = FileManager.default
        // The model's own name, taken from its manifest rather than from the folder someone
        // happened to unzip into: `Hiyori.model3.json` is what the runtime will look for, and a
        // directory named anything else makes it unloadable.
        let file = manifest.lastPathComponent
        let suffix = file.lowercased().hasSuffix(".model3.json") ? ".model3.json" : ".model.json"
        let name = String(file.dropLast(suffix.count))
        guard !name.isEmpty else { throw Failure.notACharacter }

        let destination = Live2DView.assets
            .appendingPathComponent("model", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: destination.path) { throw Failure.alreadyThere(name) }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        // Copied with its subdirectory structure intact, unlike the kit installer's flattening: a
        // model3.json refers to its textures and motions by relative path, and flattening them all
        // into one directory breaks every one of those references.
        let source = manifest.deletingLastPathComponent()
        var total = 0
        let walker = fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        while let url = walker?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
            guard suffixAllowed(url.lastPathComponent) else { continue }
            let size = values?.fileSize ?? 0
            guard size <= maxFileBytes, total + size <= maxTotalBytes else { break }
            let relative = url.path.replacingOccurrences(of: source.path + "/", with: "")
            let target = destination.appendingPathComponent(relative)
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(at: url, to: target)
            total += size
        }

        guard fm.fileExists(atPath: destination.appendingPathComponent("\(name)\(suffix)").path) else {
            try? fm.removeItem(at: destination)
            throw Failure.notACharacter
        }
        return Builtin.live2dPrefix + name
    }

    /// Matched on the *compound* suffix, because Cubism's are two-part: `Hiyori.physics3.json` is a
    /// physics file and `anything.json` is not necessarily anything.
    private static func suffixAllowed(_ filename: String) -> Bool {
        let lower = filename.lowercased()
        if lower.hasSuffix(".png") { return true }
        if lower.hasSuffix(".moc3") || lower.hasSuffix(".moc") { return true }
        return allowed.contains { lower.hasSuffix(".\($0).json") }
    }
}
