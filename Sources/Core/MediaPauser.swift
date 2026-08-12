import AppKit
import CoreAudio

/// Hushes whatever you were listening to for the length of a dictation, and starts it again
/// afterwards.
///
/// Two halves, both deliberately free of new permissions:
///
///   1. **Is anything actually playing?** CoreAudio names the processes currently driving an
///      output device (macOS 14.4+), and older systems get the coarser "is the default output
///      device running at all". Asked *before* the mic opens: with a headset the input and the
///      output are one device, so our own recording would otherwise read as playback.
///   2. **Pause it** with the play/pause media key rather than AppleScript. One synthetic key
///      covers Music, Spotify, browsers, IINA, VLC and every podcast app at once, where Apple
///      Events would mean an authorisation dialog per app — popped mid-dictation — and still
///      only reach the apps we thought to name.
///
/// That key is a *toggle*, which is the whole reason step 1 exists: pressing it blind would
/// start playing music nobody asked for. For the same reason the resume press only happens if
/// we were the ones who paused.
@MainActor
final class MediaPauser {
    static let shared = MediaPauser()

    private var pausedSomething = false

    private init() {}

    /// Call this before starting the mic.
    func pauseIfPlaying() {
        guard !pausedSomething, ConfigStore.shared.config.pauseMediaWhileDictating else { return }
        // Posting a media key is posting an event: without Accessibility it is dropped on the
        // floor, and we would then cheerfully "resume" something we never paused.
        guard TextInjector.isTrusted else { return }
        guard let source = AudioOutput.playingSource() else { return }

        L("pausing playback (\(source))")
        MediaKey.postPlayPause()
        pausedSomething = true
    }

    /// Safe to call from every path out of a session — it does nothing unless we paused.
    func resumeIfPaused() {
        guard pausedSomething else { return }
        pausedSomething = false
        L("resuming playback")
        MediaKey.postPlayPause()
    }
}

// MARK: - Who is making noise

enum AudioOutput {
    /// A description of something currently playing, or nil if the machine is quiet.
    ///
    /// The answer is a best effort by design: CoreAudio reports who is *running* an output
    /// stream, not who is producing sound, so an app that keeps its stream open for a few
    /// seconds after you pause it still counts as playing. Sending a play/pause to an app that
    /// was already paused is the one wrong turn this can take, and it costs a keypress to undo.
    static func playingSource() -> String? {
        if let byProcess = playingProcess() { return byProcess }
        return defaultOutputIsRunning() ? "output device" : nil
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    /// The bundle id of the first process found driving an output stream. nil means either
    /// "nothing is playing" or "this OS cannot tell us" — the caller cannot distinguish, which
    /// is why the device-level check runs after it either way.
    private static func playingProcess() -> String? {
        guard #available(macOS 14.4, *) else { return nil }
        var list = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else {
            return nil
        }
        var processes = [AudioObjectID](
            repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &processes) == noErr else {
            return nil
        }

        // Only processes with audio clients are listed, so this is a handful of objects, not
        // every process on the machine — and it stops at the first one that is playing.
        var running = address(kAudioProcessPropertyIsRunningOutput)
        for process in processes {
            var flag: UInt32 = 0
            var flagSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(process, &running, 0, nil, &flagSize, &flag) == noErr,
                  flag != 0 else { continue }
            return bundleID(of: process) ?? "pid \(process)"
        }
        return nil
    }

    @available(macOS 14.4, *)
    private static func bundleID(of process: AudioObjectID) -> String? {
        var property = address(kAudioProcessPropertyBundleID)
        var size = UInt32(MemoryLayout<CFString?>.size)
        // CoreAudio hands back a +1 string, hence Unmanaged and takeRetainedValue.
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(process, &property, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        let id = value.takeRetainedValue() as String
        return id.isEmpty ? nil : id
    }

    /// True while some process is running output on the default device. Coarser than the
    /// per-process answer above and blind to which app it is, but it works back to macOS 14.0.
    private static func defaultOutputIsRunning() -> Bool {
        var property = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &device) == noErr,
              device != AudioObjectID(kAudioObjectUnknown) else { return false }

        var running = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var flag: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &running, 0, nil, &size, &flag) == noErr else {
            return false
        }
        return flag != 0
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

// MARK: - The key itself

enum MediaKey {
    /// NX_KEYTYPE_PLAY from IOKit's ev_keymap.h — the ▶︎⏸ key. Spelled out rather than imported
    /// so this file needs no IOKit link.
    private static let playPause: Int32 = 16

    /// The play/pause key, as the keyboard would send it: an NSSystemDefined event carrying the
    /// key type and state in `data1`, down then up.
    static func postPlayPause() {
        post(down: true)
        post(down: false)
    }

    private static func post(down: Bool) {
        let state: Int32 = down ? 0xA : 0xB
        let data1 = Int((playPause << 16) | (state << 8))
        guard let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8, // NX_SUBTYPE_AUX_CONTROL_BUTTONS
            data1: data1,
            data2: -1
        ) else { return }
        event.cgEvent?.post(tap: .cghidEventTap)
    }
}
