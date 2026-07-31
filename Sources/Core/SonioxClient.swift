import Foundation

/// Soniox realtime speech-to-text over WebSocket.
///
/// Same service the audio_note web app uses, but talking raw PCM instead of WebM/MediaRecorder:
/// no container muxing, no browser, lower latency. Protocol (verified against the live API):
///   1. connect to wss://stt-rt.soniox.com/transcribe-websocket
///   2. first text frame = JSON config
///   3. binary frames = raw audio
///   4. empty text frame = end of stream; server replies with `finished: true`
///
/// Audio recorded before the socket opens is buffered and flushed on open, so pressing the
/// hotkey and talking immediately never drops the first words.
final class SonioxClient: NSObject, URLSessionWebSocketDelegate {
    enum Update {
        case opened
        /// Confirmed text so far, plus the still-changing tail.
        case text(final: String, partial: String)
        case finished(final: String)
        case failure(String)
    }

    /// Delivered on the main queue.
    var onUpdate: ((Update) -> Void)?

    private let endpoint = URL(string: "wss://stt-rt.soniox.com/transcribe-websocket")!
    private let queue = DispatchQueue(label: "\(AppInfo.bundleID).soniox")

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var payload: [String: Any] = [:]
    private var pendingTerms: [String] = []

    private var isOpen = false
    private var isDone = false
    private var finishRequested = false
    private var pending: [Data] = []
    private var pendingBytes = 0
    /// ~12s of 16k mono s16le, enough to cover any plausible connect delay.
    private let pendingLimit = 16_000 * 2 * 12

    private var finalText = ""
    private var partialText = ""

    // MARK: - Lifecycle

    struct Request {
        var apiKey: String
        var model: String
        var languages: [String]
        var endpointDetection: Bool
        /// Biases decoding toward these exact spellings — see Vocabulary.
        var terms: [String] = []
        var contextText: String = ""
    }

    func connect(_ request: Request) {
        var payload: [String: Any] = [
            "api_key": request.apiKey,
            "model": request.model,
            "audio_format": "pcm_s16le",
            "sample_rate": 16_000,
            "num_channels": 1,
            "language_hints": request.languages,
            "enable_endpoint_detection": request.endpointDetection,
            // Dictation is single-speaker; both of these only add latency and noise here.
            "enable_speaker_diarization": false,
            "enable_language_identification": false,
        ]

        var context: [String: Any] = [:]
        if !request.terms.isEmpty { context["terms"] = request.terms }
        let notes = request.contextText.trimmed
        if !notes.isEmpty { context["text"] = String(notes.prefix(Vocabulary.contextTextLimit)) }
        if !context.isEmpty { payload["context"] = context }
        queue.async {
            self.payload = payload
            self.pendingTerms = request.terms
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.waitsForConnectivity = false
            let delegateQueue = OperationQueue()
            delegateQueue.maxConcurrentOperationCount = 1
            delegateQueue.underlyingQueue = self.queue
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
            self.session = session
            let task = session.webSocketTask(with: self.endpoint)
            self.task = task
            task.resume()
            self.receiveNext()
        }
    }

    /// Adds terms after connect() but before the socket opens.
    ///
    /// Reading the screen takes ~10ms and the TLS handshake takes ~250ms, so screen-derived
    /// terms can be gathered *after* we start connecting and still make the config frame.
    /// Arriving late is harmless: they are simply dropped for that session.
    func supplementTerms(_ extra: [String]) {
        queue.async {
            guard !self.isDone, !self.isOpen, !extra.isEmpty else { return }
            self.pendingTerms.append(contentsOf: extra)
        }
    }

    func send(_ pcm: Data) {
        queue.async {
            guard !self.isDone else { return }
            // Buffers even before connect() is called, so resolving a credential from a token
            // endpoint costs a round trip of latency but never a word.
            if self.isOpen, let task = self.task {
                task.send(.data(pcm)) { if let e = $0 { L("audio send failed: \(e.localizedDescription)") } }
            } else if self.pendingBytes < self.pendingLimit {
                self.pending.append(pcm)
                self.pendingBytes += pcm.count
            }
        }
    }

    /// Tell Soniox we are done talking. `finished` (or the caller's timeout) follows.
    func finish() {
        queue.async {
            guard !self.isDone else { return }
            self.finishRequested = true
            guard self.isOpen, let task = self.task else { return }
            task.send(.string("")) { if let e = $0 { L("EOS send failed: \(e.localizedDescription)") } }
        }
    }

    func cancel() {
        queue.async { self.teardown() }
    }

    private func teardown() {
        guard !isDone else { return }
        isDone = true
        pending.removeAll()
        pendingBytes = 0
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        // URLSession keeps a strong reference to its delegate until invalidated.
        session?.finishTasksAndInvalidate()
        session = nil
    }

    // MARK: - Socket plumbing

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol negotiated: String?
    ) {
        guard !isDone, let task else { return }
        isOpen = true
        L("soniox socket open (flushing \(pendingBytes) buffered bytes, \(pendingTerms.count) terms)")
        var payload = self.payload
        if !pendingTerms.isEmpty {
            var context = payload["context"] as? [String: Any] ?? [:]
            // De-duplicate case-insensitively; Soniox charges context against a token budget.
            var seen = Set<String>()
            context["terms"] = pendingTerms.filter { seen.insert($0.lowercased()).inserted }
            payload["context"] = context
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let frame = String(data: data, encoding: .utf8) else {
            emit(.failure("配置序列化失败"))
            teardown()
            return
        }
        task.send(.string(frame)) { if let e = $0 { L("config send failed: \(e.localizedDescription)") } }
        for chunk in pending {
            task.send(.data(chunk)) { _ in }
        }
        pending.removeAll()
        pendingBytes = 0
        if finishRequested {
            task.send(.string("")) { _ in }
        }
        emit(.opened)
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        guard !isDone else { return }
        L("socket closed early (code \(closeCode.rawValue))")
        emit(.failure("连接已断开"))
        teardown()
    }

    private func receiveNext() {
        task?.receive { [weak self] result in
            guard let self, !self.isDone else { return }
            switch result {
            case .failure(let error):
                L("receive failed: \(error.localizedDescription)")
                self.emit(.failure("网络中断"))
                self.teardown()
            case .success(let message):
                switch message {
                case .string(let text): self.ingest(text)
                case .data(let data): self.ingest(String(decoding: data, as: UTF8.self))
                @unknown default: break
                }
                if !self.isDone { self.receiveNext() }
            }
        }
    }

    private func ingest(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if let code = object["error_code"] as? Int {
            let message = object["error_message"] as? String ?? "错误 \(code)"
            L("soniox error \(code): \(message)")
            emit(.failure(message))
            teardown()
            return
        }

        var partial = ""
        for token in object["tokens"] as? [[String: Any]] ?? [] {
            guard let text = token["text"] as? String else { continue }
            // Soniox emits control tags such as <end> inline; they are not words.
            let clean = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            guard !clean.isEmpty else { continue }
            if token["is_final"] as? Bool == true {
                finalText += clean
            } else {
                partial += clean
            }
        }
        partialText = partial

        if object["finished"] as? Bool == true {
            L("soniox finished, \(finalText.count + partialText.count) chars")
            emit(.finished(final: (finalText + partialText)))
            teardown()
        } else {
            emit(.text(final: finalText, partial: partialText))
        }
    }

    private func emit(_ update: Update) {
        let handler = onUpdate
        DispatchQueue.main.async { handler?(update) }
    }
}
