import CoreAudio
import Foundation

/// Turns the output device down to 0 for the length of a dictation, and puts it back after.
///
/// This is the *other* answer to "I do not want to talk over my music", and it is deliberately not
/// the one MediaPauser gives. MediaPauser has to guess two things it cannot know — whether anything
/// is really playing, and which app owns Now Playing — and when it guesses wrong it does not fail
/// quietly, it starts a video. See the comment at the top of MediaPauser.swift for why that one is
/// off by default.
///
/// This one guesses nothing:
///
///   * **It does not ask who is playing.** Turning the volume down is correct whether the machine
///     is silent or not, so the question that sinks MediaPauser never has to be answered.
///   * **It is exactly reversible.** We write one number and put the same number back — not a
///     toggle whose meaning depends on state we cannot read.
///   * **It needs no permission.** No Accessibility, no synthetic events, no Apple Events.
///
/// The one thing it will not do is separate *your* audio from everyone else's: macOS has no public
/// per-app output volume, so what changes is the default output device — which is what "把所有其他
/// 音量调成 0" actually means, given nothing else in the app makes a sound while you are talking.
///
/// Known failure: a hard crash mid-dictation leaves the volume at 0, because the restore lives in
/// this process. Every ordinary way out of a session calls `restore()`, including quitting, so it
/// takes an actual crash — and the fix is one keypress. Persisting the old level to disk to survive
/// that was considered and dropped: a stale file that "restores" a volume from last Tuesday is a
/// worse bug than the one it fixes.
@MainActor
final class VolumeDucker {
    static let shared = VolumeDucker()

    /// What we turned down, so we can put back exactly that and nothing else. nil means we are not
    /// currently holding anything down.
    private var ducked: Ducked?

    private struct Ducked {
        let device: AudioDeviceID
        /// The elements we actually wrote to, with the level each one had before.
        let levels: [(element: AudioObjectPropertyElement, level: Float32)]
        /// True when the device had no settable volume and we used mute instead.
        let muted: Bool
    }

    private init() {}

    /// Call this before starting the mic. Cheap and idempotent.
    func silence() {
        guard ducked == nil, ConfigStore.shared.config.silenceOutputWhileDictating else { return }
        guard let device = OutputDevice.current else { return }

        // Every element that reports a settable volume, remembered before it is written. A device
        // usually answers on the main element alone; the per-channel pair is for the ones that
        // only expose volume per channel.
        var levels: [(element: AudioObjectPropertyElement, level: Float32)] = []
        for element in OutputDevice.volumeElements(of: device) {
            guard let level = OutputDevice.volume(device, element) else { continue }
            guard OutputDevice.setVolume(device, element, 0) else { continue }
            levels.append((element, level))
        }

        if !levels.isEmpty {
            ducked = Ducked(device: device, levels: levels, muted: false)
            L("output silenced (was \(levels.map { String(format: "%.2f", $0.level) }.joined(separator: "/")))")
            return
        }

        // HDMI, AirPlay and a good number of USB DACs carry their volume in hardware and refuse
        // `VolumeScalar` outright. Without this fallback the setting would be a switch that does
        // nothing on exactly those machines. Mute is not "volume 0" — the slider does not move —
        // but it is the same silence, and it is just as reversible.
        if OutputDevice.setMuted(device, true) {
            ducked = Ducked(device: device, levels: [], muted: true)
            L("output muted (device has no settable volume)")
        } else {
            L("output volume not settable on this device; leaving it alone")
        }
    }

    /// Safe to call from every path out of a session — it does nothing unless we silenced something.
    func restore() {
        guard let ducked else { return }
        self.ducked = nil

        if ducked.muted {
            OutputDevice.setMuted(ducked.device, false)
            L("output unmuted")
            return
        }

        for (element, level) in ducked.levels {
            // If it is no longer 0, you reached for the volume key while talking. That is a
            // decision, and putting back the old number would silently undo it.
            guard let now = OutputDevice.volume(ducked.device, element), now < 0.001 else {
                L("output left alone: volume changed during the session")
                continue
            }
            OutputDevice.setVolume(ducked.device, element, level)
        }
        L("output restored")
    }
}

// MARK: - The default output device

/// The handful of CoreAudio calls this needs, kept apart from the policy above.
///
/// Separate from `AudioOutput` in MediaPauser.swift on purpose: that one answers "who is playing",
/// which is a question with no reliable answer. These are plain reads and writes of a number.
enum OutputDevice {
    /// Whatever the sound is coming out of right now.
    ///
    /// Read at silence time and remembered, not read again at restore: plugging in AirPods mid
    /// sentence changes the answer, and the device we owe a volume to is the one we took it from.
    static var current: AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         0, nil, &size, &device) == noErr,
              device != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return device
    }

    /// Where to write the volume, best first: the main element is the master slider and is what
    /// nearly every device answers on. The stereo pair is the fallback for devices that only
    /// expose volume per channel — asked for by name rather than assumed to be 1 and 2, because on
    /// a multi-channel interface the pair macOS calls "stereo" can be any two of them.
    static func volumeElements(of device: AudioDeviceID) -> [AudioObjectPropertyElement] {
        if isVolumeSettable(device, kAudioObjectPropertyElementMain) {
            return [kAudioObjectPropertyElementMain]
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyPreferredChannelsForStereo,
            mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var channels: (UInt32, UInt32) = (1, 2)
        var size = UInt32(MemoryLayout<(UInt32, UInt32)>.size)
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &channels) != noErr {
            channels = (1, 2)
        }
        return [channels.0, channels.1].filter { isVolumeSettable(device, $0) }
    }

    static func volume(_ device: AudioDeviceID, _ element: AudioObjectPropertyElement) -> Float32? {
        var address = volumeAddress(element)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    @discardableResult
    static func setVolume(_ device: AudioDeviceID, _ element: AudioObjectPropertyElement,
                          _ value: Float32) -> Bool {
        guard isVolumeSettable(device, element) else { return false }
        var address = volumeAddress(element)
        var value = value
        return AudioObjectSetPropertyData(device, &address, 0, nil,
                                          UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    @discardableResult
    static func setMuted(_ device: AudioDeviceID, _ muted: Bool) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard isSettable(device, &address) else { return false }
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil,
                                          UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private static func isVolumeSettable(_ device: AudioDeviceID,
                                         _ element: AudioObjectPropertyElement) -> Bool {
        var address = volumeAddress(element)
        return isSettable(device, &address)
    }

    /// `HasProperty` and `IsPropertySettable` are both needed: a device can report a volume it will
    /// not let you write (HDMI does exactly this), and asking only the first gets you a silent
    /// no-op instead of a fallback.
    private static func isSettable(_ device: AudioDeviceID,
                                   _ address: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    private static func volumeAddress(_ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput, mElement: element)
    }
}
