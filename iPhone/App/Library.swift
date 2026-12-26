import Foundation
import Observation

// The library as the Mac app keeps it (same files, same formats), copied to this
// iPhone by the Mac over the cable (Mac app: Devices ▸ iPhone, iPhoneSync.swift):
//
//   Documents/Library/tracks.json, playlists/*.json, play-counts.json, plays/*.jsonl,
//                     Artwork/<album>.jpg            copied from iCloud Drive
//   Documents/Library/iphone-sync.json               what the Mac copied, and how many of
//                                                    this iPhone's listens it has taken
//   Documents/Music/<song id>.<ext>                  the songs chosen for the iPhone
//   Documents/iPhone plays.jsonl                     listens on this iPhone, all of them: they go to
//                                                    iCloud (Cloud.swift) or, without it, the Mac
//                                                    takes them at the next sync; the iPhone
//                                                    scrobbles them itself (Scrobbler.swift)

struct Track: Codable, Identifiable, Hashable {
    var id: String
    var path: String
    var title: String
    var artist: String
    var albumArtist: String?
    var album: String
    var trackNumber: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    var duration: Double
    var fileSize: Int64
    var addedAt: Date
    var importedPlays: Int?
    var importedLastPlayed: Date?

    var albumID: String { Track.albumID(artist: albumArtist ?? artist, album: album) }
    var ext: String { (path as NSString).pathExtension.lowercased() }
    var shownArtist: String { albumArtist ?? artist }

    /// The Mac app's album id (Models.swift): FNV-1a of the normalised album artist and title.
    static func albumID(artist: String, album: String) -> String {
        let key = norm(artist) + "\u{1}" + norm(album)
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in key.utf8 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return String(h, radix: 16)
    }
    static func norm(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct TracksFile: Codable { var version: Int?; var tracks: [Track] }
struct Playlist: Codable, Identifiable, Hashable { var id: String; var name: String; var trackIDs: [String]; var createdAt: Date; var updatedAt: Date }
struct PlayEvent: Codable { var t: String; var at: Date; var src: String }
struct CountStart: Codable { var from: String; var user: String?; var at: Date; var counts: [String: Int]; var since: [String: Date]?; var show: String? }
/// Written by the Mac at each sync.
struct SyncInfo: Codable {
    var mac: String          // which Mac
    var at: Date
    var imported: Int        // lines of "iPhone plays.jsonl" already in the library
    var songs: [String]      // the song ids chosen for this iPhone (other files in Music/ go)
}

struct Album: Identifiable, Hashable {
    var id: String
    var title: String
    var artist: String
    var year: Int?
    var tracks: [Track]
}

struct Artist: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var albums: [Album]
    var songCount: Int { albums.reduce(0) { $0 + $1.tracks.count } }
}

@Observable final class Library {
    static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let libDir = docs.appendingPathComponent("Library")
    let musicDir = docs.appendingPathComponent("Music")
    let myPlaysURL = docs.appendingPathComponent("iPhone plays.jsonl")
    var artDir: URL { libDir.appendingPathComponent("Artwork") }
    var syncURL: URL { libDir.appendingPathComponent("iphone-sync.json") }

    private(set) var tracks: [String: Track] = [:]
    private(set) var albums: [Album] = []
    private(set) var artists: [Artist] = []
    private(set) var songs: [Track] = []
    private(set) var playlists: [Playlist] = []
    private(set) var sync: SyncInfo?
    private(set) var counts: [String: Int] = [:]
    private(set) var lastPlayed: [String: Date] = [:]
    private var files: [String: URL] = [:]          // song id -> its file
    private var stamp: Date?
    let cloud = Cloud()
    let scrobbler = Scrobbler()

    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }()

    init() {
        for d in [libDir, musicDir] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        load()
    }

    var isEmpty: Bool { songs.isEmpty }
    func url(_ t: Track) -> URL? { files[t.id] }
    /// An album's cover: synced with it, or else one the Mac sent while playing it (Remote).
    func artwork(_ albumID: String) -> URL {
        let own = artDir.appendingPathComponent(albumID + ".jpg")
        if FileManager.default.fileExists(atPath: own.path) { return own }
        let mac = Remote.artDir.appendingPathComponent(albumID + ".jpg")
        return FileManager.default.fileExists(atPath: mac.path) ? mac : own
    }
    func album(_ id: String) -> Album? { albums.first { $0.id == id } }
    func playlistTracks(_ p: Playlist) -> [Track] { p.trackIDs.compactMap { id in tracks[id].flatMap { files[id] != nil ? $0 : nil } } }

    /// Reloads when the Mac has synced since (the app was open, or in the background).
    func reloadIfSynced() {
        if modified(syncURL) != stamp { load() }
    }

    private func modified(_ u: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
    }
    private func read<T: Decodable>(_ u: URL, _: T.Type) -> T? {
        (try? Data(contentsOf: u)).flatMap { try? Self.decoder.decode(T.self, from: $0) }
    }

    func load() {
        let fm = FileManager.default
        stamp = modified(syncURL)
        sync = read(syncURL, SyncInfo.self)
        let all = read(libDir.appendingPathComponent("tracks.json"), TracksFile.self)?.tracks ?? []
        tracks = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        // The songs here: Music/<id>.<ext>. Ones the Mac no longer sends are removed.
        let chosen = sync.map { Set($0.songs) }
        files = [:]
        for u in (try? fm.contentsOfDirectory(at: musicDir, includingPropertiesForKeys: nil)) ?? [] {
            let id = u.deletingPathExtension().lastPathComponent
            if let chosen, !chosen.contains(id) { try? fm.removeItem(at: u); continue }
            if tracks[id] != nil { files[id] = u }
        }

        let here = all.filter { files[$0.id] != nil }
        songs = here.sorted { ($0.title.localizedStandardCompare($1.title)) == .orderedAscending }
        var byAlbum: [String: [Track]] = [:]
        for t in here { byAlbum[t.albumID, default: []].append(t) }
        albums = byAlbum.map { id, ts in
            let sorted = ts.sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 999, $0.title) < ($1.discNumber ?? 1, $1.trackNumber ?? 999, $1.title) }
            return Album(id: id, title: sorted[0].album, artist: sorted[0].shownArtist, year: sorted.compactMap(\.year).max(), tracks: sorted)
        }.sorted {
            let a = $0.artist.localizedStandardCompare($1.artist)
            return a == .orderedSame ? ($0.year ?? 0, $0.title) < ($1.year ?? 0, $1.title) : a == .orderedAscending
        }
        var byArtist: [String: [Album]] = [:]
        for a in albums { byArtist[a.artist, default: []].append(a) }
        artists = byArtist.map { Artist(name: $0.key, albums: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let plDir = libDir.appendingPathComponent("playlists")
        playlists = ((try? fm.contentsOfDirectory(at: plDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { read($0, Playlist.self) }
            .filter { p in p.trackIDs.contains { files[$0] != nil } }
            .sorted { a, b in a.id == "liked" ? true : b.id == "liked" ? false : a.name.localizedStandardCompare(b.name) == .orderedAscending }

        countPlays()
        share()
    }

    // MARK: Play counts, as the Mac counts them (LibraryStore.playCount)

    private var events: [String: [Date]] = [:]

    private func countPlays() {
        events = [:]
        lastPlayed = [:]
        func add(_ e: PlayEvent) {
            events[e.t, default: []].append(e.at)
            if e.at > (lastPlayed[e.t] ?? .distantPast) { lastPlayed[e.t] = e.at }
        }
        // Every other Mac's and iPhone's listens: from iCloud when it's there, else as last synced.
        let others: [Data]
        if let o = fromCloud?.others {
            others = o
        } else {
            let playsDir = libDir.appendingPathComponent("plays")
            others = ((try? FileManager.default.contentsOfDirectory(at: playsDir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "jsonl" && $0.deletingPathExtension().lastPathComponent != cloud.deviceID }
                .compactMap { try? Data(contentsOf: $0) }
        }
        for d in others { for e in Self.lines(d) { add(e) } }
        // This iPhone's: all but those the Mac took into its own file at a sync (counted above).
        let mine = Array(Self.lines((try? Data(contentsOf: myPlaysURL)) ?? Data()).dropFirst(sync?.imported ?? 0))
        for e in mine { add(e) }
        // Those the Mac can't know of yet (not in iCloud): on top of the Mac's live counts.
        notOnMac = [:]
        for e in mine.dropFirst(cloud.connected ? max(0, cloud.pushed - (sync?.imported ?? 0)) : 0) { notOnMac[e.t, default: 0] += 1 }

        let start = fromCloud?.start.flatMap { try? Self.decoder.decode(CountStart.self, from: $0) }
            ?? read(libDir.appendingPathComponent("play-counts.json"), CountStart.self)
        counts = [:]
        for t in tracks.values {
            let ev = events[t.id] ?? []
            if let s = start, s.show != "local" {          // "local": only this app's listens (Settings on the Mac)
                let after = s.since?[t.id] ?? s.at
                counts[t.id] = (s.counts[t.id] ?? 0) + ev.filter { $0 > after }.count
            } else {
                counts[t.id] = (t.importedPlays ?? 0) + ev.count
            }
            if let d = t.importedLastPlayed, d > (lastPlayed[t.id] ?? .distantPast) { lastPlayed[t.id] = d }
        }
    }

    private static func lines(_ d: Data) -> [PlayEvent] {
        guard let s = String(data: d, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { try? decoder.decode(PlayEvent.self, from: Data($0.utf8)) }
    }

    func playCount(_ id: String) -> Int {
        let here = counts[id] ?? 0
        guard let m = macCounts[id] else { return here }
        return max(here, m + (notOnMac[id] ?? 0))
    }

    /// The Mac's own play counts, live over Wi-Fi (Remote.swift), when it's near.
    private(set) var macCounts: [String: Int] = [:]
    private var notOnMac: [String: Int] = [:]
    func fromMac(counts c: [String: Int], last: [String: Date], all: Bool) {
        if all { macCounts = c } else { macCounts.merge(c) { _, b in b } }
        for (id, d) in last where d > (lastPlayed[id] ?? .distantPast) { lastPlayed[id] = d }
    }

    /// A song played to its end: one more listen.
    func recordPlay(_ id: String, at: Date) {
        guard var line = try? Self.encoder.encode(PlayEvent(t: id, at: at, src: "iphone")) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: myPlaysURL) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: myPlaysURL)
        }
        counts[id, default: 0] += 1
        notOnMac[id, default: 0] += 1
        lastPlayed[id] = at
        share()
    }

    // MARK: iCloud and Last.fm

    /// What was read in iCloud last: the other devices' listens, play-counts.json.
    private var fromCloud: (others: [Data], start: Data?)?
    private var sharing = false

    /// Sends this iPhone's new listens to iCloud and Last.fm, and reads everyone else's.
    /// When a listen ends, when the app comes up, and every minute while it's open.
    func share() {
        guard !sharing else { return }
        sharing = true
        let cloud = self.cloud, mine = myPlaysURL, imported = sync?.imported ?? 0
        let tracks = self.tracks
        // Last.fm first, on its own: iCloud can be slow.
        let scrobbler = self.scrobbler
        Task.detached(priority: .utility) {
            let data = (try? Data(contentsOf: mine)) ?? Data()
            let events = data.split(separator: 0x0A, omittingEmptySubsequences: true)
                .compactMap { try? Self.decoder.decode(PlayEvent.self, from: Data($0)) }
            await scrobbler.flush(events, tracks: tracks, already: imported)
        }
        Task.detached(priority: .utility) { [weak self] in
            let data = (try? Data(contentsOf: mine)) ?? Data()
            let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
            var got: (others: [Data], start: Data?)?
            if cloud.connected {
                let from = max(cloud.pushed, imported)
                if lines.count > from {
                    var chunk = Data()
                    for l in lines[from...] { chunk.append(l); chunk.append(0x0A) }
                    if cloud.append(chunk) { cloud.pushed = lines.count }
                }
                if let o = cloud.otherPlays(), let lib = cloud.lib {
                    got = (Array(o.values), cloud.read(lib.appendingPathComponent("play-counts.json")))
                }
            }
            cloud.tellMac()
            await MainActor.run {
                guard let self else { return }
                self.sharing = false
                if let got { self.fromCloud = got; self.countPlays() }
            }
        }
    }
}
