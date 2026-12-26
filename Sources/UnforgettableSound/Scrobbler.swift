import AppKit
import CryptoKit

/// Last.fm scrobbling of local listens (Spotify scrobbles its own songs).
///
/// The queue is this Mac's own listens file (plays/<this-mac>.jsonl): every
/// line after the first `sentCount` lines that is less than 14 days old
/// (Last.fm's limit) gets sent, so listens made offline go out later. Lines,
/// not dates, because iPod listens are added later with earlier times.
/// Each Mac scrobbles only its own listens, so nothing is sent twice.
///
/// The API key, secret and session live in Application Support (this Mac only,
/// readable only by you), not in iCloud.
final class Scrobbler {
    unowned let app: AppDelegate
    private let api = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    private var flushing = false

    private struct Creds: Codable { var apiKey: String; var secret: String; var session: String?; var user: String? }
    private var creds: Creds?
    private let credsURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(dataName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("lastfm.json")
    }()

    /// Whose page to show: the connected account, or the username typed in (looking only).
    var user: String? { connected ? creds?.user : username }
    /// Only a username: their top lists, no scrobbling (that needs Last.fm's permission).
    private var username: String? {
        get { UserDefaults.standard.string(forKey: "lastfmUsername") }
        set { UserDefaults.standard.set(newValue, forKey: "lastfmUsername"); joined = nil }
    }
    var connected: Bool { creds?.session != nil }
    /// Send what's played here to Last.fm (the intro asks; the Last.fm page switches it).
    /// Off: listens aren't sent, not even later when it's on again.
    var scrobbling: Bool {
        get { UserDefaults.standard.object(forKey: "lastfmScrobbling") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "lastfmScrobbling")
            if !newValue { sentCount = app.store.myEvents().count }
            changed()
        }
    }

    /// How many lines of this Mac's listens file have been sent (or skipped).
    private var sentCount: Int {
        get {
            let ud = UserDefaults.standard
            if let n = ud.object(forKey: "lastfmSentCount") as? Int { return n }
            // Earlier versions kept the time of the last listen sent instead.
            guard let d = ud.object(forKey: "lastfmSentThrough") as? Date else { return 0 }
            let n = app.store.myEvents().filter { $0.at <= d }.count
            ud.set(n, forKey: "lastfmSentCount")
            return n
        }
        set { UserDefaults.standard.set(newValue, forKey: "lastfmSentCount") }
    }

    init(app: AppDelegate) {
        self.app = app
        if let d = try? Data(contentsOf: credsURL) { creds = try? JSONDecoder().decode(Creds.self, from: d) }
        // Not signed in: the app's own key is the one to use, not another one kept from before.
        if let k = Self.builtInKey, let c = creds, c.session == nil, c.apiKey.lowercased() != k.lowercased() { creds = nil }
        // An earlier version had a switch to stop scrobbling local songs: scrobbling is
        // always on again, from now (what was played while it was off isn't sent).
        if UserDefaults.standard.object(forKey: "lastfmScrobbleLocal") as? Bool == false { sentCount = app.store.myEvents().count }
        UserDefaults.standard.removeObject(forKey: "lastfmScrobbleLocal")
        // (an earlier version kept your Last.fm play counts here, refreshed every 6 hours)
        try? FileManager.default.removeItem(at: credsURL.deletingLastPathComponent().appendingPathComponent("lastfm-plays.json"))
        UserDefaults.standard.removeObject(forKey: "lastfmUsePlays")
        Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.flush() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.flush() }
    }

    private func saveCreds() {
        guard let creds, let d = try? JSONEncoder().encode(creds) else { try? FileManager.default.removeItem(at: credsURL); return }
        try? d.write(to: credsURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credsURL.path)
    }

    // MARK: Connecting (from the Last.fm page in the sidebar)
    //
    // Last.fm's desktop flow: get a token, open last.fm in the browser for you to
    // allow access, then ask for a session until it's allowed (no Continue button).
    // Scrobbling needs an API key and its secret: a build can carry both (Info.plist
    // LastfmAPIKey / LastfmSecret, from build.sh's LASTFM_API_KEY / LASTFM_SECRET),
    // otherwise you paste your own (free, last.fm/api/account/create) on the page.
    // Builds carry at least the key (lastfm-api-key.txt), which is enough to show
    // anyone's top lists: they only type their username. Scrobbling uses that same key;
    // a build without its secret asks for the secret only.

    /// The public API key built into this copy of the app, if any.
    private static let builtInKey = (Bundle.main.infoDictionary?["LastfmAPIKey"] as? String).flatMap { $0.count == 32 ? $0 : nil }
    /// …with its secret, if that is built in too.
    private static let builtIn: (String, String)? = {
        let i = Bundle.main.infoDictionary
        guard let k = builtInKey, let s = i?["LastfmSecret"] as? String, s.count == 32 else { return nil }
        return (k, s)
    }()
    /// Waiting for you to allow access on last.fm.
    private(set) var waiting = false
    private var waitToken = 0
    private(set) var problem: String?

    /// For the page.
    var state: [String: Any] {
        ["connected": connected, "viewing": !connected && username != nil, "canView": Self.builtInKey != nil, "user": user ?? "", "hasKey": creds != nil || Self.builtIn != nil,
         "builtIn": Self.builtIn != nil, "waiting": waiting, "problem": problem ?? "",
         "countFrom": app.store.countStart?.from ?? "", "countUser": app.store.countStart?.user ?? "",
         "countAt": app.store.countStart?.at.timeIntervalSince1970 ?? 0, "countShow": app.store.countStart?.show ?? "", "importing": importing, "importNote": importNote ?? "", "scrobbling": scrobbling]
    }
    private func changed() { app.local?.lastfmChanged() }

    /// A username, checked with Last.fm. The problem, if there is one.
    @MainActor func setUsername(_ typed: String) async -> String? {
        var n = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = n.range(of: "/user/") { n = String(n[r.upperBound...].prefix { $0 != "/" && $0 != "?" }) }      // a profile's address
        if n.hasPrefix("@") { n.removeFirst() }
        guard !n.isEmpty else { return "Type your Last.fm username." }
        guard let key = creds?.apiKey ?? Self.builtInKey else { return "This copy of the app has no Last.fm API key." }
        var c = URLComponents(string: api.absoluteString)!
        c.queryItems = [.init(name: "method", value: "user.getInfo"), .init(name: "user", value: n),
                        .init(name: "api_key", value: key), .init(name: "format", value: "json")]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var req = URLRequest(url: c.url!)
        req.setValue("TheUnforgettableSound/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return "Couldn\u{2019}t reach Last.fm." }
        if o["error"] as? Int == 6 { return "There\u{2019}s no Last.fm user called \u{201C}\(n)\u{201D}." }
        guard let name = (o["user"] as? [String: Any])?["name"] as? String else { return o["message"] as? String ?? "Last.fm didn\u{2019}t answer." }
        username = name
        importIfAsked()
        problem = nil
        changed()
        return nil
    }

    /// The shared secret (the page's field), for the built-in key, or for a key of your own
    /// in a build without one. False if they don't look right.
    func setKey(_ key: String, _ secret: String) -> Bool {
        let k = (Self.builtInKey ?? key).trimmingCharacters(in: .whitespacesAndNewlines), s = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.count == 32, s.count == 32, (k + s).allSatisfy(\.isHexDigit) else { return false }
        creds = Creds(apiKey: k, secret: s)
        saveCreds()
        problem = nil
        changed()
        return true
    }

    /// Forgets your own key (the built-in one, if any, is used again).
    func forgetKey() {
        creds = nil
        saveCreds()
        waiting = false
        changed()
    }

    @MainActor func connect() async {
        if !connected, let (k, s) = Self.builtIn { creds = Creds(apiKey: k, secret: s) }
        guard creds != nil else { changed(); return }
        problem = nil
        waitToken += 1
        let mine = waitToken
        do {
            let token = try await call("auth.getToken", [:])["token"] as? String ?? ""
            NSWorkspace.shared.open(URL(string: "https://www.last.fm/api/auth/?api_key=\(creds!.apiKey)&token=\(token)")!)
            waiting = true
            changed()
            // Ask every 3 seconds for 10 minutes; Last.fm answers 14 until you allow access.
            for _ in 0..<200 {
                try await Task.sleep(nanoseconds: 3_000_000_000)
                guard mine == waitToken, waiting else { return }
                do {
                    let s = try await call("auth.getSession", ["token": token])["session"] as? [String: Any]
                    guard let key = s?["key"] as? String else { continue }
                    creds?.session = key
                    creds?.user = s?["name"] as? String
                    username = nil
                    saveCreds()
                    waiting = false
                    changed()
                                app.local.toast("Scrobbling to Last.fm as \(creds?.user ?? "you")")
                    // First connection: sends what this Mac played in the last 14 days.
                    flush()
                    if app.player.isPlaying, let t = app.player.current { nowPlaying(t) }   // the song already playing
                    importIfAsked()
                    return
                } catch LastfmError.api(let code, _) where code == 14 {
                    continue                    // not allowed yet
                }
            }
            throw LastfmError.api(15, "Last.fm stopped waiting. Click Connect to try again.")
        } catch LastfmError.api(let code, let msg) where code == 10 || code == 13 || code == 26 {
            if Self.builtIn == nil { creds = nil; saveCreds() }   // a wrong secret (13) or key: paste it again
            fail(code == 13 ? "Last.fm didn\u{2019}t accept the shared secret. It has to be the one that belongs to this app\u{2019}s API key." : "Last.fm didn't accept the API key: \(msg)")
        } catch LastfmError.api(_, let msg) {
            fail(msg)
        } catch is CancellationError {
            fail(nil)
        } catch {
            fail("Couldn't reach Last.fm: \(error.localizedDescription)")
        }
    }

    private func fail(_ msg: String?) {
        waiting = false
        problem = msg
        changed()
    }

    /// Stops waiting for you to allow access.
    func cancelConnect() {
        waitToken += 1
        fail(nil)
    }

    func disconnect() {
        username = nil
        creds?.session = nil
        creds?.user = nil
        saveCreds()
        changed()
    }

    // MARK: Scrobbling

    /// What to send for a listen (local songs only: Spotify scrobbles its own).
    private struct Song { var title, artist, album: String; var albumArtist: String?; var duration: Int }
    private func song(_ id: String) -> Song? {
        let store = app.store!
        if let t = store.tracks[id] {
            return Song(title: t.title, artist: t.artist, album: t.album,
                        albumArtist: t.albumArtist.flatMap { $0 == t.artist ? nil : $0 }, duration: Int(t.duration))
        }
        return nil
    }

    func nowPlaying(_ t: Track) {
        guard scrobbling, let sk = creds?.session else { return }
        var p = ["artist": t.artist, "track": t.title, "album": t.album, "sk": sk]
        if t.duration > 0 { p["duration"] = String(Int(t.duration)) }
        if let aa = t.albumArtist, aa != t.artist { p["albumArtist"] = aa }
        Task { _ = try? await call("track.updateNowPlaying", p) }
    }

    /// Sends this Mac's unsent listens, 50 per request.
    func flush() {
        defer { fillNew() }
        if !scrobbling { sentCount = app.store.myEvents().count; return }      // (not sent, not later either)
        guard let sk = creds?.session, !flushing else { return }
        let oldest = Date().addingTimeInterval(-14 * 86400 + 3600)
        let store = app.store!
        let events = store.myEvents()
        let pending = events.enumerated().dropFirst(sentCount)
            .compactMap { o -> (line: Int, e: PlayEvent, s: Song)? in
                // (an iPhone's listens, taken in at a cable sync: the iPhone scrobbles those itself)
                guard o.element.at > oldest, o.element.src != "iphone", let s = song(o.element.t) else { return nil }
                return (o.offset, o.element, s)
            }
        guard !pending.isEmpty else { if events.count > sentCount { sentCount = events.count }; return }
        flushing = true
        Task { @MainActor in
            defer { flushing = false }
            var sent = 0
            for start in stride(from: 0, to: pending.count, by: 50) {
                let chunk = Array(pending[start..<min(start + 50, pending.count)])
                var p = ["sk": sk]
                for (i, (_, e, t)) in chunk.enumerated() {
                    p["artist[\(i)]"] = t.artist
                    p["track[\(i)]"] = t.title
                    if !t.album.isEmpty { p["album[\(i)]"] = t.album }
                    p["timestamp[\(i)]"] = String(Int(e.at.timeIntervalSince1970))
                    if t.duration > 0 { p["duration[\(i)]"] = String(t.duration) }
                    if let aa = t.albumArtist { p["albumArtist[\(i)]"] = aa }
                }
                do {
                    _ = try await call("track.scrobble", p)
                    sentCount = chunk.last!.line + 1
                    sent += chunk.count
                } catch LastfmError.api(let code, _) where code == 9 {
                    disconnect()                   // session revoked on last.fm
                    app.local.toast("Last.fm disconnected. Connect again on the Last.fm page.")
                    return
                } catch LastfmError.api(let code, let msg) where ![11, 16, 29].contains(code) {
                    NSLog("Last.fm rejected scrobbles (\(code)): \(msg)")   // don't get stuck on a bad batch
                    sentCount = chunk.last!.line + 1
                } catch {
                    return                         // offline or Last.fm busy: try again later
                }
            }
            if sent > 1 { app.local.toast("Scrobbled \(sent) listens to Last.fm") }
        }
    }

    // MARK: Your top artists, albums and songs, for the page

    /// [{name, artist, plays, url}] for each of "artists", "albums", "tracks".
    /// period: Last.fm's own ("overall", "7day", "1month", "12month"), or any dates
    /// (from ..< to, seconds since 1970), counted from your weekly charts.
    func top(period: String, from: Int?, to: Int?, limit: Int = 50) async -> [String: Any] {
        guard let user, let key = creds?.apiKey ?? Self.builtInKey else { return [:] }
        let range = from != nil && to != nil
        var out: [String: Any] = [:]
        await withTaskGroup(of: (String, [[String: Any]]?).self) { g in
            for (kind, name) in [("artists", "Artist"), ("albums", "Album"), ("tracks", "Track")] {
                g.addTask {
                    var q: [URLQueryItem] = [.init(name: "user", value: user), .init(name: "api_key", value: key), .init(name: "format", value: "json")]
                    let list: String
                    if range {
                        q += [.init(name: "method", value: "user.getWeekly\(name)Chart"),
                              .init(name: "from", value: String(from!)), .init(name: "to", value: String(to!))]
                        list = "weekly\(name.lowercased())chart"
                    } else {
                        q += [.init(name: "method", value: "user.getTop\(name)s"), .init(name: "period", value: period),
                              .init(name: "limit", value: String(limit))]
                        list = "top\(name.lowercased())s"
                    }
                    var c = URLComponents(string: self.api.absoluteString)!
                    c.queryItems = q
                    var req = URLRequest(url: c.url!)
                    req.setValue("TheUnforgettableSound/1.0", forHTTPHeaderField: "User-Agent")
                    req.timeoutInterval = 30
                    var found: [String: Any]?
                    for again in 0..<3 {            // Last.fm now and then fails one of the three
                        if again > 0 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                        guard let (data, _) = try? await URLSession.shared.data(for: req) else { continue }
                        found = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?[list] as? [String: Any]
                        if found != nil { break }
                    }
                    guard let box = found else { return (kind, nil) }
                    let items = box[name.lowercased()] as? [[String: Any]] ?? []
                    let rows = items.map { i -> [String: Any] in
                        let a = i["artist"] as? [String: Any]
                        return ["name": i["name"] as? String ?? "", "artist": a?["name"] as? String ?? a?["#text"] as? String ?? "",
                                "plays": Int(i["playcount"] as? String ?? "") ?? 0, "url": i["url"] as? String ?? ""]
                    }
                    return (kind, Array(rows.sorted { ($0["plays"] as! Int) > ($1["plays"] as! Int) }.prefix(limit)))
                }
            }
            for await (k, v) in g { if let v { out[k] = v } }
        }
        if let since = await since(user: user, key: key) { out["since"] = since }
        return out
    }

    /// When you joined Last.fm (seconds since 1970): the earliest day the page offers.
    private var joined: Int?
    private func since(user: String, key: String) async -> Int? {
        if let joined { return joined }
        var c = URLComponents(string: api.absoluteString)!
        c.queryItems = [.init(name: "method", value: "user.getInfo"), .init(name: "user", value: user),
                        .init(name: "api_key", value: key), .init(name: "format", value: "json")]
        guard let (data, _) = try? await URLSession.shared.data(from: c.url!),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let r = (o["user"] as? [String: Any])?["registered"] as? [String: Any] else { return nil }
        joined = (r["unixtime"] as? String).flatMap { Int($0) } ?? (r["#text"] as? NSNumber)?.intValue
        return joined
    }

    // MARK: Starting play counts from Last.fm (Last.fm page / Settings: Import Play Counts)
    //
    // Once, when you choose to: everything you've scrobbled (user.getTopTracks, all time,
    // 1000 songs a request) becomes the start of your play counts (Library/play-counts.json).
    // A song gets the count of the Last.fm entry with exactly its artist and title (capitals
    // and extra spaces aside), else 0. From then on listens are counted here, as before.
    // Importing again starts over from Last.fm's numbers then (after renaming songs, say).

    private(set) var importing = false
    private var importNote: String?

    /// Last.fm ignores capitals and extra spaces in names.
    private static func key(_ ar: String, _ ti: String) -> String {
        func n(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return n(ar) + "\t" + n(ti)
    }

    @MainActor func importCounts() async {
        guard !importing, let user, let key = creds?.apiKey ?? Self.builtInKey else { return }
        importing = true
        importNote = nil
        changed()
        defer { importing = false; changed() }
        let started = Date()
        guard let rows = await scrobbledSongs(user: user, key: key) else {
            importNote = "Couldn\u{2019}t load your play counts from Last.fm. Nothing was changed; try again."
            return
        }
        guard user == self.user else { return }          // another account meanwhile
        var lastfm: [String: Int] = [:]
        for r in rows where r.count == 3 { lastfm[Self.key(r[0], r[1]), default: 0] += Int(r[2]) ?? 0 }
        var songs: [(String, String, String)] = app.store.tracks.values.map { ($0.id, $0.artist, $0.title) }
        for (uri, v) in app.store.spotify["tracks"] as? [String: Any] ?? [:] {
            if let m = v as? [String: Any], let ar = m["ar"] as? String, let ti = m["ti"] as? String { songs.append((uri, ar, ti)) }
        }
        var counts: [String: Int] = [:]
        var since: [String: Date] = [:]
        for (id, ar, ti) in songs {
            if let n = lastfm[Self.key(ar, ti)], n > 0 { counts[id] = n } else { since[id] = started }   // looked up: none
        }
        app.store.setCountStart(.init(from: "lastfm", user: user, at: started, counts: counts, since: since))
        let plays = counts.values.reduce(0, +)
        importNote = "Imported \(plays) plays for \(counts.count) of your \(songs.count) songs."
        app.local?.libraryChanged()
    }

    // Songs added later (to the library, or Spotify songs liked or put in a playlist here)
    // get their own start the same way: the play count of exactly that artist and title on
    // Last.fm when they're first seen, plus every listen after that moment (`since`).
    // Checked when songs are added and with each scrobble round (every 10 minutes).

    private var filling = false
    func fillNew() { Task { @MainActor in await fillNewCounts() } }

    @MainActor func fillNewCounts() async {
        let store = app.store!
        guard !filling, !importing, var s = store.countStart, s.from == "lastfm",
              let user = s.user ?? self.user, let key = creds?.apiKey ?? Self.builtInKey else { return }
        var songs: [(String, String, String)] = store.tracks.values.map { ($0.id, $0.artist, $0.title) }
        for (uri, v) in store.spotify["tracks"] as? [String: Any] ?? [:] {
            if let m = v as? [String: Any], let ar = m["ar"] as? String, let ti = m["ti"] as? String { songs.append((uri, ar, ti)) }
        }
        if s.since == nil {
            // Imported before songs were looked up one by one: everything there then was checked.
            var since: [String: Date] = [:]
            for (id, _, _) in songs where s.counts[id] == nil {
                if let t = store.tracks[id], t.addedAt > s.at { continue }
                since[id] = s.at
            }
            s.since = since
            store.setCountStart(s)
        }
        // Not yet: songs with listens on this Mac that Last.fm hasn't been sent (they'd be lost).
        let unsent = Set(store.myEvents().dropFirst(sentCount).map(\.t))
        let new = songs.filter { s.counts[$0.0] == nil && s.since?[$0.0] == nil && !unsent.contains($0.0) }
        guard !new.isEmpty else { return }
        filling = true
        defer { filling = false }
        let started = Date()
        var found: [String: Int] = [:]
        if new.count > 200 {                        // many at once: all of Last.fm in one go, as the import
            guard let rows = await scrobbledSongs(user: user, key: key) else { return }
            var lastfm: [String: Int] = [:]
            for r in rows where r.count == 3 { lastfm[Self.key(r[0], r[1]), default: 0] += Int(r[2]) ?? 0 }
            for (id, ar, ti) in new { found[id] = lastfm[Self.key(ar, ti)] ?? 0 }
        } else {
            let api = self.api
            for start in stride(from: 0, to: new.count, by: 4) {         // 4 at a time
                let got = await withTaskGroup(of: (String, Int?).self) { g -> [(String, Int?)] in
                    for (id, ar, ti) in new[start..<min(start + 4, new.count)] {
                        g.addTask { (id, await Self.userPlays(api: api, key: key, user: user, artist: ar, title: ti)) }
                    }
                    var out: [(String, Int?)] = []
                    for await r in g { out.append(r) }
                    return out
                }
                for (id, n) in got { if let n { found[id] = n } }      // nil: offline, next time
            }
        }
        guard !found.isEmpty, var now = store.countStart, now.from == "lastfm", now.at == s.at else { return }
        var since = now.since ?? [:]
        for (id, n) in found {
            if n > 0 { now.counts[id] = n }
            since[id] = started
        }
        now.since = since
        store.setCountStart(now)
        let got = found.values.filter { $0 > 0 }
        if !got.isEmpty {
            NSLog("Play counts from Last.fm for \(got.count) new songs (\(got.reduce(0, +)) plays)")
            app.local?.libraryChanged()
        }
    }

    /// Your plays of exactly this song on Last.fm; 0 if Last.fm doesn't know it, nil if it couldn't be asked.
    private static func userPlays(api: URL, key: String, user: String, artist: String, title: String) async -> Int? {
        var c = URLComponents(string: api.absoluteString)!
        c.queryItems = [.init(name: "method", value: "track.getInfo"), .init(name: "artist", value: artist),
                        .init(name: "track", value: title), .init(name: "username", value: user),
                        .init(name: "autocorrect", value: "0"), .init(name: "api_key", value: key), .init(name: "format", value: "json")]
        var req = URLRequest(url: c.url!)
        req.setValue("TheUnforgettableSound/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        for again in 0..<3 {
            if again > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if let t = o["track"] as? [String: Any] {
                let v = t["userplaycount"]
                return Int(v as? String ?? "") ?? (v as? NSNumber)?.intValue ?? 0
            }
            if (o["error"] as? Int) == 6 { return 0 }          // not on Last.fm
        }
        return nil
    }

    /// The intro's "Last.fm" choice: import as soon as there's an account (log in on the Last.fm page).
    var importWhenLoggedIn: Bool {
        get { UserDefaults.standard.bool(forKey: "countsFromLastfmPending") }
        set { UserDefaults.standard.set(newValue, forKey: "countsFromLastfmPending") }
    }
    func importIfAsked() {
        guard importWhenLoggedIn, user != nil else { return }
        importWhenLoggedIn = false
        guard app.store.countStart == nil else { return }       // chosen meanwhile (another Mac, Settings)
        Task { @MainActor in await importCounts() }
    }

    func startCountsFromZero() {
        app.store.setCountStart(.init(from: "zero", user: nil, at: Date(), counts: [:]))
        importNote = nil
        changed()
        app.local?.libraryChanged()
    }

    /// Everything you've scrobbled, [artist, title, plays] as Last.fm names them; nil if any page failed.
    private func scrobbledSongs(user: String, key: String) async -> [[String]]? {
        let api = self.api
        func page(_ n: Int) async -> (rows: [[String]], pages: Int)? {
            var c = URLComponents(string: api.absoluteString)!
            c.queryItems = [.init(name: "method", value: "user.getTopTracks"), .init(name: "user", value: user),
                            .init(name: "period", value: "overall"), .init(name: "limit", value: "1000"),
                            .init(name: "page", value: String(n)), .init(name: "api_key", value: key), .init(name: "format", value: "json")]
            var req = URLRequest(url: c.url!)
            req.setValue("TheUnforgettableSound/1.0", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 60
            for again in 0..<4 {                // Last.fm now and then fails a page
                if again > 0 { try? await Task.sleep(nanoseconds: UInt64(again) * 2_000_000_000) }
                guard let (data, _) = try? await URLSession.shared.data(for: req),
                      let box = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["toptracks"] as? [String: Any] else { continue }
                let attr = box["@attr"] as? [String: Any] ?? [:]
                let pages = Int(attr["totalPages"] as? String ?? "") ?? (attr["totalPages"] as? NSNumber)?.intValue ?? 1
                let rows = (box["track"] as? [[String: Any]] ?? []).compactMap { i -> [String]? in
                    let a = i["artist"] as? [String: Any]
                    guard let t = i["name"] as? String, let ar = a?["name"] as? String ?? a?["#text"] as? String,
                          let n = i["playcount"] as? String, n != "0" else { return nil }
                    return [ar, t, n]
                }
                return (rows, pages)
            }
            return nil
        }
        guard let first = await page(1) else { return nil }
        var all = first.rows
        let rest = Array(stride(from: 2, through: first.pages, by: 1))
        for start in stride(from: 0, to: rest.count, by: 4) {          // 4 pages at a time
            let got = await withTaskGroup(of: [[String]]?.self) { g -> [[[String]]?] in
                for n in rest[start..<min(start + 4, rest.count)] { g.addTask { await page(n)?.rows } }
                var out: [[[String]]?] = []
                for await r in g { out.append(r) }
                return out
            }
            for r in got { guard let r else { return nil }; all += r }
        }
        return all
    }

    // MARK: An artist's page (from the Last.fm page's lists)

    /// An artist on Last.fm, for its page: its name as Last.fm spells it, its
    /// address there, and your plays.
    func artist(_ name: String) async -> [String: Any] {
        guard let key = creds?.apiKey ?? Self.builtInKey else { return [:] }
        func get(_ method: String, _ extra: [String: String]) async -> [String: Any] {
            var c = URLComponents(string: api.absoluteString)!
            c.queryItems = ([("method", method), ("artist", name), ("autocorrect", "1"), ("api_key", key), ("format", "json")] + extra.map { ($0.key, $0.value) })
                .map { URLQueryItem(name: $0.0, value: $0.1) }
            var req = URLRequest(url: c.url!)
            req.setValue("TheUnforgettableSound/1.0", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 20
            guard let (data, _) = try? await URLSession.shared.data(for: req) else { return [:] }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        let num = { (v: Any?) -> Int in Int(v as? String ?? "") ?? (v as? NSNumber)?.intValue ?? 0 }
        guard let a = (await get("artist.getInfo", user.map { ["username": $0] } ?? [:]))["artist"] as? [String: Any] else { return [:] }
        let stats = a["stats"] as? [String: Any] ?? [:]
        return [
            "name": a["name"] as? String ?? name, "url": a["url"] as? String ?? "",
            "you": num(stats["userplaycount"]),
        ]
    }

    // MARK: API

    enum LastfmError: Error { case api(Int, String) }

    private func call(_ method: String, _ params: [String: String]) async throws -> [String: Any] {
        guard let creds else { throw LastfmError.api(0, "Not set up") }
        var p = params
        p["method"] = method
        p["api_key"] = creds.apiKey
        let base = p.keys.sorted().map { $0 + p[$0]! }.joined() + creds.secret
        p["api_sig"] = Insecure.MD5.hash(data: Data(base.utf8)).map { String(format: "%02x", $0) }.joined()
        p["format"] = "json"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = p.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(v.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
        var req = URLRequest(url: api)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("TheUnforgettableSound/1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(body.utf8)
        req.timeoutInterval = 20
        let (data, _) = try await URLSession.shared.data(for: req)
        let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let code = o["error"] as? Int { throw LastfmError.api(code, o["message"] as? String ?? "") }
        return o
    }
}
