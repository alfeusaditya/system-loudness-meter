import Foundation
import CoreAudio
import os

// ITU-R BS.1770-4 / EBU R128 loudness and true-peak measurement.
// The audio thread (LoudnessEngine) K-weights and reduces audio to 100 ms
// blocks; the UI side (LoudnessAnalyzer) turns blocks into M / S / I / LRA.

struct Biquad {
    var b0, b1, b2, a1, a2: Double
    var z1 = 0.0, z2 = 0.0

    @inline(__always)
    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

enum KWeighting {
    // Coefficients derived for any sample rate (same formulation as libebur128).
    static func shelf(_ fs: Double) -> Biquad {
        let f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196
        let k = tan(Double.pi * f0 / fs)
        let vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        return Biquad(b0: (vh + vb * k / q + k * k) / a0,
                      b1: 2 * (k * k - vh) / a0,
                      b2: (vh - vb * k / q + k * k) / a0,
                      a1: 2 * (k * k - 1) / a0,
                      a2: (1 - k / q + k * k) / a0)
    }

    static func highpass(_ fs: Double) -> Biquad {
        let f0 = 38.13547087602444, q = 0.5003270373238773
        let k = tan(Double.pi * f0 / fs)
        let a0 = 1 + k / q + k * k
        return Biquad(b0: 1, b1: -2, b2: 1,
                      a1: 2 * (k * k - 1) / a0,
                      a2: (1 - k / q + k * k) / a0)
    }
}

/// Polyphase oversampling true-peak detector (4x at <= 48 kHz, 2x at <= 96 kHz).
final class TruePeakDetector {
    let factor: Int
    private let taps = 16
    private var coeffs: [Double]
    private var hist: [Double]
    private var pos = 0

    init(sampleRate: Double) {
        factor = sampleRate <= 50_000 ? 4 : (sampleRate <= 100_000 ? 2 : 1)
        hist = [Double](repeating: 0, count: taps * 2)
        let n = factor * taps
        var h = [Double](repeating: 0, count: n)
        let center = Double(n - 1) / 2
        let beta = 7.0
        func i0(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0, k = 1.0
            while term > 1e-12 * sum { term *= (x / (2 * k)) * (x / (2 * k)); sum += term; k += 1 }
            return sum
        }
        let cutoff = 0.9
        for i in 0..<n {
            let t = (Double(i) - center) / Double(factor) * cutoff
            let sinc = t == 0 ? 1 : sin(Double.pi * t) / (Double.pi * t)
            let r = (Double(i) - center) / center
            h[i] = sinc * i0(beta * sqrt(max(0, 1 - r * r))) / i0(beta)
        }
        let sum = h.reduce(0, +)
        // Phase-major layout: coeffs[k * taps + j] = h[k + j * factor]
        coeffs = [Double](repeating: 0, count: n)
        for k in 0..<factor {
            for j in 0..<taps { coeffs[k * taps + j] = h[k + j * factor] * Double(factor) / sum }
        }
    }

    @inline(__always)
    func process(_ x: Double) -> Double {
        if factor == 1 { return abs(x) }
        pos = pos == 0 ? taps - 1 : pos - 1
        hist[pos] = x
        hist[pos + taps] = x
        var peak = abs(x)
        coeffs.withUnsafeBufferPointer { c in
            hist.withUnsafeBufferPointer { hb in
                for k in 0..<factor {
                    var acc = 0.0
                    let base = k * taps
                    for j in 0..<taps { acc += c[base + j] * hb[pos + j] }
                    peak = max(peak, abs(acc))
                }
            }
        }
        return peak
    }
}

struct BlockMeasure {
    var meanSquare: Double      // K-weighted, summed over channels (G = 1 for L/R)
    var truePeak: (Double, Double)
}

/// Shared between the audio thread and the UI.
final class SharedMeterState {
    private let lock = OSAllocatedUnfairLock()
    private var blocks: [BlockMeasure] = []
    private var peak: (Double, Double) = (0, 0)
    private var callbacks = 0

    func push(_ b: BlockMeasure) {
        lock.withLock { blocks.append(b) }
    }

    func updatePeak(_ l: Double, _ r: Double) {
        lock.withLock {
            peak = (max(peak.0, l), max(peak.1, r))
            callbacks &+= 1
        }
    }

    func drain() -> (blocks: [BlockMeasure], peak: (Double, Double), callbacks: Int) {
        lock.withLock {
            let out = (blocks, peak, callbacks)
            blocks.removeAll(keepingCapacity: true)
            peak = (0, 0)
            return out
        }
    }
}

/// Runs on the Core Audio IO thread.
final class LoudnessEngine {
    let sampleRate: Double
    let shared: SharedMeterState
    private var shelf: [Biquad]
    private var hp: [Biquad]
    private let tp: [TruePeakDetector]
    private let blockSize: Int
    private var count = 0
    private var sumSq = 0.0
    private var blockTP = (0.0, 0.0)

    private let skipFromEnd: Int

    /// - Parameter skipFromEnd: channels after the metered pair (0 = last two channels).
    init(sampleRate: Double, shared: SharedMeterState, skipFromEnd: Int = 0) {
        self.sampleRate = sampleRate
        self.shared = shared
        self.skipFromEnd = skipFromEnd
        shelf = [KWeighting.shelf(sampleRate), KWeighting.shelf(sampleRate)]
        hp = [KWeighting.highpass(sampleRate), KWeighting.highpass(sampleRate)]
        tp = [TruePeakDetector(sampleRate: sampleRate), TruePeakDetector(sampleRate: sampleRate)]
        blockSize = max(1, Int((sampleRate / 10).rounded()))
    }

    var oversampling: Int { tp[0].factor }

    func process(_ list: UnsafePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        // The tap's streams are appended after any sub-device input streams,
        // so take the last two channels across the buffer list.
        // Walk buffers from the end, picking the last two channels without allocating.
        var rightCh: (UnsafePointer<Float>, Int, Int)?   // (base, stride, frames)
        var leftCh: (UnsafePointer<Float>, Int, Int)?
        var toSkip = skipFromEnd
        var bi = abl.count - 1
        while bi >= 0 && leftCh == nil {
            let buf = abl[bi]
            bi -= 1
            guard let data = buf.mData, buf.mNumberChannels > 0 else { continue }
            let n = Int(buf.mNumberChannels)
            let frames = Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * n)
            let p = UnsafePointer(data.assumingMemoryBound(to: Float.self))
            var c = n - 1
            while c >= 0 && leftCh == nil {
                if toSkip > 0 { toSkip -= 1 }
                else if rightCh == nil { rightCh = (p + c, n, frames) } else { leftCh = (p + c, n, frames) }
                c -= 1
            }
        }
        guard let right = rightCh else { return }
        let left = leftCh ?? right
        let frames = min(left.2, right.2)
        if frames == 0 { return }

        var s0 = shelf[0], s1 = shelf[1], h0 = hp[0], h1 = hp[1]
        let tpL = tp[0], tpR = tp[1]
        var bufPeakL = 0.0, bufPeakR = 0.0

        for i in 0..<frames {
            let l = Double(left.0[i * left.1])
            let r = Double(right.0[i * right.1])

            let kl = h0.process(s0.process(l))
            let kr = h1.process(s1.process(r))
            sumSq += kl * kl + kr * kr

            let pl = tpL.process(l), pr = tpR.process(r)
            if pl > bufPeakL { bufPeakL = pl }
            if pr > bufPeakR { bufPeakR = pr }
            if pl > blockTP.0 { blockTP.0 = pl }
            if pr > blockTP.1 { blockTP.1 = pr }

            count += 1
            if count == blockSize {
                shared.push(BlockMeasure(meanSquare: sumSq / Double(blockSize), truePeak: blockTP))
                count = 0
                sumSq = 0
                blockTP = (0, 0)
            }
        }
        shelf[0] = s0; shelf[1] = s1; hp[0] = h0; hp[1] = h1
        shared.updatePeak(bufPeakL, bufPeakR)
    }
}

@inline(__always) func lufs(_ energy: Double) -> Double {
    energy > 0 ? -0.691 + 10 * log10(energy) : -.infinity
}

@inline(__always) func dB(_ linear: Double) -> Double {
    linear > 0 ? 20 * log10(linear) : -.infinity
}

/// Fixed-size loudness histogram: 0.01 LU bins from -70 to +5 LUFS. Constant memory and cost however long it runs
/// (the old growing lists were re-scanned and re-sorted every second). Results differ from exact by at most one bin.
struct LoudnessHistogram {
    static let lo = -70.0, step = 0.01, bins = 7500
    var count = [Int32](repeating: 0, count: bins)
    var energy = [Double](repeating: 0, count: bins)   // exact energy sum per bin, so gating means stay exact
    var total = 0, totalEnergy = 0.0

    static func bin(_ lufs: Double) -> Int { min(bins - 1, max(0, Int((lufs - lo) / step))) }
    static func center(_ i: Int) -> Double { lo + (Double(i) + 0.5) * step }

    mutating func add(lufs: Double, energy e: Double) {
        let i = Self.bin(lufs); count[i] += 1; energy[i] += e; total += 1; totalEnergy += e
    }
}

/// Turns 100 ms blocks into EBU R128 values. Runs on the main thread.
struct LoudnessAnalyzer {
    private var recent: [Double] = []          // last 30 block energies (3 s)
    private var gated = LoudnessHistogram()    // 400 ms gating blocks above -70 LUFS
    private var shortTermHist = LoudnessHistogram()   // short-term loudness above -70, for LRA
    private var blocksSinceLRA = 0
    private var blocksSinceIntegrated = 0

    private(set) var momentary = -Double.infinity
    private(set) var shortTerm = -Double.infinity
    private(set) var integrated = -Double.infinity
    private(set) var lra = 0.0
    private(set) var maxMomentary = -Double.infinity
    private(set) var maxShortTerm = -Double.infinity
    private(set) var maxTruePeak = (0.0, 0.0)
    private(set) var measuredSeconds = 0.0

    mutating func reset() { self = LoudnessAnalyzer() }

    /// - Parameter accumulate: false while paused (M/S still update, I/LRA/max frozen)
    mutating func add(_ b: BlockMeasure, accumulate: Bool) {
        recent.append(b.meanSquare)
        if recent.count > 30 { recent.removeFirst(recent.count - 30) }

        let mEnergy = recent.suffix(4).reduce(0, +) / Double(min(4, recent.count))
        let sEnergy = recent.reduce(0, +) / Double(recent.count)
        momentary = recent.count >= 4 ? lufs(mEnergy) : -.infinity
        shortTerm = lufs(sEnergy)

        guard accumulate else { return }
        measuredSeconds += 0.1
        maxTruePeak = (max(maxTruePeak.0, b.truePeak.0), max(maxTruePeak.1, b.truePeak.1))

        if recent.count >= 4 {
            maxMomentary = max(maxMomentary, momentary)
            if momentary > -70 { gated.add(lufs: momentary, energy: mEnergy) }
            blocksSinceIntegrated += 1
            if blocksSinceIntegrated >= 10 || integrated == -.infinity {
                blocksSinceIntegrated = 0
                computeIntegrated()
            }
        }
        if recent.count >= 30 {
            maxShortTerm = max(maxShortTerm, shortTerm)
            if shortTerm > -70 { shortTermHist.add(lufs: shortTerm, energy: sEnergy) }
            blocksSinceLRA += 1
            if blocksSinceLRA >= 10 { blocksSinceLRA = 0; computeLRA() }
        }
    }

    private mutating func computeIntegrated() {
        guard gated.total > 0 else { return }
        let relGate = lufs(gated.totalEnergy / Double(gated.total)) - 10   // -10 LU
        var s = 0.0, n = 0
        for i in LoudnessHistogram.bin(relGate)..<LoudnessHistogram.bins where gated.count[i] > 0 {
            s += gated.energy[i]; n += Int(gated.count[i])
        }
        integrated = n > 0 ? lufs(s / Double(n)) : -.infinity
    }

    private mutating func computeLRA() {
        let h = shortTermHist
        guard h.total > 1 else { lra = 0; return }
        let first = LoudnessHistogram.bin(lufs(h.totalEnergy / Double(h.total)) - 20)   // -20 LU relative gate
        var n = 0
        for i in first..<LoudnessHistogram.bins { n += Int(h.count[i]) }
        guard n > 1 else { lra = 0; return }
        // Same nearest-rank percentiles as before, read off cumulative bin counts.
        func pct(_ p: Double) -> Double {
            let rank = min(n - 1, Int((Double(n - 1) * p).rounded()))
            var c = 0
            for i in first..<LoudnessHistogram.bins { c += Int(h.count[i]); if c > rank { return LoudnessHistogram.center(i) } }
            return LoudnessHistogram.center(LoudnessHistogram.bins - 1)
        }
        lra = pct(0.95) - pct(0.10)
    }
}
