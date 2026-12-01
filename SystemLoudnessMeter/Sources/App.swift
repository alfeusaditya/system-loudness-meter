import SwiftUI
import AppKit

@main
struct SystemLoudnessMeterApp: App {
    @State private var model = MeterModel()

    var body: some Scene {
        Window("System Loudness Meter", id: "main") {
            ContentView()
                .environment(model)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 820, height: 600)

        MenuBarExtra {
            MenuContent().environment(model)
        } label: {
            MenuLabel(model: model)
        }
    }
}

/// Own view: reading menuText in the App body re-evaluated the whole scene, window included (~3% CPU).
struct MenuLabel: View {
    let model: MeterModel
    var body: some View { Text(model.menuText).monospacedDigit() }
}

// MARK: - Palette

enum Palette {
    static let bg = Color(red: 0.055, green: 0.06, blue: 0.075)
    static let card = Color(red: 0.10, green: 0.11, blue: 0.13)
    static let line = Color.white.opacity(0.08)
    static let dim = Color.white.opacity(0.45)
    static let ok = Color(red: 0.30, green: 0.85, blue: 0.50)
    static let warn = Color(red: 1.0, green: 0.70, blue: 0.20)
    static let hot = Color(red: 1.0, green: 0.30, blue: 0.30)
    static let quiet = Color(red: 0.55, green: 0.70, blue: 1.0)
    static let momentary = Color(red: 0.55, green: 0.70, blue: 1.0)
    static let shortTerm = Color(red: 1.0, green: 0.80, blue: 0.35)

    static func loudness(_ v: Double, target: Double) -> Color {
        guard v.isFinite else { return dim }
        let d = v - target
        if d > 3 { return hot }
        if d > 1 { return warn }
        if d >= -1 { return ok }
        return .white
    }

    static func peak(_ v: Double, ceiling: Double) -> Color {
        guard v.isFinite else { return dim }
        if v > 0 { return hot }
        if v > ceiling { return warn }
        return .white
    }
}

// MARK: - Main window

// Each panel is its own view reading only its own model properties (Observation tracks per view),
// so a 10 Hz loudness update no longer re-evaluates the whole window.
struct ContentView: View {
    @Environment(MeterModel.self) var m

    var body: some View {
        VStack(spacing: 14) {
            HeaderBar()
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) {
                    BigReadouts()
                    StatRow()
                    HistoryPanel()
                        .frame(minHeight: 170)
                        .card()
                }
                MetersPanel()
            }
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 540)
        .background(Palette.bg)
        .onAppear { m.applyWindowLevel() }
    }
}

struct HistoryPanel: View {
    @Environment(MeterModel.self) var m
    var body: some View {
        _ = m.historyVersion   // the only tracked dependency for the (untracked) history arrays
        return HistoryGraph(momentary: m.momentaryHistory, shortTerm: m.shortTermHistory, target: m.target.lufs)
    }
}

/// Title, status and controls.
struct HeaderBar: View {
    @Environment(MeterModel.self) var m

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(!m.running ? Palette.hot : (m.signalPresent ? Palette.ok : Palette.dim))
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text("System Loudness Meter").font(.system(size: 15, weight: .semibold))
                Text("\(m.status) · \(m.deviceName) · \(m.sampleRate > 0 ? String(format: "%.1f kHz", m.sampleRate / 1000) : "—") · TP \(m.oversampling)×")
                    .font(.system(size: 11)).foregroundStyle(Palette.dim).lineLimit(1)
            }
            Spacer()
            Picker("Sumber", selection: Bindable(m).source) {
                ForEach(m.sources, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden()
            .frame(width: 220)
            .help("Pilih device + pasangan channel untuk interface multichannel (mis. MADIface Pro ch 1–2)")
            Picker("Target", selection: Bindable(m).target) {
                ForEach(LoudnessTarget.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .frame(width: 200)
            Button(m.paused ? "Lanjut" : "Jeda") { m.paused.toggle() }
            Button("Reset") { m.reset() }.keyboardShortcut("r", modifiers: .command)
            Toggle(isOn: Bindable(m).alwaysOnTop) { Image(systemName: "pin.fill") }
                .toggleStyle(.button)
                .help("Selalu di atas jendela lain")
            if !m.running {
                Button("Coba lagi") { m.start() }
            }
        }
    }
}

/// Momentary / short-term / integrated.
struct BigReadouts: View {
    @Environment(MeterModel.self) var m

    var body: some View {
        HStack(spacing: 14) {
            BigValue(title: "MOMENTARY", unit: "LUFS", value: m.momentary,
                     color: Palette.loudness(m.momentary, target: m.target.lufs))
            BigValue(title: "SHORT-TERM", unit: "LUFS", value: m.shortTerm,
                     color: Palette.loudness(m.shortTerm, target: m.target.lufs))
            BigValue(title: "INTEGRATED", unit: "LUFS", value: m.integrated,
                     color: Palette.loudness(m.integrated, target: m.target.lufs),
                     footnote: deltaText)
        }
    }

    private var deltaText: String {
        guard m.integrated.isFinite else { return "target \(fmt(m.target.lufs))" }
        let d = m.integrated - m.target.lufs
        return (d >= 0 ? "+" : "") + fmt(d) + " LU dari target"
    }
}

/// True peak max, LRA, max M/S, duration.
struct StatRow: View {
    @Environment(MeterModel.self) var m

    var body: some View {
        HStack(spacing: 14) {
            SmallValue(title: "TRUE PEAK MAX", value: "\(fmt(m.maxTruePeak)) dBTP",
                       color: Palette.peak(m.maxTruePeak, ceiling: m.target.ceiling),
                       sub: "L \(fmt(m.maxTruePeakL))  R \(fmt(m.maxTruePeakR))")
            SmallValue(title: "LRA", value: "\(fmt(m.lra)) LU", color: .white, sub: "loudness range")
            SmallValue(title: "MAX M / S", value: "\(fmt(m.maxMomentary)) / \(fmt(m.maxShortTerm))",
                       color: .white, sub: "LUFS")
            SmallValue(title: "DURASI", value: duration, color: .white,
                       sub: m.paused ? "dijeda" : "terukur")
        }
    }

    private var duration: String {
        let s = Int(m.measuredSeconds)
        return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }
}


/// Own view so the 30 Hz peak bars invalidate only this panel.
struct MetersPanel: View {
    @Environment(MeterModel.self) var m

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 6) {
                Text("TRUE PEAK").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.dim)
                HStack(spacing: 6) {
                    PeakBarsView(model: m, ceiling: m.target.ceiling).frame(width: 50)
                    Scale(range: -60...3, ticks: [3, 0, -3, -6, -9, -12, -18, -24, -30, -40, -50, -60])
                }
            }
            VStack(spacing: 6) {
                Text("LOUDNESS").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.dim)
                HStack(spacing: 6) {
                    LevelBar(label: "M", value: m.momentary, hold: m.maxMomentary, range: -54...0,
                             zones: [(m.target.lufs - 1, Palette.ok), (m.target.lufs + 1, Palette.warn), (m.target.lufs + 3, Palette.hot)],
                             base: Palette.quiet, marker: m.target.lufs)
                    LevelBar(label: "S", value: m.shortTerm, hold: m.maxShortTerm, range: -54...0,
                             zones: [(m.target.lufs - 1, Palette.ok), (m.target.lufs + 1, Palette.warn), (m.target.lufs + 3, Palette.hot)],
                             base: Palette.quiet, marker: m.target.lufs)
                    Scale(range: -54...0, ticks: [0, -6, -9, -12, -14, -16, -18, -23, -30, -36, -42, -48, -54])
                }
            }
        }
        .padding(12)
        .frame(width: 250)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.card))
    }
}

/// True-peak L/R bars drawn with CALayers on their own 30 Hz timer. Kept outside SwiftUI: a 30 Hz SwiftUI
/// update re-ran layout for the whole window (~22% CPU). Layer frame changes are composited on the GPU.
struct PeakBarsView: NSViewRepresentable {
    let model: MeterModel
    let ceiling: Double
    func makeNSView(context: Context) -> PeakBarsNSView { PeakBarsNSView(model: model) }
    func updateNSView(_ v: PeakBarsNSView, context: Context) { v.ceiling = ceiling }
}

final class PeakBarsNSView: NSView {
    static let range = -60.0...3.0
    let model: MeterModel
    var ceiling = -1.0
    private var bars: [(fill: [CALayer], hold: CALayer, back: CALayer)] = []
    private let markers = [CALayer(), CALayer()]
    private var labels: [CATextLayer] = []
    private var timer: Timer?

    init(model: MeterModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        for name in ["L", "R"] {
            let back = CALayer(); back.backgroundColor = NSColor.white.withAlphaComponent(0.05).cgColor; back.cornerRadius = 3
            let fill = [Palette.ok, Palette.warn, Palette.hot].map { c -> CALayer in let l = CALayer(); l.backgroundColor = NSColor(c).cgColor; return l }
            let hold = CALayer(); hold.backgroundColor = NSColor.white.cgColor
            [back] .forEach(layer!.addSublayer); fill.forEach(layer!.addSublayer); layer!.addSublayer(hold)
            bars.append((fill, hold, back))
            let t = CATextLayer(); t.string = name; t.fontSize = 10; t.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            t.foregroundColor = NSColor(Palette.dim).cgColor; t.alignmentMode = .center; t.contentsScale = 2
            layer!.addSublayer(t); labels.append(t)
        }
        markers.forEach { $0.backgroundColor = NSColor.white.withAlphaComponent(0.7).cgColor; layer!.addSublayer($0) }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.redraw() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }
    required init?(coder: NSCoder) { nil }
    deinit { timer?.invalidate() }

    private func redraw() {
        guard let w = window, w.occlusionState.contains(.visible) else { return }
        let barW: CGFloat = 22, gap: CGFloat = 6, labelH: CGFloat = 16
        let h = bounds.height - labelH - 4, r = Self.range
        func y(_ v: Double) -> CGFloat { labelH + 4 + h * CGFloat((min(max(v, r.lowerBound), r.upperBound) - r.lowerBound) / (r.upperBound - r.lowerBound)) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, (value, hold)) in [(model.peakL, model.holdL), (model.peakR, model.holdR)].enumerated() {
            let x = CGFloat(i) * (barW + gap), b = bars[i]
            b.back.frame = CGRect(x: x, y: y(r.lowerBound), width: barW, height: h)
            // zones: green to ceiling, amber to 0 dBTP, red above
            let v = value.isFinite ? value : r.lowerBound
            let edges = [r.lowerBound, ceiling, 0.0, r.upperBound]
            for z in 0..<3 {
                let lo = edges[z], hi = min(v, edges[z + 1])
                b.fill[z].frame = hi > lo ? CGRect(x: x, y: y(lo), width: barW, height: y(hi) - y(lo)) : .zero
            }
            b.hold.frame = hold.isFinite && hold > r.lowerBound ? CGRect(x: x, y: y(hold) - 1, width: barW, height: 2) : .zero
            markers[i].frame = CGRect(x: x - 2, y: y(ceiling) - 0.5, width: barW + 4, height: 1)
            labels[i].frame = CGRect(x: x, y: 0, width: barW, height: labelH)
        }
        CATransaction.commit()
    }
}

// MARK: - Components

extension View {
    func card() -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.card))
    }
}

struct BigValue: View {
    let title: String
    let unit: String
    let value: Double
    let color: Color
    var footnote: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.dim)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(fmt(value))
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .frame(width: 128, alignment: .leading)   // fixed width: a changing number must not re-layout the window
                Text(unit).font(.system(size: 12)).foregroundStyle(Palette.dim)
            }
            Text(footnote ?? " ").font(.system(size: 11)).foregroundStyle(Palette.dim)
        }
        .card()
    }
}

struct SmallValue: View {
    let title: String
    let value: String
    let color: Color
    let sub: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.dim)
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22, alignment: .leading)
            Text(sub).font(.system(size: 10)).foregroundStyle(Palette.dim).lineLimit(1)
        }
        .card()
    }
}

/// Vertical bar meter. `zones` are (threshold, color) pairs in ascending order.
struct LevelBar: View {
    let label: String
    let value: Double
    let hold: Double
    let range: ClosedRange<Double>
    let zones: [(Double, Color)]
    let base: Color
    let marker: Double?

    var body: some View {
        VStack(spacing: 4) {
            Canvas { ctx, size in
                let h = size.height, w = size.width
                func y(_ v: Double) -> CGFloat {
                    let c = min(max(v, range.lowerBound), range.upperBound)
                    return h * (1 - CGFloat((c - range.lowerBound) / (range.upperBound - range.lowerBound)))
                }
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: 3),
                         with: .color(.white.opacity(0.05)))
                if value.isFinite && value > range.lowerBound {
                    // Draw the lit segment zone by zone so colors stay fixed to the scale.
                    var lower = range.lowerBound
                    var color = base
                    for (threshold, c) in zones + [(range.upperBound, base)] {
                        let top = min(value, threshold)
                        if top > lower {
                            ctx.fill(Path(CGRect(x: 0, y: y(top), width: w, height: y(lower) - y(top))), with: .color(color))
                        }
                        if value <= threshold { break }
                        lower = threshold
                        color = c
                    }
                }
                if let mk = marker {
                    ctx.fill(Path(CGRect(x: -2, y: y(mk) - 0.5, width: w + 4, height: 1)), with: .color(.white.opacity(0.7)))
                }
                if hold.isFinite && hold > range.lowerBound {
                    ctx.fill(Path(CGRect(x: 0, y: y(hold) - 1, width: w, height: 2)), with: .color(.white))
                }
            }
            .frame(width: 22)
            Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.dim)
        }
    }
}

struct Scale: View {
    let range: ClosedRange<Double>
    let ticks: [Double]

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { g in
                ForEach(ticks, id: \.self) { t in
                    Text(t > 0 ? "+\(Int(t))" : "\(Int(t))")
                        .font(.system(size: 9)).monospacedDigit()
                        .foregroundStyle(Palette.dim)
                        .position(x: 12, y: g.size.height * (1 - CGFloat((t - range.lowerBound) / (range.upperBound - range.lowerBound))))
                }
            }
            .frame(width: 24)
            Text(" ").font(.system(size: 10))
        }
    }
}

struct HistoryGraph: View {
    let momentary: [Double]
    let shortTerm: [Double]
    let target: Double
    private let lo = -48.0, hi = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("RIWAYAT 60 DETIK").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.dim)
                Label("Momentary", systemImage: "circle.fill").foregroundStyle(Palette.momentary)
                Label("Short-term", systemImage: "circle.fill").foregroundStyle(Palette.shortTerm)
                Label("Target", systemImage: "minus").foregroundStyle(.white.opacity(0.7))
            }
            .font(.system(size: 10))
            .labelStyle(.titleAndIcon)
            .imageScale(.small)

            Canvas { ctx, size in
                let n = MeterModel.historyLength
                func y(_ v: Double) -> CGFloat {
                    size.height * (1 - CGFloat((min(max(v, lo), hi) - lo) / (hi - lo)))
                }
                func x(_ i: Int, count: Int) -> CGFloat {
                    size.width * CGFloat(n - count + i) / CGFloat(n - 1)
                }
                for g in stride(from: hi, through: lo, by: -6) {
                    ctx.fill(Path(CGRect(x: 0, y: y(g), width: size.width, height: 0.5)), with: .color(Palette.line))
                    ctx.draw(Text("\(Int(g))").font(.system(size: 9)).foregroundColor(Palette.dim),
                             at: CGPoint(x: 2, y: y(g) + 6), anchor: .leading)
                }
                ctx.fill(Path(CGRect(x: 0, y: y(target) - 0.5, width: size.width, height: 1)), with: .color(.white.opacity(0.7)))

                func line(_ data: [Double], _ color: Color, _ width: CGFloat) {
                    var p = Path()
                    var drawing = false
                    for (i, v) in data.enumerated() {
                        guard v.isFinite && v > lo else { drawing = false; continue }
                        let pt = CGPoint(x: x(i, count: data.count), y: y(v))
                        if drawing { p.addLine(to: pt) } else { p.move(to: pt); drawing = true }
                    }
                    ctx.stroke(p, with: .color(color), lineWidth: width)
                }
                line(momentary, Palette.momentary.opacity(0.75), 1)
                line(shortTerm, Palette.shortTerm, 2)
            }
        }
    }
}

// MARK: - Menu bar

struct MenuContent: View {
    @Environment(MeterModel.self) var m
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("Short-term: \(fmt(m.shortTerm)) LUFS")
        Text("Integrated: \(fmt(m.integrated)) LUFS")
        Text("True Peak max: \(fmt(m.maxTruePeak)) dBTP")
        Text("LRA: \(fmt(m.lra)) LU")
        Divider()
        Button("Tampilkan Meter") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Reset Pengukuran") { m.reset() }
        Divider()
        Button("Keluar") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
