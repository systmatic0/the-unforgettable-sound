import Foundation
import Observation
import UIKit

/// The Macs' library folder in iCloud Drive ("The Unforgettable Sound"), picked once in the
/// Files picker: a free Apple ID can't give an app iCloud itself, but a folder picked there
/// stays reachable through a bookmark.
///
/// This iPhone's listens go to Library/plays/<this iPhone>.jsonl there, as each Mac's do (the
/// Macs count every file in plays/), and the other Macs' and iPhones' listens and the play
/// counts' start (play-counts.json) are read from there: play counts are the same everywhere,
/// with or without the cable. That one file is all this iPhone ever writes there.
///
/// Documents/icloud.json tells the Mac's cable sync that listens go this way now (so it
/// doesn't take them a second time), and how far they've gone.
@Observable final class Cloud {
    private(set) var root: URL?
    private(set) var problem: String?
    private(set) var lastSent: Date?
    let deviceID: String

    var connected: Bool { root != nil }
    var lib: URL? { root?.appendingPathComponent("Library") }
    var myFile: URL? { lib?.appendingPathComponent("plays/\(deviceID).jsonl") }

    /// Lines of "iPhone plays.jsonl" already in this iPhone's file in iCloud (counted from the top).
    var pushed: Int {
        get { UserDefaults.standard.integer(forKey: "cloudPushed") }
        set { UserDefaults.standard.set(newValue, forKey: "cloudPushed") }
    }

    init() {
        if let id = UserDefaults.standard.string(forKey: "deviceID") {
            deviceID = id
        } else {
            let name = UIDevice.current.name.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression)
            deviceID = "iPhone-\(name)-\(UUID().uuidString.prefix(8))"
            UserDefaults.standard.set(deviceID, forKey: "deviceID")
        }
        resolve()
    }

    private func resolve() {
        guard let d = UserDefaults.standard.data(forKey: "cloudBookmark") else { return }
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: d, bookmarkDataIsStale: &stale), u.startAccessingSecurityScopedResource() else {
            problem = "The iCloud folder can\u{2019}t be reached. Connect it again."
            return
        }
        if stale, let fresh = try? u.bookmarkData() { UserDefaults.standard.set(fresh, forKey: "cloudBookmark") }
        root = u
    }

    /// The folder picked in Files: the library's own folder (with Library/ in it), or Library itself.
    func pick(_ u: URL) -> Bool {
        guard u.startAccessingSecurityScopedResource() else { problem = "The app wasn\u{2019}t allowed into that folder."; return false }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: u.appendingPathComponent("Library/plays").path, isDirectory: &isDir), isDir.boolValue else {
            u.stopAccessingSecurityScopedResource()
            problem = "That isn\u{2019}t the library\u{2019}s folder. Pick \u{201C}The Unforgettable Sound\u{201D} in iCloud Drive (the one with Library and Music in it)."
            return false
        }
        guard let d = try? u.bookmarkData() else { problem = "Couldn\u{2019}t remember that folder."; return false }
        root?.stopAccessingSecurityScopedResource()
        UserDefaults.standard.set(d, forKey: "cloudBookmark")
        root = u
        problem = nil
        return true
    }

    func disconnect() {
        root?.stopAccessingSecurityScopedResource()
        root = nil
        UserDefaults.standard.removeObject(forKey: "cloudBookmark")
    }

    // MARK: Reading and writing there (coordinated: iCloud downloads and uploads safely)

    /// A file of the library there (downloaded first if it's only in iCloud).
    func read(_ u: URL) -> Data? {
        var out: Data?, err: NSError?
        try? FileManager.default.startDownloadingUbiquitousItem(at: u)
        NSFileCoordinator().coordinate(readingItemAt: u, options: [], error: &err) { out = try? Data(contentsOf: $0) }
        return out
    }

    /// Every other device's listens there: file name -> contents.
    func otherPlays() -> [String: Data]? {
        guard let dir = lib?.appendingPathComponent("plays") else { return nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        var out: [String: Data] = [:]
        for n in names {
            // A file not downloaded yet shows as ".<name>.icloud".
            let name = n.hasPrefix(".") && n.hasSuffix(".icloud") ? String(n.dropFirst().dropLast(7)) : n
            guard name.hasSuffix(".jsonl"), name != deviceID + ".jsonl", out[name] == nil else { continue }
            if let d = read(dir.appendingPathComponent(name)) { out[name] = d }
        }
        return out
    }

    /// Adds these lines (this iPhone's listens) to its file there.
    func append(_ lines: Data) -> Bool {
        guard let u = myFile else { return false }
        var ok = false, err: NSError?
        NSFileCoordinator().coordinate(writingItemAt: u, options: .forMerging, error: &err) { u in
            if let h = try? FileHandle(forWritingTo: u) {
                h.seekToEndOfFile(); h.write(lines); try? h.close(); ok = true
            } else {
                ok = (try? lines.write(to: u)) != nil
            }
        }
        if ok { DispatchQueue.main.async { self.lastSent = Date() } }
        return ok
    }

    /// For the Mac's cable sync (IPhoneSync.swift): listens go through iCloud from line `pushed` on.
    func tellMac() {
        let o: [String: Any] = ["on": connected, "pushed": pushed, "device": deviceID]
        if let d = try? JSONSerialization.data(withJSONObject: o) { try? d.write(to: Library.docs.appendingPathComponent("icloud.json")) }
    }
}
