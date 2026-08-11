import SwiftUI
import WebKit

/// Serves one directory to the WebView, and refuses to serve anything else.
///
/// The page asks for `model/Hiyori/Hiyori.moc3` and gets the file of that name inside the bundle
/// directory. Paths are resolved and then checked to still be inside that directory, so `..` in a
/// URL cannot walk out of it — the page is ours today, but a character pack is not, and a renderer
/// that can be talked into reading arbitrary files is a very short step from one that does.
private final class FileServer: NSObject, WKURLSchemeHandler {
    /// Searched in order. Two of them, because the page and what it renders have different owners:
    /// `pet.html` is ours and lives in the app bundle where it is versioned with the code, while the
    /// Cubism runtime and the characters are downloaded per-machine and must never be committed.
    private let roots: [URL]

    init(roots: [URL]) {
        self.roots = roots.map(\.standardizedFileURL)
        super.init()
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(Failure.notFound) }
        let relative = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var found: (URL, Data)?
        for root in roots {
            let file = root.appendingPathComponent(relative).standardizedFileURL
            // Resolved first, then checked to still be inside the root, so `..` in a URL cannot walk
            // out of it. The page is ours today; a character pack downloaded from a stranger is not.
            guard file.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: file) else { continue }
            found = (file, data)
            break
        }
        guard let (file, data) = found else {
            L("live2d: 404 \(relative)")
            return task.didFailWithError(Failure.notFound)
        }
        let response = URLResponse(
            url: url, mimeType: Self.mime(for: file.pathExtension.lowercased()),
            expectedContentLength: data.count, textEncodingName: nil
        )
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    /// Enough types for a Live2D bundle. A wrong MIME on the JSON is silently fatal — the runtime
    /// parses by content type, not by extension.
    private static func mime(for ext: String) -> String {
        switch ext {
        case "html": return "text/html"
        case "js": return "text/javascript"
        case "json": return "application/json"
        case "png": return "image/png"
        case "moc3", "mtn", "motion3": return "application/octet-stream"
        default: return "application/octet-stream"
        }
    }

    enum Failure: Error { case notFound }
}

/// A Live2D model rendered by the Cubism Web runtime inside a transparent `WKWebView`.
///
/// The Web SDK rather than the Native one, deliberately. Native Cubism is a C++ framework built
/// with CMake plus a closed-source prebuilt Core binary, and adopting it would turn this app from
/// "zero dependencies, one swiftc call, 881KB" into a project with a build system. The Web runtime
/// is the same renderer reached through JavaScript: no bridge to write, no toolchain to add, and a
/// spike that fails costs one HTML file instead of a week.
///
/// What it buys is the thing sprite frames cannot do. A Live2D model is a mesh driven by *named
/// parameters* — `ParamMouthOpenY`, `ParamAngleZ`, `ParamBreath` — so a voice level maps onto a
/// mouth directly instead of picking the nearest of three drawn frames. That is the entire reason
/// to want it for a dictation app.
///
/// The known cost, stated up front: a WebView is heavier than a `Canvas`, and this one runs a
/// WebGL context for as long as the pet is on screen.
struct Live2DView: NSViewRepresentable {
    /// Which character, by folder name under `model/`.
    let model: String
    /// 0…1, newest sample. Drives the mouth.
    var level: CGFloat
    /// Where the character actually lands inside the view, in unit coordinates. The window is a
    /// rectangle and a character is not; without this the pet swallows clicks in its own empty
    /// corners.
    var onFigureBox: ((CGRect) -> Void)?

    /// Where the downloaded runtime and characters live. Written by Tools/fetch-live2d.sh.
    static var assets: URL {
        AppInfo.supportDir.appendingPathComponent("Live2D", isDirectory: true)
    }

    /// Our page, versioned alongside the code that drives it.
    static var page: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("live2d", isDirectory: true)
    }

    /// The characters this machine actually has, either generation.
    static func installedModels() -> [String] {
        let dir = assets.appendingPathComponent("model", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { manifest(for: $0) != nil }.sorted()
    }

    /// Cubism 3+ names its manifest `x.model3.json`; Cubism 2 names it `x.model.json`. Checked in
    /// that order because a folder holding both is a modern model with a legacy leftover.
    static func manifest(for model: String) -> (path: String, legacy: Bool)? {
        let dir = assets.appendingPathComponent("model", isDirectory: true)
            .appendingPathComponent(model, isDirectory: true)
        let modern = dir.appendingPathComponent("\(model).model3.json")
        if FileManager.default.fileExists(atPath: modern.path) { return (modern.path, false) }
        let legacy = dir.appendingPathComponent("\(model).model.json")
        if FileManager.default.fileExists(atPath: legacy.path) { return (legacy.path, true) }
        return nil
    }

    /// Whether the Cubism 2 runtime is present. It is never downloaded by this project — see the
    /// comment in pet.html — so a legacy model can be installed and still be unplayable.
    static var hasLegacyRuntime: Bool {
        FileManager.default.fileExists(atPath: assets.appendingPathComponent("lib/live2d.min.js").path)
    }

    static var isAvailable: Bool {
        FileManager.default.fileExists(
            atPath: assets.appendingPathComponent("lib/live2dcubismcore.min.js").path
        ) && page != nil
    }

    /// The scheme the page is served under. Anything but file://, which is the point.
    static let scheme = "hearolive2d"

    /// The page URL that renders one character.
    ///
    /// One function because there are two callers. The thumbnail grid built its own URL and left
    /// `legacy` off it — so a Cubism 2 character animated fine on the desktop and came out as an
    /// empty cell in the picker, without even the line telling you which file is missing. Same
    /// mistake as the screen the pet lands on: a question answered in two places eventually gets
    /// two answers.
    static func pageURL(model: String, snapshot: Bool = false) -> URL? {
        let wanted = model.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? model
        var query = "model=\(wanted)"
        if manifest(for: model)?.legacy == true { query += "&legacy=1" }
        if snapshot { query += "&snapshot=1" }
        return URL(string: "\(scheme)://local/pet.html?\(query)")
    }

    /// Shared with the thumbnail renderer, which loads the same page from the same two roots.
    static func fileServer() -> WKURLSchemeHandler {
        FileServer(roots: [page, assets].compactMap { $0 })
    }

    func makeCoordinator() -> Bridge {
        let bridge = Bridge()
        bridge.onFigureBox = onFigureBox
        return bridge
    }

    /// Carries the page's console straight into the app's log.
    ///
    /// A WebView fails behind glass: the only evidence is whatever the page manages to draw, and a
    /// page that failed early draws nothing. Screenshotting a blank rectangle and guessing is how
    /// the last hour went; a message handler turns it back into a log line.
    final class Bridge: NSObject, WKScriptMessageHandler {
        var onFigureBox: ((CGRect) -> Void)?
        /// Which character the page is currently showing. SwiftUI reuses the same WebView when the
        /// model changes and calls updateNSView, not makeNSView — so without remembering this,
        /// picking a different character updated nothing and the old one stayed on screen.
        var loaded: String?

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "figure", let box = message.body as? [String: Double] {
                guard let x = box["x"], let y = box["y"], let w = box["w"], let h = box["h"],
                      w > 0, h > 0 else { return }
                onFigureBox?(CGRect(x: x, y: y, width: w, height: h))
                return
            }
            L("live2d: \(message.body)")
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = false
        config.userContentController.add(context.coordinator, name: "log")
        config.userContentController.add(context.coordinator, name: "figure")
        // Served under a custom scheme rather than file://.
        //
        // A file:// page cannot XHR its siblings — WebKit blocks it and reports HTTP status 0,
        // which is what stopped the model from loading. The usual workaround is to flip
        // `allowFileAccessFromFileURLs` through KVC on a private preference; that turns off a
        // security boundary process-wide to fix one fetch. A scheme handler is the supported answer:
        // same directory, ordinary origin rules, no switch thrown.
        config.setURLSchemeHandler(Self.fileServer(), forURLScheme: Self.scheme)
        // Injected before the page's own scripts so nothing that fails at load time is missed.
        config.userContentController.addUserScript(WKUserScript(
            source: """
            (function () {
              const send = (kind, args) => {
                try {
                  webkit.messageHandlers.log.postMessage(
                    kind + ': ' + args.map(a => {
                      if (a instanceof Error) return a.name + ': ' + a.message;
                      if (typeof a === 'object') { try { return JSON.stringify(a); } catch (e) { return String(a); } }
                      return String(a);
                    }).join(' ')
                  );
                } catch (e) {}
              };
              ['log', 'warn', 'error'].forEach(k => {
                const original = console[k].bind(console);
                console[k] = (...a) => { send(k, a); original(...a); };
              });
              window.addEventListener('error', e =>
                send('error', [e.error || e.message, '@', e.filename + ':' + e.lineno]));
              window.addEventListener('unhandledrejection', e => send('reject', [e.reason]));
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        let web = WKWebView(frame: .zero, configuration: config)
        // Transparent all the way down. Without both of these the pet sits on an opaque white
        // rectangle, which on a desktop reads as a broken window rather than as a character.
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        // The page is ours and shows a character; there is nothing to select, scroll or right-click
        // into a web inspector.
        web.allowsMagnification = false

        load(model, into: web, coordinator: context.coordinator)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        // The character can change under a view that is being reused. Reload before anything else,
        // or the level goes on driving the mouth of the character somebody just replaced.
        if context.coordinator.loaded != model {
            load(model, into: web, coordinator: context.coordinator)
            return
        }
        // One number crossing the bridge per frame. Anything richer belongs on the JavaScript side,
        // where it can be interpolated without a round trip.
        web.evaluateJavaScript("window.__setLevel && window.__setLevel(\(Double(level)))")
    }

    private func load(_ model: String, into web: WKWebView, coordinator: Bridge) {
        coordinator.loaded = model
        guard let url = Self.pageURL(model: model) else { return }
        web.load(URLRequest(url: url))
    }
}
