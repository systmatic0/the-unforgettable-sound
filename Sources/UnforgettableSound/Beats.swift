import AVFoundation
import Accelerate

/// The beat of a song, from its file: the tempo and where every beat is. The
/// visualizer's head nods to it. (Ellis, "Beat Tracking by Dynamic Programming", 2007:
/// how much the spectrum jumps at every moment, the tempo those jumps repeat at, then
/// the evenly spaced row of beats that meets the most of them.) About half a second
/// for a song; off the main thread.
enum Beats {
    struct Result { var bpm: Double; var times: [Double]; var strength: [Double] }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: Result] = [:]

    static func find(_ url: URL) -> Result? {
        if let r = lock.withLock({ cache[url.path] }) { return r }
        guard let (onset, rate) = onsets(url), onset.count > 400, let period = tempo(onset, rate) else { return nil }
        var beats = track(onset, period)
        guard beats.count > 8 else { return nil }
        var bpm = 60 * rate / period
        if bpm > 142 {                       // nobody bangs that fast: every other beat, the stronger ones
            let sum = { (from: Int) in stride(from: from, to: beats.count, by: 2).reduce(0.0) { $0 + Double(onset[beats[$1]]) } }
            let first = sum(0) >= sum(1) ? 0 : 1
            beats = stride(from: first, to: beats.count, by: 2).map { beats[$0] }
            bpm /= 2
        }
        let levels = beats.map { b in Double(onset[max(0, b - 2)...min(onset.count - 1, b + 2)].max() ?? 0) }
        let top = levels.sorted()[Int(Double(levels.count) * 0.9)]
        let r = Result(bpm: bpm, times: beats.map { (Double($0) + 0.5) / rate + 0.008 },
                       strength: levels.map { min(1, max(0, $0 / max(top, 1e-6))) })
        lock.withLock { if cache.count > 200 { cache.removeAll() }; cache[url.path] = r }
        return r
    }

    /// How much louder the spectrum got at every step (about 86 a second), and that rate.
    private static func onsets(_ url: URL) -> ([Float], Double)? {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return nil }
        let rate = f.processingFormat.sampleRate, n = 1024, half = n / 2, hop = Int((rate / 86).rounded()), nb = 32
        guard f.length < AVAudioFramePosition(rate * 1800),       // not for hour-long mixes
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1 << 16),
              let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self) else { return nil }
        let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        let edges: [Int] = (0...nb).map { min(half - 1, max(1, Int(40 * pow(Double(11000) / 40, Double($0) / Double(nb)) / rate * Double(n)))) }
        var mono: [Float] = [], at = 0, last = [Float](repeating: 0, count: nb), out: [Float] = []
        var x = [Float](repeating: 0, count: n), real = [Float](repeating: 0, count: half), imag = real, mags = real
        while true {
            buf.frameLength = 0
            guard (try? f.read(into: buf)) != nil, buf.frameLength > 0, let ch = buf.floatChannelData else { break }
            let c = Int(f.processingFormat.channelCount), m = Int(buf.frameLength)
            if at > 0 { mono.removeFirst(at); at = 0 }
            let base = mono.count
            mono += UnsafeBufferPointer(start: ch[0], count: m)
            if c > 1 { for i in 0..<m { mono[base + i] = (mono[base + i] + ch[1][i]) * 0.5 } }
            while at + n <= mono.count {
                for i in 0..<n { x[i] = mono[at + i] * hann[i] }
                real.withUnsafeMutableBufferPointer { rp in
                    imag.withUnsafeMutableBufferPointer { ip in
                        var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        x.withUnsafeBufferPointer { xp in
                            xp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                        }
                        let input = split
                        fft.forward(input: input, output: &split)
                        vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
                    }
                }
                var flux: Float = 0
                for b in 0..<nb {
                    var e: Float = 0
                    let lo = edges[b], hi = max(edges[b] + 1, edges[b + 1])
                    for k in lo..<hi { e += mags[k] }
                    let l = log10f(e / Float(hi - lo) + 1e-3)
                    flux += max(0, l - last[b])
                    last[b] = l
                }
                out.append(out.isEmpty ? 0 : flux / Float(nb))
                at += hop
            }
        }
        guard out.count > 400 else { return nil }
        // what stands out from its surroundings (half a second each way)
        let steps = rate / Double(hop), w = Int(steps / 2)
        var acc = [Float](repeating: 0, count: out.count + 1)
        for i in 0..<out.count { acc[i + 1] = acc[i] + out[i] }
        var o = (0..<out.count).map { i -> Float in
            let a = max(0, i - w), b = min(out.count, i + w + 1)
            return max(0, out[i] - (acc[b] - acc[a]) / Float(b - a))
        }
        let sd = sqrtf(o.reduce(0) { $0 + $1 * $1 } / Float(o.count))
        if sd > 0 { for i in o.indices { o[i] /= sd } }
        return (o, steps)
    }

    /// Steps from beat to beat: the spacing at which the jumps best repeat, 60–190 a minute,
    /// the likelier the nearer to 115.
    private static func tempo(_ o: [Float], _ rate: Double) -> Double? {
        let lo = Int(60 * rate / 190), hi = Int((60 * rate / 60).rounded(.up))
        var ac = [Double](repeating: 0, count: hi * 8 + 9)
        for lag in max(1, lo / 3)..<ac.count where lag < o.count {
            var s: Float = 0
            o.withUnsafeBufferPointer { p in vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &s, vDSP_Length(o.count - lag)) }
            ac[lag] = Double(s) / Double(o.count - lag)
        }
        func at(_ x: Double) -> Double { let i = Int(x); return i + 1 < ac.count ? ac[i] + (ac[i + 1] - ac[i]) * (x - Double(i)) : 0 }
        var best = 0.0, bestP = 0.0
        var p = Double(lo)
        while p <= Double(hi) {
            let bpm = 60 * rate / p, oct = log2(bpm / 115)
            // beats halve, and repeat in twos, fours (a bar) and eights: that tells a beat from 2/3 or 4/3
            // of it (weights found on songs of known tempo)
            let score = (at(p) + 0.4 * at(p / 2) + 0.3 * at(p * 2) + 0.6 * at(p * 4) + 0.6 * at(p * 8)) * exp(-0.5 * pow(oct / 0.7, 2))
            if score > best { best = score; bestP = p }
            p += 0.05
        }
        return best > 0 ? bestP : nil
    }

    /// The row of beats: every beat as strong a jump as possible, each about one period after the last.
    private static func track(_ o: [Float], _ period: Double) -> [Int] {
        let n = o.count, tight = 400.0
        // a little smoothing: a beat needn't be on the exact step
        var s = [Double](repeating: 0, count: n)
        let sig = max(1.0, period / 32), r = Int(sig * 3)
        let g = (-r...r).map { exp(-0.5 * pow(Double($0) / sig, 2)) }
        for i in 0..<n { for k in -r...r where i + k >= 0 && i + k < n { s[i] += Double(o[i + k]) * g[k + r] } }
        let a = Int((period * 0.5).rounded()), b = Int((period * 2).rounded())
        let cost = (a...b).map { -tight * pow(log(Double($0) / period), 2) }
        var c = s, from = [Int](repeating: -1, count: n)
        let quiet = 0.01 * (s.max() ?? 1)
        var started = false
        for i in 0..<n {
            var best = -Double.infinity, bj = -1
            for d in a...b where i - d >= 0 {
                let v = c[i - d] + cost[d - a]
                if v > best { best = v; bj = i - d }
            }
            if bj >= 0 { c[i] = s[i] + max(best, 0); from[i] = best > 0 ? bj : -1 }
            if !started, s[i] < quiet { from[i] = -1 } else { started = true }
        }
        var i = (max(0, n - Int(period * 2))..<n).max { c[$0] < c[$1] } ?? n - 1
        var out: [Int] = []
        while i >= 0 { out.append(i); i = from[i] }
        return out.reversed()
    }
}
