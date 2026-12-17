import Foundation
import Network
import Observation

/// Playing on the Mac: finds The Unforgettable Sound on a Mac on the same Wi-Fi
/// (RemoteServer.swift there, Bonjour _uts-remote._tcp), connects with the key the cable sync
/// brought (Library/Application Support/remote.json), shows what plays there, and sends
/// play, pause, next, previous, seek and songs to play. The Player sends its controls here
/// while `onMac` is on.
@Observable final class Remote {
    struct State: Equatable {
        var id: String?
        var title = "", artist = "", album = "", aid = ""
        var playing = false
        var pos = 0.0, dur = 0.0
        var source = "local"
        var at = Date()            // when it came: the position counts on from there
    }

    /// The Macs found, by name.
    private(set) var found: [String] = []
    /// The Mac connected to (introduced, with the right key).
    private(set) var mac: String?
    private(set) var state: State?
    /// Playing on the Mac: the controls go there.
    var onMac = false { didSet { if onMac && conn == nil { connect() } } }
    /// The Mac's play counts: all of them (true) when connecting, then each listen there.
    /// What plays on the Mac changed (or remote mode ended): for the lock screen.
    @ObservationIgnored var onState: (() -> Void)?
    /// Visualizer frames from the Mac (while `wantViz`), base64 as VizReader makes them.
    @ObservationIgnored var onViz: ((String) -> Void)?
    /// The visualizer is open: the Mac sends frames of what it plays (asked again on each connection).
    @ObservationIgnored var wantViz = false { didSet { write(["cmd": "vis", "on": wantViz]) } }
    /// Whether this iPhone has an album's cover itself (then the Mac isn't asked).
    @ObservationIgnored var onHasArt: ((String) -> Bool)?
    @ObservationIgnored var onCounts: (([String: Int], [String: Date], Bool) -> Void)?
    @ObservationIgnored private var heard = Date()
    /// Covers the Mac sent (its songs that aren't on this iPhone): Caches/remote-art/<album>.jpg.
    static let artDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("remote-art")
    /// Goes up when one arrives (the cover is drawn again).
    private(set) var artCount = 0
    @ObservationIgnored private var askedArt: Set<String> = []
    var hasKey: Bool { key != nil }

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var results: [String: NWEndpoint] = [:]
    @ObservationIgnored private var conn: NWConnection?
    @ObservationIgnored private var buf = Data()

    private var key: String? {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("remote.json")
        return (try? Data(contentsOf: u)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }?["key"]
    }

    var connected: Bool { mac != nil }
    /// Twice a second while the Mac plays: the progress bar moves on between its updates.
    private(set) var tick = 0
    @ObservationIgnored private var ticker: Timer?
    var position: Double {
        _ = tick
        guard let s = state else { return 0 }
        return min(s.dur > 0 ? s.dur : .infinity, s.pos + (s.playing ? Date().timeIntervalSince(s.at) : 0))
    }

    /// Starts looking (when the app comes up).
    func browse() {
        guard browser == nil, hasKey else { return }
        let b = NWBrowser(for: .bonjour(type: "_uts-remote._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] r, _ in
            guard let self else { return }
            var m: [String: NWEndpoint] = [:]
            for x in r { if case .service(let name, _, _, _) = x.endpoint { m[name] = x.endpoint } }
            self.results = m
            self.found = m.keys.sorted()
            if self.conn == nil { self.connect() }
        }
        b.stateUpdateHandler = { [weak self] s in
            if case .failed = s { self?.browser?.cancel(); self?.browser = nil }
        }
        b.start(queue: .main)
        browser = b
        if ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self else { return }
                // Nothing from the Mac for 6 seconds (it says something every 2): the connection
                // is gone (the iPhone slept, the Wi-Fi changed): a new one.
                if self.conn != nil, Date().timeIntervalSince(self.heard) > 6 { self.reconnect() }
                if self.onMac, self.state?.playing == true { self.tick &+= 1 }
            }
        }
    }

    func stopBrowsing() {
        browser?.cancel(); browser = nil
    }

    private func connect() {
        guard conn == nil, let key, let (name, ep) = results.first(where: { $0.key == mac }) ?? results.first else { browse(); return }
        let c = NWConnection(to: ep, using: .tcp)
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c, c === self.conn else { return }
            switch s {
            case .ready:
                self.write(["hello": key])
            case .failed, .cancelled:
                self.dropped()
            case .waiting:
                c.cancel()
            default: break
            }
        }
        conn = c
        buf = Data()
        heard = Date()
        c.start(queue: .main)
        receive(c)
        _ = name
    }

    private func dropped() {
        conn = nil
        mac = nil
        // Try again a few times before giving up on the Mac (and going back to the iPhone).
        retries += 1
        if retries <= 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in if self?.conn == nil { self?.connect() } }
        } else {
            state = nil
            if onMac { onMac = false }
            onState?()
        }
    }
    @ObservationIgnored private var retries = 0

    /// A fresh connection (the app came back up: the old one is likely dead).
    func reconnect() {
        let old = conn
        conn = nil
        old?.cancel()
        retries = 0
        if !onMac { state = nil }          // what the Mac says next is news (the iPhone may follow it)
        stopBrowsing()
        browse()
        connect()
    }

    func disconnect() {
        conn?.cancel()
        conn = nil
        mac = nil
        state = nil
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak c] data, _, done, err in
            guard let self, let c, c === self.conn else { return }
            if let data { self.buf.append(data) }
            while let nl = self.buf.firstIndex(of: 0x0A) {
                let line = self.buf[self.buf.startIndex..<nl]
                self.buf.removeSubrange(self.buf.startIndex...nl)
                if let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { self.handle(o) }
            }
            if done || err != nil { c.cancel(); return }
            self.receive(c)
        }
    }

    private func handle(_ o: [String: Any]) {
        heard = Date()
        if let n = o["hello"] as? String { mac = n; retries = 0; if wantViz { write(["cmd": "vis", "on": true]) } }
        if let v = o["viz"] as? String { onViz?(v); return }
        if let c = o["counts"] as? [String: Int] {
            let last = (o["last"] as? [String: Double] ?? [:]).mapValues { Date(timeIntervalSince1970: $0 / 1000) }
            onCounts?(c, last, o["last"] == nil)
        }
        if let aid = o["art"] as? String, !aid.contains("/"), let d = Data(base64Encoded: o["jpg"] as? String ?? ""), !d.isEmpty {
            try? FileManager.default.createDirectory(at: Self.artDir, withIntermediateDirectories: true)
            try? d.write(to: Self.artDir.appendingPathComponent(aid + ".jpg"))
            artCount += 1
        }
        if let s = o["state"] as? [String: Any] {
            let new = State(id: s["id"] as? String, title: s["title"] as? String ?? "", artist: s["artist"] as? String ?? "",
                            album: s["album"] as? String ?? "", aid: s["aid"] as? String ?? "", playing: s["playing"] as? Bool ?? false,
                            pos: s["pos"] as? Double ?? 0, dur: s["dur"] as? Double ?? 0, source: s["source"] as? String ?? "local")
            if !new.aid.isEmpty, !new.aid.contains("/"), !askedArt.contains(new.aid),
               !FileManager.default.fileExists(atPath: Self.artDir.appendingPathComponent(new.aid + ".jpg").path),
               onHasArt?(new.aid) != true {
                askedArt.insert(new.aid)
                write(["cmd": "art", "aid": new.aid])
            }
            // Only a real change (the Mac says where it is every 2 s: that the lock screen counts on its own).
            let old = state
            state = new
            if old?.id != new.id || old?.title != new.title || old?.playing != new.playing || abs((old.map { $0.pos + (old!.playing ? new.at.timeIntervalSince($0.at) : 0) } ?? -9) - new.pos) > 2 {
                onState?()
            }
        }
    }

    func send(_ cmd: String, _ extra: [String: Any] = [:]) {
        var o = extra
        o["cmd"] = cmd
        write(o)
        // Show it at once; the Mac's answer follows.
        if var s = state {
            switch cmd {
            case "toggle": s.pos = position; s.at = Date(); s.playing.toggle()
            case "seek": s.pos = extra["t"] as? Double ?? s.pos; s.at = Date()
            default: break
            }
            state = s
        }
    }

    private func write(_ o: [String: Any]) {
        guard let conn, var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(0x0A)
        conn.send(content: d, completion: .contentProcessed { _ in })
    }
}
