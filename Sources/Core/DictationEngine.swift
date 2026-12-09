import AppKit
import SwiftUI

/// The state machine behind one dictation session.
///
/// Order of operations on hotkey-down is deliberate: the mic starts *first* and the socket
/// connects in parallel, with early audio buffered in SonioxClient. Perceived latency is
/// therefore mic-start (~10ms), not connect (~250ms).
@MainActor
final class DictationEngine: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting
        case listening
        case finalizing
        /// Waiting on the cleanup pass. Its own phase because it is the one step that adds
        /// visible latency after you have stopped talking.
        case polishing
        case done
        case failed
    }

    enum Mode: Equatable {
        /// Hold the hotkey, talk, release to insert.
        case hold
        /// Tapped the hotkey — keep going hands-free until the next tap.
        case toggle
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var mode: Mode = .hold
    @Published private(set) var levels = [CGFloat](repeating: 0, count: Design.barCount)
    @Published private(set) var finalText = ""
    @Published private(set) var partialText = ""
    /// Short status shown in the pill for `.done` / `.failed`.
    @Published private(set) var message = ""

    var isActive: Bool { phase == .connecting || phase == .listening }
    var transcript: String { finalText + partialText }

    private let capture = AudioCapture()
    private var client: Transcriber?
    /// Distinguishes "you said nothing" from "we never got a socket open".
    private var everConnected = false
    private var startedAt: Date?
    private var targetApp: String?
    private var finalizeTimeout: DispatchWorkItem?
    private var autoHide: DispatchWorkItem?
    private var nudgeClear: DispatchWorkItem?

    // MARK: - Setup

    func prepare() {
        capture.requestPermission { [weak self] granted in
            guard let self else { return }
            L("microphone permission: \(granted)")
            if granted { self.capture.prewarm() }
        }
        capture.onLevel = { [weak self] level in
            DispatchQueue.main.async { self?.push(level: CGFloat(level)) }
        }
        capture.onPCM = { [weak self] data in
            self?.client?.send(data)
        }
    }

    // MARK: - Session control

    func begin(mode: Mode) {
        // Refusing silently is why "I pressed the hotkey and nothing happened" has been
        // impossible to diagnose: a session still finalizing or polishing swallows the next press
        // with no pill, no sound and no log line. Whether the key even arrived was unknowable.
        guard phase == .idle || phase == .done || phase == .failed else {
            L("hotkey ignored — still \(phase)")
            nudge(phase == .polishing ? "正在整理…" : "正在收尾…")
            return
        }
        L("hotkey \(mode == .hold ? "held" : "tapped")")
        cancelPendingWork()

        let store = ConfigStore.shared
        let config = store.config
        let usesChatGPT = config.transcriber == .chatgpt
        // Only conclude "not configured" once the keychain has actually been consulted.
        guard usesChatGPT || !store.credentialReady || store.isConfigured else {
            fail("先配置 Soniox API Key")
            NotificationCenter.default.post(name: .hearoOpenSettings, object: nil)
            return
        }
        // "Not asked yet" and "you said no" are different situations and need different words.
        // Reporting the first as 需要麦克风权限 sends people to System Settings to fix something
        // that is only waiting for them to answer the dialog already on their screen — which is
        // what every dictation does right after a rebuild, since an ad-hoc signature makes each
        // build a new app as far as TCC is concerned.
        switch capture.permission {
        case .authorized:
            break
        case .notDetermined:
            capture.requestPermission { _ in }
            fail("请在弹出的框里允许麦克风")
            return
        default:
            fail("麦克风被拒绝 · 去系统设置里打开")
            return
        }

        self.mode = mode
        finalText = ""
        partialText = ""
        message = ""
        levels = [CGFloat](repeating: 0, count: Design.barCount)
        everConnected = false
        startedAt = Date()
        targetApp = NSWorkspace.shared.frontmostApplication?.localizedName
        phase = .connecting
        // Wake up the target app's accessibility tree now, while there is still talking to do —
        // an Electron app needs a moment to build one, and doing this at insert time means the
        // first dictation into it always falls back to ⌘V.
        if config.autoInsert {
            DispatchQueue.global(qos: .userInitiated).async { TextInjector.prepareTarget() }
        }

        let client: Transcriber = usesChatGPT ? ChatGPTClient() : SonioxClient()
        client.onUpdate = { [weak self] update in self?.handle(update) }
        self.client = client

        // Before the mic opens, not after: on a headset the input and the output are the same
        // CoreAudio device, and our own recording would look exactly like playback.
        MediaPauser.shared.pauseIfPlaying()
        VolumeDucker.shared.silence()

        do {
            try capture.start()
        } catch {
            L("mic start failed: \(error.localizedDescription)")
            self.client = nil
            fail("麦克风启动失败")
            return
        }

        var request = SonioxClient.Request(
            apiKey: store.apiKey,
            model: config.model,
            languages: config.languageHints,
            endpointDetection: config.endpointDetection,
            terms: Vocabulary.terms(
                corrections: config.corrections,
                vocabulary: VocabularyStore.shared.activeTerms
            ),
            contextText: config.contextNotes
        )
        VocabularyStore.shared.recordUse(of: request.terms)

        // Read the window you are dictating into, in parallel with the TLS handshake. The
        // harvest takes ~10ms and the socket takes ~250ms, so these terms land in the config
        // frame; if they are ever late, they are dropped rather than delaying anything.
        if config.useScreenContext, ScreenContext.isAvailable {
            DispatchQueue.global(qos: .userInitiated).async {
                let onScreen = ScreenContext.terms(limit: 40)
                guard !onScreen.isEmpty else { return }
                L("screen context: \(onScreen.count) terms")
                client.supplementTerms(onScreen)
            }
        }

        // Fast path: key already in memory and no endpoint to ask — connect in this same tick.
        // ChatGPT needs no Soniox key at all; it reads its login when it uploads.
        if usesChatGPT || (store.credentialReady && config.tokenEndpoint.trimmed.isEmpty) {
            client.connect(request)
            return
        }

        // Otherwise resolve the credential while the mic keeps recording into the buffer.
        Task { @MainActor in
            let storedKey = await store.apiKeyWhenReady()
            guard self.client === client else { return }
            do {
                request.apiKey = try await SonioxAuth.resolveKey(
                    tokenEndpoint: config.tokenEndpoint, storedKey: storedKey
                )
                // The user may have cancelled or started over while we were waiting.
                guard self.client === client else { return }
                client.connect(request)
            } catch {
                guard self.client === client else { return }
                self.fail((error as? SonioxAuth.Failure)?.errorDescription ?? "取 token 失败")
            }
        }
    }

    func switchToToggleMode() {
        guard isActive else { return }
        mode = .toggle
    }

    /// Stop listening and (unless discarding) insert + record the transcript.
    func end(discard: Bool = false) {
        guard isActive else { return }
        capture.stop()
        // As soon as you stop talking, not once the transcript is back — waiting out the
        // finalize would add a second of silence for no reason.
        MediaPauser.shared.resumeIfPaused()
        VolumeDucker.shared.restore()

        if discard {
            client?.cancel()
            client = nil
            reset()
            return
        }

        phase = .finalizing
        client?.finish()
        // Soniox normally answers `finished` ~150ms after EOS. Never hang on it.
        // ChatGPT only starts transcribing now, with the whole recording to upload: ~0.6s for a
        // sentence, longer for a minute of talk, so it gets a budget that fits an upload.
        let budget: TimeInterval = client is ChatGPTClient ? 45 : 2.5
        let work = DispatchWorkItem { [weak self] in
            L("finalize timed out — using what we have")
            self?.complete(with: self?.transcript ?? "")
        }
        finalizeTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + budget, execute: work)
    }

    // MARK: - Client updates

    private func handle(_ update: SonioxClient.Update) {
        switch update {
        case .opened:
            everConnected = true
            if phase == .connecting { phase = .listening }
        case .text(let final, let partial):
            if phase == .connecting { phase = .listening }
            finalText = final
            partialText = partial
        case .finished(let final):
            complete(with: final)
        case .failure(let reason):
            guard phase != .done else { return }
            capture.stop()
            client = nil
            // A socket failure after the user already spoke shouldn't throw the words away.
            let salvaged = transcript.trimmed
            if !salvaged.isEmpty {
                complete(with: salvaged)
            } else {
                fail(reason)
            }
        }
    }

    private func complete(with raw: String) {
        guard phase == .finalizing || phase == .listening || phase == .connecting else { return }
        cancelPendingWork()
        capture.stop()
        // Sessions that end without passing through end() — the server finishing on its own,
        // a socket that dropped — still owe the music a resume.
        MediaPauser.shared.resumeIfPaused()
        VolumeDucker.shared.restore()
        client = nil

        let config = ConfigStore.shared.config
        // Last line of defence for the words Soniox still gets wrong despite the term list.
        let text = Vocabulary.applyCorrections(raw.trimmed, using: config.corrections).trimmed
        guard !text.isEmpty else {
            // Say whether the microphone actually heard anything, because "没听到内容" reads as
            // "you did not speak" and one of its causes is that the app was handed silence.
            //
            // macOS does not报错 when a process lacks the microphone grant, or when something else
            // has taken the device: it hands over a stream of zeroes. Bytes flow, the socket is
            // healthy, the transcriber politely returns nothing, and every number in the log looks
            // fine. The peak is the one that does not.
            let peak = capture.sessionPeak
            let device = AudioCapture.inputDeviceName
            L(String(format: "microphone peak this session: %.4f (%@)%@", peak, device,
                     peak < 0.001 ? "  ← 全程静音：不是没说话，是没录到" : ""))
            // Reporting "heard nothing" when the socket never opened sends people looking at
            // their microphone instead of at the actual problem.
            // Naming the device is the whole point: the person needs to know *which* microphone
            // stayed quiet, because the fix is in System Settings and not in this app.
            fail(everConnected ? (peak < 0.001 ? "「\(device)」没有声音 · 换个输入设备" : "没听到内容")
                               : "没连上转写服务")
            return
        }

        guard !config.polish else {
            // The cleanup pass is a network round trip, so nothing is inserted until it answers
            // (or gives up). Polisher always returns usable text, so this cannot lose words.
            phase = .polishing
            finalText = text
            partialText = ""
            // A phase with no way out is a dead hotkey: begin() refuses while polishing, so
            // anything that hangs here — a keychain prompt nobody answers, a request that outlives
            // its own timeout — kills fn+Space until the app is restarted, with no pill and no
            // clue why. The raw transcript is always better than a stuck app.
            let bail = DispatchWorkItem { [weak self] in
                guard let self, self.phase == .polishing else { return }
                L("polish never came back — inserting the raw transcript")
                self.deliver(text, startedAt: self.startedAt)
            }
            finalizeTimeout = bail
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: bail)
            Task { @MainActor in
                let key = await ConfigStore.shared.anthropicKeyWhenReady()
                var polished = await Polisher.polish(text, config: config, apiKey: key)
                // Corrections again: the rewrite can reintroduce a spelling you have taught it
                // to fix. Cheap, and idempotent.
                polished = Vocabulary.applyCorrections(polished, using: config.corrections).trimmed
                guard self.phase == .polishing else { return }
                self.deliver(polished.isEmpty ? text : polished, startedAt: self.startedAt)
            }
            return
        }

        deliver(text, startedAt: startedAt)
    }

    /// Everything after the text is final: insert it, record it, say what happened.
    private func deliver(_ text: String, startedAt: Date?) {
        cancelPendingWork()
        let config = ConfigStore.shared.config
        var delivery = TextInjector.Result.clipboardOnly(.noTextField)
        if config.autoInsert {
            // The ⌘V route cannot be confirmed synchronously, so the pill starts from the best
            // available guess and corrects itself if the paste turns out to have been ignored.
            // Claiming "已插入" over an empty field is the one outcome worth extra work to avoid.
            let pressedIn = targetApp ?? "?"
            delivery = TextInjector.insert(text) { [weak self] settled in
                MainActor.assumeIsolated {
                    // Logged before the phase guard, and every time.
                    //
                    // `session done: pasted=true` is the *guess* — the ⌘V route returns optimistically
                    // and this closure is the only thing that ever learns better. It used to correct
                    // the pill and nothing else, so the log recorded forty successes in a row for a
                    // day in which text visibly failed to land. A diagnostic that cannot express the
                    // failure it is there to catch is worse than none: it argues against the person
                    // reporting the bug.
                    //
                    // Both app names, because the one thing that moves under a paste is which app is
                    // in front. ⌘V goes wherever focus is *now*, not where it was when you started
                    // talking, and on two screens those come apart.
                    let now = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
                    let moved = now == pressedIn ? "" : " ← 前台变了"
                    L("insert settled: \(settled) (按下时 \(pressedIn) → 现在 \(now))\(moved)")
                    guard let self, self.phase == .done else { return }
                    self.message = Self.message(for: settled)
                }
            }
            // Watch what you fix in the next few seconds — that is the training signal.
            if delivery.reachedTheApp, config.learnFromEdits {
                EditWatcher.shared.watch(inserted: text)
            }
        } else {
            // Clipboard-only is the user's explicit choice here, so they will paste it themselves —
            // but it is still every sentence they speak, and it still should not end up archived in
            // a clipboard-history app.
            TextInjector.copyToClipboard(text)
        }
        let pasted = delivery.reachedTheApp

        HistoryStore.shared.add(HistoryEntry(
            date: startedAt ?? Date(),
            durationMs: Int((Date().timeIntervalSince(startedAt ?? Date())) * 1000),
            text: text,
            app: targetApp,
            inserted: pasted
        ))

        L("session done: \(text.count) chars in \(Int(Date().timeIntervalSince(startedAt ?? Date()) * 1000))ms, pasted=\(pasted)")
        finalText = text
        partialText = ""
        message = Self.message(for: delivery)
        phase = .done
        // A message the user has to act on needs to stay up long enough to read.
        scheduleHide(after: pasted ? 0.9 : 2.6)
    }

    /// Say *why* it did not go in — each failure needs a different reaction from the user.
    static func message(for delivery: TextInjector.Result) -> String {
        switch delivery {
        case .inserted, .pasted:
            return "已插入"
        case .clipboardOnly(.noPermission):
            return "缺辅助功能权限 · 已复制"
        case .clipboardOnly(.noTextField):
            return "没有输入框 · 已复制"
        case .clipboardOnly(.notAccepted):
            return "这个 App 没接收 · ⌘V 粘贴"
        }
    }

    private func fail(_ reason: String) {
        L("session failed: \(reason)")
        cancelPendingWork()
        capture.stop()
        MediaPauser.shared.resumeIfPaused()
        VolumeDucker.shared.restore()
        client = nil
        message = reason
        phase = .failed
        scheduleHide(after: 2.4)
    }

    /// Answer a press we cannot act on.
    ///
    /// The pill is already on screen with a settling waveform, so a refusal and a hotkey that never
    /// fired look exactly alike from the outside — which is precisely why this one stayed invisible
    /// for so long. It clears itself: a stale "正在收尾…" sitting over a finished session would be a
    /// worse lie than saying nothing.
    private func nudge(_ text: String) {
        message = text
        nudgeClear?.cancel()
        let clear = DispatchWorkItem { [weak self] in
            guard let self, self.message == text else { return }
            self.message = ""
        }
        nudgeClear = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: clear)
    }

    private func reset() {
        cancelPendingWork()
        phase = .idle
        mode = .hold
        message = ""
        finalText = ""
        partialText = ""
        levels = [CGFloat](repeating: 0, count: Design.barCount)
    }

    private func scheduleHide(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in self?.reset() }
        autoHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelPendingWork() {
        finalizeTimeout?.cancel()
        finalizeTimeout = nil
        autoHide?.cancel()
        autoHide = nil
        nudgeClear?.cancel()
        nudgeClear = nil
    }

    private func push(level: CGFloat) {
        guard isActive else { return }
        var next = levels
        next.removeFirst()
        next.append(level)
        levels = next
    }
}

extension Notification.Name {
    static let hearoOpenSettings = Notification.Name("hearo.openSettings")
    static let hearoOpenVocabulary = Notification.Name("hearo.openVocabulary")
    /// A transcript could not be inserted because Accessibility is missing — show the user
    /// where to fix it, since the pill only has room to say that it happened.
    static let hearoAccessibilityBlocked = Notification.Name("hearo.accessibilityBlocked")
}

extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
