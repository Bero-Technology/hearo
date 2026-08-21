import AVFoundation
import CoreAudio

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

    /// Replaceable, not a `let`. See `replaceEngine()`.
    private var engine = AVAudioEngine()
    private var configObserver: NSObjectProtocol?
    private var converter: AVAudioConverter?
    private var tapInstalled = false
    private var capturing = false
    /// Loudest sample seen since `start()`, so a session can say whether it heard anything at all.
    ///
    /// "Bytes arrived" is not the same as "sound arrived", and the difference is exactly the bug
    /// this misses: a process without microphone permission is handed a stream of *silence*, not an
    /// error. --mic-test counted bytes and passed happily on a dead mic.
    private(set) var sessionPeak: Float = 0

    /// Called on the audio thread. Keep the work in here small.
    var onPCM: ((Data) -> Void)?
    /// 0...1 perceptual level, also on the audio thread.
    var onLevel: ((Float) -> Void)?

    init() {
        watchConfiguration()
    }

    /// The observer is bound to one engine object, so it has to be re-made whenever the engine is.
    private func watchConfiguration() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = NotificationCenter.default.addObserver(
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
        sessionPeak = 0
        guard !engine.isRunning else { return }
        do {
            try engine.start()
        } catch {
            // Self-healing without waiting for a notification. AVAudioEngineConfigurationChange is
            // supposed to announce a device change and usually does — but the failure itself is
            // proof that the graph no longer matches the hardware, and it is proof that arrives
            // exactly when it matters. One rebuild, one retry; a second failure is a real one and
            // travels up to the user.
            L("engine start failed (\(error.localizedDescription)) — rebuilding the audio graph and retrying")
            rebuildGraph()
            do {
                try engine.start()
            } catch {
                // Last resort: throw the engine away and build a new one.
                //
                // Rebuilding the graph re-reads the hardware and reinstalls the tap, but it does
                // all of that *on the same AVAudioEngine*, and after an overnight sleep that object
                // is what is broken. Measured: an app left running for ten hours failed every press
                // with -10868 while a process started one second later opened the very same device
                // on the first try, with nothing else holding the microphone. Whatever survives
                // inside the engine is not reachable from removeTap and prepare.
                //
                // The previous round of this bug ended at the tap's format and stopped there. That
                // fix was real — it is still here — but "the symptom is gone from my machine today"
                // is not the same as "the cause is gone", and this is the same symptom arriving by
                // the other road.
                L("still failed after a rebuild (\(error.localizedDescription)) — replacing the engine")
                replaceEngine()
                try engine.start()
            }
        }
    }

    /// The name macOS shows for the current default input.
    ///
    /// Logged because the format alone cannot tell you *which* microphone you are recording from,
    /// and "48000Hz x1" looks identical whether it is the built-in mic or a Bluetooth headset that
    /// happens to be handing over silence. One session of "0 chars" was spent looking at the network
    /// before anybody thought to ask which device was selected; it was an earbud called 🫥.
    static var inputDeviceName: String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         0, nil, &size, &device) == noErr else { return "?" }
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        // CoreAudio hands back a +1 string, so it goes through Unmanaged — taking the address of a
        // `CFString` var instead is what the compiler warns about, and it warns for a good reason.
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &size, $0)
        }
        guard status == noErr, let name else { return "?" }
        return name.takeRetainedValue() as String
    }

    func stop() {
        capturing = false
        if engine.isRunning { engine.stop() }
    }

    // MARK: - Graph

    private func buildGraph() {
        guard !tapInstalled else { return }
        let input = engine.inputNode
        // The format a tap actually delivers is the *output* format of the bus, and after the
        // default input device changes — headphones, a dock, waking from sleep — that can disagree
        // with `inputFormat(forBus:)`. Installing the tap with the wrong one of the two is what
        // produces kAudioUnitErr_FormatNotSupported (-10868) out of `engine.start()`, long after
        // the lookup that caused it, and rebuilding the graph does not help because the rebuild
        // reads the same wrong number again. Measured here: an overnight sleep left the app dead
        // with 麦克风启动失败 on every press, through fifteen successful tap rebuilds.
        let format = input.outputFormat(forBus: 0)
        // No input device yet (or still waking up) — try again on the next start().
        guard format.sampleRate > 0, format.channelCount > 0 else {
            L("no usable audio input format yet")
            return
        }
        converter = AVAudioConverter(from: format, to: target)
        converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        // nil rather than `format`: it means "whatever this bus actually produces", which cannot be
        // a stale reading. The converter above is still built from the value we just read, and
        // `handle` verifies each buffer against it rather than assuming they agree.
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        tapInstalled = true
        L("audio input: \(Self.inputDeviceName) · \(format.sampleRate)Hz x\(format.channelCount) -> 16000Hz mono s16le")
    }

    /// A brand new engine, with the tap and the observer moved across.
    ///
    /// Costs about 150ms, which is why it is not the first thing tried — but it is the only lever
    /// left inside the process, and the alternative is telling someone to quit and reopen an app
    /// that lives in the menu bar precisely so it never has to be thought about.
    /// Not private: `--mic-test` calls it directly. The escalation it belongs to only runs after a
    /// machine has slept, which is not a state a test can arrange — so the recovery itself is
    /// exercised on demand instead, and the one thing left untested is the trigger.
    func replaceEngine() {
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
        converter = nil
        engine = AVAudioEngine()
        watchConfiguration()
        buildGraph()
        engine.prepare()
    }

    /// Default input device or its format changed: rebuild the tap in place.
    /// The engine instance is kept so the configuration-change observer stays valid.
    private func reconfigure() {
        L("audio configuration changed, rebuilding tap")
        let wasCapturing = capturing
        rebuildGraph()
        if wasCapturing { try? engine.start() }
    }

    /// Tear the tap down and build it again against whatever the hardware is now.
    private func rebuildGraph() {
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
        converter = nil
        buildGraph()
        engine.prepare()
    }

    // MARK: - Conversion

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard capturing, let converter else { return }
        // The buffer is the only authority on what the hardware is producing. Feeding one to a
        // converter built for a different format does not fail loudly — it produces garbage, or
        // silence, which reads as "it heard nothing" rather than as a format problem.
        guard converter.inputFormat == buffer.format else {
            L("input format changed under the tap — rebuilding")
            DispatchQueue.main.async { [weak self] in self?.reconfigure() }
            return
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
        // Level is computed from the *converted* buffer, not the input one. Reading
        // `floatChannelData` only worked for devices that hand us float; an interleaved-int16 input
        // returns nil there, and the waveform sat at zero forever while transcription worked
        // perfectly — a dead meter that looks like a dead app. Post-conversion there is exactly one
        // format to handle.
        let lvl = Self.level(int16[0], frames: Int(out.frameLength))
        if lvl > sessionPeak { sessionPeak = lvl }
        onLevel?(lvl)
        onPCM?(Data(bytes: int16[0], count: Int(out.frameLength) * 2))
    }

    /// 0...1 perceptual level from signed 16-bit samples.
    private static func level(_ samples: UnsafePointer<Int16>, frames: Int) -> Float {
        guard frames > 0 else { return 0 }
        var sum: Double = 0
        for i in 0..<frames {
            let sample = Double(samples[i]) / 32_768
            sum += sample * sample
        }
        let rms = sqrt(sum / Double(frames))
        // -52dB..-6dB maps to 0..1 — roughly "quiet room" to "talking normally".
        let db = 20 * log10(max(rms, 1e-7))
        return Float(min(1, max(0, (db + 52) / 46)))
    }
}
