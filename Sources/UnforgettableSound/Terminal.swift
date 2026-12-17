import AppKit
import Darwin
import WebKit

/// The terminal panel: drops down over the top of the window with the key left of 1
/// (ˇ on the Estonian layout, ` on US keyboards) and goes away with it again.
/// Your login shell runs in a pseudo-terminal (so full-screen programs like `claude`,
/// vim or top work); xterm.js in web/terminal/ draws it. The shell keeps running while
/// the panel is hidden; it ends when the app quits.
final class TerminalController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    unowned let app: AppDelegate
    let panel = NSVisualEffectView()
    private(set) var webView: WKWebView!
    private(set) var shown = false

    private var master: Int32 = -1
    private var pid: pid_t = 0
    private var reader: DispatchSourceRead?
    private var size = (cols: 100, rows: 30)
    private var pageReady = false
    // Output gathered off the main thread and handed to the page at most ~120 times a second.
    private let ioQueue = DispatchQueue(label: "uts.terminal.io")
    private var outBuffer = Data()
    private var flushScheduled = false

    init(app: AppDelegate) {
        self.app = app
        super.init()
        panel.material = .hudWindow
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.wantsLayer = true
        panel.layer?.shadowOpacity = 0.5
        panel.isHidden = true

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "term")
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .clear
        webView.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            webView.topAnchor.constraint(equalTo: panel.topAnchor, constant: 22),   // clear of the window buttons
            webView.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
        ])
        let dir = LocalController.webRootURL.appendingPathComponent("terminal")
        webView.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
    }

    // MARK: Showing

    func toggle() { shown ? hide() : show() }

    func show() {
        guard !shown else { return }
        shown = true
        if pid == 0 && pageReady { spawn() }
        panel.isHidden = false
        panel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
        app.window.makeFirstResponder(webView)
        webView.evaluateJavaScript("T.accent('\(app.tintHex())'); T.focus()")
    }

    func hide() {
        guard shown else { return }
        shown = false
        webView.evaluateJavaScript("T.blur()")
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.1; panel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in
            guard let self, !self.shown else { return }
            self.panel.isHidden = true
        })
        app.focusPage()
    }

    /// Types text into the shell as if from the keyboard.
    func type(_ s: String) { write(Data(s.utf8)) }

    // MARK: Page -> Swift

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let t = m["t"] as? String else { return }
        switch t {
        case "ready":
            pageReady = true
            setSize(m)
            if shown && pid == 0 { spawn() }
        case "in":
            guard let d = m["d"] as? String else { return }
            write(m["bin"] as? Bool == true ? Data(d.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }) : Data(d.utf8))
        case "size":
            setSize(m)
        case "restart":
            if pid == 0 { spawn() }
        case "open":
            if let s = m["url"] as? String, let u = URL(string: s) { NSWorkspace.shared.open(u) }
        default: break
        }
    }

    /// ⌘R reloads the page: start a new shell then too, as the old screen is gone.
    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) {
        if pageReady { pageReady = false; stop() }
    }

    private func setSize(_ m: [String: Any]) {
        guard let c = m["cols"] as? Int, let r = m["rows"] as? Int, c > 0, r > 0 else { return }
        size = (c, r)
        guard master >= 0 else { return }
        var ws = winsize(ws_row: UInt16(r), ws_col: UInt16(c), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &ws)
    }

    // MARK: The shell

    private func spawn() {
        let shell: String = {
            if let pw = getpwuid(getuid()), let s = pw.pointee.pw_shell, let str = String(validatingUTF8: s),
               FileManager.default.isExecutableFile(atPath: str) { return str }
            return "/bin/zsh"
        }()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // It starts inside the app itself (The Unforgettable Sound.app), wherever it was put.
        let start = Bundle.main.bundleURL.path
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "UnforgettableSound"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["SHELL"] = shell
        env["HOME"] = home
        env["PWD"] = start
        for k in ["__CFBundleIdentifier", "XPC_SERVICE_NAME", "XPC_FLAGS"] { env[k] = nil }

        // Everything the child needs is made before fork: after it, only exec.
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("-" + (shell as NSString).lastPathComponent), nil]   // "-zsh": a login shell
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let path = strdup(shell), dir = strdup(start)
        defer { (argv + envp).forEach { free($0) }; free(path); free(dir) }

        var ws = winsize(ws_row: UInt16(size.rows), ws_col: UInt16(size.cols), ws_xpixel: 0, ws_ypixel: 0)
        var fd: Int32 = -1
        let child = forkpty(&fd, nil, nil, &ws)
        if child == 0 {
            // The app ignores some signals (SIGPIPE); a shell must start with the defaults.
            for s in 1..<NSIG { signal(s, SIG_DFL) }
            var none = sigset_t(); sigemptyset(&none); sigprocmask(SIG_SETMASK, &none, nil)
            chdir(dir)
            execve(path, argv, envp)
            _exit(127)
        }
        guard child > 0 else {
            webView.evaluateJavaScript("T.exited(-1)")
            return
        }
        pid = child
        master = fd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        src.setEventHandler { [weak self] in self?.readOutput(fd) }
        src.setCancelHandler { close(fd) }
        reader = src
        src.resume()
    }

    private func readOutput(_ fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 65536)
        let n = read(fd, &buf, buf.count)
        if n > 0 {
            outBuffer.append(buf, count: n)
            if !flushScheduled {
                flushScheduled = true
                ioQueue.asyncAfter(deadline: .now() + .milliseconds(8)) { [weak self] in self?.flush() }
            }
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {   // the shell has ended (EIO)
            reader?.cancel()        // (on this queue, as reader is set before it resumes)
            flush()
            let p = pid
            DispatchQueue.main.async { [weak self] in self?.ended(p) }
        }
    }

    private func flush() {
        flushScheduled = false
        guard !outBuffer.isEmpty else { return }
        let b64 = outBuffer.base64EncodedString()
        outBuffer.removeAll(keepingCapacity: true)
        DispatchQueue.main.async { [weak self] in self?.webView.evaluateJavaScript("T.write('\(b64)')") }
    }

    private func ended(_ p: pid_t) {
        guard pid != 0, p == pid else { return }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        cleanup()
        webView.evaluateJavaScript("T.exited(\(code))")
    }

    private func cleanup() {
        reader?.cancel()
        reader = nil
        master = -1
        pid = 0
    }

    private func write(_ data: Data) {
        guard master >= 0 else { return }
        let fd = master
        ioQueue.async {
            data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                    if n > 0 { off += n } else if errno != EINTR && errno != EAGAIN { break }
                }
            }
        }
    }

    /// Hangs up the shell (and what it runs), as closing a Terminal window does.
    func stop() {
        guard pid != 0 else { return }
        let p = pid
        kill(-p, SIGHUP)            // its whole process group
        kill(p, SIGHUP)
        cleanup()
        DispatchQueue.global().async { var s: Int32 = 0; waitpid(p, &s, 0) }
    }
}
