import Foundation

/// iCloud Drive/The Unforgettable Sound/Music/: songs you copy there play on
/// every Mac. Copy an artist or album folder from ~/Music keeping the same
/// layout (~/Music/Artist/Album/song.mp3 → Music/Artist/Album/song.mp3).
///
/// A song whose own file is missing on this Mac is looked up here: first by
/// its path under ~/Music, then by its folder and file name, then by file name.
/// Files iCloud hasn't downloaded yet count as there; they download when played.
enum ICloudMusic {
    private static let lock = NSLock()
    private static var _root: URL?
    private static var byKey: [String: URL] = [:]
    private static var stamp = ""

    static var root: URL? { lock.lock(); defer { lock.unlock() }; return _root }

    static func setRoot(_ u: URL) {
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        lock.lock(); _root = u; lock.unlock()
        rescan()
    }

    /// Re-reads the folder. True when what's in it changed.
    @discardableResult
    static func rescan() -> Bool {
        guard let root else { return false }
        var map: [String: URL] = [:]
        var names: [String] = []
        let base = root.standardizedFileURL.path
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [])
        while let u = e?.nextObject() as? URL {
            var name = u.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {          // not downloaded yet (older iCloud)
                name = String(name.dropFirst().dropLast(".icloud".count))
            } else if name.hasPrefix(".") { continue }
            guard Importer.audioExts.contains((name as NSString).pathExtension.lowercased()) else { continue }
            let real = u.deletingLastPathComponent().appendingPathComponent(name)
            let rel = String(real.standardizedFileURL.path.dropFirst(base.count + 1))
            names.append(rel)
            let parts = rel.lowercased().split(separator: "/").map(String.init)
            map["rel:" + parts.joined(separator: "/")] = real
            if parts.count >= 2 { map["dir:" + parts.suffix(2).joined(separator: "/"), default: real] = real }
            map["name:" + parts.last!, default: real] = real
        }
        let s = names.sorted().joined(separator: "\n")
        lock.lock(); defer { lock.unlock() }
        byKey = map
        let changed = s != stamp
        stamp = s
        return changed
    }

    /// The iCloud copy of a song stored at `path` ("~/Music/…" or absolute).
    static func find(_ path: String) -> URL? {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        guard let name = parts.last else { return nil }
        lock.lock(); defer { lock.unlock() }
        if byKey.isEmpty { return nil }
        if path.hasPrefix("~/Music/"), let u = byKey["rel:" + parts.dropFirst(2).joined(separator: "/")] { return u }
        if parts.count >= 2, let u = byKey["dir:" + parts.suffix(2).joined(separator: "/")] { return u }
        return byKey["name:" + name]
    }

    /// True when the file has to come down from iCloud before it can be read.
    static func needsDownload(_ u: URL) -> Bool {
        guard let root, u.path.hasPrefix(root.path + "/") else { return false }
        if !FileManager.default.fileExists(atPath: u.path) { return true }
        let st = (try? u.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
        return st != nil && st != .current
    }

    static func download(_ u: URL) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: u)
    }

    /// Where a song goes in the Music folder: its place under ~/Music, or Artist/Album/file.
    static func destination(for t: Track) -> URL? {
        guard let root else { return nil }
        if t.path.hasPrefix("~/Music/") { return root.appendingPathComponent(String(t.path.dropFirst("~/Music/".count))) }
        let safe = { (s: String) in s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }
        return root.appendingPathComponent(safe(t.albumArtist ?? t.artist))
            .appendingPathComponent(safe(t.album)).appendingPathComponent(t.originalURL.lastPathComponent)
    }
}
