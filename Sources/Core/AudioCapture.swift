import AVFoundation

/// Mic -> 16 kHz mono s16le PCM, which is exactly what the Soniox realtime socket wants.
///
/// The engine is built and `prepare()`d at launch and only `start()`/`stop()`ed per session,
/// so the hotkey-to-first-sample path is ~10ms instead of ~150ms. Stopping the engine
/// (rather than just gating the tap) is what releases the mic and clears the orange
/// recording indicator between sessions.
final class AudioCapture {
    /// 16 kHz mono, interleaved Int16 — Soniox `audio_format: "pcm_s16le"`.
    private let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true
    )!

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var tapInstalled = false
    private var capturing = false

    /// Called on the audio thread. Keep the work in here small.
    var onPCM: ((Data) -> Void)?
    /// 0...1 perceptual level, also on the audio thread.
    var onLevel: ((Float) -> Void)?

    init() {
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.reconfigure()
        }
    }

    func requestPermission(_ done: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: done(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
        default: done(false)
        }
    }

    var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    var hasPermission: Bool { permission == .authorized }

    func prewarm() {
        buildGraph()
        engine.prepare()
    }

    func start() throws {
        buildGraph()
        converter?.reset()
        capturing = true
        if !engine.isRunning { try engine.start() }
    }

    func stop() {
        capturing = false
        if engine.isRunning { engine.stop() }
    }

    // MARK: - Graph

    private func buildGraph() {
        guard !tapInstalled else { return }
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        // No input device yet (or still waking up) — try again on the next start().
        guard format.sampleRate > 0, format.channelCount > 0 else {
            L("no usable audio input format yet")
            return
        }
        converter = AVAudioConverter(from: format, to: target)
        converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        tapInstalled = true
        L("audio input: \(format.sampleRate)Hz x\(format.channelCount) -> 16000Hz mono s16le")
    }

    /// Default input device or its format changed: rebuild the tap in place.
    /// The engine instance is kept so the configuration-change observer stays valid.
    private func reconfigure() {
        L("audio configuration changed, rebuilding tap")
        let wasCapturing = capturing
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
        converter = nil
        buildGraph()
        engine.prepare()
        if wasCapturing { try? engine.start() }
    }

    // MARK: - Conversion

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard capturing, let converter else { return }

        if let channel = buffer.floatChannelData, buffer.frameLength > 0 {
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            let samples = channel[0]
            for i in 0..<n { sum += samples[i] * samples[i] }
            let rms = sqrt(sum / Float(n))
            // -52dB..-6dB maps to 0..1 — roughly "quiet room" to "talking normally".
            let db = 20 * log10(max(rms, 1e-7))
            onLevel?(min(1, max(0, (db + 52) / 46)))
        }

        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 128
        guard capacity > 0, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        if let error {
            L("resample failed: \(error.localizedDescription)")
            return
        }
        guard let int16 = out.int16ChannelData, out.frameLength > 0 else { return }
        onPCM?(Data(bytes: int16[0], count: Int(out.frameLength) * 2))
    }
}
