import Foundation
import CoreAudio
import AudioToolbox

// Captures the mixed output of every process on the Mac using a Core Audio
// global process tap (macOS 14.2+). The tap is attached to a private aggregate
// device so we get an IOProc callback with the system mix.

enum TapError: LocalizedError {
    case status(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .status(let what, let s): return "\(what) gagal (OSStatus \(s))"
        }
    }
}

private func check(_ s: OSStatus, _ what: String) throws {
    if s != noErr { throw TapError.status(what, s) }
}

enum CA {
    static func address(_ sel: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ initial: T) throws -> T {
        var addr = address(sel)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        try withUnsafeMutablePointer(to: &value) { p in
            try check(AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, p), "Baca property")
        }
        return value
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) throws -> String {
        var addr = address(sel)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        try check(AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value), "Baca string property")
        return (value?.takeRetainedValue() as String?) ?? ""
    }

    static func defaultOutputDevice() throws -> AudioObjectID {
        try get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(kAudioObjectUnknown))
    }

    /// Hardware and virtual devices that have output channels.
    static func outputDevices() -> [OutputDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let ch = outputChannels(id)
            guard ch > 0, let uid = try? string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("loudnessmeter.agg.") else { return nil }
            return OutputDevice(id: id, uid: uid, name: (try? string(id, kAudioObjectPropertyName)) ?? uid, channels: ch)
        }
    }

    static func device(uid: String) -> AudioObjectID? {
        outputDevices().first { $0.uid == uid }?.id
    }

    /// Channels of the first output stream, the stream a device tap reads.
    static func outputChannels(_ id: AudioObjectID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.first.map { Int($0.mNumberChannels) } ?? 0
    }
}

extension CA {
    /// "ch 1–2 (Analog 1 / Analog 2)" when the driver names its channels, else "ch 1–2".
    static func pairLabel(_ id: AudioObjectID, _ pair: Int) -> String {
        let a = pair * 2 + 1, b = a + 1
        func name(_ ch: Int) -> String? {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyElementName,
                                                  mScope: kAudioObjectPropertyScopeOutput, mElement: UInt32(ch))
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var value: Unmanaged<CFString>?
            guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr,
                  let s = value?.takeRetainedValue() as String?, !s.isEmpty else { return nil }
            return s
        }
        guard let na = name(a), let nb = name(b) else { return "ch \(a)–\(b)" }
        return "ch \(a)–\(b) (\(na) / \(nb))"
    }
}

struct OutputDevice {
    let id: AudioObjectID
    let uid: String
    let name: String
    let channels: Int
}

/// What the meter listens to. No device: every app mixed to stereo (global tap).
/// A device: only audio sent to that device, without downmix, one channel pair.
/// The global stereo mix averages all channels of a multichannel output
/// (e.g. 70-ch MADIface Pro reads ~31 dB low), so pro interfaces need a device source.
struct MeterSource: Hashable {
    var deviceUID: String?
    var pair = 0   // 0 = ch 1–2, 1 = ch 3–4, ...

    static var saved: MeterSource {
        get {
            MeterSource(deviceUID: UserDefaults.standard.string(forKey: "sourceUID"),
                        pair: UserDefaults.standard.integer(forKey: "sourcePair"))
        }
        set {
            UserDefaults.standard.set(newValue.deviceUID, forKey: "sourceUID")
            UserDefaults.standard.set(newValue.pair, forKey: "sourcePair")
        }
    }

    /// Every selectable source with its menu label.
    static func all() -> [(MeterSource, String)] {
        var out: [(MeterSource, String)] = [(MeterSource(), "Semua aplikasi (stereo)")]
        for d in CA.outputDevices() {
            if d.channels <= 2 {
                out.append((MeterSource(deviceUID: d.uid), d.name))
            } else {
                for p in 0..<(d.channels / 2) {
                    out.append((MeterSource(deviceUID: d.uid, pair: p), "\(d.name) · \(CA.pairLabel(d.id, p))"))
                }
            }
        }
        return out
    }
}

final class SystemAudioTap {
    typealias Handler = (UnsafePointer<AudioBufferList>) -> Void

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "meter.audio.io", qos: .userInteractive)

    private(set) var format = AudioStreamBasicDescription()
    private(set) var outputDeviceName = ""
    private(set) var deviceID = AudioObjectID(kAudioObjectUnknown)   // device whose clock/rate we follow
    /// Channels to skip from the end of the tap so the engine reads the chosen pair.
    private(set) var skipFromEnd = 0

    func start(source: MeterSource, handler: @escaping Handler) throws {
        stop()

        // A device that was unplugged falls back to the global mix instead of failing.
        let deviceTap = source.deviceUID.flatMap { CA.device(uid: $0) }
        let outID = try deviceTap ?? CA.defaultOutputDevice()
        deviceID = outID
        let outUID = try CA.string(outID, kAudioDevicePropertyDeviceUID)
        let name = (try? CA.string(outID, kAudioObjectPropertyName)) ?? "Unknown"

        let desc: CATapDescription
        var pair = 0
        if deviceTap != nil {
            // shortcut: taps the device's first output stream only, add a stream choice if a device ever splits channels across streams
            desc = CATapDescription(__excludingProcesses: [], andDeviceUID: outUID, withStream: 0)
            let ch = CA.outputChannels(outID)
            pair = ch > 2 ? min(source.pair, ch / 2 - 1) : 0
            outputDeviceName = ch > 2 ? "\(name) · \(CA.pairLabel(outID, pair))" : name
        } else {
            desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            outputDeviceName = "Semua aplikasi → \(name)"
        }
        desc.uuid = UUID()
        desc.name = "System Loudness Meter Tap"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var tid = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(desc, &tid), "Membuat process tap")
        tapID = tid
        format = try CA.get(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription())
        skipFromEnd = deviceTap != nil ? max(0, Int(format.mChannelsPerFrame) - pair * 2 - 2) : 0

        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "System Loudness Meter",
            kAudioAggregateDeviceUIDKey: "loudnessmeter.agg." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]

        var agg = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &agg), "Membuat aggregate device")
        aggregateID = agg

        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, inData, _, _, _ in
            handler(inData)
        }, "Membuat IOProc")
        try check(AudioDeviceStart(aggregateID, procID), "Memulai capture")
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let p = procID {
                AudioDeviceStop(aggregateID, p)
                AudioDeviceDestroyIOProcID(aggregateID, p)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}
