import AppKit
import WebKit

/// The first start (web/intro.html): the desktop dims, a light opens into the shape of the
/// app's window, and you choose your colour and icon, and (once per library) where play
/// counts start. Once on each Mac; Settings plays it again.
final class Intro: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static var seen: Bool {
        get { UserDefaults.standard.bool(forKey: "introSeen") }
        set { UserDefaults.standard.set(newValue, forKey: "introSeen") }
    }

    private final class Overlay: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }
    private unowned let app: AppDelegate
    private var overlay: Overlay?
    private(set) var webView: WKWebView?
    private var ready = false
    var showing: Bool { overlay != nil }

    init(app: AppDelegate) { self.app = app }

    func show() {
        guard overlay == nil, let screen = app.window.screen ?? NSScreen.main else { app.window.alphaValue = 1; return }
        let area = screen.frame
        // The window the light opens into: the app's own, or a middling one when that's small.
        var card = app.window.frame
        if card.width < 700 || card.height < 620 || !screen.visibleFrame.insetBy(dx: -2, dy: -2).contains(card) {
            let s = NSSize(width: min(1040, area.width - 80), height: min(760, area.height - 120))
            card = NSRect(x: area.midX - s.width / 2, y: area.midY - s.height / 2, width: s.width, height: s.height)
        }

        let w = Overlay(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        w.hidesOnDeactivate = true                // another app: it's out of the way until you're back
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.setFrame(area, display: false)

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(app.local, forURLScheme: "uts")
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(self, name: "intro")
        let v = WKWebView(frame: NSRect(origin: .zero, size: area.size), configuration: config)
        v.navigationDelegate = self
        v.autoresizingMask = [.width, .height]
        v.underPageBackgroundColor = .clear
        v.setValue(false, forKey: "drawsBackground")
        w.contentView = v

        var c = URLComponents(string: "uts://app/intro.html")!
        c.queryItems = [
            .init(name: "x", value: "\(card.minX - area.minX)"), .init(name: "y", value: "\(area.maxY - card.maxY)"),
            .init(name: "w", value: "\(card.width)"), .init(name: "h", value: "\(card.height)"),
            .init(name: "mac", value: app.macTintHex()), .init(name: "colour", value: app.lookColour),
            .init(name: "icon", value: app.lookIcon ?? ""), .init(name: "again", value: Self.seen ? "1" : "0"),
            .init(name: "counts", value: app.store.countStart == nil ? "1" : "0"),      // where play counts start: not chosen yet
            // The first start: your music folder (an empty library) and Spotify (not decided yet).
            .init(name: "music", value: !Self.seen && app.store.tracks.isEmpty ? "1" : "0"),
            .init(name: "spotify", value: !Self.seen && UserDefaults.standard.object(forKey: "spotifyChosen") == nil ? "1" : "0"),
            // no sound over music
            .init(name: "quiet", value: app.player.muted || app.player.isPlaying || app.spotify.isPlaying || app.spotify.resumeOnLoad ? "1" : "0"),
        ]
        ready = false
        overlay = w
        webView = v
        v.load(URLRequest(url: c.url!))
        app.window.alphaValue = 0
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(v)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if let self, self.overlay === w, !self.ready { self.close() }      // the page didn't come: just the app
        }
    }

    private func reveal() {
        app.window.makeKeyAndOrderFront(nil)
        overlay?.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.4; app.window.animator().alphaValue = 1 }
        let w = overlay
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if let self, self.overlay === w { self.close() }
        }
    }
    private func close() {
        guard let w = overlay else { return }
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "intro")
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        overlay = nil
        webView = nil
        w.orderOut(nil)
        app.window.alphaValue = 1
        app.window.makeKeyAndOrderFront(nil)
    }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let b = message.body as? [String: Any], let cmd = b["cmd"] as? String else { return }
        switch cmd {
        case "ready": ready = true
        case "chooseFolder": chooseFolder()
        case "lastfmLogin":
            Task { @MainActor in
                await app.scrobbler.connect()           // opens Last.fm in the browser; returns once allowed (or not)
                let s = app.scrobbler.state
                let ok = s["connected"] as? Bool == true
                if ok { NSApp.activate(ignoringOtherApps: true) }      // back from the browser
                js("introLastfm", ["ok": ok, "user": s["user"] as? String ?? "", "problem": s["problem"] as? String ?? ""])
            }
        case "lastfmCancel": app.scrobbler.cancelConnect()
        case "done":
            Self.seen = true
            app.setLook(colour: b["colour"] as? String, icon: b["icon"] as? String)
            if let s = b["scrobble"] as? Bool { app.scrobbler.scrobbling = s }
            let sp = b["spotify"] as? String ?? ""
            if !sp.isEmpty {
                UserDefaults.standard.set(true, forKey: "spotifyChosen")
                app.spotifyOn = sp == "login"
                if sp == "off" { app.spotify.webView.load(URLRequest(url: URL(string: "about:blank")!)) }
            }
            reveal()
            let c = b["counts"] as? String ?? ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [app] in       // once the app is there
                if !c.isEmpty { app.startCounts(from: c) }
                if sp == "login" { app.showTab("spotify"); app.spotify.logIn() }
            }
        case "cancel": reveal()
        case "closed": close()
        default: break
        }
    }
    /// Tells the page something: window[fn](arg).
    private func js(_ fn: String, _ arg: Any) {
        guard let d = try? JSONSerialization.data(withJSONObject: arg), let s = String(data: d, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.\(fn) && window.\(fn)(\(s))")
    }

    /// The music folder: the songs in it are added (they stay where they are), while the intro goes on.
    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.allowsMultipleSelection = false
        p.prompt = "Use This Folder"
        p.message = "Choose the folder your music is in. The files stay where they are."
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
        if let o = overlay { p.level = NSWindow.Level(rawValue: o.level.rawValue + 1) }      // above the intro
        p.begin { [weak self] r in
            guard let self, r == .OK, let u = p.url else { return }
            UserDefaults.standard.set(u.path, forKey: "musicFolder")
            self.app.importURLs([u])
            self.overlay?.makeKeyAndOrderFront(nil)
            self.js("introFolder", ["name": u.lastPathComponent])
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { close() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { close() }
}
