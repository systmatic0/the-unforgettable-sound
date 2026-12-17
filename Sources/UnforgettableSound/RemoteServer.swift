import Foundation
import Network
import ImageIO

/// The iPhone app's remote control, on the same Wi-Fi: this Mac announces itself (Bonjour,
/// _uts-remote._tcp) and the iPhone app (Remote.swift there) connects, sees what's playing
/// here and plays, pauses, skips, seeks, or plays songs of the library here.
///
/// Lines of JSON both ways. The iPhone first says {"hello": <key>}: the key comes to it only
/// with the cable sync (Library/Application Support/remote.json on the iPhone), so nobody
/// else on the network can play with the music. Then:
///   iPhone -> Mac   {"cmd": "toggle" | "play" | "pause" | "next" | "prev"}, {"cmd": "seek", "t": s},
///                   {"cmd": "playTracks", "ids": [...], "index": i}
///                   {"cmd": "art", "aid": <album>}  its cover (for songs not on the iPhone)
///                   {"cmd": "vis", "on": bool}  its visualizer is open: send it frames
///   Mac -> iPhone   {"state": {id, title, artist, album, aid, playing, pos, dur, source}}
///                   {"counts": {id: n}}  every song's play count here, when the iPhone connects
///                   {"counts": {id: n}, "last": {id: ms}}  a listen was counted here
///                   {"art": <album>, "jpg": <base64>}  a cover asked for (600 px; "" if none)
///                   {"viz": <base64>}  30 a second while asked: a VizReader frame of what's heard here
final class RemoteServer {
    static let type = "_uts-remote._tcp"
    unowned let app: AppDelegate
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var pending = false
    let key: String

    private final class Client {
        let conn: NWConnection
        var ok = false
        var viz = false
        var buf = Data()
        init(_ c: NWConnection) { conn = c }
    }

    /// Where the key lives on this Mac (and what the cable sync takes to the iPhone).
    static let keyURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(dataName).appendingPathComponent("remote.json")

    init(app: AppDelegate) {
        self.app = app
        if let d = try? Data(contentsOf: Self.keyURL), let o = try? JSONSerialization.jsonObject(with: d) as? [String: String], let k = o["key"] {
            key = k
        } else {
            key = UUID().uuidString + UUID().uuidString
            try? FileManager.default.createDirectory(at: Self.keyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONSerialization.data(withJSONObject: ["key": key]).write(to: Self.keyURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.keyURL.path)
        }
        if !isTestCopy { start() }           // (a test copy: the iPhone is the real app's)
        // Spotify's changes, and the position: every 2 seconds too, while an iPhone is connected.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.changed() }
    }

    private func start() {
        do {
            let l = try NWListener(using: .tcp)
            l.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: Self.type)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] s in
                if case .failed = s {                      // (the network changed): again in a while
                    self?.listener?.cancel(); self?.listener = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.start() }
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            NSLog("Remote: couldn't listen: \(error)")
        }
    }

    private func accept(_ c: NWConnection) {
        let cl = Client(c)
        clients[ObjectIdentifier(cl)] = cl
        c.stateUpdateHandler = { [weak self, weak cl] s in
            guard let self, let cl else { return }
            switch s {
            case .failed, .cancelled: self.clients[ObjectIdentifier(cl)] = nil; self.vizCheck()
            default: break
            }
        }
        c.start(queue: .main)
        receive(cl)
        // Not introduced within 10 seconds: goodbye.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak cl] in if let cl, !cl.ok { cl.conn.cancel() } }
    }

    private func receive(_ cl: Client) {
        cl.conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak cl] data, _, done, err in
            guard let self, let cl else { return }
            if let data { cl.buf.append(data) }
            while let nl = cl.buf.firstIndex(of: 0x0A) {
                let line = cl.buf[cl.buf.startIndex..<nl]
                cl.buf.removeSubrange(cl.buf.startIndex...nl)
                if let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { self.handle(o, cl) }
            }
            if cl.buf.count > 1_000_000 { cl.conn.cancel(); return }
            if done || err != nil { cl.conn.cancel(); return }
            self.receive(cl)
        }
    }

    private func handle(_ o: [String: Any], _ cl: Client) {
        if !cl.ok {
            guard let k = o["hello"] as? String, k == key else { cl.conn.cancel(); return }
            cl.ok = true
            send(["hello": Host.current().localizedName ?? "Mac"], to: cl)
            send(["state": state()], to: cl)
            let s = app.store!
            var all: [String: Int] = [:]
            for id in s.tracks.keys { let n = s.playCount(id); if n > 0 { all[id] = n } }
            send(["counts": all], to: cl)
            return
        }
        switch o["cmd"] as? String {
        case "toggle": app.playPause(nil)
        case "play": if !isPlaying { app.playPause(nil) }
        case "pause": if isPlaying { app.playPause(nil) }
        case "next": app.nextTrack(nil)
        case "prev": app.previousTrack(nil)
        case "seek": app.seek(o["t"] as? Double ?? 0)
        case "vis":
            cl.viz = o["on"] as? Bool ?? false
            vizCheck()
            return
        case "art":
            guard let aid = o["aid"] as? String, !aid.contains("/") else { return }
            let url = app.store.artDir.appendingPathComponent(aid + ".jpg")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let jpg = Self.small(url)?.base64EncodedString() ?? ""
                DispatchQueue.main.async { self?.send(["art": aid, "jpg": jpg], to: cl) }
            }
            return
        case "playTracks":
            let ids = (o["ids"] as? [String] ?? []).filter { app.store.tracks[$0] != nil }
            if !ids.isEmpty { app.player.play(ids, at: min(ids.count - 1, max(0, o["index"] as? Int ?? 0)), context: nil) }
        default: break
        }
        changed()
    }

    // MARK: The iPhone's visualizer, for what plays here: the same frames the Mac's page gets.

    private let vizReader = VizReader()
    private var vizTimer: Timer?

    private func vizCheck() {
        let want = clients.values.contains { $0.ok && $0.viz }
        if want, vizTimer == nil {
            vizTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.vizTick() }
        } else if !want {
            vizTimer?.invalidate(); vizTimer = nil
        }
    }

    private func vizTick() {
        guard app.activeSource != "spotify", let h = app.player.heard else { return }
        vizReader.frame(h.url, at: h.at) { [weak self] b64 in
            DispatchQueue.main.async {
                guard let self else { return }
                for c in self.clients.values where c.ok && c.viz { self.send(["viz": b64], to: c) }
            }
        }
    }

    /// A cover at most 600 px, as JPEG.
    private static func small(_ url: URL) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 600, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        let d = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? d as Data : nil
    }

    private var isPlaying: Bool { app.activeSource == "spotify" ? app.spotify.isPlaying : app.player.isPlaying }

    /// What's playing here, for the iPhone.
    private func state() -> [String: Any] {
        if app.activeSource == "spotify" {
            return ["source": "spotify", "playing": isPlaying, "title": (app.spotify.title.isEmpty ? "Spotify" : app.spotify.title), "artist": "", "album": "", "pos": 0, "dur": 0]
        }
        let p = app.player!
        guard let t = p.current else { return ["source": "local", "playing": false] }
        return ["source": "local", "id": t.id, "title": t.title, "artist": t.artist, "album": t.album, "aid": t.albumID,
                "playing": p.isPlaying, "pos": p.position, "dur": p.duration]
    }

    /// Something changed here (the player's onChange): tell the iPhones, at most 5 times a second.
    func changed() {
        guard !pending, clients.values.contains(where: \.ok) else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.pending = false
            let s = self.state()
            for c in self.clients.values where c.ok { self.send(["state": s], to: c) }
        }
    }

    /// A listen was counted here.
    func listened(_ id: String, at: Date) {
        let o: [String: Any] = ["counts": [id: app.store.playCount(id)], "last": [id: at.timeIntervalSince1970 * 1000]]
        for c in clients.values where c.ok { send(o, to: c) }
    }

    private func send(_ o: [String: Any], to cl: Client) {
        guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(0x0A)
        cl.conn.send(content: d, completion: .contentProcessed { _ in })
    }
}
