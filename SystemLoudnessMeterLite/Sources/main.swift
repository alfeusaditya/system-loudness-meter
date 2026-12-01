import AppKit
import CoreAudio
import ServiceManagement

// Menu-bar-only loudness meter. No window, no SwiftUI: one NSStatusItem whose
// title is refreshed 4x per second, plus a menu with the full readout.

enum DisplayMode: String, CaseIterable {
    case shortTerm = "Short-term"
    case integrated = "Integrated"
    case momentary = "Momentary"
}

func fmt(_ v: Double) -> String {
    guard v.isFinite else { return "−∞" }
    return String(format: "%.1f", v).replacingOccurrences(of: "-", with: "−")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let tap = SystemAudioTap()
    private let shared = SharedMeterState()
    private let box = EngineBox()
    private var analyzer = LoudnessAnalyzer()
    private var timer: Timer?
    private var restartWork: DispatchWorkItem?
    private var rateListener: (AudioObjectID, AudioObjectPropertyListenerBlock)?
    private var errorText: String?
    private var lastTitle = ""
    private var menuOpen = false
    private let debug = ProcessInfo.processInfo.environment["LOUDNESS_DEBUG"] != nil

    private var mode: DisplayMode = DisplayMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .shortTerm {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }

    private let mItem = NSMenuItem(), sItem = NSMenuItem(), iItem = NSMenuItem()
    private let lraItem = NSMenuItem(), tpItem = NSMenuItem(), statusItem = NSMenuItem()
    private var modeItems: [NSMenuItem] = []
    private let sourceMenu = NSMenu()
    private var source = MeterSource.saved {
        didSet { MeterSource.saved = source }
    }
    private let loginItem = NSMenuItem(title: "Buka saat login", action: #selector(toggleLogin), keyEquivalent: "")

    func applicationDidFinishLaunching(_ n: Notification) {
        item.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        buildMenu()
        var addr = CA.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.scheduleRestart()
        }
        start()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)   // keeps updating while the menu is open
        timer = t
    }

    // MARK: - Capture

    private func start() {
        tap.stop()
        box.engine = nil
        do {
            let b = box
            try tap.start(source: source) { list in b.engine?.process(list) }
            let f = tap.format
            guard f.mFormatID == kAudioFormatLinearPCM, f.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  f.mBitsPerChannel == 32 else { throw TapError.status("Format tap tidak didukung", -1) }
            box.engine = LoudnessEngine(sampleRate: f.mSampleRate, shared: shared, skipFromEnd: tap.skipFromEnd)
            errorText = nil
            statusItem.title = "\(tap.outputDeviceName) · \(String(format: "%.1f", f.mSampleRate / 1000)) kHz"
            installRateListener()
        } catch {
            errorText = error.localizedDescription
            statusItem.title = errorText ?? ""
        }
    }

    private func scheduleRestart() {
        restartWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.start() }
        restartWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    private func installRateListener() {
        var addr = CA.address(kAudioDevicePropertyNominalSampleRate)
        if let (dev, block) = rateListener {
            AudioObjectRemovePropertyListenerBlock(dev, &addr, .main, block)
            rateListener = nil
        }
        let dev = tap.deviceID
        guard dev != kAudioObjectUnknown else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRestart() }
        if AudioObjectAddPropertyListenerBlock(dev, &addr, .main, block) == noErr { rateListener = (dev, block) }
    }

    // MARK: - Update

    private func tick() {
        for b in shared.drain().blocks { analyzer.add(b, accumulate: true) }

        let value: Double
        switch mode {
        case .shortTerm: value = analyzer.shortTerm
        case .integrated: value = analyzer.integrated
        case .momentary: value = analyzer.momentary
        }
        let title = errorText != nil ? "LUFS ⚠︎" : "\(fmt(value)) LUFS"
        if title != lastTitle {
            item.button?.title = title
            lastTitle = title
            if debug { FileHandle.standardError.write("\(title) I \(fmt(analyzer.integrated))\n".data(using: .utf8)!) }
        }
        if menuOpen { updateMenuValues() }
    }

    private func updateMenuValues() {
        mItem.title = "Momentary      \(fmt(analyzer.momentary)) LUFS"
        sItem.title = "Short-term       \(fmt(analyzer.shortTerm)) LUFS"
        iItem.title = "Integrated        \(fmt(analyzer.integrated)) LUFS"
        lraItem.title = "LRA                 \(fmt(analyzer.lra)) LU"
        let tp = analyzer.maxTruePeak
        tpItem.title = "True Peak max  \(fmt(dB(max(tp.0, tp.1)))) dBTP"
    }

    // MARK: - Menu

    private func buildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        for i in [mItem, sItem, iItem, lraItem, tpItem] { i.isEnabled = false; menu.addItem(i) }
        menu.addItem(.separator())
        statusItem.isEnabled = false
        menu.addItem(statusItem)
        menu.addItem(.separator())

        let show = NSMenuItem(title: "Tampilkan di menu bar", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for m in DisplayMode.allCases {
            let mi = NSMenuItem(title: m.rawValue, action: #selector(pickMode(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = m.rawValue
            modeItems.append(mi)
            sub.addItem(mi)
        }
        show.submenu = sub
        menu.addItem(show)

        let src = NSMenuItem(title: "Sumber", action: nil, keyEquivalent: "")
        src.submenu = sourceMenu
        menu.addItem(src)

        let reset = NSMenuItem(title: "Reset Integrated / LRA / Peak", action: #selector(reset), keyEquivalent: "r")
        reset.target = self
        menu.addItem(reset)
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Keluar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        updateMenuValues()
        for mi in modeItems { mi.state = (mi.representedObject as? String) == mode.rawValue ? .on : .off }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        // Rebuilt on open so plugged/unplugged interfaces show up.
        sourceMenu.removeAllItems()
        for (s, label) in MeterSource.all() {
            let mi = NSMenuItem(title: label, action: #selector(pickSource(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = s
            mi.state = s == source ? .on : .off
            sourceMenu.addItem(mi)
            if s.deviceUID == nil { sourceMenu.addItem(.separator()) }
        }
    }

    @objc private func pickSource(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? MeterSource, s != source else { return }
        source = s
        analyzer.reset()   // readings from the old source don't belong to the new one
        start()
        lastTitle = ""
        tick()
    }

    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    @objc private func pickMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let m = DisplayMode(rawValue: raw) { mode = m }
        lastTitle = ""
        tick()
    }

    @objc private func reset() {
        analyzer.reset()
        lastTitle = ""
        tick()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            NSSound.beep()
        }
    }
}

final class EngineBox: @unchecked Sendable {
    var engine: LoudnessEngine?
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
