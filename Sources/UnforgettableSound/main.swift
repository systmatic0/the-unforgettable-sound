import AppKit
import CoreAudio
import MediaPlayer
import WebKit

/// Thin invisible strip along the top edge for dragging the window.
final class DragStrip: NSView {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: event) }
    }
    override var mouseDownCanMoveWindow: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    var window: NSWindow!
    var store: LibraryStore!
    var player: Player!
    var local: LocalController!
    var spotify: SpotifyController!
    var scrobbler: Scrobbler!
    @MainActor lazy var lastfmPhotos = LastfmPhotos()      // artists' photos, from their pages on last.fm
    var ipod: IPodSync!
    var devices: Devices!
    var terminal: TerminalController!
    lazy var iphone = IPhoneSync(app: self)
    var remote: RemoteServer!

    /// Which player the Dock menu and media keys control: the one that played last.
    var activeSource = "local" {
        didSet { if activeSource != oldValue { local?.setSource(activeSource) } }
    }
    func localPageLoaded() { local.setSource(activeSource) }
    func seek(_ t: Double) { activeSource == "spotify" ? spotify.seek(t) : player.seek(t) }

    /// Song details (F): the local page fills the window, in either section, and
    /// shows everything about the playing song with a large play bar.
    /// F opens and closes it; Esc closes it.
    private(set) var detail = false
    @objc func toggleDetail(_ sender: Any?) {
        setDetail(!detail)
    }
    func setDetail(_ on: Bool) {
        guard on != detail, !(on && alwaysOnTop) else { return }
        detail = on
        visOnTop = on
        updateLevel()
        sizeForDetail(on)
        layoutViews()
        local.setDetail(on)
        focusPage()
    }

    /// Above other windows: the mini player and F mode (the details page). The visualizer (V)
    /// lies over either mode and has that mode's level; F in it switches.
    private func updateLevel() {
        window.level = alwaysOnTop || (visShown ? visOnTop : detail) ? .floating : .normal
    }

    /// The details page's window: portrait 9:16, the shape of Spotify's Canvas videos.
    /// Scaled down to fit a smaller screen and centred on it; it can be dragged to any
    /// other size. The window goes back to its previous frame when the page closes.
    /// Not in full screen.
    let detailPortrait = NSSize(width: 450, height: 800)   // 9:16
    private var preDetailFrame: NSRect?
    /// The smallest the window can be dragged to (the mini player sets its own).
    private func updateMinSize() {
        window.minSize = preVisFrame != nil ? NSSize(width: 100, height: 100)
            : detail ? NSSize(width: 360, height: 360) : NSSize(width: 900, height: 300)
    }
    private func sizeForDetail(_ on: Bool) {
        updateMinSize()
        if on {
            guard !window.styleMask.contains(.fullScreen) else { preDetailFrame = nil; return }
            preDetailFrame = window.frame
            window.setFrameAutosaveName("")           // never save the details size
            placeDetailWindow()
        } else if let f = preDetailFrame {
            preDetailFrame = nil
            if !window.styleMask.contains(.fullScreen) { window.setFrame(f, display: true, animate: true) }
            window.setFrameAutosaveName(frameName)
        }
    }
    private func placeDetailWindow() {
        let size = detailPortrait
        let f = window.frame, vis = window.screen?.visibleFrame ?? f
        let k = min(1, vis.width / size.width, vis.height / size.height)
        let w = (size.width * k).rounded(), h = (size.height * k).rounded()
        window.setFrame(NSRect(x: (vis.midX - w / 2).rounded(), y: (vis.midY - h / 2).rounded(), width: w, height: h),
                        display: true, animate: true)
    }

    /// Height of the shared play bar (now-playing row + bar) = the mini player.
    let stripHeight: CGFloat = 84
    var keyLogPath: String?
    private var localTop: NSLayoutConstraint!
    private var localStrip: NSLayoutConstraint!
    private var spotifyBottom: NSLayoutConstraint!
    private var appearanceWatch: NSKeyValueObservation?

    /// The colour tinted icons use: its own setting next to the icon style
    /// (AppleIconAppearanceTintColor: Red, Orange, … or "r g b"), separate from the
    /// accent colour. Not set: the accent colour.
    private func iconTint() -> NSColor {
        let v = CFPreferencesCopyAppValue("AppleIconAppearanceTintColor" as CFString, kCFPreferencesAnyApplication) as? String ?? ""
        let named: [String: NSColor] = [
            "red": .systemRed, "orange": .systemOrange, "yellow": .systemYellow, "green": .systemGreen,
            "blue": .systemBlue, "purple": .systemPurple, "pink": .systemPink, "graphite": .systemGray,
            "teal": .systemTeal, "mint": .systemMint, "cyan": .systemCyan, "indigo": .systemIndigo, "brown": .systemBrown,
        ]
        if let c = named[v.lowercased()] { return c }
        let n = v.split(separator: " ").compactMap { Double($0) }
        if n.count >= 3 { return NSColor(srgbRed: n[0], green: n[1], blue: n[2], alpha: 1) }
        return .controlAccentColor
    }

    /// The colour and icon chosen in the intro or Settings (this Mac only): "mac" (the Mac's
    /// icon tint, followed as it changes) or "#rrggbb"; alien, wizard, hero (LOOK_ICONS, web/look.js).
    var lookColour: String { UserDefaults.standard.string(forKey: "lookColour") ?? "mac" }
    var lookIcon: String? { UserDefaults.standard.string(forKey: "lookIcon") }
    var look: [String: Any] { ["colour": lookColour, "icon": lookIcon ?? "", "mac": macTintHex()] }
    func setLook(colour: String?, icon: String?) {
        if let c = colour, c == "mac" || c.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil {
            UserDefaults.standard.set(c, forKey: "lookColour")
            local?.webView.evaluateJavaScript("setPref('visColour', 'mac')")      // the visualizer follows it too
        }
        if let i = icon, i.range(of: "^[a-z]+$", options: .regularExpression) != nil { UserDefaults.standard.set(i, forKey: "lookIcon") }
        updateDockIcon()
    }
    @objc func openSettings(_ sender: Any?) {
        if alwaysOnTop { toggleOnTop(nil) }       // the mini player has no room for it
        showTab("local")
        window.makeKeyAndOrderFront(nil)
        local.webView.evaluateJavaScript("UTS.closeVisualizer && UTS.closeVisualizer(); UTS.go && UTS.go({ view: 'settings' })")
    }
    lazy var intro = Intro(app: self)

    /// The app's colour as "#rrggbb", for the pages: the chosen one, or the Mac's icon tint.
    func tintHex() -> String { lookColour == "mac" ? macTintHex() : lookColour }
    func macTintHex() -> String {
        let c = iconTint().usingColorSpace(.sRGB) ?? .systemBlue
        return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    func updateDockIcon() {
        // The app icon itself is macOS's to draw (Assets.car, from AppIcon.icon), in every
        // icon style. Both pages' accent colours follow the app's colour. Sent on every check (cheap), so a
        // reloaded page picks it up too.
        let hex = tintHex()
        local?.webView.evaluateJavaScript("UTS.tint && UTS.tint('\(hex)'); UTS.look && UTS.look(\(json(look)))")
        spotify?.webView.evaluateJavaScript("""
            document.documentElement.style.setProperty('--sys-tint', '\(hex)');
            document.documentElement.setAttribute('data-tint', '');
            """)
    }
    var tab: String {
        get { UserDefaults.standard.string(forKey: "tab") ?? "local" }
        set { UserDefaults.standard.set(newValue, forKey: "tab") }
    }
    /// Spotify in the app (its section, its search). Off when skipped in the intro: its page
    /// isn't loaded until you log in (View ▸ Log In to Spotify, or the Spotify section).
    var spotifyOn: Bool {
        get { UserDefaults.standard.object(forKey: "spotifyOn") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "spotifyOn")
            local?.webView.evaluateJavaScript("window.UTS_SPOTIFY_OFF = \(!newValue)")
        }
    }
    var alwaysOnTop: Bool {
        get { UserDefaults.standard.bool(forKey: "alwaysOnTop") }
        set { UserDefaults.standard.set(newValue, forKey: "alwaysOnTop") }
    }
    let miniHeight: CGFloat = 84                  // now-playing row + player bar (web/app.css)
    let frameName = "UnforgettableSoundWindow"

    // Launch options (for testing): --library-root <dir>, --mute
    lazy var args = ProcessInfo.processInfo.arguments

    func applicationDidFinishLaunching(_ note: Notification) {
        let rootOverride = args.firstIndex(of: "--library-root").flatMap { i in
            i + 1 < args.count ? URL(fileURLWithPath: args[i + 1]) : nil
        }
        store = LibraryStore(rootOverride: rootOverride)
        store.load()
        player = Player(store: store)
        player.muted = args.contains("--mute")
        scrobbler = Scrobbler(app: self)
        devices = Devices(app: self)
        ipod = IPodSync(app: self)
        wirePlayer()

        buildMenu()
        // The key left of 1 (ˇ on the Estonian layout, ` on US keyboards) opens and closes
        // the terminal; with ⌥ it toggles the Spotify skin (in the terminal: types a `).
        // keyCode 10 = ISO keyboards, 50 = ANSI keyboards. With ⇧ it types as usual (~).
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if let self, let p = self.keyLogPath {    // debug: which key code is "ˇ"?
                try? "\(e.keyCode) \(e.charactersIgnoringModifiers ?? "")".write(toFile: p, atomically: true, encoding: .utf8)
                self.keyLogPath = nil
            }
            guard let self, [10, 50].contains(e.keyCode), e.window == self.window else { return e }
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            if mods.isEmpty { self.terminal.toggle(); return nil }
            if mods == .option {
                if self.terminal.shown { self.terminal.type("`") } else { self.toggleCSS(nil) }
                return nil
            }
            return e
        }
        // A new install: Spotify waits for the intro's answer (logged in, or skipped).
        if !Intro.seen && !args.contains("--no-intro") && UserDefaults.standard.object(forKey: "spotifyChosen") == nil { spotifyOn = false }
        local = LocalController(app: self)
        spotify = SpotifyController(app: self)
        terminal = TerminalController(app: self)
        remote = RemoteServer(app: self)
        buildWindow()
        showTab("local")            // opens on Home (the local page shows it at load)
        player.restore()
        if player.current == nil && spotifyOn { activeSource = "spotify" }
        // Spotify was the one playing at quit: start it again once it has loaded.
        if !player.isPlaying && UserDefaults.standard.bool(forKey: "spotifyWasPlaying") {
            spotify.resumeOnLoad = true
            activeSource = "spotify"
        }   // nothing local to show: the bar follows Spotify
        setupRemoteCommands()
        updateDockIcon()
        appearanceWatch = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateDockIcon() }
        }
        // Light/dark, accent colour, icon style: there's no notice for every one
        // of these, so also look again on these events and every 10 s (cheap: it
        // only redraws when something changed).
        for n in ["AppleInterfaceThemeChangedNotification", "AppleColorPreferencesChangedNotification", "AppleAquaColorVariantChanged"] {
            DistributedNotificationCenter.default().addObserver(forName: .init(n), object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.updateDockIcon() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.updateDockIcon() }
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.updateDockIcon() }

        // Pick up changes made on another Mac.
        Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.checkElsewhere() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.checkElsewhere() }
        if !Intro.seen && !args.contains("--no-intro") { intro.show() }
        #if DEBUG_HOOK
        startDebugHook()   // test hook, only in this Mac's development build
        #endif
    }

    func applicationWillTerminate(_ note: Notification) {
        player.save()
        terminal.stop()
        UserDefaults.standard.set(spotify.isPlaying, forKey: "spotifyWasPlaying")
    }
    /// Not in the middle of a sync: the song being copied (or the iPod's sync) is finished first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard devices.isSyncing || ipod.busy else { return .terminateNow }
        if devices.quitting { return .terminateLater }
        devices.quitting = true
        local.toast("Finishing the sync before quitting…")
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] t in
            guard let self, !self.devices.isSyncing, !self.ipod.busy else { return }
            t.invalidate()
            sender.reply(toApplicationShouldTerminate: true)
        }
        RunLoop.main.add(t, forMode: .common)         // AppKit waits in another mode
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil); return true
    }

    private func checkElsewhere() {
        if store.reloadIfChangedElsewhere() { local.libraryChanged(); devices.reload() }
        // Songs added to (or removed from) iCloud Drive's Music folder, here or on another Mac.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            if ICloudMusic.rescan() { DispatchQueue.main.async { self?.local.libraryChanged() } }
        }
    }

    /// Copies songs into iCloud Drive's Music folder (same layout as ~/Music),
    /// so the other Mac can play them.
    /// Takes songs' copies out of iCloud Drive's Music folder: only the file at the
    /// exact place "Add to iCloud" puts it (never one found by name), into the Trash.
    /// Empty album and artist folders left behind go too. The songs' own files stay.
    /// The last removal, for Undo: where each file went in the Trash, and where it was.
    private var lastICloudRemoval: [(trash: URL, original: URL)] = []
    @discardableResult
    func removeFromICloud(_ ids: [String]) -> Int {
        guard let root = ICloudMusic.root else { return 0 }
        lastICloudRemoval = []
        let fm = FileManager.default
        var removed = 0, failed = 0, dirs = Set<URL>()
        for id in ids {
            guard let t = store.tracks[id], let u = ICloudMusic.destination(for: t), u.path.hasPrefix(root.path + "/") else { continue }
            // not downloaded yet: iCloud keeps it as ".name.icloud" beside it
            let placeholder = u.deletingLastPathComponent().appendingPathComponent("." + u.lastPathComponent + ".icloud")
            guard let file = [u, placeholder].first(where: { fm.fileExists(atPath: $0.path) }) else { continue }
            var err: NSError?
            var ok = false
            NSFileCoordinator().coordinate(writingItemAt: file, options: .forDeleting, error: &err) { f in
                var inTrash: NSURL?
                ok = (try? fm.trashItem(at: f, resultingItemURL: &inTrash)) != nil
                if ok, let t = inTrash as URL? { lastICloudRemoval.append((t, file)) }
            }
            if ok { removed += 1; dirs.insert(u.deletingLastPathComponent()) } else { failed += 1 }
        }
        for d in dirs {           // the album folder, then the artist folder, when nothing's left in them
            var dir = d
            while dir.path.hasPrefix(root.path + "/"),
                  ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? ["?"]).allSatisfy({ $0 == ".DS_Store" }) {
                try? fm.removeItem(at: dir)
                dir = dir.deletingLastPathComponent()
            }
        }
        ICloudMusic.rescan()
        local.libraryChanged()
        if failed > 0 { local.toast("Removed \(removed) songs from iCloud, \(failed) couldn't be removed") }
        return removed
    }

    /// Undo: the files back from the Trash to where they were (their folders made again).
    func undoICloudRemove() -> Int {
        let fm = FileManager.default
        var back = 0
        for (t, o) in lastICloudRemoval where fm.fileExists(atPath: t.path) && !fm.fileExists(atPath: o.path) {
            try? fm.createDirectory(at: o.deletingLastPathComponent(), withIntermediateDirectories: true)
            var err: NSError?
            NSFileCoordinator().coordinate(writingItemAt: o, options: .forReplacing, error: &err) { dest in
                if (try? fm.moveItem(at: t, to: dest)) != nil { back += 1 }
            }
        }
        lastICloudRemoval = []
        ICloudMusic.rescan()
        local.libraryChanged()
        return back
    }

    func copyToICloud(_ ids: [String]) {
        let jobs: [(URL, URL)] = ids.compactMap { id in
            guard let t = store.tracks[id], let dest = ICloudMusic.destination(for: t),
                  FileManager.default.fileExists(atPath: t.originalURL.path) else { return nil }
            return (t.originalURL, dest)
        }
        guard !jobs.isEmpty else { local.toast("Those songs' files aren't on this Mac"); return }
        local.toast("Copying \(jobs.count) songs to iCloud…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            var copied = 0, failed = 0
            for (src, dest) in jobs {
                if fm.fileExists(atPath: dest.path) { continue }
                do {
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: src, to: dest)
                    copied += 1
                } catch { failed += 1; NSLog("Copy to iCloud: \(error)") }
            }
            ICloudMusic.rescan()
            DispatchQueue.main.async {
                guard let self else { return }
                let had = jobs.count - copied - failed
                self.local.toast(failed > 0 ? "Copied \(copied) songs to iCloud, \(failed) failed"
                                 : copied == 0 ? "Already in iCloud" : "Copied \(copied) songs to iCloud" + (had > 0 ? " (\(had) were there)" : ""))
                self.local.libraryChanged()
            }
        }
    }

    private func wirePlayer() {
        var lastSave = Date.distantPast
        player.onChange = { [weak self] in
            guard let self else { return }
            self.remote?.changed()
            self.local?.pushState()
            self.updateNowPlaying()
            if Date().timeIntervalSince(lastSave) > 5 { self.player.save(); lastSave = Date() }
        }
        player.onStart = { [weak self] in
            self?.activeSource = "local"
            self?.spotify?.pauseIfPlaying()
            if let self, let t = self.player.current, self.store.tracks[t.id] != nil { self.scrobbler.nowPlaying(t) }
        }
        player.onListen = { [weak self] track, at in
            guard self?.store.tracks[track.id] != nil else { return }     // a device's song: not in the library
            self?.store.recordPlay(track.id, at: at, source: "app")
            self?.remote?.listened(track.id, at: at)
            self?.scrobbler.flush()
            self?.local?.libraryChanged()
        }
        player.onViz = { [weak self] bands in
            guard let self, self.vizTimer != nil || self.window?.occlusionState.contains(.visible) == true else { return }
            self.local.viz(bands)
        }
    }

    // MARK: Visualizer (web/visualizer.js): while it's open, 60 frames a second of the playing local song

    private let vizReader = VizReader()
    private var vizTimer: Timer?
    private var vizTicks = 0, vizSent = 0
    /// The visualizer is open with a song playing, but gets no sound: what's known about it,
    /// in Library/visualizer-report-<this Mac>.txt.
    func visReport(_ page: [String: Any]) {
        let h = player.heard
        let r: [String: Any] = [
            "page": page, "when": ISO8601DateFormatter().string(from: Date()),
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString, "ticks": vizTicks, "sent": vizSent,
            "pageErrors": local.vizErrors, "source": activeSource, "playing": player.isPlaying,
            "heard": h.map { "\($0.at) in \($0.url.lastPathComponent)" } ?? "nothing", "position": player.position,
            "windowSaysVisible": window?.occlusionState.contains(.visible) ?? false, "reader": vizReader.status,
            "timer": vizTimer != nil, "app": (try? FileManager.default.attributesOfItem(atPath: Bundle.main.executablePath ?? "")[.modificationDate] as? Date)??.description ?? "",
        ]
        guard JSONSerialization.isValidJSONObject(r), let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) else { return }
        store.write(d, to: store.lib.appendingPathComponent("visualizer-report-\(store.deviceID).txt"))
    }
    /// The window may be any size while it's open (a tiny one in a corner); closing it
    /// brings back room for the library.
    private var preVisFrame: NSRect?
    private func sizeForVisualizer(_ on: Bool) {
        guard on != (preVisFrame != nil), !alwaysOnTop || !on else { return }
        if on {
            preVisFrame = window.frame
            window.setFrameAutosaveName("")           // never save the small size
            updateMinSize()
            return
        }
        let was = preVisFrame!
        preVisFrame = nil
        guard !alwaysOnTop else { return }            // the mini player has its own size
        let least = NSSize(width: 900, height: 300)
        updateMinSize()
        if detail && !visOnTop && preDetailFrame != nil { return }      // F mode ends too: it brings back its own frame
        var f = window.frame
        if !window.styleMask.contains(.fullScreen), detail ? f.size != was.size : f.width < least.width || f.height < least.height {
            let size = detail ? was.size : NSSize(width: max(was.width, least.width), height: max(was.height, least.height))
            f = NSRect(x: f.minX, y: f.maxY - size.height, width: size.width, height: size.height)      // its top left stays
            if let s = window.screen?.visibleFrame {
                f.origin.x = max(s.minX, min(f.minX, s.maxX - f.width))
                f.origin.y = max(s.minY, min(f.minY, s.maxY - f.height))
            }
            window.setFrame(f, display: true)
        }
        if preDetailFrame == nil { window.setFrameAutosaveName(frameName) }
    }
    /// The visualizer is a layer over both modes (F and not). Opening it keeps the mode; F in
    /// it switches the mode, seen only in the window's level until the visualizer closes.
    private var visOnTop = false
    /// Open, and not hidden behind Spotify.
    private var visShown: Bool { vizTimer != nil && (detail || tab == "local") }
    func toggleVisOnTop() {
        guard visShown else { return }
        visOnTop.toggle()
        updateLevel()
    }
    /// The blur behind the window (its own layer under the pages).
    private var blur: NSVisualEffectView!
    func setVisualizer(_ on: Bool) {
        let shown = visShown, mode = visOnTop
        sizeForVisualizer(on)
        vizTimer?.invalidate()
        vizTimer = nil
        defer { updateLevel() }
        guard on else {
            if shown, mode != detail { setDetail(mode) }
            return
        }
        visOnTop = detail
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            // (not by the window's occlusionState: on some Macs it says hidden while it's in plain view)
            guard let self else { return }
            self.vizTicks += 1
            guard self.activeSource == "local", self.window?.isMiniaturized != true, let h = self.player.heard else { return }
            self.vizReader.frame(h.url, at: h.at) { s in
                DispatchQueue.main.async { if self.vizTimer != nil { self.vizSent += 1; self.local.vizFrame(s) } }
            }
        }
        RunLoop.main.add(t, forMode: .common)      // also while a menu is open or the window is resized
        vizTimer = t
    }
    @objc func toggleVisualizer(_ sender: Any?) {
        if !detail { showTab("local") }              // (showTab ends F mode)
        local.toggleVisualizer()
    }

    /// The playing song (local track id or Spotify URI) and whether it's in the
    /// app's Liked Songs, for the Dock menu.
    var nowID: String? { activeSource == "local" ? player.current?.id : spotify.uri }
    var nowLiked: Bool { nowID.map { store.playlists["liked"]?.trackIDs.contains($0) ?? false } ?? false }

    /// Your Spotify library, read from its sidebar by web/spotify-playlists.js.
    func spotifyLibrary(_ items: [[String: Any]]) {
        if store.setSpotifyLibrary(items) { local.libraryChanged() }
    }

    /// A Spotify song listened to (half of it, or 4 minutes): counts as a play (local songs count when they end).
    func spotifyListened(_ uri: String, at: Date, meta: [String: Any]) {
        // its title and artist kept (it may be in no playlist of this app)
        if (store.spotify["tracks"] as? [String: Any])?[uri] == nil { store.addSpotifyTracks([uri: meta]) }
        store.recordPlay(uri, at: at, source: "spotify")
        local.libraryChanged()
    }

    func spotifyStartedPlaying() {
        activeSource = "spotify"
        player.pause()
    }

    // MARK: Window

    private func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = appName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // the native close / minimise / zoom buttons, in their usual place at the top left
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 300)   // the play bar's song block narrows to stay clear of the controls and search
        // See-through like Finder's sidebar: the desktop shows, blurred, behind
        // the local section (its page has no background of its own).
        window.isOpaque = false
        window.backgroundColor = .clear

        // Local fills the window, or (Spotify section) shrinks to the shared
        // play bar under Spotify.
        // (the blur is its own layer under the pages)
        let content = NSView()
        let back = NSVisualEffectView()
        back.material = .sidebar
        back.blendingMode = .behindWindow
        back.state = .active
        back.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(back)
        NSLayoutConstraint.activate([
            back.leadingAnchor.constraint(equalTo: content.leadingAnchor), back.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            back.topAnchor.constraint(equalTo: content.topAnchor), back.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        blur = back
        let strip = DragStrip()
        let lv = local.webView!, sv = spotify.webView!
        for v in [sv, lv, strip] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            ])
        }
        localTop = lv.topAnchor.constraint(equalTo: content.topAnchor)
        localStrip = lv.heightAnchor.constraint(equalToConstant: stripHeight)
        spotifyBottom = sv.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -stripHeight)
        NSLayoutConstraint.activate([
            lv.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sv.topAnchor.constraint(equalTo: content.topAnchor),
            spotifyBottom,
            strip.topAnchor.constraint(equalTo: content.topAnchor),
            strip.heightAnchor.constraint(equalToConstant: 10),
            localTop,
        ])
        // The terminal panel, over everything: 60% of the window from the top, all of a small one.
        let tp = terminal.panel
        tp.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(tp)
        let share = tp.heightAnchor.constraint(equalTo: content.heightAnchor, multiplier: 0.6)
        share.priority = .defaultHigh
        let least = tp.heightAnchor.constraint(greaterThanOrEqualToConstant: 320)
        least.priority = .defaultHigh + 1
        NSLayoutConstraint.activate([
            tp.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tp.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tp.topAnchor.constraint(equalTo: content.topAnchor),
            tp.heightAnchor.constraint(lessThanOrEqualTo: content.heightAnchor),
            share, least,
        ])
        window.contentView = content

        window.setFrameAutosaveName(frameName)
        if !window.setFrameUsingName(frameName) { window.center() }
        applyOnTop(resize: alwaysOnTop)
        if !Intro.seen && !args.contains("--no-intro") { window.alphaValue = 0 }      // the intro brings it in
        window.makeKeyAndOrderFront(nil)
    }

    func showTab(_ name: String) {
        if name == "spotify" && !spotifyOn { spotifyOn = true; spotify.logIn() }      // skipped at first: log in now
        setDetail(false)
        tab = name
        updateLevel()
        // Nothing playing: the shared bar follows the section you're looking at,
        // so its play button starts that player.
        if !player.isPlaying && !spotify.isPlaying { activeSource = name }
        layoutViews()
        focusPage()
    }

    /// The keyboard goes to the page being looked at (or the terminal, while it's open).
    func focusPage() {
        if terminal?.shown == true { window.makeFirstResponder(terminal.webView); return }
        window.makeFirstResponder(tab == "local" || alwaysOnTop || detail ? local.webView : spotify.webView)
    }

    /// Spotify section: Spotify on top, the local page as the shared play bar
    /// below it (unless the skin is off, then Spotify gets the whole window).
    /// Mini player: always the local page, which shows whichever player is active.
    func layoutViews() {
        guard localTop != nil else { return }
        let spotifyShown = tab == "spotify" && !alwaysOnTop && !detail
        let withBar = spotifyShown && spotify.cssEnabled
        spotify.webView.isHidden = !spotifyShown
        local.webView.isHidden = spotifyShown && !withBar
        localTop.isActive = !spotifyShown
        localStrip.isActive = withBar
        spotifyBottom.constant = withBar ? -stripHeight : 0
        local.setStrip(withBar)
    }

    // MARK: Importing

    func chooseImport() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.prompt = "Add to Library"
        p.message = "Choose songs or folders. Files stay where they are."
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
        p.beginSheetModal(for: window) { r in
            if r == .OK { self.importURLs(p.urls) }
        }
    }

    func importURLs(_ urls: [URL], then: (() -> Void)? = nil) {
        Task { @MainActor in
            let files = await Task.detached { Importer.collectFiles(urls) }.value
            guard !files.isEmpty else { local.toast("No music files found"); then?(); return }
            local.toast("Adding \(files.count) songs…")
            var found: [Track] = []
            await withTaskGroup(of: Track.self) { g in
                var next = 0
                for _ in 0..<min(8, files.count) {
                    let f = files[next]; next += 1
                    g.addTask { await Importer.readTrack(f) }
                }
                while let t = await g.next() {
                    found.append(t)
                    if found.count % 100 == 0 { local.toast("Adding songs… \(found.count) / \(files.count)") }
                    if next < files.count {
                        let f = files[next]; next += 1
                        g.addTask { await Importer.readTrack(f) }
                    }
                }
            }
            let before = store.tracks.count
            store.upsert(found)
            let added = store.tracks.count - before
            local.libraryChanged()
            if added > 0 { scrobbler.fillNew() }    // new songs' play counts from Last.fm
            local.toast(added == found.count ? "Added \(added) songs"
                        : "Added \(added) new songs, updated \(found.count - added)")
            then?()
        }
    }

    /// Brings in Apple Music's play counts (and optionally its playlists). The
    /// songs are imported from their files first if they aren't in the library.
    /// Where play counts start, as chosen in the intro: "lastfm", "applemusic" or "zero" (LibraryStore.CountStart).
    func startCounts(from: String) {
        switch from {
        case "lastfm":
            showTab("local")
            local.webView.evaluateJavaScript("UTS.go && UTS.go({ view: 'lastfm' })")
            scrobbler.importWhenLoggedIn = true
            scrobbler.importIfAsked()               // already logged in
        case "applemusic": importAppleMusic(playlists: false, startCounts: true)
        case "zero": scrobbler.startCountsFromZero()
        default: break
        }
    }

    /// Apple Music's songs (files only, wherever they are: Apple Music's library says where
    /// each one is) and their play counts. With `startCounts` (and always once counts have
    /// a starting point) the counts become where play counts start.
    func importAppleMusic(playlists: Bool, confirm: Bool = true, startCounts: Bool = false) {
        let lib: (items: [AppleMusic.Item], playlists: [AppleMusic.List])
        do { lib = try AppleMusic.read() } catch {
            alert("Couldn't read the Apple Music library", error.localizedDescription); return
        }
        let present = lib.items.filter { FileManager.default.fileExists(atPath: $0.path) }
        let plays = present.reduce(0) { $0 + $1.plays }
        if confirm {
            let a = NSAlert()
            a.messageText = playlists ? "Import \(lib.playlists.count) playlists from Apple Music?"
                                      : "Import \(present.count) songs and their play counts from Apple Music?"
            a.informativeText = playlists
                ? "Songs in those playlists are added to the library if they aren't already. Playlists with a name you already use are skipped."
                : "\(plays) plays are carried over. Your files stay where they are; Apple Music is not changed."
            a.addButton(withTitle: "Import")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        let paths = playlists ? Array(Set(lib.playlists.flatMap(\.paths))) : present.map(\.path)
        let missing = paths.filter { store.idByPath[Track.storedPath(URL(fileURLWithPath: $0))] == nil }
        importURLs(missing.map { URL(fileURLWithPath: $0) }) { [self] in
            if playlists {
                let names = Set(store.playlists.values.map { Track.norm($0.name) })
                var made = 0
                for l in lib.playlists where !names.contains(Track.norm(l.name)) {
                    let ids = l.paths.compactMap { store.idByPath[Track.storedPath(URL(fileURLWithPath: $0))] }
                    guard !ids.isEmpty else { continue }
                    store.savePlaylist(Playlist(id: UUID().uuidString, name: l.name, trackIDs: ids,
                                                createdAt: Date(), updatedAt: Date()))
                    made += 1
                }
                local.toast("Imported \(made) playlists")
            } else {
                for item in lib.items {
                    guard let id = store.idByPath[Track.storedPath(URL(fileURLWithPath: item.path))] else { continue }
                    store.update(id) { t in
                        t.importedPlays = item.plays
                        t.importedLastPlayed = item.lastPlayed
                        if let d = item.added { t.addedAt = d }
                    }
                }
                store.saveTracks()
                if startCounts || store.countStart != nil {
                    var counts: [String: Int] = [:]
                    for (id, t) in store.tracks { if let n = t.importedPlays, n > 0 { counts[id] = n } }
                    store.setCountStart(.init(from: "applemusic", user: nil, at: Date(), counts: counts))
                    local.lastfmChanged()
                }
                local.toast("Carried over \(plays) plays from Apple Music")
            }
            local.libraryChanged()
        }
    }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    // MARK: Controls (route to whichever player is active)

    @objc func playPause(_ sender: Any?) { activeSource == "spotify" ? spotify.playPause() : player.toggle() }
    @objc func nextTrack(_ sender: Any?) { activeSource == "spotify" ? spotify.next() : player.next() }
    /// Details page ⤨: a different song next.
    func reshuffleNext() { activeSource == "spotify" ? spotify.reshuffle() : player.reshuffleNext() }
    @objc func previousTrack(_ sender: Any?) { activeSource == "spotify" ? spotify.previous() : player.previous() }
    @objc func toggleLastfm(_ sender: Any?) {
        showTab("local")                    // the Last.fm page connects and disconnects
        local.webView.evaluateJavaScript("UTS.go && UTS.go({ view: 'lastfm' })")
    }
    /// The app's own Liked Songs, for local and Spotify songs alike (Spotify's own
    /// Liked Songs is never changed).
    @objc func toggleLike(_ sender: Any?) { local.webView.evaluateJavaScript("UTS.toggleLike && UTS.toggleLike()") }
    @objc func showLocal(_ sender: Any?) { showTab("local") }
    /// Home: the Local / Spotify tiles (on the local page).
    @objc func showHome(_ sender: Any?) {
        showTab("local")
        return
        local.webView.evaluateJavaScript("UTS.home && UTS.home()")
    }
    @objc func showSpotify(_ sender: Any?) { showTab("spotify") }
    @objc func addToLibrary(_ sender: Any?) { showTab("local"); chooseImport() }
    @objc func importAMCounts(_ sender: Any?) { showTab("local"); importAppleMusic(playlists: false) }
    @objc func importAMPlaylists(_ sender: Any?) { showTab("local"); importAppleMusic(playlists: true) }
    @objc func showLibraryFolder(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting([store.lib]) }
    /// File ▸ Sync iPhone: the iPhone added on the Devices page (Add Device, then choose its albums).
    @objc func syncIPhone(_ sender: Any?) {
        guard let d = devices.list.first(where: { $0.kind == "iphone" }) else {
            showLocal(nil)
            local.toast("Add your iPhone on the Devices page first (Add device), then choose its albums.")
            return
        }
        devices.sync(d.id)
    }

    @objc func showMusicFolder(_ sender: Any?) {
        try? FileManager.default.createDirectory(at: store.musicDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(store.musicDir)
    }
    @objc func reload(_ sender: Any?) { tab == "local" ? local.reload() : spotify.reload() }
    @objc func toggleTerminal(_ sender: Any?) { terminal.toggle() }
    @objc func toggleCSS(_ sender: Any?) { spotify.cssEnabled.toggle(); spotify.reload(); layoutViews() }
    @objc func spotifyLogIn(_ sender: Any?) { let was = spotifyOn; showTab("spotify"); if was { spotify.logIn() } }
    @objc func spotifyHome(_ sender: Any?) { showTab("spotify"); spotify.goHome() }
    @objc func goBack(_ sender: Any?) {
        if tab == "spotify" { spotify.webView.goBack() } else { local.webView.evaluateJavaScript("UTS.back()") }
    }
    @objc func goForward(_ sender: Any?) { if tab == "spotify" { spotify.webView.goForward() } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleLastfm(_:)):
            item.title = scrobbler.user != nil ? "Last.fm…" : "Connect to Last.fm…"
        case #selector(toggleTerminal(_:)): item.state = terminal.shown ? .on : .off
        case #selector(toggleCSS(_:)): item.state = spotify.cssEnabled ? .on : .off
        case #selector(toggleOnTop(_:)): item.state = alwaysOnTop ? .on : .off
        case #selector(showLocal(_:)): item.state = tab == "local" ? .on : .off
        case #selector(showSpotify(_:)): item.state = tab == "spotify" ? .on : .off
        default: break
        }
        return true
    }

    // Media keys / Control Center / headphone buttons. macOS also sends "pause" and "play"
    // by itself (headphones connecting, AirPlay to this Mac), so those two must never toggle.
    private func setupRemoteCommands() {
        watchAudioDevices()
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.remotePlay(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.remotePause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.playPause(nil); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.nextTrack(nil); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previousTrack(nil); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(e.positionTime)
            return .success
        }
    }

    private func remotePlay() {
        let playing = activeSource == "spotify" ? spotify.isPlaying : player.isPlaying
        let since = Date().timeIntervalSince(audioDevicesChanged)
        NSLog("Remote play (playing: \(playing), audio devices changed \(Int(min(since, 9999))) s ago)")
        // Right after a device change it comes from the headphones or macOS, not from a person.
        guard !playing, since > 5 else { return }
        playPause(nil)
    }

    private func remotePause() {
        NSLog("Remote pause (playing: \(player.isPlaying || spotify.isPlaying))")
        player.pause()
        spotify.pauseIfPlaying()
    }

    private var audioDevicesChanged = Date.distantPast
    /// Notes when headphones or speakers connect, disconnect or become the output.
    private func watchAudioDevices() {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { [weak self] _, _ in
                self?.audioDevicesChanged = Date()
            }
        }
    }

    func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = player.current else {
            if activeSource == "local" { center.nowPlayingInfo = nil }
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.album,
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.position,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? 1.0 : 0.0,
        ]
        if let img = NSImage(contentsOf: store.artDir.appendingPathComponent("\(t.albumID).jpg")) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        center.nowPlayingInfo = info
        center.playbackState = player.isPlaying ? .playing : .paused
    }

    // MARK: Always on top = mini player

    @objc func toggleOnTop(_ sender: Any?) {
        setDetail(false)
        if !alwaysOnTop { UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: "normalFrame") }
        alwaysOnTop.toggle()
        applyOnTop(animate: true)
    }

    func applyOnTop(animate: Bool = false, resize: Bool = true) {
        updateLevel()
        var f = window.frame
        if alwaysOnTop {
            window.setFrameAutosaveName("")           // never save the mini size
            window.minSize = NSSize(width: 240, height: miniHeight)
            window.maxSize = NSSize(width: 10_000, height: miniHeight)
            f = NSRect(x: f.minX, y: f.maxY - miniHeight, width: min(f.width, 380), height: miniHeight)
        } else {
            window.minSize = NSSize(width: 900, height: 300)   // the play bar's song block narrows to stay clear of the controls and search
            window.maxSize = NSSize(width: 10_000, height: 10_000)
            let saved = UserDefaults.standard.string(forKey: "normalFrame").map(NSRectFromString)
                ?? NSRect(x: 0, y: 0, width: 1040, height: 760)
            f = NSRect(x: f.minX, y: f.maxY - saved.height, width: saved.width, height: saved.height)
        }
        if resize { window.setFrame(f, display: true, animate: animate) }
        if !alwaysOnTop { window.setFrameAutosaveName(frameName) }
        local?.setMini(alwaysOnTop)
        spotify?.setMini(alwaysOnTop)
        layoutViews()
    }

    // MARK: Dock menu

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        func add(_ title: String, _ sel: Selector) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self
            m.addItem(i)
            return i
        }
        let local = activeSource == "local"
        let playing = local ? player.isPlaying : spotify.isPlaying
        let title: String? = local
            ? player.current.map { "\($0.title) • \($0.artist)" }
            : (spotify.title.contains("•") ? spotify.title : nil)
        if let title {
            let t = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            t.isEnabled = false
            m.addItem(t)
            m.addItem(.separator())
        }
        _ = add(playing ? "Pause" : "Play", #selector(playPause(_:)))
        _ = add("Next", #selector(nextTrack(_:)))
        _ = add("Previous", #selector(previousTrack(_:)))
        if nowID != nil {
            _ = add(nowLiked ? "Remove from Liked Songs" : "Add to Liked Songs", #selector(toggleLike(_:)))
        }
        m.addItem(.separator())
        add("Always on Top", #selector(toggleOnTop(_:))).state = alwaysOnTop ? .on : .off
        return m
    }

    // MARK: Menu bar

    private func buildMenu() {
        let main = NSMenu()
        func item(_ menu: NSMenu, _ title: String, _ sel: Selector?, _ key: String = "",
                  _ mods: NSEvent.ModifierFlags = .command) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            menu.addItem(i)
        }
        let arrow = { (k: Int) in String(Character(UnicodeScalar(UInt32(k))!)) }

        let appMenu = NSMenu()
        item(appMenu, "Settings…", #selector(openSettings(_:)), ",")
        item(appMenu, "Connect to Last.fm…", #selector(toggleLastfm(_:)))
        appMenu.addItem(.separator())
        item(appMenu, "Hide \(appName)", #selector(NSApplication.hide(_:)), "h")
        appMenu.addItem(.separator())
        item(appMenu, "Quit \(appName)", #selector(NSApplication.terminate(_:)), "q")

        let file = NSMenu(title: "File")
        item(file, "Add to Library…", #selector(addToLibrary(_:)), "o")
        file.addItem(.separator())
        item(file, "Import Play Counts from Apple Music…", #selector(importAMCounts(_:)))
        item(file, "Import Playlists from Apple Music…", #selector(importAMPlaylists(_:)))
        file.addItem(.separator())
        item(file, "Sync iPhone", #selector(syncIPhone(_:)))
        file.addItem(.separator())
        item(file, "Show Library Folder", #selector(showLibraryFolder(_:)))
        item(file, "Show iCloud Music Folder", #selector(showMusicFolder(_:)))

        let edit = NSMenu(title: "Edit")
        item(edit, "Undo", Selector(("undo:")), "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, "Cut", #selector(NSText.cut(_:)), "x")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Paste", #selector(NSText.paste(_:)), "v")
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")

        let view = NSMenu(title: "View")
        item(view, "Library", #selector(showLocal(_:)), "1")
        item(view, "Visualizer", #selector(toggleVisualizer(_:)), "t")
        item(view, "Terminal (ˇ or `)", #selector(toggleTerminal(_:)))
        item(view, "Spotify Skin (⌥ˇ)", #selector(toggleCSS(_:)))
        view.addItem(.separator())
        item(view, "Back", #selector(goBack(_:)), "[")
        item(view, "Forward", #selector(goForward(_:)), "]")
        item(view, "Reload", #selector(reload(_:)), "r")
        view.addItem(.separator())
        item(view, "Log In to Spotify…", #selector(spotifyLogIn(_:)), "l", [.command, .shift])   // ⌘1 comes back
        view.addItem(.separator())
        item(view, "Toggle Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let controls = NSMenu(title: "Controls")
        item(controls, "Play/Pause", #selector(playPause(_:)), "p")
        item(controls, "Next", #selector(nextTrack(_:)), arrow(NSRightArrowFunctionKey))
        item(controls, "Previous", #selector(previousTrack(_:)), arrow(NSLeftArrowFunctionKey))

        let win = NSMenu(title: "Window")
        item(win, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(win, "Close", #selector(NSWindow.performClose(_:)), "w")
        win.addItem(.separator())
        item(win, "Always on Top", #selector(toggleOnTop(_:)), "t", [.command, .shift])

        for (title, sub) in [(appName, appMenu), ("File", file), ("Edit", edit), ("View", view),
                             ("Controls", controls), ("Window", win)] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = sub
            main.addItem(top)
        }
        NSApp.mainMenu = main
        NSApp.windowsMenu = win
    }

    // MARK: Debug hook (temporary, for testing during development)
    // Another local process posts "local.uts.debug" with a JSON string:
    // {"path": "/private/tmp/claude-…", "js": "...", "snap": true, "tab": "local",
    //  "import": ["/path"], "appleMusic": "counts"|"playlists", "onTop": true}

    private func startDebugHook() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(isTestCopy ? "local.uts.debug.test" : "local.uts.debug"), object: nil, queue: .main
        ) { [weak self] n in
            guard let self, let s = n.object as? String, let d = s.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let path = o["path"] as? String, path.hasPrefix("/private/tmp/claude-") else { return }
            if let t = o["tab"] as? String { self.showTab(t) }
            if let ij = o["introjs"] as? String { self.intro.webView?.evaluateJavaScript(ij) }      // click through the intro
            if let on = o["onTop"] as? Bool, on != self.alwaysOnTop { self.toggleOnTop(nil) }
            if let paths = o["import"] as? [String] {
                self.importURLs(paths.map { URL(fileURLWithPath: $0) }) {
                    try? "imported \(self.store.tracks.count)".write(toFile: path, atomically: true, encoding: .utf8)
                }
            }
            if let am = o["appleMusic"] as? String {
                self.importAppleMusic(playlists: am == "playlists", confirm: false)
            }
            if let js = o["spjs"] as? String {
                self.spotify.webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { r in
                    let out: String
                    switch r {
                    case .success(let v): out = "\(v)"
                    case .failure(let e): out = "ERROR \(e)"
                    }
                    try? out.write(toFile: path, atomically: true, encoding: .utf8)
                }
            }
            if let js = o["introjs"] as? String {
                self.intro.webView?.evaluateJavaScript(js) { r, e in try? "\(r ?? e ?? "nothing")".write(toFile: path, atomically: true, encoding: .utf8) }
            }
            if o["keys"] as? Bool == true { self.keyLogPath = path }
            // {"term": true, "type": "ls\r", "termjs": "…"}: open the terminal, type into it, read its screen
            if o["term"] as? Bool == true { self.terminal.show() }
            if let t = o["type"] as? String { self.terminal.type(t) }
            if let js = o["termjs"] as? String {
                self.terminal.webView.evaluateJavaScript(js) { r, e in try? "\(r ?? e ?? "nothing")".write(toFile: path, atomically: true, encoding: .utf8) }
            }
            // {"ipodTest": {"vol": "/private/tmp/claude-…/fake", "albums": [ids]}}: sync into a fake iPod folder
            if let t = o["ipodTest"] as? [String: Any], let vol = t["vol"] as? String, vol.hasPrefix("/private/tmp/claude-") {
                let (items, lists) = self.ipod.plan(.init(albums: t["albums"] as? [String] ?? [], playlists: []))
                let v = URL(fileURLWithPath: vol)
                let old = (try? Data(contentsOf: v.appendingPathComponent("iPod_Control/UnforgettableSound.json")))
                    .flatMap { try? LibraryStore.decoder.decode(IPodSync.Manifest.self, from: $0) }
                let job = IPodSync.Job(volume: v, items: items, lists: lists, old: old)
                DispatchQueue.global().async {
                    let r = (try? job.run()) ?? "FAILED"
                    try? r.write(toFile: path, atomically: true, encoding: .utf8)
                }
            }
            if let js = o["js"] as? String {
                self.local.webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { r in
                    let out: String
                    switch r {
                    case .success(let v): out = "\(v)"
                    case .failure(let e): out = "ERROR \(e)"
                    }
                    try? out.write(toFile: path, atomically: true, encoding: .utf8)
                }
            }
            if o["snap"] as? Bool == true {
                let wv: WKWebView = self.tab == "local" ? self.local.webView : self.spotify.webView
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    wv.takeSnapshot(with: nil) { img, _ in
                        guard let img, let tiff = img.tiffRepresentation,
                              let rep = NSBitmapImageRep(data: tiff),
                              let png = rep.representation(using: .png, properties: [:]) else { return }
                        try? png.write(to: URL(fileURLWithPath: path))
                    }
                }
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.activate(ignoringOtherApps: true)
app.run()
