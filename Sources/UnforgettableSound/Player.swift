import AVFoundation
import Accelerate
import AppKit
import MediaPlayer

/// Plays local files with AVAudioEngine. The engine lets us tap the audio for
/// a real spectrum analyzer (the Winamp bars). Main thread only, except the
/// analyzer tap.
final class Player {
    struct Context: Codable { var kind: String; var id: String; var name: String }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let vizMix = AVAudioMixerNode()        // analyzer taps here, before the volume
    private unowned let store: LibraryStore

    private(set) var queue: [String] = []
    private(set) var index = -1
    private(set) var context: Context?
    private(set) var isPlaying = false

    private var file: AVAudioFile?
    private var connected: (rate: Double, channels: AVAudioChannelCount)?
    private var startFrame: AVAudioFramePosition = 0
    private var pausedPosition = 0.0
    private var generation = 0
    private var loadSeq = 0                        // a newer load cancels a pending iCloud download

    // When this play-through started. A listen counts when the song reaches its
    // end (skipping to another song doesn't count).
    private var startedAt: Date?

    var onChange: (() -> Void)?
    var onStart: (() -> Void)?
    var onListen: ((Track, Date) -> Void)?
    var onViz: (([Float]) -> Void)?
    var muted = false { didSet { engine.mainMixerNode.outputVolume = muted ? 0 : 1 } }

    init(store: LibraryStore) {
        self.store = store
        engine.attach(node)
        engine.attach(vizMix)
        engine.connect(vizMix, to: engine.mainMixerNode, format: nil)
        engine.connect(node, to: vizMix, format: nil)
        installTap()
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.outputChanged() }
    }

    var current: Track? { queue.indices.contains(index) ? store.track(queue[index]) : nil }

    var duration: Double {
        if let f = file { return Double(f.length) / f.processingFormat.sampleRate }
        return current?.duration ?? 0
    }

    var position: Double {
        guard isPlaying, let f = file, let nt = node.lastRenderTime,
              let pt = node.playerTime(forNodeTime: nt) else { return pausedPosition }
        return max(0, Double(startFrame + max(0, pt.sampleTime)) / f.processingFormat.sampleRate)
    }

    /// The playing file and the position being heard right now (the visualizer).
    var heard: (url: URL, at: Double)? {
        guard isPlaying, let f = file else { return nil }
        return (f.url, max(0, position - engine.outputNode.presentationLatency))
    }

    // MARK: Commands

    func play(_ ids: [String], at i: Int, context: Context?) {
        guard ids.indices.contains(i) else { return }
        queue = ids
        index = i
        self.context = context
        load(from: 0, autoplay: true)
    }

    func toggle() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        if file == nil { load(from: pausedPosition, autoplay: true); return }
        start()
    }

    func pause() {
        guard isPlaying else { return }
        pausedPosition = position
        generation += 1
        node.stop()
        engine.pause()
        isPlaying = false
        changed()
    }

    func next() {
        guard index + 1 < queue.count else { return }
        index += 1
        load(from: 0, autoplay: true)
    }

    func previous() {
        if position > 3 || index == 0 { seek(0); return }
        index -= 1
        load(from: 0, autoplay: true)
    }

    func seek(_ t: Double) {
        guard file != nil || current != nil else { return }
        pausedPosition = min(max(0, t), max(0, duration - 0.05))
        if isPlaying { start() } else { changed() }
    }

    /// A different song next: a random one from later in the queue (swapped in),
    /// or, with nothing after the next song, a random song from the library.
    func reshuffleNext() {
        let n = index + 1
        guard queue.indices.contains(n) else { return }
        if let j = queue.indices.dropFirst(n + 1).filter({ queue[$0] != queue[n] }).randomElement() {
            queue.swapAt(n, j)
        } else {
            let inQueue = Set(queue)
            guard let id = store.tracks.values.filter({ $0.isAvailable && !inQueue.contains($0.id) }).randomElement()?.id
            else { return }
            queue[n] = id
        }
        changed()
    }

    func jump(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        load(from: 0, autoplay: true)
    }

    func enqueue(_ ids: [String], next: Bool) {
        if current == nil { play(ids, at: 0, context: nil); return }
        queue.insert(contentsOf: ids, at: next ? index + 1 : queue.count)
        changed()
    }

    func dequeue(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        queue.remove(at: i)
        if i < index { index -= 1 }
        else if i == index {
            let wasPlaying = isPlaying
            if index >= queue.count { index = queue.count - 1 }
            if wasPlaying, index >= 0 { load(from: 0, autoplay: true) }
            else { stopPlayback(); file = nil; pausedPosition = 0 }
        }
        changed()
    }

    /// Songs were removed from the library: drop them from the queue.
    func forget(_ ids: Set<String>) {
        guard queue.contains(where: ids.contains) else { return }
        let cur = queue.indices.contains(index) ? queue[index] : nil
        queue.removeAll(where: ids.contains)
        if let cur, let i = queue.firstIndex(of: cur) { index = i }
        else { stopPlayback(); file = nil; index = queue.isEmpty ? -1 : min(max(index, 0), queue.count - 1); pausedPosition = 0 }
        changed()
    }

    // MARK: Engine

    private func load(from pos: Double, autoplay: Bool) {
        stopPlayback()
        file = nil
        startedAt = nil
        pausedPosition = pos
        guard let t = current else { changed(); return }
        let url = t.url
        loadSeq += 1
        // A song in iCloud Drive's Music folder that this Mac hasn't downloaded
        // yet: fetch it, then play (gives up after 2 minutes).
        if ICloudMusic.needsDownload(url) {
            ICloudMusic.download(url)
            changed()
            let seq = loadSeq, started = Date()
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
                guard let self, self.loadSeq == seq else { timer.invalidate(); return }
                if !ICloudMusic.needsDownload(url) {
                    timer.invalidate(); self.load(from: pos, autoplay: autoplay)
                } else if Date().timeIntervalSince(started) > 120 {
                    timer.invalidate()
                    NSLog("iCloud didn't download \(url.path)")
                    if autoplay, self.index + 1 < self.queue.count { self.index += 1; self.load(from: 0, autoplay: true) } else { self.changed() }
                }
            }
            return
        }
        // Get the next song ready too, if it's waiting in iCloud.
        if queue.indices.contains(index + 1), let n = store.track(queue[index + 1]), ICloudMusic.needsDownload(n.url) {
            ICloudMusic.download(n.url)
        }
        guard let f = try? AVAudioFile(forReading: url) else {
            NSLog("Can't open \(t.path)")
            if autoplay, index + 1 < queue.count { index += 1; load(from: 0, autoplay: true) } else { changed() }
            return
        }
        file = f
        let fmt = f.processingFormat
        if connected?.rate != fmt.sampleRate || connected?.channels != fmt.channelCount {
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: vizMix, format: fmt)
            connected = (fmt.sampleRate, fmt.channelCount)
        }
        if autoplay { start() } else { changed() }
    }

    private func start() {
        guard let f = file else { return }
        generation += 1
        let gen = generation
        node.stop()
        let rate = f.processingFormat.sampleRate
        startFrame = min(AVAudioFramePosition(pausedPosition * rate), f.length)
        let count = AVAudioFrameCount(max(0, f.length - startFrame))
        guard count > 0 else { trackEnded(); return }
        node.scheduleSegment(f, startingFrame: startFrame, frameCount: count, at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.trackEnded()
            }
        }
        if !engine.isRunning {
            do { try engine.start() } catch { NSLog("Audio engine: \(error)"); return }
        }
        node.play()
        if startedAt == nil { startedAt = Date() }
        isPlaying = true
        onStart?()
        changed()
    }

    private func stopPlayback() {
        generation += 1
        node.stop()
        isPlaying = false
    }

    private func trackEnded() {
        if let t = current, duration > 30 { onListen?(t, startedAt ?? Date()) }
        startedAt = nil
        if index + 1 < queue.count {
            index += 1
            load(from: 0, autoplay: true)
        } else {                                  // end of the album/playlist: back to its first song, paused
            stopPlayback()
            engine.pause()
            pausedPosition = 0
            file = nil
            index = 0
            changed()
        }
    }

    /// Headphones plugged in/out, output device changed: the engine stops itself.
    private func outputChanged() {
        let wasPlaying = isPlaying
        let pos = position
        generation += 1
        isPlaying = false
        connected = nil
        if let f = file {
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: vizMix, format: f.processingFormat)
            connected = (f.processingFormat.sampleRate, f.processingFormat.channelCount)
        }
        pausedPosition = pos
        if wasPlaying { start() } else { changed() }
    }

    private func changed() { onChange?() }

    // MARK: State for the UI and for restoring after a restart

    func stateDict() -> [String: Any] {
        [
            "id": current?.id ?? NSNull(),
            "playing": isPlaying,
            "pos": position,
            "dur": duration,
            "at": Date().timeIntervalSince1970 * 1000,
            "queue": queue,
            "index": index,
            "ctx": context.map { ["kind": $0.kind, "id": $0.id, "name": $0.name] } ?? NSNull(),
        ]
    }

    func save() {
        let ctx = context.flatMap { try? JSONEncoder().encode($0) }
        UserDefaults.standard.set([
            "queue": queue, "index": index, "pos": position, "ctx": ctx ?? Data(), "playing": isPlaying,
        ] as [String: Any], forKey: "player")
    }

    func restore() {
        guard let d = UserDefaults.standard.dictionary(forKey: "player"),
              let q = d["queue"] as? [String], let i = d["index"] as? Int else { return }
        queue = q.filter { store.tracks[$0] != nil }
        guard !queue.isEmpty else { return }
        index = min(max(0, i), queue.count - 1)
        context = (d["ctx"] as? Data).flatMap { try? JSONDecoder().decode(Context.self, from: $0) }
        load(from: d["pos"] as? Double ?? 0, autoplay: d["playing"] as? Bool ?? false)   // keep playing after a restart
    }

    // MARK: Spectrum analyzer: 12 bands, 60 Hz – 16 kHz, ~30 times a second

    private let fftSize = 1024
    private lazy var fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)!
    private lazy var hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                         count: 1024, isHalfWindow: false)
    private var lastViz = 0.0

    private func installTap() {
        vizMix.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buf, _ in
            self?.analyze(buf)
        }
    }

    private func analyze(_ buf: AVAudioPCMBuffer) {
        let now = CACurrentMediaTime()
        guard now - lastViz >= 1.0 / 30, let ch = buf.floatChannelData, buf.frameLength > 0 else { return }
        lastViz = now
        let n = fftSize, half = n / 2
        let channels = Int(buf.format.channelCount)
        var samples = [Float](repeating: 0, count: n)
        for i in 0..<min(n, Int(buf.frameLength)) {
            var s: Float = 0
            for c in 0..<channels { s += ch[c][i] }
            samples[i] = s / Float(channels)
        }
        vDSP.multiply(samples, hann, result: &samples)

        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                samples.withUnsafeBufferPointer { sp in
                    sp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                let input = split
                fft.forward(input: input, output: &split)
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        let rate = Float(buf.format.sampleRate)
        var bands = [Float](repeating: 0, count: 12)
        for b in 0..<12 {
            let f0 = 60 * powf(16000 / 60, Float(b) / 12)
            let f1 = 60 * powf(16000 / 60, Float(b + 1) / 12)
            let lo = max(1, Int(f0 / rate * Float(n)))
            let hi = max(lo + 1, min(half, Int(f1 / rate * Float(n))))
            var peak: Float = 0
            for k in lo..<hi { peak = max(peak, mags[k]) }
            let db = 10 * log10f(peak / Float(n * n) + 1e-12)
            bands[b] = max(0, min(1, (db + 62) / 52))
        }
        DispatchQueue.main.async { [weak self] in self?.onViz?(bands) }
    }
}
