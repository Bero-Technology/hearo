import Foundation

/// The common shape of a speech-to-text backend, so DictationEngine does not care which one it has.
/// Every method may be called from the main thread; `onUpdate` is delivered on the main queue.
protocol Transcriber: AnyObject {
    var onUpdate: ((SonioxClient.Update) -> Void)? { get set }
    func connect(_ request: SonioxClient.Request)
    func supplementTerms(_ extra: [String])
    func send(_ pcm: Data)
    func finish()
    func cancel()
}

extension SonioxClient: Transcriber {}

/// ChatGPT's own dictation, the call the Codex desktop app makes when you press its microphone:
/// one recording in, one transcript out, signed in as the ChatGPT account in `~/.codex/auth.json`.
///
/// Unofficial. The route is not a published API and can change without notice, and it runs on a
/// personal ChatGPT login; Henry chose to accept that (2026-11-18) to stop paying Soniox for
/// dictation. Same request as github.com/wangnov/codex-asr.
///
/// What it gives up against Soniox: no partial text while you talk (the pill shows the waveform
/// only), no speaker labels, no vocabulary biasing. The Codex app keeps the token fresh; this
/// file only reads it.
final class ChatGPTClient: Transcriber {
    var onUpdate: ((SonioxClient.Update) -> Void)?

    private let endpoint = URL(string: "https://chatgpt.com/backend-api/transcribe")!
    private let queue = DispatchQueue(label: "\(AppInfo.bundleID).chatgpt")
    private var pcm = Data()
    private var isDone = false
    private var task: URLSessionDataTask?
    /// Ten minutes of 16 kHz mono s16le; past this a press is a mistake, not a sentence.
    private let byteLimit = 16_000 * 2 * 600

    func connect(_ request: SonioxClient.Request) {
        // Nothing to open: the audio goes up in one request at the end. Saying "opened" now moves
        // the pill from connecting to listening, which is the truth — the mic is recording.
        emit(.opened)
    }

    func supplementTerms(_ extra: [String]) {}

    func send(_ data: Data) {
        queue.async {
            guard !self.isDone, self.pcm.count < self.byteLimit else { return }
            self.pcm.append(data)
        }
    }

    func finish() {
        queue.async {
            guard !self.isDone else { return }
            // Under ~0.3 s there is no word in it, and the route answers very short clips unreliably.
            guard self.pcm.count > 16_000 * 2 * 3 / 10 else {
                self.isDone = true
                self.emit(.finished(final: ""))
                return
            }
            self.upload(Self.wav(self.pcm))
        }
    }

    func cancel() {
        queue.async {
            self.isDone = true
            self.task?.cancel()
            self.pcm = Data()
        }
    }

    // MARK: - Request

    private func upload(_ wav: Data) {
        let auth: Credentials
        do { auth = try Credentials.load() } catch {
            isDone = true
            emit(.failure((error as? Failure)?.message ?? "读不到 ChatGPT 登录"))
            return
        }
        let boundary = "hearo-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("Bearer \(auth.accessToken)", forHTTPHeaderField: "Authorization")
        if let account = auth.accountID { request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id") }
        request.setValue("Codex Desktop", forHTTPHeaderField: "originator")
        request.setValue("Codex Desktop/\(Self.codexVersion) (macos; \(Self.arch))", forHTTPHeaderField: "User-Agent")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"hearo.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let started = Date()
        let seconds = Double(pcm.count) / 32_000
        task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            self.queue.async {
                guard !self.isDone else { return }
                self.isDone = true
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                L(String(format: "chatgpt transcribe: %.1fs audio, HTTP %d in %.2fs",
                         seconds, status, Date().timeIntervalSince(started)))
                if let error {
                    self.emit(.failure("连不上 ChatGPT：\(error.localizedDescription)"))
                    return
                }
                switch status {
                case 200:
                    let text = (try? JSONSerialization.jsonObject(with: data ?? Data()) as? [String: Any])?["text"] as? String
                    self.emit(.finished(final: (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)))
                case 401, 403:
                    self.emit(.failure("ChatGPT 登录过期 · 打开一次 Codex app"))
                case 429:
                    self.emit(.failure("ChatGPT 限流了，稍后再试"))
                default:
                    let snippet = String(decoding: (data ?? Data()).prefix(120), as: UTF8.self)
                    L("chatgpt transcribe failed: \(snippet)")
                    self.emit(.failure("ChatGPT 转写失败 (\(status))"))
                }
            }
        }
        task?.resume()
    }

    private func emit(_ update: SonioxClient.Update) {
        DispatchQueue.main.async { self.onUpdate?(update) }
    }

    // MARK: - Credentials

    struct Failure: Error { let message: String }

    struct Credentials {
        let accessToken: String
        let accountID: String?

        static func load() throws -> Credentials {
            let home = ProcessInfo.processInfo.environment["CODEX_HOME"]
                ?? (NSHomeDirectory() as NSString).appendingPathComponent(".codex")
            let url = URL(fileURLWithPath: home).appendingPathComponent("auth.json")
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure(message: "没找到 ChatGPT 登录 · 先登录 Codex app")
            }
            let mode = (json["auth_mode"] ?? json["authMode"]) as? String
            if let mode, mode != "chatgpt", mode != "chatgpt_auth_tokens" {
                throw Failure(message: "Codex 用的是 API Key，不是 ChatGPT 登录")
            }
            let tokens = json["tokens"] as? [String: Any] ?? [:]
            guard let token = tokens["access_token"] as? String, !token.isEmpty else {
                throw Failure(message: "没找到 ChatGPT 登录 · 先登录 Codex app")
            }
            return Credentials(accessToken: token, accountID: tokens["account_id"] as? String)
        }
    }

    private static let codexVersion: String = {
        for path in ["/Applications/Codex.app", "/Applications/ChatGPT.app"] {
            if let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
               info["CFBundleIdentifier"] as? String == "com.openai.codex",
               let version = info["CFBundleShortVersionString"] as? String { return version }
        }
        return "26.1111.21308"
    }()

    private static var arch: String {
        #if arch(arm64)
        return "aarch64"
        #else
        return "x86_64"
        #endif
    }

    // MARK: - WAV

    /// 16 kHz mono s16le, the format AudioCapture already produces for Soniox.
    static func wav(_ pcm: Data) -> Data {
        func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        var d = Data("RIFF".utf8)
        d += le32(UInt32(36 + pcm.count))
        d += Data("WAVEfmt ".utf8)
        d += le32(16) + le16(1) + le16(1) + le32(16_000) + le32(32_000) + le16(2) + le16(16)
        d += Data("data".utf8)
        d += le32(UInt32(pcm.count))
        d += pcm
        return d
    }
}
