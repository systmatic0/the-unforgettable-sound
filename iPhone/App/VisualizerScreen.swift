import SwiftUI
import WebKit

/// The Mac app's visualizer, full screen: vis.html runs the same visualizer.js (Shared/),
/// fed the same way, 60 times a second, by the same VizReader (Shared/Visualizer.swift)
/// reading the playing file a second time at the moment being heard. A tap: the next
/// motion (as a click on the Mac); ⋯: icon, motion, colours.
struct VisualizerScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var web = VisWeb()

    var body: some View {
        ZStack(alignment: .top) {
            VisView(web: web).ignoresSafeArea()
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).frame(width: 40, height: 40)
                        .background(.white.opacity(0.12), in: Circle())
                }
                Spacer()
                Menu {
                    Menu("Icon") {
                        ForEach([("alien", "Alien"), ("wizard", "Wizard"), ("hero", "Hero")], id: \.0) { k, n in
                            Button(n) { web.js("setLook({ icon: '\(k)' })") }
                        }
                    }
                    Menu("Motion") {
                        ForEach([("bang", "Headbang"), ("groove", "Groove"), ("float", "Float")], id: \.0) { k, n in
                            Button(n) { web.js("setPref('visMotion', '\(k)')") }
                        }
                    }
                    Menu("Timing: \(web.offset == 0 ? "Normal" : String(format: "%+.2f s", web.offset))") {
                        Button("Sooner (if it lags behind)") { web.offset = min(1, web.offset + 0.05) }
                        Button("Later (if it runs ahead)") { web.offset = max(-1, web.offset - 0.05) }
                        Button("Normal") { web.offset = 0 }
                    }
                    Menu("Colours") {
                        Button("App Colour") { web.js("setPref('visColour', 'mac')") }
                        Button("Rainbow") { web.js("setPref('visColour', 'rainbow')") }
                        ForEach([("#ff383c", "Red"), ("#ff8d28", "Orange"), ("#ffcc00", "Yellow"), ("#34c759", "Green"), ("#00c8b3", "Mint"),
                                 ("#0088ff", "Blue"), ("#8b5cf6", "Purple"), ("#ff2d55", "Pink"), ("#9a9aa0", "Graphite")], id: \.0) { h, n in
                            Button(n) { web.js("setPref('visColour', '\(h)')") }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 40, height: 40)
                        .background(.white.opacity(0.12), in: Circle())
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(.black)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { web.start(library: library, player: player) }
        .onDisappear { web.stop() }
    }
}

/// The page and what feeds it.
@Observable final class VisWeb: NSObject, WKScriptMessageHandlerWithReply {
    @ObservationIgnored let view: WKWebView
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private let reader = VizReader()
    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private weak var player: Player?
    @ObservationIgnored private var sent = ""
    @ObservationIgnored private var sentAt = Date.distantPast
    /// Timing (⋯ menu): seconds the picture is moved earlier (+) or later (−), set by ear.
    var offset = UserDefaults.standard.double(forKey: "visOffset") {
        didSet { UserDefaults.standard.set(offset, forKey: "visOffset") }
    }

    override init() {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        // Served as uts://app/…, one origin: the visualizer reads its icon's pixels (a file:// page may not).
        c.setURLSchemeHandler(BundleFiles(), forURLScheme: "uts")
        view = WKWebView(frame: .zero, configuration: c)
        super.init()
        c.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "uts")
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.load(URLRequest(url: URL(string: "uts://app/vis.html")!))
    }

    func js(_ s: String) { view.evaluateJavaScript(s) }

    func start(library: Library, player: Player) {
        self.library = library
        self.player = player
        let tint = UITraitCollection(userInterfaceStyle: .dark)
        let c = UIColor(Theme.accent).resolvedColor(with: tint)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: nil)
        js(String(format: "window.UTS.tint && UTS.tint('#%02x%02x%02x')", Int(r * 255), Int(g * 255), Int(b * 255)))
        UIApplication.shared.isIdleTimerDisabled = true            // the screen stays on while it's watched
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link?.add(to: .main, forMode: .common)
        // Playing on the Mac: its frames come over the Wi-Fi (the song may not be on this iPhone).
        player.remote.onViz = { [weak self, weak player] b64 in
            guard let self, player?.onMac == true else { return }
            self.js("UTS.vizFrame('\(b64)')")
        }
        player.remote.wantViz = true
        #if DEBUG
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.view.evaluateJavaScript("JSON.stringify({err: window.__errs, note: document.querySelector('.vis-note')?.textContent, hidden: document.querySelector('#vis')?.hidden, w: innerWidth, gl: !!document.createElement('canvas').getContext('webgl2')})") { r, e in
                try? "\(r ?? e ?? "nothing")".write(to: Library.docs.appendingPathComponent("vis-debug.txt"), atomically: true, encoding: .utf8)
            }
        }
        #endif
    }

    func stop() {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "uts", contentWorld: .page)
        link?.invalidate()
        link = nil
        player?.remote.wantViz = false
        player?.remote.onViz = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    @objc private func tick() {
        guard let player, let library else { return }
        let t = player.current
        // AVPlayer's time is already what's heard (it allows for the headphones), but a frame is
        // made, sent and drawn a few screen frames later: look that far ahead, plus the user's Timing.
        let pos = player.onMac ? player.exactPosition : player.exactPosition + 0.06 + offset
        // The song and where it is, when that changes (the page counts on from there).
        let state = "\(t?.id ?? "")|\(player.isPlaying)"
        if state != sent || Date().timeIntervalSince(sentAt) > 2 {
            sent = state
            sentAt = Date()
            let o: [String: Any] = ["id": t?.id ?? NSNull(), "aid": t?.albumID ?? "", "playing": player.isPlaying, "pos": pos]
            if let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) {
                js("window.UTS.song && UTS.song(\(s))")
            }
        }
        guard player.isPlaying, !player.onMac, let t, let url = library.url(t) else { return }     // (on the Mac: its frames)
        reader.frame(url, at: pos) { [weak self] b64 in
            DispatchQueue.main.async { self?.js("UTS.vizFrame('\(b64)')") }
        }
    }

    // The page asks for a song's beats (the head nods to them).
    func userContentController(_ uc: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard let b = m.body as? [String: Any], b["cmd"] as? String == "beats", let id = b["id"] as? String,
              let t = library?.tracks[id], let u = library?.url(t) else { replyHandler(nil, nil); return }
        Task.detached(priority: .userInitiated) {
            let r = Beats.find(u)
            await MainActor.run { replyHandler(r.map { ["bpm": $0.bpm, "times": $0.times, "strength": $0.strength] as [String: Any] }, nil) }
        }
    }
}

/// The app's own files (vis.html, visualizer.js, the icons) at uts://app/<name>.
final class BundleFiles: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let name = task.request.url?.lastPathComponent ?? ""
        guard let u = Bundle.main.url(forResource: name, withExtension: nil), let d = try? Data(contentsOf: u) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let types = ["html": "text/html", "js": "text/javascript", "svg": "image/svg+xml"]
        task.didReceive(HTTPURLResponse(url: task.request.url!, statusCode: 200, httpVersion: nil,
                                        headerFields: ["Content-Type": types[u.pathExtension] ?? "application/octet-stream"])!)
        task.didReceive(d)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

struct VisView: UIViewRepresentable {
    var web: VisWeb
    func makeUIView(context: Context) -> WKWebView { web.view }
    func updateUIView(_ v: WKWebView, context: Context) {}
}
