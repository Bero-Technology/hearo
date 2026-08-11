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
        /// A picture of the character from Live2D's own gallery, when one could be matched.
        var preview: URL?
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
    private static let gallery = URL(string: "https://www.live2d.com/en/learn/sample/")!

    /// Everything on offer. Throws rather than returning an empty list on a network failure: "there
    /// are no characters" and "we could not ask" need different words on screen.
    static func fetch() async throws -> [Entry] {
        var request = URLRequest(url: script)
        request.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: request)
        var entries = parse(String(decoding: data, as: UTF8.self))

        // Pictures, matched in afterwards. A column of names is a list with the one thing you
        // actually need to know left out — "Natori" and "Rice" are not descriptions of anybody.
        // Failing to find a picture is fine and stays quiet; the download list still works.
        if let art = try? await previews() {
            entries = entries.map { entry in
                var copy = entry
                copy.preview = match(entry.id, in: art)
                return copy
            }
        }
        return entries
    }

    /// Gallery slug → picture, scraped from the page that lists the samples.
    static func previews() async throws -> [String: URL] {
        var request = URLRequest(url: gallery)
        request.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: request)
        return parsePreviews(String(decoding: data, as: UTF8.self))
    }

    static func parsePreviews(_ html: String) -> [String: URL] {
        guard let link = try? NSRegularExpression(
            pattern: #"<a[^>]+href="[^"]*?/sample/([a-z0-9_\-]+)/"[^>]*>(.*?)</a>"#,
            options: [.dotMatchesLineSeparators]
        ), let image = try? NSRegularExpression(
            pattern: #"(?:data-src|src)="([^"]+\.(?:png|jpg|webp))""#
        ) else { return [:] }

        var found: [String: URL] = [:]
        let full = NSRange(html.startIndex..., in: html)
        for m in link.matches(in: html, range: full) {
            guard let slugRange = Range(m.range(at: 1), in: html),
                  let innerRange = Range(m.range(at: 2), in: html) else { continue }
            let slug = String(html[slugRange])
            guard found[slug] == nil else { continue }
            let inner = String(html[innerRange])
            let innerFull = NSRange(inner.startIndex..., in: inner)
            guard let i = image.firstMatch(in: inner, range: innerFull),
                  let urlRange = Range(i.range(at: 1), in: inner),
                  let url = URL(string: String(inner[urlRange])) else { continue }
            found[slug] = url
        }
        return found
    }

    /// Which gallery picture belongs to which download id.
    ///
    /// The two lists do not share names: the archive is `hiyori`, the page is `momose-hiyori`. So
    /// they are matched by containment — and then by the *closest length*, because "longest match"
    /// hands `haru` the picture of `haru-greeter`, which is a different character in a different
    /// pose. A wrong picture is worse than no picture: no picture says "we do not know", a wrong one
    /// says something false about what you are about to download.
    static func match(_ id: String, in previews: [String: URL]) -> URL? {
        let target = normalise(id)
        let candidates = previews.keys.filter { slug in
            let s = normalise(slug)
            return s == target || s.contains(target) || target.contains(s)
        }
        guard !candidates.isEmpty else { return nil }
        let best = candidates.min { a, b in
            let na = normalise(a), nb = normalise(b)
            if (na == target) != (nb == target) { return na == target }
            return abs(na.count - target.count) < abs(nb.count - target.count)
        }
        return best.flatMap { previews[$0] }
    }

    private static func normalise(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "_", with: "-")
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
