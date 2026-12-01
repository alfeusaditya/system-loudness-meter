import Observation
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

/// @Observable: SwiftUI tracks each property per view, so 30 Hz peak updates redraw only the meter bars,
/// not the whole window (the old ObservableObject invalidated everything on every set).
@MainActor @Observable
final class MeterModel {
    static let historyLength = 600 // 60 s at 10 blocks/s
    static let debug = ProcessInfo.processInfo.environment["LOUDNESS_DEBUG"] != nil

    var momentary = -Double.infinity
    var shortTerm = -Double.infinity
    var integrated = -Double.infinity
    var lra = 0.0
    var maxMomentary = -Double.infinity
    var maxShortTerm = -Double.infinity
    var maxTruePeak = -Double.infinity
    var maxTruePeakL = -Double.infinity
    var maxTruePeakR = -Double.infinity
    var measuredSeconds = 0.0

    // Bar meters (dBTP) with ballistics
    @ObservationIgnored var peakL = -Double.infinity   // read by PeakBarsView's own 30 Hz timer, not SwiftUI
    @ObservationIgnored var peakR = -Double.infinity   // read by PeakBarsView's own 30 Hz timer, not SwiftUI
    @ObservationIgnored var holdL = -Double.infinity   // read by PeakBarsView's own 30 Hz timer, not SwiftUI
    @ObservationIgnored var holdR = -Double.infinity   // read by PeakBarsView's own 30 Hz timer, not SwiftUI

    @ObservationIgnored var momentaryHistory: [Double] = []   // views redraw on historyVersion (5 Hz)
    @ObservationIgnored var shortTermHistory: [Double] = []
    var historyVersion = 0
    @ObservationIgnored private var blocksSincePublish = 0

    var deviceName = "—"
    var sampleRate = 0.0
    var oversampling = 4
    var status = "Memulai…"
    var running = false
    var signalPresent = false
    var menuText = "— LUFS"

    var target: LoudnessTarget = .spotify {
        didSet { UserDefaults.standard.set(target.rawValue, forKey: "target") }
    }
    var source = MeterSource.saved {
        didSet {
            guard source != oldValue else { return }
            MeterSource.saved = source
            reset()   // readings from the old source don't belong to the new one
            start()
        }
    }
    var sources: [(MeterSource, String)] = []   // refreshed on each start, not per redraw
    var paused = false
    var alwaysOnTop = false {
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
        sources = MeterSource.all()
        do {
            // Engine is created after the tap reports its format, but the IO
            // block must exist first, so it reads the engine through a box.
            let box = EngineBox()
            try tap.start(source: source) { list in box.engine?.process(list) }
            let fmt = tap.format
            guard fmt.mFormatID == kAudioFormatLinearPCM,
                  fmt.mFormatFlags & kAudioFormatFlagIsFloat != 0, fmt.mBitsPerChannel == 32 else {
                throw TapError.status("Format tap tidak didukung", -1)
            }
            let e = LoudnessEngine(sampleRate: fmt.mSampleRate, shared: shared, skipFromEnd: tap.skipFromEnd)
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
        let dev = tap.deviceID
        guard dev != kAudioObjectUnknown else { return }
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
        // Every block is measured; the UI is refreshed at 5 Hz (each SwiftUI refresh costs a window-wide layout pass).
        blocksSincePublish += blocks.count
        if blocksSincePublish >= 2 { blocksSincePublish = 0; publishAnalyzer() }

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
        let present = now.timeIntervalSince(lastSignalTime) < 1
        if present != signalPresent { signalPresent = present }   // sets notify even when unchanged

        if callbacks != lastCallbacks {
            lastCallbacks = callbacks
            lastCallbackTime = now
            let st = paused ? "Dijeda (M/S tetap jalan)" : "Mengukur"
            if running && status != st { status = st }
        } else if running && now.timeIntervalSince(lastCallbackTime) > 2 {
            if status != "Hening (tidak ada audio ke device ini)" { status = "Hening (tidak ada audio ke device ini)" }
        }

        menuCounter += 1
        if menuCounter >= 30 {   // menu bar text once per second: each status-item refresh is a SwiftUI pass
            menuCounter = 0
            let mt = "S \(fmt(analyzer.shortTerm))  I \(fmt(analyzer.integrated))  TP \(fmt(maxTruePeak))"
            if mt != menuText { menuText = mt }
            if Self.debug {
                FileHandle.standardError.write("[\(status)] \(deviceName) \(sampleRate) cb=\(callbacks) \(menuText) peakL=\(fmt(peakL))\n".data(using: .utf8)!)
            }
        }
    }

    private func publishAnalyzer() {
        historyVersion &+= 1
        if momentary != analyzer.momentary { momentary = analyzer.momentary }
        if shortTerm != analyzer.shortTerm { shortTerm = analyzer.shortTerm }
        if integrated != analyzer.integrated { integrated = analyzer.integrated }
        if lra != analyzer.lra { lra = analyzer.lra }
        if maxMomentary != analyzer.maxMomentary { maxMomentary = analyzer.maxMomentary }
        if maxShortTerm != analyzer.maxShortTerm { maxShortTerm = analyzer.maxShortTerm }
        maxTruePeakL = dB(analyzer.maxTruePeak.0)
        maxTruePeakR = dB(analyzer.maxTruePeak.1)
        maxTruePeak = max(maxTruePeakL, maxTruePeakR)
        if Int(analyzer.measuredSeconds) != Int(measuredSeconds) || analyzer.measuredSeconds < measuredSeconds {
            measuredSeconds = analyzer.measuredSeconds   // display shows whole seconds
        }
    }
}

private final class EngineBox: @unchecked Sendable {
    var engine: LoudnessEngine?
}

func fmt(_ v: Double, digits: Int = 1) -> String {
    guard v.isFinite else { return "−∞" }
    return String(format: "%.\(digits)f", v).replacingOccurrences(of: "-", with: "−")
}
