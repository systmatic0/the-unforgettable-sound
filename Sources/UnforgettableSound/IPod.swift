import AppKit
import CryptoKit

/// iPod shuffle (3rd and 4th generation) sync.
///
/// You pick albums and playlists ("On iPod"); the choice is kept in
/// Library/ipod.json. Sync then makes the iPod hold exactly those songs:
///
///   iPod_Control/Music/Uxx/<id>.<ext>        the audio files (copied as they are)
///   iPod_Control/iTunes/iTunesSD             the song list the shuffle reads
///   iPod_Control/Speakable/Tracks/<id>.wav   VoiceOver: "title, by artist"
///   iPod_Control/Speakable/Playlists/<id>.wav VoiceOver: playlist / album names
///   iPod_Control/UnforgettableSound.json     which song is where, and how many
///                                            iPod plays have been counted
///
/// Each selected album also becomes a playlist on the iPod, so VoiceOver can
/// pick an album to play. When the iPod is plugged in, the plays it counted
/// (iTunesStats) are read back, added to play counts and scrobbled.
/// Before each sync the iPod's small database files are backed up to
/// Application Support/The Unforgettable Sound/iPod Backups.
final class IPodSync {
    unowned let app: AppDelegate
    private(set) var volume: URL?
    private(set) var busy = false
    private var status = ""
    private var note: String?

    struct Selection: Codable { var albums: [String] = []; var playlists: [String] = [] }
    private(set) var selection = Selection()
    private var selectionURL: URL { app.store.lib.appendingPathComponent("ipod.json") }

    /// The iPod as last seen plugged in (on any Mac), so the Devices page can show
    /// it and what's on it while it's not connected: Library/ipod-device.json
    /// and its picture, Library/ipod-device.png.
    struct Known: Codable, Equatable {
        var name: String
        var capacity: Int64
        var room: Int64
        var other: Int64
        var ours: Bool
        var syncedAt: Date?
        var songs: Int
        var ids: [String]                     // song ids on the iPod, in its order (synced by this app)
        var seenAt: Date
    }
    private var knownURL: URL { app.store.lib.appendingPathComponent("ipod-device.json") }
    private var knownImageURL: URL { app.store.lib.appendingPathComponent("ipod-device.png") }
    private func known() -> Known? {
        app.store.read(knownURL).flatMap { try? LibraryStore.decoder.decode(Known.self, from: $0) }
    }

    /// Writes down the connected iPod and what's on it now.
    private func remember() {
        guard let v = volume else { return }
        let m = manifest(v), sp = space(v)
        let name = Self.displayName((try? v.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "iPod")
        var k = Known(name: name, capacity: sp.capacity, room: sp.room, other: sp.other, ours: m != nil,
                      syncedAt: m?.syncedAt, songs: m?.tracks.count ?? (info()["songs"] as? Int ?? 0),
                      ids: m?.tracks.map(\.id) ?? [], seenAt: Date())
        let old = known()
        if let old { k.seenAt = old.seenAt }
        if k != old {
            k.seenAt = Date()
            if let d = try? LibraryStore.encoder.encode(k) { app.store.write(d, to: knownURL) }
        }
        if old?.name != name || !FileManager.default.fileExists(atPath: knownImageURL.path), let png = imagePNG() {
            app.store.write(png, to: knownImageURL)
        }
    }

    struct Manifest: Codable {
        var syncedAt: Date
        var sdHash: String
        var tracks: [Entry]
        var voice: String?                     // VoiceOver names were recorded with this voice
        /// One per song, in iTunesSD order. `counted`: iPod plays already added.
        struct Entry: Codable { var id: String; var path: String; var srcSize: Int64; var counted: Int }
    }

    static let backupDir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(dataName).appendingPathComponent("iPod Backups")

    init(app: AppDelegate) {
        self.app = app
        if let d = app.store.read(selectionURL), let s = try? JSONDecoder().decode(Selection.self, from: d) { selection = s }
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.scan() }
        }
        DispatchQueue.main.async { [weak self] in self?.scan() }
    }

    // MARK: Finding the iPod

    static func isShuffle(_ v: URL) -> Bool {
        let c = v.appendingPathComponent("iPod_Control")
        guard FileManager.default.fileExists(atPath: c.appendingPathComponent("iTunes").path) else { return false }
        if let h = try? FileHandle(forReadingFrom: c.appendingPathComponent("iTunes/iTunesSD")),
           let d = try? h.read(upToCount: 4), d == Data("bdhs".utf8) { return true }
        if let d = try? Data(contentsOf: c.appendingPathComponent("Device/SysInfoExtended")),
           let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
           let f = p["FamilyID"] as? Int, [130, 133].contains(f) { return true }
        return false
    }

    /// Looks for the iPod away from the main thread: the first read of a removable disk by a
    /// new build waits for macOS to ask "access files on a removable volume?", and on the main
    /// thread that kept the whole window empty until it was answered.
    private let scanQueue = DispatchQueue(label: "ipod-scan", qos: .utility)
    /// Only one that was added (Devices.swift), or the one synced before that was needed.
    func scan() {
        let added = Set(app.devices.list.filter { $0.kind == "shuffle" }.map(\.id))
        let legacy = added.isEmpty && known() != nil
        if added.isEmpty && !legacy { found(nil); return }
        scanQueue.async { [weak self] in
            let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
            let found = vols.first { (legacy || added.contains(Devices.key($0))) && Self.isShuffle($0) }
            DispatchQueue.main.async {
                self?.found(found)
                if legacy, let found { self?.app.devices.adoptShuffle(found) }
            }
        }
    }
    /// Removed from Devices. (What was chosen for it stays, in case it's added again.)
    func forget() {
        volume = nil
        for u in [knownURL, knownImageURL] { try? FileManager.default.removeItem(at: u) }
        push()
    }
    private func found(_ found: URL?) {
        guard found != volume else { return }
        volume = found
        note = nil
        if found != nil, !busy { readPlays() }
        remember()
        push()
    }

    private static func paths(_ v: URL) -> (sd: URL, stats: URL, pstate: URL, manifest: URL, music: URL, spTracks: URL, spLists: URL) {
        let c = v.appendingPathComponent("iPod_Control")
        return (c.appendingPathComponent("iTunes/iTunesSD"), c.appendingPathComponent("iTunes/iTunesStats"),
                c.appendingPathComponent("iTunes/iTunesPState"), c.appendingPathComponent("UnforgettableSound.json"),
                c.appendingPathComponent("Music"), c.appendingPathComponent("Speakable/Tracks"),
                c.appendingPathComponent("Speakable/Playlists"))
    }

    private func manifest(_ v: URL) -> Manifest? {
        guard let d = try? Data(contentsOf: Self.paths(v).manifest) else { return nil }
        return try? LibraryStore.decoder.decode(Manifest.self, from: d)
    }

    /// Bytes the music and VoiceOver files may use: free space plus what's there now.
    /// The iPod's space in bytes: total, used by files a sync doesn't touch
    /// (the iPod's own system and VoiceOver menus), and what's left for music.
    private func space(_ v: URL) -> (capacity: Int64, other: Int64, room: Int64) {
        let p = Self.paths(v)
        let r = try? v.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        let cap = Int64(r?.volumeTotalCapacity ?? 0), free = Int64(r?.volumeAvailableCapacity ?? 0)
        let ours = Self.size(of: p.music) + Self.size(of: p.spTracks) + Self.size(of: p.spLists)
        let other = max(0, cap - free - ours)
        return (cap, other, max(0, cap - other - 8_000_000))       // keep 8 MB spare for the iPod's own files
    }
    private func room(_ v: URL) -> Int64 { space(v).room }

    /// Space a song takes on the iPod: the file rounded up to the iPod's
    /// 8 KB blocks, plus its spoken name.
    static func cost(_ size: Int64) -> Int64 { (size + 8191) / 8192 * 8192 + 150_000 }

    static func size(of dir: URL) -> Int64 {
        var n: Int64 = 0
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let u = e?.nextObject() as? URL {
            // The iPod's disk format doesn't report allocated size: round up to its 8 KB blocks.
            if let r = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), r.isRegularFile == true {
                n += (Int64(r.fileSize ?? 0) + 8191) / 8192 * 8192
            }
        }
        return n
    }

    // MARK: Picture

    /// Shuffle 4th gen colours by the last four characters of the serial number.
    static let colours = ["DCMJ": "Silver", "DCMK": "Pink", "DFDM": "Orange", "DFDN": "Green", "DFDP": "Blue"]

    /// PNG of the connected iPod in its colour, from the same pictures Apple Music uses.
    func imagePNG() -> Data? {
        guard let v = volume else { return app.store.read(knownImageURL) }   // the iPod as last seen
        let res = "/System/Library/PrivateFrameworks/AMPDevices.framework/Versions/A/Resources/"
        var file = res + "SidebariPodShuffle4.icns"
        if let d = try? Data(contentsOf: v.appendingPathComponent("iPod_Control/Device/SysInfoExtended")),
           let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
           let family = p["FamilyID"] as? Int {
            let serial = p["SerialNumber"] as? String ?? ""
            let f = res + "iPod\(family)-\(Self.colours[String(serial.suffix(4))] ?? "Silver").icns"
            if FileManager.default.fileExists(atPath: f) { file = f }
        }
        guard let img = NSImage(contentsOfFile: file) else { return nil }
        var rect = NSRect(x: 0, y: 0, width: 512, height: 512)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    // MARK: Page

    /// The disk name is all capitals ("KIM´S IPOD"); show it as "Kim´s iPod".
    static func displayName(_ s: String) -> String {
        guard s == s.uppercased() else { return s }
        return s.lowercased().split(separator: " ", omittingEmptySubsequences: false).map { w in
            w == "ipod" ? "iPod" : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    func info() -> [String: Any] {
        var d: [String: Any] = ["albums": selection.albums, "playlists": selection.playlists, "busy": busy, "status": status,
                                "connected": volume != nil,
                                "added": app.devices.hasShuffle || volume != nil || known() != nil]
        if volume == nil, let k = known() {         // not plugged in: as it was last seen
            d["name"] = k.name
            d["room"] = k.room
            d["capacity"] = k.capacity
            d["other"] = k.other
            d["ours"] = k.ours
            d["songs"] = k.songs
            d["onIPod"] = k.ids
            d["seenAt"] = k.seenAt.timeIntervalSince1970
            if let t = k.syncedAt { d["syncedAt"] = t.timeIntervalSince1970 }
        }
        if let v = volume {
            d["name"] = Self.displayName((try? v.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "iPod")
            let sp = space(v)
            d["room"] = sp.room
            d["capacity"] = sp.capacity
            d["other"] = sp.other
            if let m = manifest(v) {
                d["ours"] = true
                d["syncedAt"] = m.syncedAt.timeIntervalSince1970
                d["songs"] = m.tracks.count
                d["onIPod"] = m.tracks.map(\.id)
            } else {
                d["ours"] = false
                d["songs"] = (try? FileManager.default.subpathsOfDirectory(atPath: Self.paths(v).music.path))?
                    .filter { !$0.hasPrefix(".") && !($0 as NSString).lastPathComponent.hasPrefix("._") && $0.contains(".") }.count ?? 0
            }
        }
        if let note { d["note"] = note }
        return d
    }

    private func push() { app.local?.ipod(info()) }

    func toggle(kind: String, id: String) {
        if kind == "album" {
            if let i = selection.albums.firstIndex(of: id) { selection.albums.remove(at: i) } else { selection.albums.append(id) }
        } else {
            if let i = selection.playlists.firstIndex(of: id) { selection.playlists.remove(at: i) } else { selection.playlists.append(id) }
        }
        if let d = try? JSONEncoder().encode(selection) { app.store.write(d, to: selectionURL) }
        push()
    }

    func eject() {
        guard let v = volume, !busy else { return }
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: v) } catch {
            app.alert("Couldn't eject the iPod", error.localizedDescription)
        }
    }

    // MARK: Plays made on the iPod

    /// Reads the shuffle's play counts (iTunesStats) and records the new ones
    /// as listens, which also sends them to Last.fm. Only for an iPod this app
    /// synced, and only while its song list is still ours.
    func readPlays() {
        guard let v = volume, var m = manifest(v) else { return }
        let p = Self.paths(v)
        guard let stats = try? Data(contentsOf: p.stats), let sd = try? Data(contentsOf: p.sd),
              Self.sha(sd) == m.sdHash else { return }
        Self.backup([p.stats], tag: "stats")
        guard let counts = Self.parseStats(stats, songs: m.tracks.count) else {
            NSLog("iPod: couldn't read iTunesStats (\(stats.count) bytes, \(m.tracks.count) songs)")
            note = "Couldn't read the plays on the iPod (the file is saved in iPod Backups)."
            return
        }
        let store = app.store!
        let now = Date()
        // Each iPod keeps its own clock: set by whichever Mac (and time zone) it was last
        // set from, and drifting. Nothing can have been played after it was plugged in, so a
        // newest play "in the future" shows how far this one's clock is ahead: all its times
        // move back by that much (in quarter hours, as time zones go). One that is behind
        // can't be told apart from real times; a clock never set (before the sync) isn't used.
        let ahead = (counts.compactMap(\.last).max()?.timeIntervalSince(now)).map { $0 > 60 ? ($0 / 900).rounded(.up) * 900 : 0 } ?? 0
        if ahead > 0 { NSLog("iPod: its clock is \(Int(ahead / 60)) min ahead; plays moved back") }
        var played: [(t: Track, last: Date?, n: Int)] = []
        var changed = false
        for (i, st) in counts.enumerated() where st.plays != m.tracks[i].counted {
            if st.plays > m.tracks[i].counted, let t = store.tracks[m.tracks[i].id] {
                played.append((t, st.last?.addingTimeInterval(-ahead), st.plays - m.tracks[i].counted))
            }
            m.tracks[i].counted = st.plays       // a lower number means the iPod started counting again
            changed = true
        }
        guard changed else { return }
        if let d = try? LibraryStore.encoder.encode(m) { try? d.write(to: p.manifest) }
        guard !played.isEmpty else { return }
        // Use the iPod's "last played" when it is believable (after the sync, not in the
        // future); otherwise place the listens back to back, ending now.
        var cursor = now
        var total = 0
        for (t, last, n) in played.sorted(by: { ($0.last ?? .distantFuture) > ($1.last ?? .distantFuture) }) {
            var at = last.flatMap { $0 > m.syncedAt && $0 <= now ? $0 : nil } ?? cursor.addingTimeInterval(-max(t.duration, 30) - 2)
            for _ in 0..<n {
                at = max(m.syncedAt, min(at, cursor.addingTimeInterval(-max(t.duration, 30) - 2)))
                store.recordPlay(t.id, at: at, source: "ipod")
                cursor = at
                total += 1
            }
        }
        note = "Counted \(total) \(total == 1 ? "play" : "plays") from the iPod."
        app.local.toast(note!)
        app.local.libraryChanged()
        app.scrobbler.flush()
    }

    struct Stat { var plays: Int; var last: Date? }

    /// iTunesStats, one entry per song in iTunesSD order (layouts as libgpod reads them).
    /// 3rd/4th gen: 32-bit count, 4 bytes, then entries: length (≥ 32), bookmark,
    /// play count at +8, last played at +12, skips at +16.
    /// 1st/2nd gen: 24-bit count, 3 bytes, then entries: length (≥ 18), play count at +12.
    static func parseStats(_ data: Data, songs: Int) -> [Stat]? {
        let d = [UInt8](data)
        func u24(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16 }
        func u32(_ o: Int) -> Int { u24(o) | Int(d[o + 3]) << 24 }
        func read(start: Int, minLen: Int, len: (Int) -> Int, entry: (Int) -> Stat) -> [Stat]? {
            var out: [Stat] = []
            var o = start
            for _ in 0..<songs {
                guard o + minLen <= d.count else { return nil }
                let n = len(o)
                guard n >= minLen else { return nil }
                out.append(entry(o))
                o += n
            }
            return out
        }
        guard d.count >= 8 else { return nil }
        if u32(0) == songs, let s = read(start: 8, minLen: 32, len: u32, entry: { o in
            let t = u32(o + 12)
            // Seconds since 1904 (Mac) or 1970, in the Mac's local time (not UTC: read as UTC,
            // every play was hours off, "in the future", and got placed at the sync instead); 0 when never played.
            let date: Date? = t == 0 ? nil : {
                let wall = Date(timeIntervalSince1970: TimeInterval(t > 3_000_000_000 ? t - 2_082_844_800 : t))
                return wall.addingTimeInterval(-TimeInterval(TimeZone.current.secondsFromGMT(for: wall)))
            }()
            return Stat(plays: u32(o + 8), last: date)
        }) { return s }
        if u24(0) == songs, let s = read(start: 6, minLen: 18, len: u24, entry: { Stat(plays: u24($0 + 12), last: nil) }) {
            return s
        }
        return nil
    }

    // MARK: Sync

    struct Item { var id: String; var src: URL; var srcSize: Int64; var title: String; var artist: String
                  var duration: Double; var track: Int; var disc: Int; var album: String; var albumArtist: String }
    struct List { var key: String; var name: String; var items: [Int] }

    /// The songs the selection puts on the iPod, and its playlists (albums first).
    func plan(_ selection: Selection? = nil) -> (items: [Item], lists: [List]) {
        let selection = selection ?? self.selection
        let store = app.store!
        let fm = FileManager.default
        var items: [Item] = []
        var index: [String: Int] = [:]
        var lists: [List] = []
        func add(_ t: Track) -> Int? {
            if let i = index[t.id] { return i }
            guard fm.fileExists(atPath: t.url.path) else { return nil }
            index[t.id] = items.count
            items.append(Item(id: t.id, src: t.url, srcSize: t.fileSize, title: t.title, artist: t.artist,
                              duration: t.duration, track: t.trackNumber ?? 0, disc: t.discNumber ?? 0,
                              album: t.album, albumArtist: t.albumArtist ?? t.artist))
            return items.count - 1
        }
        let byAlbum = Dictionary(grouping: store.tracks.values, by: \.albumID)
        for aid in selection.albums {
            guard let ts = byAlbum[aid], let first = ts.first else { continue }
            let sorted = ts.sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 999, $0.title) < ($1.discNumber ?? 1, $1.trackNumber ?? 999, $1.title) }
            let ids = sorted.compactMap(add)
            if !ids.isEmpty { lists.append(List(key: "al:" + aid, name: "\(first.album), by \(first.albumArtist ?? first.artist)", items: ids)) }
        }
        for pid in selection.playlists {
            guard let p = store.playlists[pid] else { continue }
            let ids = p.trackIDs.compactMap { store.tracks[$0] }.compactMap(add)
            if !ids.isEmpty { lists.append(List(key: "pl:" + pid, name: p.name, items: ids)) }
        }
        return (items, lists)
    }

    func sync() {
        guard let v = volume, !busy else { return }
        readPlays()
        let (items, lists) = plan()
        guard !items.isEmpty else { app.alert("Nothing to sync", "Add albums or playlists to the iPod first."); return }
        let need = items.reduce(Int64(0)) { $0 + Self.cost($1.srcSize) }
        let have = room(v)
        if need > have {
            let gb = { (n: Int64) in String(format: "%.2f GB", Double(n) / 1e9) }
            app.alert("Too much for the iPod", "Your choice needs \(gb(need)), the iPod has room for \(gb(have)). Remove an album or playlist.")
            return
        }
        let old = manifest(v)
        if old == nil {
            let n = info()["songs"] as? Int ?? 0
            let a = NSAlert()
            a.messageText = "Replace the songs on the iPod?"
            a.informativeText = "Finder synced this iPod. The \(n) songs on it will be replaced with your choice "
                + "(\(items.count) songs). The files on your Mac aren't touched.\n\n"
                + "From now on, sync this iPod from \(appName). A Finder sync would replace these songs again."
            a.addButton(withTitle: "Replace")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        busy = true
        status = "Getting ready…"
        note = nil
        push()
        let job = Job(volume: v, items: items, lists: lists, old: old)
        job.progress = { [weak self] s in DispatchQueue.main.async { self?.status = s; self?.push() } }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try job.run() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.busy = false
                self.status = ""
                switch result {
                case .success(let s): self.note = s; self.app.local.toast(s); self.remember()
                case .failure(let e):
                    self.note = "Sync stopped: \(e.localizedDescription)"
                    self.app.alert("The iPod sync stopped", "\(e.localizedDescription)\n\nSync again to finish. "
                        + "The iPod's previous song list is saved in iPod Backups.")
                }
                self.push()
            }
        }
    }

    static func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    static func fnv(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return h
    }

    /// Copies the iPod's database files into iPod Backups/<date> <tag>/.
    static func backup(_ files: [URL], tag: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let dir = backupDir.appendingPathComponent("\(f.string(from: Date())) \(tag)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for u in files where FileManager.default.fileExists(atPath: u.path) {
            try? FileManager.default.copyItem(at: u, to: dir.appendingPathComponent(u.lastPathComponent))
        }
    }

    enum SyncError: LocalizedError {
        case failed(String)
        var errorDescription: String? { if case .failed(let s) = self { return s }; return nil }
    }

    /// The file work, off the main thread.
    final class Job {
        let volume: URL, items: [Item], lists: [List], old: Manifest?
        var progress: (String) -> Void = { _ in }
        let fm = FileManager.default

        init(volume: URL, items: [Item], lists: [List], old: Manifest?) {
            self.volume = volume; self.items = items; self.lists = lists; self.old = old
        }

        /// VoiceOver voice: Samantha (US English, female), built into macOS.
        static let voice = "Samantha"

        static let playable: [String: UInt32] = ["mp3": 1, "m4a": 2, "m4b": 2, "aac": 2, "wav": 4]

        func dest(_ it: Item) -> String {
            let h = IPodSync.fnv(it.id)
            let ext = it.src.pathExtension.lowercased()
            return String(format: "/iPod_Control/Music/U%02d/%012llX.%@", Int(h % 20), h >> 16,
                          Self.playable[ext] != nil ? ext : "m4a")
        }

        func run() throws -> String {
            let p = IPodSync.paths(volume)
            IPodSync.backup([p.sd, p.manifest, p.stats, p.pstate, p.sd.deletingLastPathComponent().appendingPathComponent("iTunesDB")], tag: "before sync")
            let dests = items.map(dest)
            let wanted = Set(dests.map { volume.path + $0 })

            // 1. Remove music that's no longer wanted (or changed on the Mac) to make room.
            var keep = Set<String>()
            if let old {
                let byID = Dictionary(old.tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for (it, d) in zip(items, dests) {
                    if let e = byID[it.id], e.path == d, e.srcSize == it.srcSize { keep.insert(volume.path + d) }
                }
            }
            var removed = 0
            if let e = fm.enumerator(at: p.music, includingPropertiesForKeys: [.isRegularFileKey]) {
                while let u = e.nextObject() as? URL {
                    guard (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                    if !keep.contains(u.path) {
                        try? fm.removeItem(at: u)
                        if wanted.contains(u.path) || u.lastPathComponent.hasPrefix(".") { continue }
                        removed += 1
                    }
                }
            }

            // 2. Copy the new songs (data only: no Finder metadata files on the iPod).
            let toCopy = zip(items, dests).filter { !keep.contains(volume.path + $0.1) }
            for (n, (it, d)) in toCopy.enumerated() {
                progress("Copying song \(n + 1) of \(toCopy.count)")
                let out = URL(fileURLWithPath: volume.path + d)
                try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                let part = out.deletingPathExtension().appendingPathExtension("part." + out.pathExtension)
                try? fm.removeItem(at: part)
                if Self.playable[it.src.pathExtension.lowercased()] != nil {
                    guard copyfile(it.src.path, part.path, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
                        throw SyncError.failed("Couldn't copy “\(it.title)” to the iPod (\(String(cString: strerror(errno)))).")
                    }
                } else {
                    try runTool("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", "-b", "256000", it.src.path, part.path])
                }
                try fm.moveItem(at: part, to: out)
            }

            // 3. VoiceOver: song and playlist names, spoken by the Mac's voice.
            let trackIDs = items.map { IPodSync.fnv("t:" + $0.id) }
            let listIDs = lists.map { IPodSync.fnv($0.key) }
            try fm.createDirectory(at: p.spTracks, withIntermediateDirectories: true)
            try fm.createDirectory(at: p.spLists, withIntermediateDirectories: true)
            var speak: [(URL, String)] = []
            for (it, id) in zip(items, trackIDs) {
                speak.append((p.spTracks.appendingPathComponent(String(format: "%016llX.wav", id)), "\(it.title), by \(it.artist)"))
            }
            for (l, id) in zip(lists, listIDs) {
                speak.append((p.spLists.appendingPathComponent(String(format: "%016llX.wav", id)), l.name))
            }
            prune(p.spTracks, keeping: Set(speak.map(\.0.lastPathComponent)))
            prune(p.spLists, keeping: Set(speak.map(\.0.lastPathComponent)))
            let redo = old?.voice != Self.voice          // a different voice: record everything again
            let missing = speak.filter { redo || !Self.isPlainWAV($0.0) }
            let tmp = fm.temporaryDirectory.appendingPathComponent("uts-voice-\(UUID().uuidString)")
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tmp) }
            let q = OperationQueue()
            q.maxConcurrentOperationCount = 6
            let lock = NSLock()
            var done = 0
            for (out, text) in missing {
                q.addOperation { [self] in
                    let w = tmp.appendingPathComponent(out.lastPathComponent)
                    if (try? self.runTool("/usr/bin/say", ["-v", Self.voice, "-o", w.path, "--data-format=LEI16@22050"], input: text)) != nil,
                       let raw = try? Data(contentsOf: w), let wav = Self.plainWAV(raw) {
                        try? fm.removeItem(at: out)
                        try? wav.write(to: out)
                    }
                    lock.lock(); done += 1; let n = done; lock.unlock()
                    self.progress("Recording VoiceOver names \(n) of \(missing.count)")
                }
            }
            q.waitUntilAllOperationsAreFinished()

            // 4. The song list.
            progress("Writing the song list")
            let sd = buildSD(dests: dests, trackIDs: trackIDs, listIDs: listIDs)
            try sd.write(to: p.sd, options: .atomic)
            try? fm.removeItem(at: p.stats)          // counts for the old song list
            try? fm.removeItem(at: p.pstate)         // play position in the old song list
            let m = Manifest(syncedAt: Date(), sdHash: IPodSync.sha(sd), tracks: zip(items, dests).map {
                Manifest.Entry(id: $0.id, path: $1, srcSize: $0.srcSize, counted: 0)
            }, voice: Self.voice)
            try LibraryStore.encoder.encode(m).write(to: p.manifest, options: .atomic)
            let added = toCopy.count
            return "iPod synced: \(items.count) songs" + (added > 0 ? ", \(added) added" : "") + (removed > 0 ? ", \(removed) removed" : "") + "."
        }

        /// The iPod only reads the plain 44-byte WAV header ("fmt " then "data");
        /// macOS adds JUNK and FLLR padding chunks, so keep only those two.
        static func plainWAV(_ d: Data) -> Data? {
            let b = [UInt8](d)
            guard b.count > 12, b[0..<4] == [0x52, 0x49, 0x46, 0x46] else { return nil }
            func u32(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
            var fmt: ArraySlice<UInt8>?, data: ArraySlice<UInt8>?
            var o = 12
            while o + 8 <= b.count {
                let id = String(bytes: b[o..<o + 4], encoding: .ascii), n = u32(o + 4)
                guard o + 8 + n <= b.count else { break }
                if id == "fmt " { fmt = b[o + 8..<o + 8 + min(n, 16)] }
                if id == "data" { data = b[o + 8..<o + 8 + n] }
                o += 8 + n + (n & 1)
            }
            guard let fmt, fmt.count == 16, let data else { return nil }
            var out = Data()
            func tag(_ s: String) { out.append(Data(s.utf8)) }
            func le(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
            tag("RIFF"); le(36 + data.count); tag("WAVE")
            tag("fmt "); le(16); out.append(contentsOf: fmt)
            tag("data"); le(data.count); out.append(contentsOf: data)
            return out
        }

        static func isPlainWAV(_ u: URL) -> Bool {
            guard let h = try? FileHandle(forReadingFrom: u), let d = try? h.read(upToCount: 16) else { return false }
            try? h.close()
            return d.count == 16 && d[12..<16] == Data("fmt ".utf8)
        }

        private func prune(_ dir: URL, keeping names: Set<String>) {
            for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !names.contains(n) {
                try? fm.removeItem(at: dir.appendingPathComponent(n))
            }
        }

        private func runTool(_ path: String, _ args: [String], input: String? = nil) throws {
            let pr = Process()
            pr.executableURL = URL(fileURLWithPath: path)
            pr.arguments = args
            pr.standardOutput = FileHandle.nullDevice
            pr.standardError = FileHandle.nullDevice
            let pipe = Pipe()
            if input != nil { pr.standardInput = pipe }
            try pr.run()
            if let input {
                pipe.fileHandleForWriting.write(Data(input.utf8))
                try? pipe.fileHandleForWriting.close()
            }
            pr.waitUntilExit()
            guard pr.terminationStatus == 0 else { throw SyncError.failed("\((path as NSString).lastPathComponent) failed") }
        }

        /// iTunesSD, the layout iTunes writes for the 3rd/4th generation shuffle
        /// (all numbers little-endian): header, song records, playlist records.
        func buildSD(dests: [String], trackIDs: [UInt64], listIDs: [UInt64]) -> Data {
            var d = Data()
            func u8(_ v: Int) { d.append(UInt8(truncatingIfNeeded: v)) }
            func u16(_ v: Int) { withUnsafeBytes(of: UInt16(truncatingIfNeeded: v).littleEndian) { d.append(contentsOf: $0) } }
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            func i32(_ v: Int) { u32(UInt32(truncatingIfNeeded: v)) }
            func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            func zeros(_ n: Int) { d.append(Data(count: n)) }
            func tag(_ s: String) { d.append(Data(s.utf8)) }
            func patch(_ at: Int, _ v: Int) {
                let b = withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) }
                d.replaceSubrange(at..<at + 4, with: b)
            }

            let n = items.count
            var albumIndex: [String: Int] = [:], artistIndex: [String: Int] = [:]

            // Header (64 bytes)
            tag("bdhs"); u32(0x0201_0001); i32(64); i32(n); i32(lists.count + 1)
            zeros(8); u8(0); u8(1); u16(0)               // max volume (none), VoiceOver on
            i32(n); i32(64)
            let listHeaderAt = d.count; i32(0)           // playlist header offset, set below
            zeros(20)

            // Song header + records (372 bytes each)
            tag("hths"); i32(20 + 4 * n); i32(n); zeros(8)
            let offsetsAt = d.count
            zeros(4 * n)
            for (i, it) in items.enumerated() {
                patch(offsetsAt + 4 * i, d.count)
                let start = d.count
                tag("rths"); i32(0x174); i32(0); i32(Int(it.duration * 1000)); i32(0)
                u32(Self.playable[it.src.pathExtension.lowercased()] ?? 2)
                var name = Data(dests[i].utf8.prefix(255)); name.append(Data(count: 256 - name.count)); d.append(name)
                i32(0)                                   // bookmark
                u8(1); u8(0); u8(0); u8(0)               // don't skip when shuffling, remember position, gapless album
                i32(0x200); i32(0x200); i32(0); i32(0); i32(0); i32(0)
                let al = albumIndex[it.album + "\u{1}" + it.albumArtist] ?? { let k = albumIndex.count; albumIndex[it.album + "\u{1}" + it.albumArtist] = k; return k }()
                i32(al)
                u16(it.track); u16(it.disc); zeros(8)
                u64(trackIDs[i])
                let ar = artistIndex[it.artist] ?? { let k = artistIndex.count; artistIndex[it.artist] = k; return k }()
                i32(ar)
                zeros(32)
                assert(d.count - start == 0x174)
            }

            // Playlist header (68 bytes) + playlists: "All Songs" first, then ours.
            patch(listHeaderAt, d.count)
            let all = [List(key: "", name: "", items: Array(0..<n))] + lists
            tag("hphs"); i32(68 + 4 * all.count); i32(all.count)
            i32(1); i32(all.count - 1)
            u32(0xFFFF_FFFF); i32(0); u32(0xFFFF_FFFF); i32(0); u32(0xFFFF_FFFF); i32(0); u32(0xFFFF_FFFF)
            zeros(20)
            let listOffsetsAt = d.count
            zeros(4 * all.count)
            for (j, l) in all.enumerated() {
                patch(listOffsetsAt + 4 * j, d.count)
                tag("lphs"); i32(44 + 4 * l.items.count); i32(l.items.count); i32(l.items.count)
                u64(j == 0 ? 0 : listIDs[j - 1])
                i32(j == 0 ? 1 : 2)                      // 1 = all songs, 2 = playlist
                zeros(16)
                for i in l.items { i32(i) }
            }
            return d
        }
    }
}
