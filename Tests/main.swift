import Foundation
import CoreAudio
func run(_ name: String, fs: Double, seconds: Double, gen: (Int) -> (Float, Float)) {
    let shared = SharedMeterState(); let e = LoudnessEngine(sampleRate: fs, shared: shared)
    var an = LoudnessAnalyzer()
    let n = Int(fs * seconds); let chunk = 512
    var buf = [Float](repeating: 0, count: chunk * 2)
    var i = 0
    while i < n {
        let f = min(chunk, n - i)
        for k in 0..<f { let (l, r) = gen(i + k); buf[2*k] = l; buf[2*k+1] = r }
        buf.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(f * 8), mData: raw.baseAddress))
            e.process(&abl)
        }
        i += f
        for b in shared.drain().blocks { an.add(b, accumulate: true) }
    }
    print(name, "M", fmt(an.momentary, digits: 2), "S", fmt(an.shortTerm, digits: 2), "I", fmt(an.integrated, digits: 2),
          "LRA", fmt(an.lra, digits: 2), "TP", fmt(max(dB(an.maxTruePeak.0), dB(an.maxTruePeak.1)), digits: 2))
}
for fs in [44100.0, 48000.0, 96000.0] {
    // 997 Hz @ -20 dBFS both channels -> expect -20.0 LUFS (approx)
    run("sine1k -20dBFS stereo fs=\(Int(fs))", fs: fs, seconds: 10) { i in let v = Float(0.1 * sin(2 * .pi * 997 * Double(i) / fs)); return (v, v) }
}
// 0 dBFS 997 Hz in one channel -> -3.01 LUFS
run("sine1k 0dBFS left only", fs: 48000, seconds: 10) { i in (Float(sin(2 * .pi * 997 * Double(i) / 48000)), 0) }
// fs/4 sine at 45deg phase: sample peak -3.01 dBFS, true peak 0 dBTP
run("fs/4 45deg (TP expect ~0.0)", fs: 48000, seconds: 5) { i in let v = Float(sin(.pi / 2 * Double(i) + .pi / 4)); return (v, v) }
// EBU 3341-style: 20 s @ -20 + 20 s @ -30 LUFS-ish -> LRA test (EBU 3342 case 1 expects LRA 10)
run("LRA -20/-30 (expect LRA ~10)", fs: 48000, seconds: 40) { i in
    let a = i < 48000 * 20 ? 0.1 : 0.0316227766
    let v = Float(a * sin(2 * .pi * 1000 * Double(i) / 48000)); return (v, v) }
// Channel-pair selection: 6-ch interleaved, -20 dBFS sine only on ch 3–4.
// Pair ch 3–4 (skip last 2) must read -20 LUFS; pair ch 5–6 (skip 0) must read silence.
for (skip, label, expect) in [(2, "ch3-4", "-20.00"), (0, "ch5-6", "-inf")] {
    let shared = SharedMeterState(); let e = LoudnessEngine(sampleRate: 48000, shared: shared, skipFromEnd: skip)
    var an = LoudnessAnalyzer(); let ch = 6, chunk = 512
    var buf = [Float](repeating: 0, count: chunk * ch)
    for start in stride(from: 0, to: 48000 * 5, by: chunk) {
        for k in 0..<chunk { let v = Float(0.1 * sin(2 * .pi * 997 * Double(start + k) / 48000)); buf[k * ch + 2] = v; buf[k * ch + 3] = v }
        buf.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: UInt32(ch), mDataByteSize: UInt32(chunk * ch * 4), mData: raw.baseAddress))
            e.process(&abl)
        }
        for b in shared.drain().blocks { an.add(b, accumulate: true) }
    }
    let got = fmt(an.integrated, digits: 2)
    print("6ch pair \(label): I \(got) (expect \(expect))")
    precondition(got == expect, "channel pair selection broken")
}
