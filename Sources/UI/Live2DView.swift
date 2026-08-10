import SwiftUI
import WebKit

/// Serves one directory to the WebView, and refuses to serve anything else.
///
/// The page asks for `model/Hiyori/Hiyori.moc3` and gets the file of that name inside the bundle
/// directory. Paths are resolved and then checked to still be inside that directory, so `..` in a
/// URL cannot walk out of it — the page is ours today, but a character pack is not, and a renderer
/// that can be talked into reading arbitrary files is a very short step from one that does.
private final class FileServer: NSObject, WKURLSchemeHandler {
    private let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
        super.init()
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(Failure.notFound) }
        let relative = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let file = root.appendingPathComponent(relative).standardizedFileURL
        guard file.path.hasPrefix(root.path), let data = try? Data(contentsOf: file) else {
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
    /// Directory holding `pet.html`, `lib/` and `model/`.
    let bundle: URL
    /// 0…1, newest sample. Drives the mouth.
    var level: CGFloat

    /// The scheme the page is served under. Anything but file://, which is the point.
    static let scheme = "hearolive2d"

    func makeCoordinator() -> Bridge { Bridge() }

    /// Carries the page's console straight into the app's log.
    ///
    /// A WebView fails behind glass: the only evidence is whatever the page manages to draw, and a
    /// page that failed early draws nothing. Screenshotting a blank rectangle and guessing is how
    /// the last hour went; a message handler turns it back into a log line.
    final class Bridge: NSObject, WKScriptMessageHandler {
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            L("live2d: \(message.body)")
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = false
        config.userContentController.add(context.coordinator, name: "log")
        // Served under a custom scheme rather than file://.
        //
        // A file:// page cannot XHR its siblings — WebKit blocks it and reports HTTP status 0,
        // which is what stopped the model from loading. The usual workaround is to flip
        // `allowFileAccessFromFileURLs` through KVC on a private preference; that turns off a
        // security boundary process-wide to fix one fetch. A scheme handler is the supported answer:
        // same directory, ordinary origin rules, no switch thrown.
        config.setURLSchemeHandler(FileServer(root: bundle), forURLScheme: Self.scheme)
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

        if let url = URL(string: "\(Self.scheme)://local/pet.html") {
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        // One number crossing the bridge per frame. Anything richer belongs on the JavaScript side,
        // where it can be interpolated without a round trip.
        web.evaluateJavaScript("window.__setLevel && window.__setLevel(\(Double(level)))")
    }
}
