import Foundation

/// The list of characters Live2D gives away, fetched from Live2D.
///
/// I said this was not possible and I was wrong. The sample pages carry no `.zip` links in their
/// HTML — I grepped for those, found none, and stopped — but the download button is built by
/// `sample-data/js/download.js`, and that file is a plain table of id → archive path. Reading their
/// own published table is not guessing at URLs; it is the same list the buttons on their site use,
/// so it stays right when they change it.
///
/// Fetched at the moment somebody opens the list rather than baked in. A copy compiled into the app
/// is a copy that goes stale, and the failure mode of a stale download URL is a confusing error
/// months later rather than an empty list today.
enum Live2DCatalog {
    struct Entry: Identifiable, Equatable {
        let id: String
        /// Absolute URL of the archive.
        let url: URL
        /// The name as it will appear once installed is not knowable until it is unpacked, so the
        /// catalogue's own id is what the list shows.
        var title: String {
            id.replacingOccurrences(of: "_", with: " ")
                .split(separator: " ")
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: " ")
        }
    }

    private static let script = URL(string: "https://cubism.live2d.com/sample-data/js/download.js")!
    private static let base = "https://cubism.live2d.com/sample-data/bin/"

    /// Everything on offer. Throws rather than returning an empty list on a network failure: "there
    /// are no characters" and "we could not ask" need different words on screen.
    static func fetch() async throws -> [Entry] {
        var request = URLRequest(url: script)
        request.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: request)
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// Pull `id: { models: [ { lang, url } ] }` back out of the script.
    ///
    /// Split out and non-private so it can be tested against a captured copy: a parser for someone
    /// else's file is exactly the thing that breaks silently when they reformat it.
    static func parse(_ source: String) -> [Entry] {
        let block = try? NSRegularExpression(
            pattern: #"(\w+)\s*:\s*\{\s*models\s*:\s*\[(.*?)\]\s*\}"#, options: [.dotMatchesLineSeparators]
        )
        let pair = try? NSRegularExpression(pattern: #"lang\s*:\s*"(\w+)"\s*,\s*url\s*:\s*"([^"]+)""#)
        guard let block, let pair else { return [] }

        let full = NSRange(source.startIndex..., in: source)
        var entries: [Entry] = []
        for match in block.matches(in: source, range: full) {
            guard let idRange = Range(match.range(at: 1), in: source),
                  let listRange = Range(match.range(at: 2), in: source) else { continue }
            let id = String(source[idRange])
            let list = String(source[listRange])

            var byLanguage: [String: String] = [:]
            let listRangeNS = NSRange(list.startIndex..., in: list)
            for p in pair.matches(in: list, range: listRangeNS) {
                guard let l = Range(p.range(at: 1), in: list),
                      let u = Range(p.range(at: 2), in: list) else { continue }
                byLanguage[String(list[l])] = String(list[u])
            }
            // English where it exists, Japanese otherwise. The difference is the bundled
            // documentation, not the model.
            guard let path = byLanguage["en"] ?? byLanguage["ja"] ?? byLanguage.values.first,
                  let url = URL(string: base + path) else { continue }
            entries.append(Entry(id: id, url: url))
        }
        return entries.sorted { $0.id < $1.id }
    }
}
