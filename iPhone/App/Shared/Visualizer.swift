import AVFoundation
import Accelerate

/// What the visualizer (web/visualizer.js) draws: the spectrum and waveform of the
/// playing local song at the moment being heard, 60 times a second.
///
/// The audio engine's tap isn't used for this: it only delivers 10 times a second,
/// after the sound was played. Instead the playing file is decoded a second time, a
/// little ahead, and the part at the playing position is analysed.
/// All work happens on its own queue; frames it can't keep up with are skipped.
final class VizReader: @unchecked Sendable {
    static let bands = 64, points = 256
    private let fftSize = 2048
    private let queue = DispatchQueue(label: "visualizer", qos: .userInteractive)
    private let gate = NSLock()
    private var busy = false, busySince = Date.distantPast
    private var asked = 0, made = 0, problem = "", opened = Date.distantPast
    /// For the report: frames asked for, frames made, the last thing that went wrong.
    var status: [String: Any] { gate.withLock { ["asked": asked, "made": made, "problem": problem, "busy": busy] } }

    // Only on `queue`:
    private var file: AVAudioFile?
    private var url: URL?
    private var start: AVAudioFramePosition = 0        // the file position of left[0]
    private var left: [Float] = [], right: [Float] = []
    private lazy var fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self)!
    private lazy var hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false)

    /// The frame at `seconds` into the file, base64: 64 bands (low to high, 0–255), then
    /// 256 waveform points left and 256 right (128 = silence), then `seconds` (Float32). On any thread.
    func frame(_ u: URL, at seconds: Double, _ done: @escaping (String) -> Void) {
        gate.lock()
        asked += 1
        let skip = busy && Date().timeIntervalSince(busySince) < 2      // (stuck: try again)
        if !skip { busy = true; busySince = Date() }
        gate.unlock()
        if skip { return }
        queue.async { [self] in
            let s = make(u, seconds)
            gate.lock(); busy = false; if s != nil { made += 1 }; gate.unlock()
            if let s { done(s) }
        }
    }

    private func note(_ s: String) { gate.withLock { problem = s } }

    private func make(_ u: URL, _ seconds: Double) -> String? {
        if u != url || (file == nil && Date().timeIntervalSince(opened) > 1) {      // (couldn't be opened: again in a second)
            url = u
            opened = Date()
            left = []; right = []; start = 0
            do { file = try AVAudioFile(forReading: u) } catch { file = nil; note("open: \(error)") }
        }
        guard let f = file else { return nil }
        let rate = f.processingFormat.sampleRate
        let at = AVAudioFramePosition(max(0, seconds) * rate)
        let need = AVAudioFramePosition(fftSize)
        guard load(f, from: max(0, at - need / 2), count: need) else {
            note("load: at \(at) of \(f.length), have \(start)+\(left.count), \(f.processingFormat)")
            return nil
        }
        let i0 = Int(max(0, at - need / 2) - start)

        var out = [UInt8]()
        out.reserveCapacity(Self.bands + 2 * Self.points)
        out += spectrum(i0, Float(rate))
        // The waveform starts where it crosses zero going up, so it doesn't jitter sideways.
        let step = 4, span = Self.points * step
        var w = i0 + (fftSize - span) / 2
        for k in stride(from: w, to: max(i0 + 1, w - 400), by: -1) where left[k - 1] <= 0 && left[k] > 0 { w = k; break }
        for ch in [left, right] {
            for p in 0..<Self.points { out.append(UInt8(max(0, min(255, 128 + ch[w + p * step] * 127)))) }
        }
        withUnsafeBytes(of: Float32(seconds).bitPattern.littleEndian) { out += $0 }
        return Data(out).base64EncodedString()
    }

    /// Makes sure those samples are in memory: carries on reading, or jumps there.
    private func load(_ f: AVAudioFile, from: AVAudioFramePosition, count: AVAudioFramePosition) -> Bool {
        guard from + count <= f.length else { return false }
        let end = start + AVAudioFramePosition(left.count)
        if from >= start, from + count <= end { return true }
        let chunk = AVAudioFrameCount(max(Double(count) * 2, f.processingFormat.sampleRate / 2))
        if left.isEmpty || from < start || from > end {          // a jump (a new song, a seek)
            left = []; right = []
            start = from
            f.framePosition = from
        } else {                                                 // further on: drop what's been played
            let old = Int(from - start)
            left.removeFirst(old); right.removeFirst(old)
            start = from
        }
        while AVAudioFramePosition(left.count) < count {
            guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: chunk) else { return false }
            do { try f.read(into: buf, frameCount: chunk) } catch { note("read: \(error)") }
            guard buf.frameLength > 0, let ch = buf.floatChannelData else { left = []; right = []; return false }
            let n = Int(buf.frameLength)
            left += UnsafeBufferPointer(start: ch[0], count: n)
            right += UnsafeBufferPointer(start: ch[f.processingFormat.channelCount > 1 ? 1 : 0], count: n)
        }
        return true
    }

    private func spectrum(_ i0: Int, _ rate: Float) -> [UInt8] {
        let n = fftSize, half = n / 2
        var x = [Float](repeating: 0, count: n)
        for i in 0..<n { x[i] = (left[i0 + i] + right[i0 + i]) * 0.5 }
        vDSP.multiply(x, hann, result: &x)
        var real = [Float](repeating: 0, count: half), imag = real, mags = real
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                x.withUnsafeBufferPointer { xp in
                    xp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                let input = split
                fft.forward(input: input, output: &split)
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }
        mags[0] = 0
        return (0..<Self.bands).map { b in
            let f0 = 40 * powf(16000 / 40, Float(b) / Float(Self.bands))
            let f1 = 40 * powf(16000 / 40, Float(b + 1) / Float(Self.bands))
            let a = f0 / rate * Float(n), z = f1 / rate * Float(n)
            var peak: Float = 0
            if z - a < 1.5 {                       // low bands are narrower than a bin: read between two
                let m = (a + z) / 2, k = min(half - 2, Int(m)), t = m - Float(k)
                peak = mags[k] * (1 - t) + mags[k + 1] * t
            } else {
                for k in Int(a)..<max(Int(a) + 1, min(half, Int(z))) { peak = max(peak, mags[min(k, half - 1)]) }
            }
            // music gets quieter toward the highs: lift them 2.5 dB an octave
            let db = 10 * log10f(peak / Float(n * n) + 1e-12) + 2.5 * log2f(max(f0, 100) / 100)
            return UInt8(max(0, min(1, (db + 58) / 52)) * 255)
        }
    }
}
