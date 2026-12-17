import AppKit
import UniformTypeIdentifiers

/// The iPhone app (iPhone/, bundle local.unforgettablesound.iphone[.<team>]) as a device on the
/// Devices page: added like a drive (Add Device lists iPhones connected with a cable),
/// with albums and playlists chosen for it, synced with its Sync button. Uses Xcode's
/// devicectl, which can copy into the data folder of an app you installed from Xcode.
///
/// Each sync:
///   1. takes the iPhone's listens ("iPhone plays.jsonl", past the lines taken last time)
///      into this Mac's plays file, so they count everywhere and get scrobbled;
///   2. copies the library files (tracks, playlists, plays, play counts, covers) and the
///      chosen songs to the app's Documents folder (devicectl skips files that haven't
///      changed, so only new songs go over the cable; songs no longer chosen are removed);
///   3. writes iphone-sync.json last: which songs the iPhone has, and how many of its
///      listens are now in the library.
///
/// The files are put together first in ~/Library/Caches/UnforgettableSound-iPhone, the
/// songs as APFS clones (no extra disk space).
final class IPhoneSync {
    /// The iPhone app's bundle id starts with this; install.sh adds the builder's team
    /// (".abcde12345") when the plain one is taken. Each phone's is looked up (appID).
    static let bundleID = "local.unforgettablesound.iphone"
    private var appIDs: [String: String] = [:]

    /// The bundle id the app has on this phone (its data folder goes by it).
    private func appID(_ phone: Phone) -> String {
        if let id = appIDs[phone.udid] { return id }
        let out = try? devicectl(["device", "info", "apps", "--device", phone.udid])
        let o = out.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let apps = (o?["result"] as? [String: Any])?["apps"] as? [[String: Any]] ?? []
        let ids = apps.compactMap { $0["bundleIdentifier"] as? String }.filter { $0.hasPrefix(Self.bundleID) }
        guard let id = ids.contains(Self.bundleID) ? Self.bundleID : ids.first else { return Self.bundleID }
        appIDs[phone.udid] = id
        return id
    }
    static let prefix = "iphone:"                  // device ids on the Devices page: "iphone:<UDID>"
    unowned let app: AppDelegate
    private let stage = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("UnforgettableSound-iPhone", isDirectory: true)
    private let queue = DispatchQueue(label: "iphone", qos: .userInitiated)

    struct Phone: Equatable { var udid: String; var name: String; var model: String; var productType: String; var capacity: Int64; var connected: Bool }
    /// iPhones this Mac knows (paired), as last looked: main thread.
    private(set) var phones: [Phone] = []
    private(set) var syncing: [String: String] = [:]       // udid -> how far
    private var looking = false

    init(app: AppDelegate) {
        self.app = app
        try? FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        // Plugged in or out: looked at every 10 seconds, while an iPhone is on the Devices page.
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self, self.app.devices?.list.contains(where: { $0.kind == "iphone" }) == true else { return }
            self.refresh()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.refresh() }
    }

    func phone(_ deviceID: String) -> Phone? { phones.first { Self.prefix + $0.udid == deviceID } }

    /// Looks again which iPhones are connected; tells the page when that changed.
    func refresh() {
        guard !looking else { return }
        looking = true
        queue.async { [self] in
            let found = (try? findPhones()) ?? []
            DispatchQueue.main.async { [self] in
                looking = false
                guard found != phones else { return }
                phones = found
                app.devices?.iphonesChanged()
            }
        }
    }

    private struct SyncInfo: Codable { var mac: String; var at: Date; var imported: Int; var songs: [String] }
    enum Failure: Error { case msg(String) }

    /// What's on it (as the last sync left it): song ids.
    func onPhone(_ udid: String) -> [String] {
        (try? Data(contentsOf: stage.appendingPathComponent(udid + ".songs.json"))).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    /// Syncs these songs to it. progress: how far (main thread); done: the result to show.
    func sync(_ udid: String, songs chosen: [Track], progress: @escaping () -> Void, done: @escaping (Result<String, Error>) -> Void) {
        guard syncing[udid] == nil, let p = phones.first(where: { $0.udid == udid }) else { return }
        syncing[udid] = "Getting ready…"
        progress()
        let lib = app.store.lib, deviceID = app.store.deviceID
        queue.async { [self] in
            let result = Result { try run(p, chosen, lib: lib, deviceID: deviceID) { s in
                DispatchQueue.main.async { self.syncing[udid] = s; progress() }
            } }
            DispatchQueue.main.async { [self] in
                syncing[udid] = nil
                done(result)
            }
        }
    }

    private func onMain<T>(_ f: () -> T) -> T { Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }

    private func run(_ phone: Phone, _ chosen: [Track], lib: URL, deviceID: String, say: (String) -> Void) throws -> String {
        let fm = FileManager.default
        let tmp = stage.appendingPathComponent("from-iphone", isDirectory: true)
        try? fm.removeItem(at: tmp)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        // 1. Listens made on the iPhone.
        say("Reading listens on \(phone.name)…")
        let before = (try? pull(phone, "Documents/Library/iphone-sync.json", to: tmp.appendingPathComponent("sync.json")))
            .flatMap { try? LibraryStore.decoder.decode(SyncInfo.self, from: Data(contentsOf: $0)) }
        let playsURL = try? pull(phone, "Documents/iPhone plays.jsonl", to: tmp.appendingPathComponent("plays.jsonl"))
        let lines = playsURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
            .split(separator: "\n").compactMap { try? LibraryStore.decoder.decode(PlayEvent.self, from: Data($0.utf8)) } ?? []
        var taken = before?.imported ?? 0
        if lines.count < taken { taken = 0 }           // the app was deleted and installed again: a new file
        // Listens it sends to iCloud itself (Cloud.swift on the iPhone): those are counted from
        // there (Library/plays/iPhone-….jsonl), so not taken here. Only ones from before that.
        let viaCloud = (try? pull(phone, "Documents/icloud.json", to: tmp.appendingPathComponent("icloud.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] }
        let cloudOn = viaCloud?["on"] as? Bool == true, pushed = viaCloud?["pushed"] as? Int ?? 0
        if lines.count >= pushed { taken = max(taken, pushed) }
        let fresh = cloudOn ? [] : Array(lines.dropFirst(taken))
        let imported = cloudOn ? taken : lines.count
        let added = onMain { () -> Int in
            var n = 0
            for e in fresh where app.store.tracks[e.t] != nil { app.store.recordPlay(e.t, at: e.at, source: "iphone"); n += 1 }
            if n > 0 { app.scrobbler.flush(); app.local.libraryChanged() }
            return n
        }

        // 2. The library, put together for the iPhone.
        let docs = stage.appendingPathComponent(phone.udid).appendingPathComponent("Documents", isDirectory: true)
        let libOut = docs.appendingPathComponent("Library", isDirectory: true)
        let music = docs.appendingPathComponent("Music", isDirectory: true)
        try? fm.removeItem(at: libOut)
        try fm.createDirectory(at: libOut, withIntermediateDirectories: true)
        try fm.createDirectory(at: music, withIntermediateDirectories: true)
        for name in ["tracks.json", "play-counts.json", "playlists", "plays", "Artwork"] {
            let src = lib.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) { try fm.copyItem(at: src, to: libOut.appendingPathComponent(name)) }
        }
        var songs: [String] = [], missing = 0, newSongs = 0
        let had = Set(before?.songs ?? [])
        var keep = Set<String>()
        for t in chosen {
            let src = t.url
            guard fm.fileExists(atPath: src.path) else { missing += 1; continue }
            let name = t.id + "." + src.pathExtension.lowercased()
            let dst = music.appendingPathComponent(name)
            keep.insert(name)
            if !fm.fileExists(atPath: dst.path) {
                do { try fm.copyItem(at: src, to: dst) } catch { missing += 1; keep.remove(name); continue }   // a clone on APFS
            }
            songs.append(t.id)
            if !had.contains(t.id) { newSongs += 1 }
        }
        for f in (try? fm.contentsOfDirectory(atPath: music.path)) ?? [] where !keep.contains(f) {
            try? fm.removeItem(at: music.appendingPathComponent(f))
        }
        let gone = had.subtracting(songs).count

        // 3. Over the cable: songs and library first, then the note saying what's there.
        say(newSongs > 0 ? "Copying \(newSongs) song\(newSongs == 1 ? "" : "s")…" : "Syncing…")
        try push(phone, music, to: "Documents/Music", removeOthers: !songs.isEmpty)
        try push(phone, libOut, to: "Documents/Library")
        // The Last.fm login: the iPhone scrobbles its own listens with it (out of sight of Files).
        let creds = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(dataName).appendingPathComponent("lastfm.json")
        if let o = (try? Data(contentsOf: creds)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }), o["session"] != nil {
            try? push(phone, creds, to: "Library/Application Support/lastfm.json")
        }
        // The remote control's key (RemoteServer.swift): only an iPhone synced here may use it.
        if FileManager.default.fileExists(atPath: RemoteServer.keyURL.path) {
            try? push(phone, RemoteServer.keyURL, to: "Library/Application Support/remote.json")
        }
        let info = SyncInfo(mac: deviceID, at: Date(), imported: imported, songs: songs)
        let infoURL = tmp.appendingPathComponent("iphone-sync.json")
        try LibraryStore.encoder.encode(info).write(to: infoURL)
        try push(phone, infoURL, to: "Documents/Library/iphone-sync.json")
        try? JSONEncoder().encode(songs).write(to: stage.appendingPathComponent(phone.udid + ".songs.json"))

        var msg = "\(phone.name) synced: \(songs.count) song\(songs.count == 1 ? "" : "s")"
        if newSongs > 0 { msg += ", \(newSongs) new" }
        if gone > 0 { msg += ", \(gone) removed" }
        if added > 0 { msg += ", \(added) listen\(added == 1 ? "" : "s") from the iPhone" }
        if missing > 0 { msg += " (\(missing) not on this Mac)" }
        return msg
    }

    // MARK: Its picture

    /// The picture macOS has for this model (Finder's), else a generic iPhone.
    func imagePNG(_ deviceID: String) -> Data? {
        let type = phone(deviceID)?.productType ?? UserDefaults.standard.string(forKey: "iphoneModel." + deviceID) ?? ""
        if !type.isEmpty { UserDefaults.standard.set(type, forKey: "iphoneModel." + deviceID) }
        var img: NSImage?
        if !type.isEmpty, let t = UTType(tag: type, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil) {
            img = NSWorkspace.shared.icon(for: t)
        }
        if img == nil || img?.representations.isEmpty == true {
            img = NSImage(contentsOfFile: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/com.apple.iphone.icns")
        }
        guard let img else { return nil }
        var rect = NSRect(x: 0, y: 0, width: 256, height: 256)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    // MARK: devicectl

    @discardableResult
    private func devicectl(_ args: [String]) throws -> Data {
        let json = stage.appendingPathComponent("devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: json) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["devicectl"] + args + ["--quiet", "--json-output", json.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { throw Failure.msg("Syncing an iPhone needs Xcode on this Mac.") }
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = (try? Data(contentsOf: json)) ?? Data()
        if p.terminationStatus != 0 {
            let o = (try? JSONSerialization.jsonObject(with: out)) as? [String: Any]
            let e = (o?["error"] as? [String: Any])?["userInfo"] as? [String: Any]
            let desc = ((e?["NSLocalizedDescription"] as? [String: Any])?["string"] as? String)
                ?? String(data: errData, encoding: .utf8)?.split(separator: "\n").first.map(String.init) ?? "devicectl failed"
            throw Failure.msg(desc)
        }
        return out
    }

    private func findPhones() throws -> [Phone] {
        let out = try devicectl(["list", "devices"])
        let o = (try? JSONSerialization.jsonObject(with: out)) as? [String: Any]
        let devices = (o?["result"] as? [String: Any])?["devices"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        return devices.compactMap { d -> Phone? in
            let hw = d["hardwareProperties"] as? [String: Any] ?? [:]
            let conn = d["connectionProperties"] as? [String: Any] ?? [:]
            guard hw["platform"] as? String == "iOS", hw["reality"] as? String == "physical",
                  let udid = hw["udid"] as? String, seen.insert(udid).inserted else { return nil }
            let name = (d["deviceProperties"] as? [String: Any])?["name"] as? String ?? "iPhone"
            return Phone(udid: udid, name: name, model: hw["marketingName"] as? String ?? "iPhone",
                         productType: hw["productType"] as? String ?? "", capacity: (hw["internalStorageCapacity"] as? NSNumber)?.int64Value ?? 0,
                         connected: conn["tunnelState"] as? String == "connected"
                            // plugged in: devicectl opens the link when it's used (newer macOS doesn't keep one open)
                            || conn["transportType"] as? String == "wired")
        }
        .sorted { $0.connected && !$1.connected }
    }

    private func pull(_ phone: Phone, _ path: String, to dst: URL) throws -> URL {
        try devicectl(["device", "copy", "from", "--device", phone.udid, "--domain-type", "appDataContainer",
                       "--domain-identifier", appID(phone), "--source", path, "--destination", dst.path])
        guard FileManager.default.fileExists(atPath: dst.path) else { throw Failure.msg("nothing copied") }
        return dst
    }

    /// removeOthers: files there that aren't in src go (songs no longer chosen).
    private func push(_ phone: Phone, _ src: URL, to path: String, removeOthers: Bool = false) throws {
        do {
            try devicectl(["device", "copy", "to", "--device", phone.udid, "--domain-type", "appDataContainer",
                           "--domain-identifier", appID(phone), "--source", src.path, "--destination", path]
                          + (removeOthers ? ["--remove-existing-content", "true"] : []))
        } catch Failure.msg(let m) {
            if m.localizedCaseInsensitiveContains("not installed") || m.localizedCaseInsensitiveContains("container") {
                throw Failure.msg("The Unforgettable Sound isn't installed on \(phone.name) yet.")
            }
            throw Failure.msg("Couldn\u{2019}t copy to \(phone.name): \(m)")
        }
    }
}

extension IPhoneSync.Failure: LocalizedError {
    var errorDescription: String? { if case .msg(let m) = self { return m }; return nil }
}
