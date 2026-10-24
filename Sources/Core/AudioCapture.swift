import AudioToolbox
import AVFoundation
import CoreAudio

/// Mic -> 16 kHz mono s16le PCM, which is exactly what the Soniox realtime socket wants.
///
/// An input-only AudioQueue, deliberately not AVAudioEngine. On macOS the engine's input node is
/// one half of a duplex unit whose other half is the *default output device*, and it runs on that
/// device's clock. Measured: DJI MIC MINI at 48 kHz, speakers switched to 44.1 kHz, and
/// `inputNode.outputFormat` reports 44.1 kHz. With Bluetooth headphones as the output, every
/// profile switch on the headphones (music mode ↔ headset mode, 48 kHz ↔ 24 kHz) is an
/// AVAudioEngineConfigurationChange on a microphone that never moved. The log on 2026-10-24 with
/// AirPods Max connected: a configuration change ~3.6s into every session and another as it ended,
/// each rebuild holding the main thread for 3–6s, and Soniox receiving 20–35% of the audio —
/// "103KB over 12.4s" where a healthy session sends 32KB a second. That read as "Soniox got bad at
/// Chinese" and "the app freezes after a while". It was neither: it was this file.
///
/// The queue is bound to one device by UID when it is made, converts to the target format itself,
/// and has no output side for anything to change underneath it. A default-input change mid-sentence
/// is ignored on purpose — switching microphones halfway through a sentence is never what you meant
/// — and picked up by the next `start()`.
final class AudioCapture {
    /// 16 kHz mono, interleaved Int16 — Soniox `audio_format: "pcm_s16le"`. The queue resamples and
    /// downmixes to this from whatever the device produces.
    private var target = AudioStreamBasicDescription(
        mSampleRate: 16_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
        mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
    )
    /// 50ms per buffer, four of them. Smaller is lower latency to the first callback; four is
    /// enough that a slow callback never leaves the queue without somewhere to write.
    private let bufferFrames: UInt32 = 800
    private let bufferCount = 4

    private var queue: AudioQueueRef?
    private var buffers: [AudioQueueBufferRef] = []
    /// UID of the device the queue is bound to, so `start()` can tell the default has moved.
    private var queueDevice: String?
    private var running = false
    private var capturing = false
    /// Loudest sample seen since `start()`, so a session can say whether it heard anything at all.
    ///
    /// "Bytes arrived" is not the same as "sound arrived", and the difference is exactly the bug
    /// this misses: a process without microphone permission is handed a stream of *silence*, not an
    /// error. --mic-test counted bytes and passed happily on a dead mic.
    private(set) var sessionPeak: Float = 0

    /// Called on the audio queue's thread. Keep the work in here small.
    var onPCM: ((Data) -> Void)?
    /// 0...1 perceptual level, also on the audio queue's thread.
    var onLevel: ((Float) -> Void)?

    deinit {
        if let queue { AudioQueueDispose(queue, true) }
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

    /// Makes the queue ahead of time. Creating one does not open the device — no orange dot — but
    /// it takes the first start from ~110ms down to ~30ms.
    func prewarm() {
        if queue == nil { replaceQueue() }
    }

    func start() throws {
        guard !running else { return }
        if queue == nil || queueDevice != Self.defaultInputUID { replaceQueue() }
        sessionPeak = 0
        capturing = true
        var status = startQueue()
        if status != noErr {
            // After an overnight sleep the old engine failed every press with -10868 while a fresh
            // process opened the same device first time. Whatever survives a sleep inside the
            // object is not reachable from outside it, so the recovery is the same here: throw
            // the queue away and make a new one. A second failure is a real one and goes up to
            // the user.
            L("audio queue start failed (\(status)) — replacing the queue and retrying")
            replaceQueue()
            status = startQueue()
        }
        guard status == noErr else {
            capturing = false
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        running = true
    }

    func stop() {
        capturing = false
        guard running, let queue else { return }
        running = false
        // Immediate, and it is what releases the microphone and clears the recording indicator.
        AudioQueueStop(queue, true)
    }

    private func startQueue() -> OSStatus {
        guard let queue else { return OSStatus(kAudioQueueErr_InvalidDevice) }
        // A stopped queue hands every buffer back; they have to be queued again before it records.
        for buffer in buffers { AudioQueueEnqueueBuffer(queue, buffer, 0, nil) }
        return AudioQueueStart(queue, nil)
    }

    /// The name macOS shows for the current default input.
    ///
    /// Logged because the format alone cannot tell you *which* microphone you are recording from,
    /// and "48000Hz x1" looks identical whether it is the built-in mic or a Bluetooth headset that
    /// happens to be handing over silence. One session of "0 chars" was spent looking at the network
    /// before anybody thought to ask which device was selected; it was an earbud called 🫥.
    static var inputDeviceName: String {
        guard let device = defaultInputDevice else { return "?" }
        return string(kAudioObjectPropertyName, of: device) ?? "?"
    }

    private static var defaultInputUID: String? {
        defaultInputDevice.flatMap { string(kAudioDevicePropertyDeviceUID, of: $0) }
    }

    private static var defaultInputDevice: AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         0, nil, &size, &device) == noErr,
              device != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return device
    }

    private static func string(_ selector: AudioObjectPropertySelector, of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        // CoreAudio hands back a +1 string, so it goes through Unmanaged — taking the address of a
        // `CFString` var instead is what the compiler warns about, and it warns for a good reason.
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func nominalRate(of device: AudioDeviceID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        return rate
    }

    // MARK: - Queue

    /// A brand new queue, bound to whatever the default input is right now.
    ///
    /// Not private: `--mic-test` calls it directly. The escalation it belongs to only runs after a
    /// machine has slept, which is not a state a test can arrange — so the recovery itself is
    /// exercised on demand instead, and the one thing left untested is the trigger.
    func replaceQueue() {
        if let queue { AudioQueueDispose(queue, true) }
        queue = nil
        buffers = []
        running = false
        queueDevice = nil

        // No input device yet (or still waking up) — try again on the next start().
        guard let device = Self.defaultInputDevice, let uid = Self.string(kAudioDevicePropertyDeviceUID, of: device) else {
            L("no usable audio input device yet")
            return
        }

        var made: AudioQueueRef?
        let status = AudioQueueNewInput(&target, { context, queue, buffer, _, _, _ in
            guard let context else { return }
            Unmanaged<AudioCapture>.fromOpaque(context).takeUnretainedValue().handle(buffer, from: queue)
        }, Unmanaged.passUnretained(self).toOpaque(), nil, nil, 0, &made)
        guard status == noErr, let made else {
            L("audio queue could not be created (\(status))")
            return
        }

        // Bound by UID, so a default that moves mid-sentence does not take the recording with it.
        // Same +1/pointer care as reading a string, the other way round.
        var cfUID = uid as CFString
        let bound = withUnsafePointer(to: &cfUID) {
            AudioQueueSetProperty(made, kAudioQueueProperty_CurrentDevice, $0,
                                  UInt32(MemoryLayout<CFString>.size))
        }
        if bound != noErr { L("could not bind the audio queue to \(uid) (\(bound)) — using the default") }

        for _ in 0..<bufferCount {
            var buffer: AudioQueueBufferRef?
            guard AudioQueueAllocateBuffer(made, bufferFrames * target.mBytesPerFrame, &buffer) == noErr,
                  let buffer else { continue }
            buffers.append(buffer)
        }
        queue = made
        queueDevice = uid
        L("audio input: \(Self.inputDeviceName) · \(Self.nominalRate(of: device))Hz -> 16000Hz mono s16le")
    }

    // MARK: - Delivery

    private func handle(_ buffer: AudioQueueBufferRef, from queue: AudioQueueRef) {
        guard capturing else { return }
        let frames = Int(buffer.pointee.mAudioDataByteSize) / 2
        if frames > 0 {
            let samples = UnsafePointer(buffer.pointee.mAudioData.assumingMemoryBound(to: Int16.self))
            let lvl = Self.level(samples, frames: frames)
            if lvl > sessionPeak { sessionPeak = lvl }
            onLevel?(lvl)
            onPCM?(Data(bytes: samples, count: frames * 2))
        }
        AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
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
