import Foundation

/// Puts library songs on an added drive (Devices.swift), like the iPod's sync:
///
///   Music/<Artist>/<Album>/<file>          the songs, as they are in the library
///   Music/Playlists/<name>.m3u8            the chosen playlists
///   .UnforgettableSound.json               what this app put there
///
/// The drive is the user's own, with other things on it: a file that was already there is
/// never overwritten, and only files this app copied (and nobody changed since) are removed.
enum DriveSync {
    struct File: Codable { var id: String; var rel: String; var srcSize: Int64; var srcMtime: Double
                           var owned: Bool }        // false: the same file was already there, not ours to remove
    struct Manifest: Codable { var syncedAt: Date; var files: [File]; var lists: [String] }

    static let manifestName = ".UnforgettableSound.json"

    /// Read from the drive, so not trusted: only plain places inside its Music folder count.
    static func manifest(_ root: URL) -> Manifest? {
        guard let d = try? Data(contentsOf: root.appendingPathComponent(manifestName)),
              var m = try? LibraryStore.decoder.decode(Manifest.self, from: d) else { return nil }
        m.files.removeAll { !inside($0.rel, root) }
        m.lists.removeAll { !inside($0, root) || !$0.hasSuffix(".m3u8") }
        return m
    }
    private static func inside(_ rel: String, _ root: URL) -> Bool {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "Music", !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) else { return false }
        let base = root.resolvingSymlinksInPath().path
        let dir = root.appendingPathComponent(rel).deletingLastPathComponent().resolvingSymlinksInPath().path
        return dir.hasPrefix(base + "/")
    }

    /// A name every kind of drive takes.
    private static func safe(_ s: String) -> String {
        var t = String(s.map { "/\\:*?\"<>|".contains($0) || $0.unicodeScalars.contains { $0.value < 32 } ? "_" : $0 })
            .trimmingCharacters(in: .whitespaces)
        while t.hasSuffix(".") || t.hasSuffix(" ") { t.removeLast() }
        while t.hasPrefix(".") { t.removeFirst() }
        return t.isEmpty ? "Unknown" : String(t.prefix(100))
    }
    private static func fileName(_ u: URL) -> String { safe(u.deletingPathExtension().lastPathComponent) + "." + u.pathExtension }
    private static func stat(_ u: URL) -> (size: Int64, mtime: Double)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: u.path), let n = a[.size] as? NSNumber else { return nil }
        return (n.int64Value, ((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0).rounded())
    }

    /// keep: every chosen song, also ones whose file isn't on this Mac (their copies stay).
    static func run(root: URL, items: [IPodSync.Item], lists: [IPodSync.List], keep: Set<String>,
                    stop: () -> Bool = { false }, progress: (String) -> Void) throws -> String {
        let fm = FileManager.default
        let old = manifest(root) ?? Manifest(syncedAt: .distantPast, files: [], lists: [])
        var now: [String: File] = Dictionary(old.files.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func at(_ rel: String) -> URL { root.appendingPathComponent(rel) }
        var listFiles = old.lists
        func save() throws {
            let m = Manifest(syncedAt: Date(), files: now.values.sorted { $0.rel < $1.rel }, lists: listFiles)
            try LibraryStore.encoder.encode(m).write(to: at(manifestName), options: .atomic)
        }
        /// Takes away a copy of ours (not one that was changed on the drive), and folders left empty.
        func remove(_ f: File) throws -> Bool {
            guard f.owned, let s = stat(at(f.rel)), s.size == f.srcSize else { return false }
            try fm.removeItem(at: at(f.rel))
            var dir = at(f.rel).deletingLastPathComponent()
            while dir.path.hasPrefix(at("Music").path + "/"), (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty == true {
                rmdir(dir.path)
                dir.deleteLastPathComponent()
            }
            return true
        }

        // 1. Songs no longer chosen go, to make room.
        var removed = 0, copied = 0
        for f in old.files where !keep.contains(f.id) {
            if try remove(f) { removed += 1 }
            now[f.id] = nil
        }
        try save()

        // 2. New or changed songs.
        var todo: [(IPodSync.Item, size: Int64, mtime: Double)] = []
        for it in items {
            guard let s = stat(it.src) else { continue }
            if let f = now[it.id], f.srcSize == s.size, !f.owned || f.srcMtime == s.mtime, stat(at(f.rel))?.size == s.size { continue }
            todo.append((it, s.size, s.mtime))
        }
        var resumed = Set<String>()                  // folders where a copy was cut off: what's there from this list is ours
        for (n, (it, size, mtime)) in todo.enumerated() {
            if stop() { throw IPodSync.SyncError.failed("The app is quitting.") }
            progress("Copying song \(n + 1) of \(todo.count)")
            if let f = now[it.id] { _ = try remove(f); now[it.id] = nil }
            let dir = "Music/\(safe(it.albumArtist))/\(safe(it.album))"
            let name = fileName(it.src)
            let taken = Set(now.values.map { $0.rel.lowercased() })
            if fm.fileExists(atPath: at(dir).appendingPathComponent(".unforgettable-copying").path) { resumed.insert(dir) }
            var rel = "\(dir)/\(name)", k = 2, there = false
            while fm.fileExists(atPath: at(rel).path) || taken.contains(rel.lowercased()) {
                if !taken.contains(rel.lowercased()), fm.contentsEqual(atPath: it.src.path, andPath: at(rel).path) { there = true; break }
                let u = URL(fileURLWithPath: name)
                rel = "\(dir)/\(u.deletingPathExtension().lastPathComponent) \(k).\(u.pathExtension)"
                k += 1
            }
            if !there {
                guard inside(rel, root) else { throw IPodSync.SyncError.failed("“\(it.title)” would end up outside the drive.") }
                try fm.createDirectory(at: at(dir), withIntermediateDirectories: true)
                let part = at(dir).appendingPathComponent(".unforgettable-copying")
                try? fm.removeItem(at: part)
                // data only: no Finder metadata files on the drive
                guard copyfile(it.src.path, part.path, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
                    let why = String(cString: strerror(errno))
                    try? fm.removeItem(at: part)
                    throw IPodSync.SyncError.failed("Couldn't copy “\(it.title)” (\(why)).")
                }
                try fm.moveItem(at: part, to: at(rel))
                // macOS's hidden "._" twins of it: car stereos list them as broken songs
                for n in [part.lastPathComponent, at(rel).lastPathComponent] { try? fm.removeItem(at: at(dir).appendingPathComponent("._" + n)) }
                copied += 1
            }
            now[it.id] = File(id: it.id, rel: rel, srcSize: size, srcMtime: mtime, owned: !there || resumed.contains(dir))
            try save()
        }

        for d in resumed { try? fm.removeItem(at: at(d).appendingPathComponent(".unforgettable-copying")) }

        // 3. Playlists.
        for l in listFiles { try? fm.removeItem(at: at(l)) }
        listFiles = []
        for l in lists where l.key.hasPrefix("pl:") {
            let rels = l.items.compactMap { now[items[$0].id]?.rel }
            guard !rels.isEmpty else { continue }
            try fm.createDirectory(at: at("Music/Playlists"), withIntermediateDirectories: true)
            var rel = "Music/Playlists/\(safe(l.name)).m3u8", k = 2
            while fm.fileExists(atPath: at(rel).path) { rel = "Music/Playlists/\(safe(l.name)) \(k).m3u8"; k += 1 }
            let text = "#EXTM3U\n" + rels.map { "../" + $0.dropFirst("Music/".count) }.joined(separator: "\n") + "\n"
            try Data(text.utf8).write(to: at(rel))
            listFiles.append(rel)
        }
        try save()
        let part = [copied > 0 ? "\(copied) added" : nil, removed > 0 ? "\(removed) removed" : nil].compactMap { $0 }
        return "Synced: \(now.count) \(now.count == 1 ? "song" : "songs")" + (part.isEmpty ? "." : ", \(part.joined(separator: ", ")).")
    }
}
