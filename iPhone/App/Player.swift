import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Plays a list of songs (an album, a playlist, …) like the Mac app: a song played to its
/// end is a listen; after the last one it goes back to the first, paused. Keeps playing
/// in the background, with the lock screen, Control Center, headphones and car controls.
@Observable final class Player {
    private let av = AVPlayer()
    private let library: Library
    private(set) var queue: [Track] = []
    private(set) var index = 0
    private var localPlaying = false
    private var localPosition: Double = 0
    var shuffle = false { didSet { save() } }
    var repeatOne = false { didSet { save() } }
    private var startedAt: Date?
    private var timeObserver: Any?
    private var order: [Int] = []                // play order (shuffled or not) of queue indices

    private var localCurrent: Track? { queue.indices.contains(index) ? queue[index] : nil }

    // What the app shows: this iPhone's player, or the Mac's while playing there (Remote.swift).
    let remote = Remote()
    private var mac: Remote? { remote.onMac && remote.connected ? remote : nil }
    var current: Track? {
        guard let r = mac else { return localCurrent }
        guard let s = r.state, s.id != nil || !s.title.isEmpty else { return nil }
        if let id = s.id, let t = library.tracks[id] { return t }
        return Track(id: s.id ?? "remote", path: "", title: s.title, artist: s.artist, album: s.album, duration: s.dur, fileSize: 0, addedAt: Date())
    }
    /// The cover to show for it: the Mac says which album, when it plays there.
    var currentAlbumID: String? {
        if let r = mac, let a = r.state?.aid, !a.isEmpty { return a }
        return current?.albumID
    }
    var isPlaying: Bool { mac.map { $0.state?.playing ?? false } ?? localPlaying }
    var position: Double { mac?.position ?? localPosition }
    var duration: Double { mac.map { $0.state?.dur ?? 0 } ?? localCurrent?.duration ?? 0 }
    var onMac: Bool { mac != nil }
    /// Where the song is this moment (position is only updated twice a second).
    var exactPosition: Double {
        if let r = mac { return r.position }
        let t = av.currentTime().seconds; return t.isFinite ? t : localPosition
    }

    /// For a few seconds after the app opens or comes back: if the Mac is playing, follow it
    /// (unless this iPhone is playing itself). Then it's left to the user's choice.
    private var followMacUntil = Date().addingTimeInterval(12)
    func lookForMac() {
        guard !remote.onMac, !localPlaying else { return }
        followMacUntil = Date().addingTimeInterval(12)
    }

    /// Plays on the Mac (true) or here. Going to the Mac pauses this iPhone.
    func playOnMac(_ on: Bool) {
        if on { pauseHere() }
        remote.onMac = on
        keepAlive(on)
        nowPlaying()
    }

    init(library: Library) {
        self.library = library
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, policy: .longFormAudio)
        timeObserver = av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            guard let self else { return }
            self.localPosition = t.seconds.isFinite ? t.seconds : 0
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, (n.object as? AVPlayerItem) === self.av.currentItem else { return }
            self.ended()
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let v = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: v) else { return }
            if type == .began { self.setPlaying(false) }
            else if let o = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                    AVAudioSession.InterruptionOptions(rawValue: o).contains(.shouldResume) { self.play() }
        }
        // Headphones unplugged: pause, as every iPhone player does.
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            guard let v = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: v) == .oldDeviceUnavailable else { return }
            self?.pauseHere()                    // (not the Mac's music, in remote mode)
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.save() }
        remoteCommands()
        restore()
        remote.onState = { [weak self] in
            guard let self else { return }
            // Just opened, and the Mac on this Wi-Fi is playing: show that, as its remote.
            if Date() < self.followMacUntil, !self.remote.onMac, !self.localPlaying, self.remote.state?.playing == true {
                self.followMacUntil = .distantPast
                self.playOnMac(true)
            }
            if !self.remote.onMac { self.keepAlive(false) }      // the Mac went away
            if self.remote.onMac || self.silence != nil { self.nowPlaying() }
        }
        remote.onHasArt = { [weak library] aid in library.map { FileManager.default.fileExists(atPath: $0.artwork(aid).path) } ?? false }
        remote.onCounts = { [weak library] c, last, all in library?.fromMac(counts: c, last: last, all: all) }
        remote.browse()
    }

    // MARK: Controls

    /// Plays these songs from one of them.
    func play(_ tracks: [Track], from i: Int = 0) {
        guard !tracks.isEmpty else { return }
        if let r = mac { r.send("playTracks", ["ids": tracks.map(\.id), "index": i]); return }
        queue = tracks
        makeOrder(startingAt: i)
        index = i
        load(from: 0, autoplay: true)
    }

    func play() { if let r = mac { r.send("play") } else { playHere() } }
    func pause() { if let r = mac { r.send("pause") } else { pauseHere() } }
    func toggle() { if let r = mac { r.send("toggle") } else { localPlaying ? pauseHere() : playHere() } }

    private func playHere() {
        guard localCurrent != nil else { return }
        if av.currentItem == nil { load(from: localPosition, autoplay: true); return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if startedAt == nil { startedAt = Date() }
        if let t = localCurrent { library.scrobbler.nowPlaying(t) }     // on Last.fm, live
        av.play()
        setPlaying(true)
    }
    private func pauseHere() { av.pause(); setPlaying(false); save() }

    func next() {
        if let r = mac { r.send("next"); return }
        guard let p = order.firstIndex(of: index) else { return }
        if p + 1 < order.count { index = order[p + 1]; load(from: 0, autoplay: localPlaying) }
        else { index = order.first ?? 0; load(from: 0, autoplay: false) }
    }
    /// Back to the start of the song, or (in its first 3 seconds) the song before.
    func previous() {
        if let r = mac { r.send("prev"); return }
        if localPosition > 3 { seek(to: 0); return }
        guard let p = order.firstIndex(of: index), p > 0 else { seek(to: 0); return }
        index = order[p - 1]
        load(from: 0, autoplay: localPlaying)
    }
    func seek(to s: Double) {
        if let r = mac { r.send("seek", ["t": s]); return }
        av.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        localPosition = s
        nowPlaying()
    }

    func toggleShuffle() {
        shuffle.toggle()
        makeOrder(startingAt: index)
    }

    // MARK: Inside

    private func makeOrder(startingAt i: Int) {
        let all = Array(queue.indices)
        if shuffle {
            order = [i] + all.filter { $0 != i }.shuffled()
        } else {
            order = all
        }
    }

    private func load(from pos: Double, autoplay: Bool) {
        startedAt = nil
        guard let t = localCurrent, let url = library.url(t) else { av.replaceCurrentItem(with: nil); setPlaying(false); return }
        av.replaceCurrentItem(with: AVPlayerItem(url: url))
        if pos > 0 { av.seek(to: CMTime(seconds: pos, preferredTimescale: 600)) }
        localPosition = pos
        if autoplay { playHere() } else { setPlaying(false) }
        nowPlaying()
        save()
    }

    private func ended() {
        if let t = localCurrent, t.duration > 30 { library.recordPlay(t.id, at: startedAt ?? Date()) }
        startedAt = nil
        if repeatOne { load(from: 0, autoplay: true); return }
        if let p = order.firstIndex(of: index), p + 1 < order.count {
            index = order[p + 1]
            load(from: 0, autoplay: true)
        } else {                                 // the end of the album/playlist: back to its first song, paused
            index = order.first ?? 0
            load(from: 0, autoplay: false)
        }
    }

    private func setPlaying(_ on: Bool) {
        localPlaying = on
        nowPlaying()
    }

    // MARK: Lock screen, Control Center, headphones

    private func remoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: e.positionTime); return .success
        }
    }

    private var artFor: String?
    private var art: MPMediaItemArtwork?

    /// The lock screen and Control Center: this iPhone's song, or the Mac's in remote mode.
    func nowPlaying() {
        guard let t = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        if artFor != t.albumID {
            artFor = t.albumID
            art = UIImage(contentsOfFile: library.artwork(t.albumID).path).map { img in
                MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            }
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title, MPMediaItemPropertyArtist: t.artist, MPMediaItemPropertyAlbumTitle: t.album,
            MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: exactPosition,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let art { info[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    // MARK: Remote mode in the background

    /// Silence, looped, while the Mac plays for us: iOS keeps an app running in the background
    /// only while it plays sound, and only then can the lock screen follow the Mac.
    private var silence: AVAudioPlayer?

    private func keepAlive(_ on: Bool) {
        if !on { silence?.stop(); silence = nil; return }
        guard silence == nil else { return }
        // A second of silence: 8 kHz, 16-bit mono WAV.
        let n = 8000
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + n * 2); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(8000); u32(16000); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(n * 2); d.append(Data(count: n * 2))
        try? AVAudioSession.sharedInstance().setActive(true)
        silence = try? AVAudioPlayer(data: d)
        silence?.numberOfLoops = -1
        silence?.volume = 0.01
        silence?.play()
    }

    // MARK: Where you were, for next time

    private struct Saved: Codable { var ids: [String]; var index: Int; var position: Double; var shuffle: Bool; var repeatOne: Bool; var order: [Int] }

    func save() {
        let s = Saved(ids: queue.map(\.id), index: index, position: localPosition, shuffle: shuffle, repeatOne: repeatOne, order: order)
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: "player")
    }

    private func restore() {
        guard let d = UserDefaults.standard.data(forKey: "player"), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        let q = s.ids.compactMap { id in library.tracks[id].flatMap { library.url($0) != nil ? $0 : nil } }
        guard q.count == s.ids.count, q.indices.contains(s.index) else { return }   // songs gone since: start fresh
        queue = q
        index = s.index
        shuffle = s.shuffle
        repeatOne = s.repeatOne
        order = s.order.count == q.count ? s.order : Array(q.indices)
        localPosition = s.position
        nowPlaying()
    }
}
