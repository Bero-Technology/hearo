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
    /// ~12s of 16k mono s16le, enough to cover any plausible connect delay — and, now, a
    /// reconnect. Audio keeps accumulating here whenever the socket is down, so a drop costs the
    /// gap only if it lasts longer than this.
    private let pendingLimit = 16_000 * 2 * 12

    private var finalText = ""
    private var partialText = ""

    /// Session bookkeeping. "没听到内容" has at least three causes — a microphone that produced
    /// nothing, a socket that died mid-sentence, and a press too short to contain speech — and
    /// until these are recorded the log cannot tell them apart.
    private var bytesSent = 0
    private var openedAt: Date?

    /// Text confirmed by *previous* connections. A reconnect starts a new Soniox session with an
    /// empty transcript, so what the old one had already committed has to be carried over here or
    /// the first half of the sentence disappears.
    private var carriedText = ""
    private var reconnects = 0
    /// Two. A dropped socket is usually a blip and reconnecting recovers the sentence; a socket
    /// that keeps dropping is a real outage, and retrying past this only delays telling the user.
    private let reconnectLimit = 2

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
            self.openSocket()
        }
    }

    /// Opens (or re-opens) the websocket using the config frame already built by `connect`.
    private func openSocket() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.waitsForConnectivity = false
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        self.session = session
        let task = session.webSocketTask(with: endpoint)
        self.task = task
        task.resume()
        receiveNext()
    }

    /// A socket died while the user was still talking. Carry over what was confirmed, throw away
    /// the dead session, and open a new one — the audio that arrives meanwhile is buffered by
    /// `send` exactly as it is before the first connection, and flushed on open.
    ///
    /// Returns false when reconnecting is not the right answer, and the caller should fail.
    private func reconnect(after reason: String) -> Bool {
        // After the user has released the key there is normally nothing left to recover — the audio
        // is already sent and only the closing tokens are outstanding, which a new session cannot
        // produce. The exception is a socket that died *before* the buffer was flushed: that audio
        // has never been transcribed by anyone, so it is still worth a reconnect.
        guard !isDone, reconnects < reconnectLimit,
              !finishRequested || pendingBytes > 0 else { return false }
        reconnects += 1

        carriedText = Self.carryOver(carried: carriedText, final: finalText, partial: partialText)
        finalText = ""
        partialText = ""

        isOpen = false
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil

        L("socket dropped (\(reason)) — reconnecting (\(reconnects)/\(reconnectLimit)), \(pendingBytes) bytes buffered")
        openSocket()
        return true
    }

    /// Everything transcribed this session, across reconnects.
    private var transcriptSoFar: String { carriedText + finalText }

    /// What survives a dropped socket.
    ///
    /// Only the *finalised* text carries over. The partial tail is deliberately thrown away: Soniox
    /// had not committed it, and the audio behind it is still sitting in the pending buffer, so the
    /// new session will transcribe those same words again. Keeping the partial is how you end up
    /// inserting the middle of the user's sentence twice — the one failure here that is worse than
    /// losing the reconnect entirely.
    nonisolated static func carryOver(carried: String, final: String, partial: String) -> String {
        carried + final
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
                self.bytesSent += pcm.count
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
        if openedAt == nil { openedAt = Date() }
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
        // A close that arrives while the user is still talking used to end the session and insert
        // half a sentence, reported as a success. Try to get the socket back first.
        if reconnect(after: "close code \(closeCode.rawValue)") { return }
        L("socket closed early (code \(closeCode.rawValue))")
        emit(.failure("连接已断开"))
        teardown()
    }

    private func receiveNext() {
        task?.receive { [weak self] result in
            guard let self, !self.isDone else { return }
            switch result {
            case .failure(let error):
                if self.reconnect(after: error.localizedDescription) { return }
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
            // Characters, audio actually sent, and how long the socket was up. "没听到内容" has at
            // least three causes — a microphone that produced nothing, a socket that died, and a
            // press too short to contain speech — and one number cannot tell them apart. The log
            // said only "0 chars", which is the one fact that fits all three.
            let seconds = openedAt.map { Date().timeIntervalSince($0) } ?? 0
            L(String(format: "soniox finished, %d chars from %dKB audio over %.1fs (%d reconnects)",
                     transcriptSoFar.count + partialText.count, bytesSent / 1024, seconds, reconnects))
            emit(.finished(final: transcriptSoFar + partialText))
            teardown()
        } else {
            emit(.text(final: transcriptSoFar, partial: partialText))
        }
    }

    private func emit(_ update: Update) {
        let handler = onUpdate
        DispatchQueue.main.async { handler?(update) }
    }
}
