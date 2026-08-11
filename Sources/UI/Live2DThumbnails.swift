import AppKit
import Combine
import WebKit

/// Still pictures of the Live2D characters, so a picker can show all of them at once.
///
/// A grid of live models is not an option: each one is a WebGL context, and seven of them running
/// side by side for a window that is open for twenty seconds is a lot of machinery to look at a
/// row of faces. So every character gets one picture, rendered once and kept — and the *selected*
/// cell is live, which is the only one where motion is part of the decision.
///
/// Rendered by the real renderer rather than exported by hand. A thumbnail that came from anywhere
/// else is a promise about what the character looks like; this one is the character.
@MainActor
final class Live2DThumbnails: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let shared = Live2DThumbnails()

    private var directory: URL {
        Live2DView.assets.appendingPathComponent("thumbnails", isDirectory: true)
    }

    private var web: WKWebView?
    private var pending: [String] = []
    private var current: String?
    private var timeout: DispatchWorkItem?
    /// Bumped when a picture lands, so SwiftUI redraws a grid that was showing a placeholder.
    @Published private(set) var generation = 0
    /// How many characters are still being prepared, and how many the run started with. Shown as a
    /// progress bar: this takes twenty seconds the first time, and twenty silent seconds reads as a
    /// window that is broken rather than one that is working.
    @Published private(set) var remaining = 0
    @Published private(set) var total = 0

    private override init() { super.init() }

    func image(for model: String) -> NSImage? {
        NSImage(contentsOf: url(for: model))
    }

    private func url(for model: String) -> URL {
        directory.appendingPathComponent("\(model).png")
    }

    /// Render whatever is missing, one at a time.
    ///
    /// Sequential on purpose: this exists precisely because several WebGL contexts at once is the
    /// thing to avoid, and generating them in parallel would do exactly that while claiming to
    /// prevent it.
    func ensure(_ models: [String]) {
        guard Live2DView.isAvailable else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let missing = models.filter { !FileManager.default.fileExists(atPath: url(for: $0).path) }
        guard !missing.isEmpty else { return }
        pending.append(contentsOf: missing.filter { !pending.contains($0) && $0 != current })
        total = pending.count + (current == nil ? 0 : 1)
        remaining = total
        startNext()
    }

    private func startNext() {
        guard current == nil, !pending.isEmpty else { return }
        let model = pending.removeFirst()
        current = model

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "snapshot")
        // The page also posts to these two; without them registered it throws on every call and the
        // console bridge takes the failure instead of the snapshot.
        config.userContentController.add(self, name: "log")
        config.userContentController.add(self, name: "figure")
        config.setURLSchemeHandler(
            Live2DView.fileServer(), forURLScheme: Live2DView.scheme
        )
        // Off-screen but real: a zero-sized or unattached WebView never lays out, never renders, and
        // hands back a blank picture with no error to say why.
        //
        // Twice the size it looks like it needs. A WebView with no window has no backing scale
        // factor, so it renders at 1x however good the display is — and the trimmed result came out
        // around 140x276 for a cell that wants 296x288 on Retina. Every Live2D thumbnail was being
        // enlarged, which is exactly what "why does this look blurry" means.
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 720), configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        self.web = web

        let wanted = model.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? model
        if let url = URL(string: "\(Live2DView.scheme)://local/pet.html?model=\(wanted)&snapshot=1") {
            web.load(URLRequest(url: url))
        }

        // A model that fails to load would otherwise stall the queue for ever, and the symptom is a
        // grid that is permanently half empty.
        let bail = DispatchWorkItem { [weak self] in
            L("live2d thumbnail timed out: \(model)")
            self?.finish()
        }
        timeout = bail
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: bail)
    }

    private func finish() {
        timeout?.cancel()
        timeout = nil
        web = nil
        current = nil
        generation += 1
        remaining = max(0, remaining - 1)
        if pending.isEmpty { total = 0; remaining = 0 }
        startNext()
    }

    /// Trim fully transparent margins. Returns nil when the image cannot be read, in which case
    /// the untrimmed original is kept — a slightly small thumbnail beats no thumbnail.
    private static func trimmed(_ data: Data) -> Data? {
        guard let source = NSBitmapImageRep(data: data) else { return nil }
        let w = source.pixelsWide, h = source.pixelsHigh
        guard w > 0, h > 0, let cg = source.cgImage else { return nil }

        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w where pixels[row + x * 4 + 3] > 8 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let pad = 4
        let rect = CGRect(
            x: max(0, minX - pad), y: max(0, minY - pad),
            width: min(w - max(0, minX - pad), maxX - minX + 1 + pad * 2),
            height: min(h - max(0, minY - pad), maxY - minY + 1 + pad * 2)
        )
        guard let cut = cg.cropping(to: rect) else { return nil }
        return NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:])
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "snapshot", let model = current else {
            if message.name == "log" { L("live2d: \(message.body)") }
            return
        }
        defer { finish() }
        guard let text = message.body as? String,
              let comma = text.firstIndex(of: ","),
              let data = Data(base64Encoded: String(text[text.index(after: comma)...])) else {
            L("live2d thumbnail: unreadable snapshot for \(model)")
            return
        }
        // Cropped to the character before it is kept. The snapshot is a whole 300x340 canvas with
        // the figure filling 80% of it, so a grid of raw snapshots shows every Live2D character
        // noticeably smaller than the ones drawn in Canvas — same cell, different apparent size,
        // and the difference is margin nobody asked for. Third time today this measurement has been
        // the answer: Shimeji sprites, Cubism framing, and now this.
        let cropped = Self.trimmed(data) ?? data
        try? cropped.write(to: url(for: model))
        // Sampled while the picture is fresh, so choosing a character later costs nothing at all.
        // Preparing both in one pass is the difference between "set it up once" and "it does a
        // little work every time you touch it".
        CharacterPalette.prepare(Builtin.live2dPrefix + model)
        L("live2d thumbnail written: \(model)")
    }
}
