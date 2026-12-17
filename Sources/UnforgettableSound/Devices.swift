import AppKit

/// Devices the user added (Devices ▸ Add Device): USB drives, memory cards, iPods. Each is
/// a disk connected to this Mac; the Devices page shows the songs on it and plays them from
/// it, and syncs albums and playlists chosen from the library to a drive (DriveSync.swift).
/// The iPod shuffle is IPod.swift's; other iPods are only played from. iPhones (kind "iphone",
/// id "iphone:<UDID>") run this app's iPhone app and sync over the cable (IPhoneSync.swift).
///
/// A drive that hasn't been added is never read: only its name and size are listed.
///   Library/devices.json                             the added devices (all Macs)
///   Application Support/<app>/Devices/<hash>.json    the songs last seen on each
/// Main thread only, except the reading.
final class Devices {
    struct Device: Codable { var id: String; var name: String; var kind: String; var addedAt: Date
                             var albums: [String]?; var playlists: [String]? }      // chosen to sync to it   // kind: drive | ipod | shuffle | iphone
    private struct Entry: Codable { var rel: String; var size: Int64; var mtime: Double; var track: Track }
    struct Volume { var id: String; var name: String; var url: URL; var capacity: Int64; var free: Int64 }

    unowned let app: AppDelegate
    private(set) var list: [Device] = []
    private var mounted: [String: Volume] = [:]          // every drive connected, by id
    private var entries: [String: [Entry]] = [:]
    private var reading: [String: Int] = [:]             // songs found so far, while it's being read
    private var runs: [String: UUID] = [:]               // the reading that counts (a newer one replaces it)
    private var manifests: [String: DriveSync.Manifest] = [:]     // what this app put on it
    private var syncing: [String: String] = [:]          // drives being synced: how far
    private var notes: [String: String] = [:]
    /// Copying. (Not while it gets ready: that may be waiting for macOS's permission question.)
    var isSyncing: Bool { syncing.values.contains { $0 != Self.preparing } }
    private static let preparing = "Getting ready…"
    var quitting = false                                 // a sync stops after the song it's copying
    private let queue = DispatchQueue(label: "devices", qos: .userInitiated, attributes: .concurrent)
    private var listURL: URL { app.store.lib.appendingPathComponent("devices.json") }

    init(app: AppDelegate) {
        self.app = app
        mounted = Self.volumes()
        loadList()
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.drivesChanged() }
        }
        // About to be ejected in Finder: let go of a song playing from it, or macOS says it's in use.
        nc.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let u = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
                  let id = self.mounted.first(where: { $0.value.url.path == u.path })?.key, self.has(id) else { return }
            self.drop(id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {       // still here: it wasn't ejected after all
                if self.runs[id] == nil, FileManager.default.fileExists(atPath: u.path) { self.read(id) }
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for d in self.list { self.read(d.id) }
        }
    }

    private func loadList() {
        list = app.store.read(listURL).flatMap { try? LibraryStore.decoder.decode([Device].self, from: $0) } ?? []
        for d in list where entries[d.id] == nil {
            manifests[d.id] = (try? Data(contentsOf: Self.syncURL(d.id))).flatMap { try? LibraryStore.decoder.decode(DriveSync.Manifest.self, from: $0) }
            entries[d.id] = (try? Data(contentsOf: Self.cacheURL(d.id))).flatMap { try? LibraryStore.decoder.decode([Entry].self, from: $0) } ?? []
        }
    }
    private func saveList() {
        if let d = try? LibraryStore.encoder.encode(list) { app.store.write(d, to: listURL) }
    }
    /// The list changed on another Mac.
    func reload() {
        let old = Set(list.map(\.id))
        loadList()
        for d in list where !old.contains(d.id) { read(d.id) }
        for id in old where !has(id) { drop(id) }
        app.ipod.scan()
        push()
    }

    func has(_ id: String) -> Bool { list.contains { $0.id == id } }
    var hasShuffle: Bool { list.contains { $0.kind == "shuffle" } }

    // MARK: Drives connected now

    static func key(_ u: URL) -> String {
        let r = try? u.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        return r?.volumeUUIDString ?? "name:" + (r?.volumeName ?? u.lastPathComponent)
    }

    static func volumes() -> [String: Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey,
                                      .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeUUIDStringKey]
        var out: [String: Volume] = [:]
        for u in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            guard u.path.hasPrefix("/Volumes/"), let r = try? u.resourceValues(forKeys: Set(keys)),
                  r.volumeIsLocal == true, r.volumeIsBrowsable != false, r.volumeIsRootFileSystem != true else { continue }
            let id = key(u)
            out[id] = Volume(id: id, name: r.volumeName ?? u.lastPathComponent, url: u,
                             capacity: Int64(r.volumeTotalCapacity ?? 0), free: Int64(r.volumeAvailableCapacity ?? 0))
        }
        return out
    }

    private func drivesChanged() {
        let old = mounted
        mounted = Self.volumes()
        for id in old.keys where mounted[id]?.url != old[id]?.url { drop(id) }
        for id in mounted.keys where mounted[id]?.url != old[id]?.url { read(id) }
        push()
        app.local?.volumes()
    }

    /// For the Add Device window: drives, and iPhones connected with a cable.
    func volumesJSON() -> [[String: Any]] {
        mounted = Self.volumes()
        app.iphone.refresh()                         // (the window is told when one comes)
        return mounted.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map {
            ["id": $0.id, "name": Self.shownName($0.name), "capacity": $0.capacity, "free": $0.free, "added": has($0.id)]
        } + app.iphone.phones.filter(\.connected).map {
            ["id": IPhoneSync.prefix + $0.udid, "name": $0.name, "kind": "iphone", "model": $0.model, "added": has(IPhoneSync.prefix + $0.udid)]
        }
    }

    /// An iPhone was plugged in or out.
    func iphonesChanged() {
        push(songs: false)
        app.local?.volumes()
    }

    /// An iPod's all-capitals disk name as "Kim's iPod"; other drives as they are.
    private static func shownName(_ s: String) -> String { s.uppercased().contains("IPOD") ? IPodSync.displayName(s) : s }

    // MARK: Adding and removing

    /// done: what went wrong, or "".
    func add(_ id: String, done: @escaping (String) -> Void) {
        if id.hasPrefix(IPhoneSync.prefix) {
            guard let p = app.iphone.phone(id) else { done("It isn\u{2019}t connected any more."); return }
            if !has(id) {
                // What was chosen before the iPhone was a device here (Library/iphone.json): kept.
                let old = app.store.lib.appendingPathComponent("iphone.json")
                let was = app.store.read(old).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String]] }
                list.append(Device(id: id, name: p.name, kind: "iphone", addedAt: Date(), albums: was?["albums"] ?? [], playlists: was?["playlists"] ?? []))
                try? FileManager.default.removeItem(at: old)
                saveList()
                push()
            }
            done("")
            return
        }
        guard let v = mounted[id] else { done("It isn’t connected any more."); return }
        guard !has(id) else { done(""); return }
        queue.async {                               // the first look waits for macOS to ask for permission
            let ok = (try? FileManager.default.contentsOfDirectory(atPath: v.url.path)) != nil
            let kind = IPodSync.isShuffle(v.url) ? "shuffle"
                : FileManager.default.fileExists(atPath: v.url.appendingPathComponent("iPod_Control").path) ? "ipod" : "drive"
            DispatchQueue.main.async {
                guard ok else {
                    done("macOS didn’t let the app read it. Allow it in System Settings ▸ Privacy & Security ▸ Files and Folders, then try again.")
                    return
                }
                self.adopt(v, kind: kind)
                done("")
            }
        }
    }
    private func adopt(_ v: Volume, kind: String) {
        guard !has(v.id) else { return }
        list.append(Device(id: v.id, name: v.name, kind: kind, addedAt: Date()))
        saveList()
        read(v.id)
        app.ipod.scan()
        push()
    }
    /// The shuffle this app already synced before devices had to be added.
    func adoptShuffle(_ u: URL) {
        if let v = Self.volumes()[Self.key(u)] { adopt(v, kind: "shuffle") }
    }

    /// "shuffle": the iPod shuffle's section. Only forgets it; what's on the device stays.
    func remove(_ id: String) {
        let gone = list.filter { id == "shuffle" ? $0.kind == "shuffle" : $0.id == id }
        if id == "shuffle" { guard !app.ipod.busy else { return }; app.ipod.forget() }
        guard !gone.contains(where: { syncing[$0.id] != nil }) else { return }
        list.removeAll { d in gone.contains { $0.id == d.id } }
        saveList()
        for d in gone {
            drop(d.id)
            entries[d.id] = nil
            manifests[d.id] = nil
            notes[d.id] = nil
            for u in [Self.cacheURL(d.id), Self.iconURL(d.id), Self.syncURL(d.id)] { try? FileManager.default.removeItem(at: u) }
        }
        app.ipod.scan()
        push()
    }

    func eject(_ id: String) {
        guard let v = mounted[id], syncing[id] == nil else { return }
        drop(id)                                     // lets go of a song playing from it
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: v.url) } catch {
            read(id)
            app.alert("Couldn't eject \(v.name)", error.localizedDescription)
        }
    }

    // MARK: Songs

    private static func cacheURL(_ id: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(dataName).appendingPathComponent("Devices")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(String(IPodSync.fnv(id), radix: 16) + ".json")
    }
    private static func syncURL(_ id: String) -> URL { cacheURL(id).deletingPathExtension().appendingPathExtension("sync.json") }
    private static func songID(_ id: String, _ rel: String) -> String { "dev:" + String(IPodSync.fnv(id + "/" + rel), radix: 16) }

    /// Not connected (or removed): its songs can't play.
    private func drop(_ id: String) {
        runs[id] = nil
        reading[id] = nil
        let ids = Set((entries[id] ?? []).map { Self.songID(id, $0.rel) })
        guard !ids.isEmpty else { return }
        app.player?.forget(ids)
        for i in ids { app.store.deviceTracks[i] = nil }
    }

    private func use(_ id: String, _ v: Volume, _ es: [Entry]) {
        for e in entries[id] ?? [] { app.store.deviceTracks[Self.songID(id, e.rel)] = nil }
        entries[id] = es
        for e in es {
            var t = e.track
            t.id = Self.songID(id, e.rel)
            t.path = v.url.appendingPathComponent(e.rel).path
            app.store.deviceTracks[t.id] = t
        }
    }

    /// Reads what's on it: the tags of songs that are new or changed since last time.
    func read(_ id: String) {
        guard let d = list.first(where: { $0.id == id }), d.kind != "shuffle", let v = mounted[id] else { return }
        let run = UUID()
        runs[id] = run
        reading[id] = 0
        let old = entries[id] ?? []
        use(id, v, old)                              // as last seen, at once
        push()
        Task.detached(priority: .userInitiated) { [weak self] in
            let root = v.url.path
            let known = Dictionary(old.map { ($0.rel, $0) }, uniquingKeysWith: { a, _ in a })
            let files = Self.files(v.url, ipod: d.kind == "ipod")
            let manifest = d.kind == "drive" ? DriveSync.manifest(v.url) : nil
            var out: [Entry] = []
            out.reserveCapacity(files.count)
            var shown = Date()
            await withTaskGroup(of: Entry.self) { group in
                var next = files.makeIterator()
                func more() {
                    guard let u = next.next() else { return }
                    group.addTask {
                        let rel = String(u.path.dropFirst(root.count + 1))
                        let r = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                        let size = Int64(r?.fileSize ?? 0), mtime = (r?.contentModificationDate?.timeIntervalSince1970 ?? 0).rounded()
                        if let k = known[rel], k.size == size, k.mtime == mtime { return k }
                        var t = await Importer.readTrack(u)
                        // no tags, and the folders don't say (top of the drive, an iPod's F00…): not a drive's name as the artist
                        let parts = rel.split(separator: "/")
                        if t.artist == u.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent,
                           d.kind == "ipod" || parts.count < 3 { t.artist = "Unknown Artist" }
                        if d.kind == "ipod", t.album == u.deletingLastPathComponent().lastPathComponent { t.album = "Unknown Album" }
                        return Entry(rel: rel, size: size, mtime: mtime, track: t)
                    }
                }
                for _ in 0..<4 { more() }
                for await e in group {
                    out.append(e)
                    more()
                    if Date().timeIntervalSince(shown) > 0.7 {
                        shown = Date()
                        let n = out.count
                        let go = await MainActor.run { () -> Bool in
                            guard let self, self.runs[id] == run else { return false }
                            self.reading[id] = n
                            self.push(songs: false)
                            return true
                        }
                        if !go { next = [].makeIterator() }
                    }
                }
            }
            let done = out
            await MainActor.run {
                guard let self, self.runs[id] == run, FileManager.default.fileExists(atPath: root) else { return }
                self.runs[id] = nil
                self.reading[id] = nil
                self.manifests[id] = manifest
                if let manifest, let data = try? LibraryStore.encoder.encode(manifest) { try? data.write(to: Self.syncURL(id), options: .atomic) }
                // songs that are gone from it leave the queue
                let now = Set(done.map(\.rel))
                let lost = Set((self.entries[id] ?? []).filter { !now.contains($0.rel) }.map { Self.songID(id, $0.rel) })
                if !lost.isEmpty { self.app.player?.forget(lost) }
                self.use(id, v, done)
                if let data = try? LibraryStore.encoder.encode(done) { try? data.write(to: Self.cacheURL(id), options: .atomic) }
                if let i = self.list.firstIndex(where: { $0.id == id }), self.list[i].name != v.name { self.list[i].name = v.name; self.saveList() }
                self.push()
            }
        }
    }

    // MARK: Sync

    func toggle(_ id: String, kind: String, item: String) {
        guard let i = list.firstIndex(where: { $0.id == id && ($0.kind == "drive" || $0.kind == "iphone") }) else { return }
        func flip(_ a: [String]?) -> [String] { (a ?? []).contains(item) ? (a ?? []).filter { $0 != item } : (a ?? []) + [item] }
        if kind == "album" { list[i].albums = flip(list[i].albums) } else { list[i].playlists = flip(list[i].playlists) }
        saveList()
        push(songs: false)
    }

    /// The songs chosen for a device: its albums, and its playlists' songs (not Spotify's).
    private func chosen(_ d: Device) -> [Track] {
        let store = app.store!, albums = Set(d.albums ?? [])
        var out = store.tracks.values.filter { albums.contains($0.albumID) }
        var seen = Set(out.map(\.id))
        for p in d.playlists ?? [] { for id in store.playlists[p]?.trackIDs ?? [] where seen.insert(id).inserted { if let t = store.tracks[id] { out.append(t) } } }
        return out
    }

    func sync(_ id: String) {
        if let d = list.first(where: { $0.id == id && $0.kind == "iphone" }) {
            let udid = String(id.dropFirst(IPhoneSync.prefix.count))
            app.iphone.sync(udid, songs: chosen(d), progress: { [weak self] in self?.push(songs: false) }) { [weak self] r in
                guard let self else { return }
                switch r {
                case .success(let s): self.notes[id] = nil; self.app.local.toast(s)
                case .failure(let e):
                    self.notes[id] = "Sync stopped. Sync again to finish."
                    self.app.alert("The sync to \(d.name) stopped", e.localizedDescription)
                }
                self.push(songs: false)
            }
            return
        }
        guard let d = list.first(where: { $0.id == id && $0.kind == "drive" }), let v = mounted[id], syncing[id] == nil else { return }
        let name = Self.shownName(v.name), store = app.store!
        let (items, lists) = app.ipod.plan(.init(albums: d.albums ?? [], playlists: d.playlists ?? []))
        let albums = Set(d.albums ?? [])
        var keep = Set(store.tracks.values.filter { albums.contains($0.albumID) }.map(\.id))
        for p in d.playlists ?? [] { keep.formUnion(store.playlists[p]?.trackIDs ?? []) }
        syncing[id] = Self.preparing
        notes[id] = nil
        push(songs: false)
        queue.async {
            let m = DriveSync.manifest(v.url)
            let have = Set(m?.files.map(\.id) ?? [])
            let need = items.filter { !have.contains($0.id) }.reduce(Int64(0)) { $0 + $1.srcSize + 65_536 }
            let freed = (m?.files ?? []).filter { $0.owned && !keep.contains($0.id) }.reduce(Int64(0)) { $0 + $1.srcSize }
            let free = Int64((try? FileManager.default.attributesOfFileSystem(forPath: v.url.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0)
            DispatchQueue.main.async {
                // Songs it would take off that this library doesn't have: the drive's may be the only copy.
                let strange = (m?.files ?? []).filter { $0.owned && !keep.contains($0.id) && store.tracks[$0.id] == nil }.count
                if need > free + freed - 20_000_000 {
                    self.syncing[id] = nil
                    self.push(songs: false)
                    let gb = { (n: Int64) in String(format: "%.2f GB", Double(max(0, n)) / 1e9) }
                    self.app.alert("Too much for \(name)", "The new songs need \(gb(need)), it has room for \(gb(free + freed)). Remove an album or playlist.")
                    return
                }
                if strange > 0 {
                    let a = NSAlert()
                    a.messageText = strange == 1 ? "Remove a song that isn't in your library?" : "Remove \(strange) songs that aren't in your library?"
                    a.informativeText = "They were synced to \(name) before, and aren't chosen now. The copies on it may be the only ones."
                    a.addButton(withTitle: "Cancel")
                    a.addButton(withTitle: "Remove and Sync")
                    guard a.runModal() == .alertSecondButtonReturn else { self.syncing[id] = nil; self.push(songs: false); return }
                }
                self.queue.async {
                    var shown = Date.distantPast
                    let result = Result { try DriveSync.run(root: v.url, items: items, lists: lists, keep: keep, stop: { self.quitting }) { s in
                        guard Date().timeIntervalSince(shown) > 0.5 else { return }
                        shown = Date()
                        DispatchQueue.main.async { if self.syncing[id] != nil { self.syncing[id] = s; self.push(songs: false) } }
                    } }
                    DispatchQueue.main.async {
                        self.syncing[id] = nil
                        switch result {
                        case .success(let s): self.app.local.toast(s)
                        case .failure where self.quitting: break
                        case .failure(let e):
                            self.notes[id] = "Sync stopped. Sync again to finish."
                            self.app.alert("The sync to \(name) stopped", "\(e.localizedDescription)\n\nSync again to finish.")
                        }
                        self.mounted = Self.volumes()
                        self.push(songs: false)
                        self.read(id)
                    }
                }
            }
        }
    }

    /// The music on a drive. A phone's or player's own sounds, and videos, aren't music.
    private static let notMusic: Set<String> = ["android", "alarms", "notifications", "ringtones", "dcim"]
    private static func files(_ root: URL, ipod: Bool) -> [URL] {
        let top = ipod ? root.appendingPathComponent("iPod_Control/Music") : root     // (a hidden folder: start inside it)
        let e = FileManager.default.enumerator(at: top, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var out: [URL] = []
        while let u = e?.nextObject() as? URL {
            let name = u.lastPathComponent
            if name.hasPrefix("$") || name.hasSuffix(".musiclibrary")
                || (!ipod && e?.level == 1 && notMusic.contains(name.lowercased())) { e?.skipDescendants(); continue }
            let ext = u.pathExtension.lowercased()
            if ext != "mp4", Importer.audioExts.contains(ext),
               (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { out.append(u) }
        }
        return out
    }

    // MARK: Page

    /// songs false: just the state (while reading), to keep it light.
    func info(songs: Bool = true) -> [String: Any] {
        ["list": list.filter { $0.kind != "shuffle" }.map { d -> [String: Any] in
            if d.kind == "iphone" {
                let udid = String(d.id.dropFirst(IPhoneSync.prefix.count)), p = app.iphone.phone(d.id)
                var o: [String: Any] = ["id": d.id, "name": p?.name ?? d.name, "kind": "iphone", "connected": p?.connected == true,
                                        "model": p?.model ?? "iPhone", "sync": true, "albums": d.albums ?? [], "playlists": d.playlists ?? [],
                                        "on": app.iphone.onPhone(udid), "songs": [Any]()]
                if let p { o["capacity"] = p.capacity; o["free"] = p.capacity }      // (an iPhone doesn't say how full it is)
                if let s = app.iphone.syncing[udid] { o["busy"] = true; o["status"] = s }
                if let n = notes[d.id] { o["note"] = n }
                return o
            }
            let v = mounted[d.id]
            var o: [String: Any] = ["id": d.id, "name": Self.shownName(v?.name ?? d.name), "kind": d.kind, "connected": v != nil]
            if let v { o["capacity"] = v.capacity; o["free"] = v.free }
            if let n = reading[d.id] { o["reading"] = n }
            let synced = manifests[d.id]
            if d.kind == "drive" {
                o["sync"] = true
                o["albums"] = d.albums ?? []
                o["playlists"] = d.playlists ?? []
                o["on"] = synced?.files.map(\.id) ?? []
                if let s = syncing[d.id] { o["busy"] = true; o["status"] = s }
                if let n = notes[d.id] { o["note"] = n }
            }
            let ours = Set(synced?.files.map { $0.rel.precomposedStringWithCanonicalMapping } ?? [])
            if songs {
                o["songs"] = (entries[d.id] ?? []).map { e -> [String: Any] in
                    let t = e.track
                    var s: [String: Any] = ["id": Self.songID(d.id, e.rel), "ti": t.title, "ar": t.artist, "al": t.album, "aid": t.albumID,
                                            "du": t.duration, "sz": t.fileSize, "ok": v != nil, "p": 0,
                                            "add": t.addedAt.timeIntervalSince1970, "ft": (e.rel as NSString).pathExtension.uppercased()]
                    if ours.contains(e.rel.precomposedStringWithCanonicalMapping) { s["ours"] = true }
                    if let x = t.albumArtist { s["aa"] = x }
                    if let x = t.trackNumber { s["n"] = x }
                    if let x = t.discNumber { s["dn"] = x }
                    if let x = t.year { s["y"] = x }
                    if let x = t.genre { s["g"] = x }
                    return s
                }
            }
            return o
        }]
    }
    private func push(songs: Bool = true) { app.local?.devices(info(songs: songs)) }

    /// The icon a drive had when it was last connected.
    private static func iconURL(_ id: String) -> URL { cacheURL(id).deletingPathExtension().appendingPathExtension("png") }

    /// A device's picture: the iPod's, or the icon Finder shows for the drive (kept, so it
    /// looks the same when the drive isn't connected).
    func imagePNG(_ id: String) -> Data? {
        if id.hasPrefix(IPhoneSync.prefix) { return app.iphone.imagePNG(id) }
        let ipod = "/System/Library/PrivateFrameworks/AMPDevices.framework/Versions/A/Resources/iPodGeneric.icns"
        let removable = "/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/Removable.icns"
        let img: NSImage
        var keep = false
        if list.first(where: { $0.id == id })?.kind == "ipod", let i = NSImage(contentsOfFile: ipod) { img = i }
        else if let v = mounted[id], (try? URL(fileURLWithPath: v.url.path).resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true {   // (being ejected: a plain folder)
            img = NSWorkspace.shared.icon(forFile: v.url.path)
            keep = has(id)
        }
        else if let png = try? Data(contentsOf: Self.iconURL(id)) { return png }
        else if let i = NSImage(contentsOfFile: removable) { img = i }       // not seen connected yet
        else { img = NSWorkspace.shared.icon(for: .volume) }
        var rect = NSRect(x: 0, y: 0, width: 256, height: 256)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        if keep { try? png?.write(to: Self.iconURL(id)) }
        return png
    }
}
