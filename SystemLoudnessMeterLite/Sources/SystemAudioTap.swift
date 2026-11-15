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
}

final class SystemAudioTap {
    typealias Handler = (UnsafePointer<AudioBufferList>) -> Void

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "meter.audio.io", qos: .userInteractive)

    private(set) var format = AudioStreamBasicDescription()
    private(set) var outputDeviceName = ""

    func start(handler: @escaping Handler) throws {
        stop()

        let outID = try CA.defaultOutputDevice()
        let outUID = try CA.string(outID, kAudioDevicePropertyDeviceUID)
        outputDeviceName = (try? CA.string(outID, kAudioObjectPropertyName)) ?? "Unknown"

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.name = "System Loudness Meter Tap"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var tid = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(desc, &tid), "Membuat process tap")
        tapID = tid
        format = try CA.get(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription())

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
