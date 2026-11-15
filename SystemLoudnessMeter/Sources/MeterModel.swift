import Foundation
import CoreAudio
import AppKit
import SwiftUI

enum LoudnessTarget: String, CaseIterable, Identifiable {
    case spotify = "Spotify / YouTube (−14)"
    case apple = "Apple Music (−16)"
    case podcast = "Podcast (−16)"
    case ebu = "EBU R128 (−23)"
    case atsc = "ATSC A/85 (−24)"

    var id: String { rawValue }
    var lufs: Double {
        switch self {
        case .spotify: return -14
        case .apple, .podcast: return -16
        case .ebu: return -23
        case .atsc: return -24
        }
    }
    var ceiling: Double { self == .atsc ? -2 : -1 }
}

@MainActor
final class MeterModel: ObservableObject {
    static let historyLength = 600 // 60 s at 10 blocks/s
    static let debug = ProcessInfo.processInfo.environment["LOUDNESS_DEBUG"] != nil

    @Published var momentary = -Double.infinity
    @Published var shortTerm = -Double.infinity
    @Published var integrated = -Double.infinity
    @Published var lra = 0.0
    @Published var maxMomentary = -Double.infinity
    @Published var maxShortTerm = -Double.infinity
    @Published var maxTruePeak = -Double.infinity
    @Published var maxTruePeakL = -Double.infinity
    @Published var maxTruePeakR = -Double.infinity
    @Published var measuredSeconds = 0.0

    // Bar meters (dBTP) with ballistics
    @Published var peakL = -Double.infinity
    @Published var peakR = -Double.infinity
    @Published var holdL = -Double.infinity
    @Published var holdR = -Double.infinity

    @Published var momentaryHistory: [Double] = []
    @Published var shortTermHistory: [Double] = []

    @Published var deviceName = "—"
    @Published var sampleRate = 0.0
    @Published var oversampling = 4
    @Published var status = "Memulai…"
    @Published var running = false
    @Published var signalPresent = false
    @Published var menuText = "— LUFS"

    @Published var target: LoudnessTarget = .spotify {
        didSet { UserDefaults.standard.set(target.rawValue, forKey: "target") }
    }
    @Published var paused = false
    @Published var alwaysOnTop = false {
        didSet { applyWindowLevel() }
    }

    private let tap = SystemAudioTap()
    private let shared = SharedMeterState()
    private var engine: LoudnessEngine?
    private var analyzer = LoudnessAnalyzer()
    private var timer: Timer?
    private var lastTick = Date()
    private var holdTimeL = Date.distantPast
    private var holdTimeR = Date.distantPast
    private var lastCallbacks = 0
    private var lastCallbackTime = Date()
    private var lastSignalTime = Date.distantPast
    private var menuCounter = 0
    private var restartWork: DispatchWorkItem?
    private var rateListener: (AudioObjectID, AudioObjectPropertyListenerBlock)?

    init() {
        if let saved = UserDefaults.standard.string(forKey: "target"),
           let t = LoudnessTarget(rawValue: saved) { target = t }
        installDefaultDeviceListener()
        start()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: - Capture lifecycle

    func start() {
        tap.stop()
        do {
            // Engine is created after the tap reports its format, but the IO
            // block must exist first, so it reads the engine through a box.
            let box = EngineBox()
            try tap.start { list in box.engine?.process(list) }
            let fmt = tap.format
            guard fmt.mFormatID == kAudioFormatLinearPCM,
                  fmt.mFormatFlags & kAudioFormatFlagIsFloat != 0, fmt.mBitsPerChannel == 32 else {
                throw TapError.status("Format tap tidak didukung", -1)
            }
            let e = LoudnessEngine(sampleRate: fmt.mSampleRate, shared: shared)
            box.engine = e
            engine = e
            sampleRate = fmt.mSampleRate
            oversampling = e.oversampling
            deviceName = tap.outputDeviceName
            running = true
            status = "Mengukur"
            lastCallbackTime = Date()
            installRateListener()
        } catch {
            running = false
            status = error.localizedDescription
        }
    }

    private func scheduleRestart() {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.start() }
        }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func installDefaultDeviceListener() {
        var addr = CA.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleRestart() }
        }
    }

    private func installRateListener() {
        var addr = CA.address(kAudioDevicePropertyNominalSampleRate)
        if let (dev, block) = rateListener {
            AudioObjectRemovePropertyListenerBlock(dev, &addr, .main, block)
            rateListener = nil
        }
        guard let dev = try? CA.defaultOutputDevice() else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleRestart() }
        }
        if AudioObjectAddPropertyListenerBlock(dev, &addr, .main, block) == noErr {
            rateListener = (dev, block)
        }
    }

    // MARK: - Controls

    func reset() {
        analyzer.reset()
        momentaryHistory.removeAll()
        shortTermHistory.removeAll()
        holdL = -.infinity; holdR = -.infinity
        publishAnalyzer()
    }

    func applyWindowLevel() {
        for w in NSApp.windows where w.styleMask.contains(.titled) {
            w.level = alwaysOnTop ? .floating : .normal
            w.collectionBehavior = alwaysOnTop ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
        }
    }

    // MARK: - UI update

    private func tick() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now

        let (blocks, peak, callbacks) = shared.drain()
        for b in blocks {
            analyzer.add(b, accumulate: !paused)
            momentaryHistory.append(analyzer.momentary)
            shortTermHistory.append(analyzer.shortTerm)
        }
        if momentaryHistory.count > Self.historyLength {
            momentaryHistory.removeFirst(momentaryHistory.count - Self.historyLength)
            shortTermHistory.removeFirst(shortTermHistory.count - Self.historyLength)
        }
        if !blocks.isEmpty { publishAnalyzer() }

        // Bar ballistics: instant attack, 24 dB/s release, 2 s peak hold
        let decay = 24.0 * dt
        let l = dB(peak.0), r = dB(peak.1)
        peakL = max(l, (peakL.isFinite ? peakL : -120) - decay)
        peakR = max(r, (peakR.isFinite ? peakR : -120) - decay)
        if peakL < -90 { peakL = -.infinity }
        if peakR < -90 { peakR = -.infinity }
        if l >= holdL || now.timeIntervalSince(holdTimeL) > 2 { holdL = l; holdTimeL = now }
        if r >= holdR || now.timeIntervalSince(holdTimeR) > 2 { holdR = r; holdTimeR = now }

        if max(peak.0, peak.1) > 1e-6 { lastSignalTime = now }
        signalPresent = now.timeIntervalSince(lastSignalTime) < 1

        if callbacks != lastCallbacks {
            lastCallbacks = callbacks
            lastCallbackTime = now
            if running { status = paused ? "Dijeda (M/S tetap jalan)" : "Mengukur" }
        } else if running && now.timeIntervalSince(lastCallbackTime) > 2 {
            status = "Tidak ada data audio dari sistem"
        }

        menuCounter += 1
        if menuCounter >= 8 {
            menuCounter = 0
            menuText = "S \(fmt(analyzer.shortTerm))  I \(fmt(analyzer.integrated))  TP \(fmt(maxTruePeak))"
            if Self.debug {
                FileHandle.standardError.write("[\(status)] \(deviceName) \(sampleRate) cb=\(callbacks) \(menuText) peakL=\(fmt(peakL))\n".data(using: .utf8)!)
            }
        }
    }

    private func publishAnalyzer() {
        momentary = analyzer.momentary
        shortTerm = analyzer.shortTerm
        integrated = analyzer.integrated
        lra = analyzer.lra
        maxMomentary = analyzer.maxMomentary
        maxShortTerm = analyzer.maxShortTerm
        maxTruePeakL = dB(analyzer.maxTruePeak.0)
        maxTruePeakR = dB(analyzer.maxTruePeak.1)
        maxTruePeak = max(maxTruePeakL, maxTruePeakR)
        measuredSeconds = analyzer.measuredSeconds
    }
}

private final class EngineBox: @unchecked Sendable {
    var engine: LoudnessEngine?
}

func fmt(_ v: Double, digits: Int = 1) -> String {
    guard v.isFinite else { return "−∞" }
    return String(format: "%.\(digits)f", v).replacingOccurrences(of: "-", with: "−")
}
