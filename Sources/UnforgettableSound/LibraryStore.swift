import Foundation

/// The local library on disk, in iCloud Drive so every Mac sees the same one:
///
///   iCloud Drive/The Unforgettable Sound/
///     Library/tracks.json            all songs (metadata + where the file is)
///     Library/playlists/<id>.json    one file per playlist
///     Library/plays/<device>.jsonl   append-only listens, one file per Mac
///     Library/play-counts.json       where play counts start, once chosen (CountStart)
///     Library/spotify.json           your Spotify library (playlists, albums,
///                                    artists) and the Spotify songs kept in
///                                    this app's playlists (title, artist, …)
///     Library/Artwork/<album>.jpg    album covers, shared so a Mac without
///                                    the audio files still shows them
///     Music/<Artist>/<Album>/…       songs copied here play on every Mac
///                                    (same layout as ~/Music; see ICloudMusic)
///
/// The audio files themselves stay where they are (~/Music).
/// Main thread only.
final class LibraryStore {
    let root: URL
    let lib: URL
    let deviceID: String
    private(set) var tracks: [String: Track] = [:]
    /// Songs on connected devices (Devices.swift): they play, but aren't in the library.
    var deviceTracks: [String: Track] = [:]
    func track(_ id: String) -> Track? { tracks[id] ?? deviceTracks[id] }
    private(set) var idByPath: [String: String] = [:]
    private(set) var playlists: [String: Playlist] = [:]
    /// Spotify, as JSON: "library" = [{uri, ti, sub, img}] (read from Spotify's
    /// sidebar), "tracks" = {"spotify:track:…": {ti, ar, al, art, du}} (songs
    /// liked or added to playlists in this app; Spotify itself is never changed).
    private(set) var spotify: [String: Any] = [:]
    private var eventCounts: [String: Int] = [:]
    private var eventLast: [String: Date] = [:]
    private var eventTimes: [String: [Date]] = [:]   // every listen's time, for "listens since" (Last.fm play counts)
    private var seen: [String: Date] = [:]       // file -> modification date at last load/save

    /// Where play counts start, once chosen (Last.fm page / Settings): "lastfm", each song's
    /// play count on Last.fm at that moment (`counts`, by song id; Scrobbler.importCounts), or
    /// "zero". A song's count is then its start plus every listen after `at`, on any Mac.
    /// Without one: Apple Music's count (if imported) plus every listen here, as before.
    /// `since`: songs looked up on Last.fm later (added after the import; Scrobbler.fillNewCounts)
    /// or found there with no plays: their own start time instead of `at`.
    /// `show`: "local" shows only this app's listens (plus Apple Music's imported counts)
    /// instead, keeping the start for when you switch back (Settings); nil: the start.
    struct CountStart: Codable { var from: String; var user: String?; var at: Date; var counts: [String: Int]; var since: [String: Date]? = nil; var show: String? = nil }
    private(set) var countStart: CountStart?
    var countStartURL: URL { lib.appendingPathComponent("play-counts.json") }
    func setCountStart(_ s: CountStart) {
        countStart = s
        if let d = try? Self.encoder.encode(s) { write(d, to: countStartURL) }
        seen = currentStamps()
    }
    /// Which play counts to show: the start (nil) or only this app's listens ("local").
    func setCountShow(_ show: String?) {
        guard var s = countStart else { return }
        s.show = show
        setCountStart(s)
    }

    var tracksURL: URL { lib.appendingPathComponent("tracks.json") }
    var playlistsDir: URL { lib.appendingPathComponent("playlists") }
    var playsDir: URL { lib.appendingPathComponent("plays") }
    var artDir: URL { lib.appendingPathComponent("Artwork") }
    var spotifyURL: URL { lib.appendingPathComponent("spotify.json") }
    var myPlaysURL: URL { playsDir.appendingPathComponent("\(deviceID).jsonl") }
    var musicDir: URL { root.appendingPathComponent("Music") }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(rootOverride: URL? = nil) {
        let fm = FileManager.default
        if let r = rootOverride {
            root = r
        } else {
            let icloud = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
            let base = !isTestCopy && fm.fileExists(atPath: icloud.path)      // (a test copy: never in iCloud, not even a look)
                ? icloud
                : fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            root = base.appendingPathComponent(dataName)
        }
        lib = root.appendingPathComponent("Library")
        if let id = UserDefaults.standard.string(forKey: "deviceID") {
            deviceID = id
        } else {
            let host = (Host.current().localizedName ?? "Mac")
                .replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression)
            deviceID = host + "-" + UUID().uuidString.prefix(8)
            UserDefaults.standard.set(deviceID, forKey: "deviceID")
        }
        for d in [lib, playlistsDir, playsDir, artDir] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        ICloudMusic.setRoot(musicDir)
    }

    // MARK: Reading

    func load() {
        tracks = [:]
        if let d = read(tracksURL), let f = try? Self.decoder.decode(TracksFile.self, from: d) {
            for t in f.tracks { tracks[t.id] = t }
        }
        idByPath = Dictionary(tracks.values.map { ($0.path, $0.id) }, uniquingKeysWith: { a, _ in a })

        playlists = [:]
        for u in files(in: playlistsDir, ext: "json") {
            if let d = read(u), let p = try? Self.decoder.decode(Playlist.self, from: d) { playlists[p.id] = p }
        }

        spotify = read(spotifyURL).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        countStart = read(countStartURL).flatMap { try? Self.decoder.decode(CountStart.self, from: $0) }

        eventCounts = [:]
        eventLast = [:]
        eventTimes = [:]
        for u in files(in: playsDir, ext: "jsonl") {
            guard let d = read(u), let s = String(data: d, encoding: .utf8) else { continue }
            for line in s.split(separator: "\n") {
                guard let e = try? Self.decoder.decode(PlayEvent.self, from: Data(line.utf8)) else { continue }
                eventCounts[e.t, default: 0] += 1
                eventTimes[e.t, default: []].append(e.at)
                if e.at > (eventLast[e.t] ?? .distantPast) { eventLast[e.t] = e.at }
            }
        }
        seen = currentStamps()
    }

    /// This Mac's own listens (the Last.fm queue).
    func myEvents() -> [PlayEvent] {
        guard let d = read(myPlaysURL), let s = String(data: d, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { try? Self.decoder.decode(PlayEvent.self, from: Data($0.utf8)) }
    }

    /// Spotify songs with a play count: uri -> [count, last listen (seconds since 1970)].
    func spotifyPlays() -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        let ids = Set(eventCounts.keys).union(countStart.map { Array($0.counts.keys) } ?? [])
        for id in ids where id.hasPrefix("spotify:") {
            let n = playCount(id)
            if n > 0 { out[id] = [Double(n), eventLast[id]?.timeIntervalSince1970 ?? 0] }
        }
        return out
    }

    /// Listens to this song after a moment (all Macs).
    func listens(_ id: String, after d: Date) -> Int { eventTimes[id]?.reduce(0) { $0 + ($1 > d ? 1 : 0) } ?? 0 }

    func playCount(_ id: String) -> Int {
        if let s = countStart, s.show != "local" { return (s.counts[id] ?? 0) + listens(id, after: s.since?[id] ?? s.at) }
        return (tracks[id]?.importedPlays ?? 0) + (eventCounts[id] ?? 0)
    }
    func lastPlayed(_ id: String) -> Date? {
        [tracks[id]?.importedLastPlayed, eventLast[id]].compactMap { $0 }.max()
    }

    /// True when another Mac changed something since we last looked; reloads.
    @discardableResult
    func reloadIfChangedElsewhere() -> Bool {
        let now = currentStamps()
        guard now != seen else { return false }
        load()
        return true
    }

    // MARK: Writing

    /// Adds new songs, or refreshes the tags of songs already in the library
    /// (same file path), keeping their id, date added and play counts.
    func upsert(_ incoming: [Track]) {
        for var t in incoming {
            if let id = idByPath[t.path], let old = tracks[id] {
                t.id = old.id
                t.addedAt = old.addedAt
                t.importedPlays = old.importedPlays
                t.importedLastPlayed = old.importedLastPlayed
            }
            tracks[t.id] = t
            idByPath[t.path] = t.id
        }
        markCompilations()
        saveTracks()
    }

    /// Songs without an album artist that share a folder and album name but
    /// have different artists are a compilation: group them as one album.
    private func markCompilations() {
        var groups: [String: [String]] = [:]
        for t in tracks.values where t.albumArtist == nil {
            let dir = (t.path as NSString).deletingLastPathComponent
            groups[dir + "\u{1}" + Track.norm(t.album), default: []].append(t.id)
        }
        for ids in groups.values where ids.count > 1 {
            let artists = Set(ids.compactMap { tracks[$0].map { Track.norm($0.artist) } })
            guard artists.count > 1 else { continue }
            for id in ids { tracks[id]?.albumArtist = "Various Artists" }
        }
    }

    func update(_ id: String, _ change: (inout Track) -> Void) {
        guard var t = tracks[id] else { return }
        change(&t)
        tracks[id] = t
    }

    /// A song edited in the app (Edit Info): new tags, maybe a new file name. Call saveTracks() after.
    func replaceTrack(_ t: Track) {
        if let old = tracks[t.id], old.path != t.path { idByPath[old.path] = nil }
        tracks[t.id] = t
        idByPath[t.path] = t.id
    }

    func removeTracks(_ ids: [String]) {
        let gone = Set(ids)
        for id in ids {
            if let t = tracks.removeValue(forKey: id) { idByPath[t.path] = nil }
        }
        for var p in playlists.values where p.trackIDs.contains(where: gone.contains) {
            p.trackIDs.removeAll(where: gone.contains)
            savePlaylist(p)
        }
        saveTracks()
    }

    func saveTracks() {
        let all = tracks.values.sorted { $0.path < $1.path }
        if let d = try? Self.encoder.encode(TracksFile(tracks: all)) { write(d, to: tracksURL) }
    }

    func savePlaylist(_ p: Playlist) {
        var p = p
        p.updatedAt = Date()
        playlists[p.id] = p
        if let d = try? Self.encoder.encode(p) {
            write(d, to: playlistsDir.appendingPathComponent("\(p.id).json"))
        }
    }

    /// Your Spotify library as last read from its sidebar. True if it changed.
    func setSpotifyLibrary(_ items: [[String: Any]]) -> Bool {
        if (spotify["library"] as? NSArray)?.isEqual(to: items) == true { return false }
        spotify["library"] = items
        saveSpotify()
        return true
    }

    /// Title, artist, album, cover and length of Spotify songs put in this
    /// app's playlists (Liked Songs included), so they can be listed later.
    func addSpotifyTracks(_ meta: [String: Any]) {
        var tracks = spotify["tracks"] as? [String: Any] ?? [:]
        var changed = false
        for (uri, v) in meta where uri.hasPrefix("spotify:track:") {
            guard let d = v as? [String: Any], (tracks[uri] as? NSDictionary)?.isEqual(to: d) != true else { continue }
            tracks[uri] = d
            changed = true
        }
        guard changed else { return }
        spotify["tracks"] = tracks
        saveSpotify()
    }

    private func saveSpotify() {
        if let d = try? JSONSerialization.data(withJSONObject: spotify, options: [.sortedKeys]) { write(d, to: spotifyURL) }
    }

    func deletePlaylist(_ id: String) {
        playlists[id] = nil
        let u = playlistsDir.appendingPathComponent("\(id).json")
        var err: NSError?
        NSFileCoordinator().coordinate(writingItemAt: u, options: .forDeleting, error: &err) { u in
            try? FileManager.default.removeItem(at: u)
        }
        seen = currentStamps()
    }

    func recordPlay(_ id: String, at: Date, source: String) {
        guard var line = try? Self.encoder.encode(PlayEvent(t: id, at: at, src: source)) else { return }
        line.append(0x0A)
        let url = myPlaysURL
        var err: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &err) { u in
            if let h = try? FileHandle(forWritingTo: u) {
                h.seekToEndOfFile()
                h.write(line)
                try? h.close()
            } else {
                try? line.write(to: u)
            }
        }
        eventCounts[id, default: 0] += 1
        eventTimes[id, default: []].append(at)
        if at > (eventLast[id] ?? .distantPast) { eventLast[id] = at }
        seen = currentStamps()
    }

    // MARK: File helpers (coordinated, so iCloud downloads/uploads safely)

    func read(_ url: URL) -> Data? {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var result: Data?
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { u in
            result = try? Data(contentsOf: u)
        }
        return result
    }

    func write(_ data: Data, to url: URL) {
        var err: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &err) { u in
            try? data.write(to: u, options: .atomic)
        }
        seen = currentStamps()
    }

    /// Files in a folder, including ones iCloud has not downloaded yet
    /// (those appear as ".name.ext.icloud" placeholders).
    private func files(in dir: URL, ext: String) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var out = Set<String>()
        for n in names {
            if n.hasSuffix("." + ext), !n.hasPrefix(".") { out.insert(n) }
            if n.hasPrefix("."), n.hasSuffix("." + ext + ".icloud") {
                out.insert(String(n.dropFirst().dropLast(".icloud".count)))
            }
        }
        return out.sorted().map { dir.appendingPathComponent($0) }
    }

    private func currentStamps() -> [String: Date] {
        var s: [String: Date] = [:]
        let fm = FileManager.default
        for dir in [lib, playlistsDir, playsDir] {
            for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let p = dir.appendingPathComponent(n).path
                if let a = try? fm.attributesOfItem(atPath: p), (a[.type] as? FileAttributeType) == .typeRegular {
                    s[p] = a[.modificationDate] as? Date
                }
            }
        }
        return s
    }
}
