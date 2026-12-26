import AppKit
import WebKit

/// Web view that also accepts music files/folders dropped from Finder.
final class DropWebView: WKWebView {
    var onDropFiles: (([URL]) -> Void)?

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        fileURLs(info).isEmpty ? super.draggingEntered(info) : .copy
    }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        fileURLs(info).isEmpty ? super.draggingUpdated(info) : .copy
    }
    override func prepareForDragOperation(_ info: NSDraggingInfo) -> Bool {
        fileURLs(info).isEmpty ? super.prepareForDragOperation(info) : true
    }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let urls = fileURLs(info)
        if urls.isEmpty { return super.performDragOperation(info) }
        onDropFiles?(urls)
        return true
    }
}

/// The local library UI: web/index.html served from uts://app/, album covers
/// from uts://art/<albumID>. The page talks to Swift through
/// window.webkit.messageHandlers.uts.postMessage({cmd, ...}) (returns a Promise).
final class LocalController: NSObject, WKScriptMessageHandlerWithReply, WKURLSchemeHandler, WKNavigationDelegate {
    unowned let app: AppDelegate
    var webView: DropWebView!
    private var stoppedTasks = Set<ObjectIdentifier>()
    private var loaded = false

    /// web/ in the source folder while developing (Cmd+R picks up edits),
    /// else the copy inside the app.
    let webRoot: URL = LocalController.webRootURL
    static let webRootURL: URL = {
        if let p = Bundle.main.object(forInfoDictionaryKey: "WebRoot") as? String,
           FileManager.default.fileExists(atPath: p + "/index.html") { return URL(fileURLWithPath: p) }
        return Bundle.main.resourceURL!.appendingPathComponent("web")
    }()

    init(app: AppDelegate) {
        self.app = app
        super.init()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(self, forURLScheme: "uts")
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "uts")
        config.userContentController.addUserScript(WKUserScript(
            source: "document.documentElement.toggleAttribute('data-mini', \(app.alwaysOnTop)); window.UTS_SPOTIFY_OFF = \(!app.spotifyOn);",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = DropWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.underPageBackgroundColor = .clear
        webView.setValue(false, forKey: "drawsBackground")
        webView.onDropFiles = { [weak app] urls in app?.importURLs(urls) }
        webView.load(URLRequest(url: URL(string: "uts://app/index.html")!))
    }

    func reload() { webView.reload() }

    /// macOS's own iCloud Drive icon, as the iPod's picture is the Mac's iPod icon.
    static let icloudPNG: Data? = {
        let f = "/System/Library/PrivateFrameworks/iCloudDriveCore.framework/Versions/A/Resources/iCloudDrive.icns"
        guard let img = NSImage(contentsOfFile: f) else { return nil }
        var rect = NSRect(x: 0, y: 0, width: 512, height: 512)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }()

    // MARK: Swift -> page

    private func call(_ js: String) {
        guard loaded else { return }
        webView.evaluateJavaScript("window.UTS && \(js)", completionHandler: nil)
    }
    func pushState() { call("UTS.state(\(json(app.player.stateDict())))") }
    func libraryChanged() { call("UTS.libraryChanged()") }
    func lastfmChanged() { call("UTS.lastfm(\(json(app.scrobbler.state)))") }
    func toast(_ s: String) { call("UTS.toast(\(json([s]))[0])") }
    private(set) var vizErrors = ""
    func vizFrame(_ s: String) {                                                      // base64: no quotes in it
        guard loaded else { vizErrors = "page not loaded"; return }
        webView.evaluateJavaScript("window.UTS && UTS.vizFrame && UTS.vizFrame('\(s)')") { [weak self] _, e in
            if let e { self?.vizErrors = "\(e)" }
        }
    }
    func toggleVisualizer() { call("UTS.visualizer && UTS.visualizer()") }
    func viz(_ bands: [Float]) { call("UTS.viz([\(bands.map { String(format: "%.3f", $0) }.joined(separator: ","))])") }
    func setMini(_ on: Bool) {
        webView.evaluateJavaScript("document.documentElement.toggleAttribute('data-mini', \(on))")
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: "document.documentElement.toggleAttribute('data-mini', \(on));",
                                       injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    func navigate(_ route: [String: Any]) { call("UTS.go(\(json(route)))") }
    /// Shared play bar: which player it shows, and Spotify's now-playing info.
    func setSource(_ src: String) { call("UTS.source(\(json(src)))") }
    func spotifyState(_ st: [String: Any]) { call("UTS.spotify(\(json(st)))") }
    func ipod(_ info: [String: Any]) { call("UTS.ipod(\(json(info)))") }
    func devices(_ info: [String: Any]) { call("UTS.devices(\(json(info)))") }
    func volumes() { call("UTS.volumes()") }       // a drive came or went (the Add Device window)
    /// Bar-only strip under the Spotify section.
    func setStrip(_ on: Bool) {
        strip = on
        webView.evaluateJavaScript("document.documentElement.toggleAttribute('data-strip', \(on))")
    }
    private var strip = false
    /// Song details page (F).
    func setDetail(_ on: Bool) { detail = on; call("UTS.detail(\(on))") }
    private var detail = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        webView.evaluateJavaScript("document.documentElement.toggleAttribute('data-strip', \(strip))")
        if detail { call("UTS.detail(true)") }
        app.localPageLoaded()
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loaded = false }

    // MARK: Page -> Swift

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let b = message.body as? [String: Any], let cmd = b["cmd"] as? String else {
            replyHandler(nil, "bad message"); return
        }
        let store = app.store!, player = app.player!
        let ids = b["ids"] as? [String] ?? []
        // Spotify songs going into a playlist (or Liked Songs): keep what they are.
        if let meta = b["sp"] as? [String: Any] { store.addSpotifyTracks(meta) }
        switch cmd {
        case "library": replyHandler(libraryJSON(), nil); return
        case "state": replyHandler(json(player.stateDict()), nil); return
        case "ipod": replyHandler(json(app.ipod.info()), nil); return
        case "devices": replyHandler(json(app.devices.info()), nil); return
        case "deviceVolumes": replyHandler(json(app.devices.volumesJSON()), nil); return
        case "deviceAdd": app.devices.add(b["id"] as? String ?? "") { replyHandler($0, nil) }; return
        case "deviceRemove": app.devices.remove(b["id"] as? String ?? "")
        case "deviceToggle": app.devices.toggle(b["id"] as? String ?? "", kind: b["kind"] as? String ?? "", item: b["item"] as? String ?? "")
        case "deviceSync": let id = b["id"] as? String ?? ""; DispatchQueue.main.async { self.app.devices.sync(id) }
        case "deviceEject": app.devices.eject(b["id"] as? String ?? "")
        case "ipodToggle": app.ipod.toggle(kind: b["kind"] as? String ?? "", id: b["id"] as? String ?? "")
        case "ipodSync": DispatchQueue.main.async { self.app.ipod.sync() }
        case "ipodEject": app.ipod.eject()
        case "play":
            let ctx = (b["ctx"] as? [String: String]).flatMap { c -> Player.Context? in
                guard let k = c["kind"], let i = c["id"], let n = c["name"] else { return nil }
                return Player.Context(kind: k, id: i, name: n)
            }
            player.play(ids, at: b["index"] as? Int ?? 0, context: ctx)
        // the shared play bar controls whichever player is active
        case "toggle": app.playPause(nil)
        case "next": app.nextTrack(nil)
        case "reshuffle": app.reshuffleNext()
        case "prev": app.previousTrack(nil)
        case "seek": app.seek(b["t"] as? Double ?? 0)
        case "jump": player.jump(b["i"] as? Int ?? 0)
        case "enqueue": player.enqueue(ids, next: b["next"] as? Bool ?? false)
        case "dequeue": player.dequeue(b["i"] as? Int ?? -1)

        case "plCreate":
            let p = Playlist(id: UUID().uuidString, name: b["name"] as? String ?? "New Playlist",
                             trackIDs: ids, createdAt: Date(), updatedAt: Date())
            store.savePlaylist(p)
            libraryChanged()
            replyHandler(p.id, nil); return
        case "plRename", "plAdd", "plRemove", "plMove":
            guard let id = b["id"] as? String, var p = store.playlists[id] else { break }
            switch cmd {
            case "plRename": p.name = b["name"] as? String ?? p.name
            case "plAdd": p.trackIDs += ids
            case "plRemove":
                for i in Set(b["indices"] as? [Int] ?? []).sorted(by: >) where p.trackIDs.indices.contains(i) {
                    p.trackIDs.remove(at: i)
                }
            default:
                let from = b["from"] as? Int ?? -1, to = b["to"] as? Int ?? -1
                if p.trackIDs.indices.contains(from), (0...p.trackIDs.count).contains(to) {
                    let t = p.trackIDs.remove(at: from)
                    p.trackIDs.insert(t, at: to > from ? to - 1 : to)
                }
            }
            store.savePlaylist(p)
            libraryChanged()
        case "like":
            // Liked Songs: one playlist with a fixed id (the same on every Mac),
            // made on the first like. Newest likes first, like Spotify's.
            let on = b["on"] as? Bool ?? true
            var p = store.playlists["liked"] ?? Playlist(id: "liked", name: "Liked Songs", trackIDs: [],
                                                          createdAt: Date(), updatedAt: Date())
            if on { p.trackIDs = ids.filter { !p.trackIDs.contains($0) } + p.trackIDs }
            else { p.trackIDs.removeAll(where: Set(ids).contains) }
            store.savePlaylist(p)
            libraryChanged()
        case "plDelete":
            if let id = b["id"] as? String { store.deletePlaylist(id); libraryChanged() }

        case "remove":
            store.removeTracks(ids)
            player.forget(Set(ids))
            libraryChanged()
        case "copyToICloud": app.copyToICloud(ids)
        case "editInfo":                           // Edit Info: tags (and file name) into the files themselves
            app.editTracks(ids, fields: b["fields"] as? [String: String] ?? [:], name: b["name"] as? String) { replyHandler($0, nil) }
            return
        // the Last.fm page
        case "lastfm": replyHandler(app.scrobbler.state, nil); return
        case "lastfmKey":
            replyHandler(app.scrobbler.setKey(b["key"] as? String ?? "", b["secret"] as? String ?? ""), nil); return
        case "lastfmUsername":
            let name = b["name"] as? String ?? ""
            Task { @MainActor in replyHandler(await app.scrobbler.setUsername(name) ?? "", nil) }
            return
        case "lastfmForgetKey": app.scrobbler.forgetKey()
        case "lastfmConnect": Task { await app.scrobbler.connect() }
        case "lastfmCancel": app.scrobbler.cancelConnect()
        case "lastfmDisconnect": app.scrobbler.disconnect()
        case "lastfmScrobbling": app.scrobbler.scrobbling = b["on"] as? Bool ?? true
        case "countsImport": Task { @MainActor in await app.scrobbler.importCounts() }     // play counts start from Last.fm's
        case "countsZero": app.scrobbler.startCountsFromZero()
        case "countsShow":                                          // Settings: Last.fm's counts or only this app's
            app.store.setCountShow(b["show"] as? String == "local" ? "local" : nil)
            lastfmChanged(); libraryChanged()
        case "countsAppleMusic": app.importAppleMusic(playlists: false, startCounts: true)
        case "lastfmPhotos":
            let url = b["url"] as? String ?? ""
            Task { @MainActor in replyHandler(await app.lastfmPhotos.photos(artistURL: url), nil) }
            return
        case "lastfmArtist":
            let name = b["name"] as? String ?? ""
            Task { @MainActor in replyHandler(await app.scrobbler.artist(name), nil) }
            return
        case "lastfmTop":
            let period = b["period"] as? String ?? "overall", from = (b["from"] as? NSNumber)?.intValue, to = (b["to"] as? NSNumber)?.intValue
            Task { @MainActor in replyHandler(await app.scrobbler.top(period: period, from: from, to: to), nil) }
            return
        case "openURL":
            if let s = b["url"] as? String, let u = URL(string: s), u.host?.hasSuffix("last.fm") == true { NSWorkspace.shared.open(u) }
        case "removeFromICloud": replyHandler(app.removeFromICloud(ids), nil); return    // how many (the page offers Undo)
        case "undoICloudRemove": replyHandler(app.undoICloudRemove(), nil); return
        case "reveal":
            let urls = ids.compactMap { store.track($0)?.url }
            if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        case "spotify": app.showTab("spotify")
        // Spotify, from the local page: search it, play songs, open a playlist,
        // album or artist in the Spotify section (or play it from here).
        case "spApi":
            app.spotify.api(b["op"] as? String ?? "", b["args"] as? [String: Any] ?? [:]) { replyHandler($0, nil) }
            return
        case "spRevive": app.spotify.revive { replyHandler($0, nil) }; return
        case "spOpen":
            guard let item = b["item"] as? [String: Any] else { break }
            app.showTab("spotify")
            app.spotify.open(item)
        case "spQueue":
            guard let item = b["item"] as? [String: Any], let track = b["track"] as? String else { break }
            app.spotify.queue(item, track: track, index: b["index"] as? Int ?? -1) { replyHandler($0, nil) }
            return
        // one queue for both players (app.js): back to the one that was interrupted
        case "spResume":
            player.pause()
            app.spotify.seek(0)
            if !app.spotify.isPlaying { app.spotify.playPause() }
        case "localResume":
            app.spotify.pauseIfPlaying()     // resuming doesn't pause Spotify by itself (starting a song does)
            app.activeSource = "local"
            player.seek(0)
            player.resume()
        case "spWant": app.spotify.want = (b["uri"] as? String ?? "", b["ti"] as? String ?? "")
        case "spPlay":
            guard let item = b["item"] as? [String: Any] else { break }
            app.spotify.play(item, shuffle: b["shuffle"] as? Bool ?? false, track: b["track"] as? String,
                             index: b["index"] as? Int ?? -1)
        case "tint": replyHandler(app.tintHex(), nil); return
        case "look": replyHandler(app.look, nil); return
        case "setLook": app.setLook(colour: b["colour"] as? String, icon: b["icon"] as? String)
        case "intro": app.intro.show()
        case "spotifyQueue": app.showTab("spotify"); app.spotify.openQueue()
        case "local": app.showTab("local")
        case "beats":                              // a song's beats, for the visualizer's head
            guard let id = b["id"] as? String, let u = store.track(id)?.url else { replyHandler(nil, nil); return }
            Task { @MainActor in
                let r = await Task.detached(priority: .userInitiated) { Beats.find(u) }.value
                replyHandler(r.map { ["bpm": $0.bpm, "times": $0.times, "strength": $0.strength] as [String: Any] }, nil)
            }
            return
        case "visReport": app.visReport(b["page"] as? [String: Any] ?? [:])
        case "visualizer": app.setVisualizer(b["on"] as? Bool ?? false)
        case "visOnTop": app.toggleVisOnTop()
        case "detail": app.toggleDetail(nil)
        case "closeDetail": app.setDetail(false)
        case "info":
            guard let id = b["id"] as? String, let t = store.track(id) else { replyHandler("{}", nil); return }
            let url = t.url
            Task.detached {
                let d = await TrackInfo.load(url)
                await MainActor.run { replyHandler(json(d), nil) }
            }
            return
        case "import": app.chooseImport()
        case "importAppleMusic": app.importAppleMusic(playlists: false)
        case "log": NSLog("page: \(b["msg"] ?? "")")
        default:
            replyHandler(nil, "unknown command \(cmd)"); return
        }
        replyHandler(true, nil)
    }

    private func libraryJSON() -> String {
        let store = app.store!
        var tracks: [[String: Any]] = []
        tracks.reserveCapacity(store.tracks.count)
        for t in store.tracks.values {
            var d: [String: Any] = [
                "id": t.id, "ti": t.title, "ar": t.artist, "al": t.album, "aid": t.albumID,
                "du": t.duration, "add": t.addedAt.timeIntervalSince1970,
                "p": store.playCount(t.id), "sz": t.fileSize, "ok": t.isAvailable,
            ]
            if let v = t.albumArtist { d["aa"] = v }
            if let v = t.trackNumber { d["n"] = v }
            if let v = t.discNumber { d["dn"] = v }
            if let v = t.year { d["y"] = v }
            if let v = t.genre { d["g"] = v }
            let ext = (t.path as NSString).pathExtension.uppercased()      // the file type (File Type column)
            if !ext.isEmpty { d["ft"] = ext }
            d["fn"] = (t.path as NSString).lastPathComponent
            if let v = store.lastPlayed(t.id) { d["lp"] = v.timeIntervalSince1970 }
            if ICloudMusic.find(t.path) != nil { d["ic"] = true }       // has a copy in iCloud Drive's Music folder
            tracks.append(d)
        }
        let lists = store.playlists.values.map {
            ["id": $0.id, "name": $0.name, "ids": $0.trackIDs, "up": $0.updatedAt.timeIntervalSince1970] as [String: Any]
        }
        return json(["tracks": tracks, "playlists": lists, "root": store.root.path, "spotify": store.spotify,
                     "spPlays": store.spotifyPlays()])
    }

    private static let deviceArtDir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(dataName).appendingPathComponent("Device Artwork")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    // MARK: uts:// scheme

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        // Covers live under uts://app/art/<albumID> (same origin as the page,
        // so the album-colour code may read their pixels).
        let isArt = url.host == "app" && url.path.hasPrefix("/art/")
        switch isArt ? "art" : url.host {
        case "app":
            if url.path == "/icloud-image", let png = Self.icloudPNG {     // the Devices page's iCloud Music picture
                respond(task, status: 200, data: png, type: "image/png"); return
            }
            if url.path == "/device-image" {
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value ?? ""
                if let png = app.devices.imagePNG(id) { respond(task, status: 200, data: png, type: "image/png") }
                else { respond(task, status: 404, data: Data(), type: "text/plain") }
                return
            }
            if url.path == "/ipod-image" {
                if let png = app.ipod.imagePNG() { respond(task, status: 200, data: png, type: "image/png") }
                else { respond(task, status: 404, data: Data(), type: "text/plain") }
                return
            }
            let rel = url.path.isEmpty || url.path == "/" ? "index.html" : String(url.path.dropFirst())
            let file = webRoot.appendingPathComponent(rel).standardizedFileURL
            guard file.path.hasPrefix(webRoot.standardizedFileURL.path), let data = try? Data(contentsOf: file) else {
                respond(task, status: 404, data: Data(), type: "text/plain"); return
            }
            let types = ["html": "text/html", "css": "text/css", "js": "text/javascript",
                         "svg": "image/svg+xml", "png": "image/png", "json": "application/json"]
            respond(task, status: 200, data: data, type: types[file.pathExtension] ?? "application/octet-stream")
        case "art":
            let albumID = url.lastPathComponent
            let store = app.store!
            let own = store.tracks.values.filter { $0.albumID == albumID }
            // an album only on a device: its cover is kept on this Mac, not with the library's
            let songs = (own.isEmpty ? store.deviceTracks.values.filter { $0.albumID == albumID } : own)
                .sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 999) < ($1.discNumber ?? 1, $1.trackNumber ?? 999) }
                .map(\.url)
            if own.isEmpty, songs.isEmpty { respond(task, status: 404, data: Data(), type: "text/plain"); return }
            let dir = own.isEmpty ? Self.deviceArtDir : store.artDir, full = url.query?.contains("full") == true      // art/<album>?full: as large as it is
            Task.detached {
                let data = full ? await Artwork.full(songs: songs) : await Artwork.load(albumID: albumID, songs: songs, cacheDir: dir)
                await MainActor.run {
                    if let data { self.respond(task, status: 200, data: data, type: "image/jpeg") }
                    else { self.respond(task, status: 404, data: Data(), type: "text/plain") }
                }
            }
        default:
            respond(task, status: 404, data: Data(), type: "text/plain")
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        stoppedTasks.insert(ObjectIdentifier(task as AnyObject))
    }

    private func respond(_ task: WKURLSchemeTask, status: Int, data: Data, type: String) {
        let key = ObjectIdentifier(task as AnyObject)
        if stoppedTasks.remove(key) != nil { return }
        guard let url = task.request.url,
              let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [
                  "Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-cache",
              ]) else { return }
        task.didReceive(r)
        task.didReceive(data)
        task.didFinish()
    }
}

func json(_ obj: Any) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed]) else { return "null" }
    return String(data: d, encoding: .utf8) ?? "null"
}
