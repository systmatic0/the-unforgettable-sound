import WebKit

/// An artist's photos from its Photos page on last.fm (the artist page's gallery).
/// Last.fm's API gives apps no artist photos, and its pages only open in a real
/// browser, so the page is opened in a hidden web view, like Safari would, and the
/// photos are read from it. One page at a time.
@MainActor
final class LastfmPhotos: NSObject, WKNavigationDelegate {
    private var web: WKWebView?
    private var busy = false
    private var waiting: [(URL, Int, ([String]) -> Void)] = []
    private var cache: [String: [String]] = [:]

    /// Photo URLs (large) for an artist's last.fm address, from its first `pages` Photos pages.
    func photos(artistURL: String, pages: Int = 2) async -> [String] {
        if let c = cache[artistURL] { return c }
        guard let base = URL(string: artistURL) else { return [] }
        var all: [String] = []
        for p in 1...pages {
            guard var c = URLComponents(url: base.appendingPathComponent("+images"), resolvingAgainstBaseURL: false) else { break }
            if p > 1 { c.queryItems = [URLQueryItem(name: "page", value: String(p))] }
            let got = await withCheckedContinuation { (k: CheckedContinuation<[String], Never>) in
                waiting.append((c.url!, p, { k.resume(returning: $0) }))
                next()
            }
            all += got.filter { !all.contains($0) }
            if got.isEmpty { break }
        }
        if !all.isEmpty { cache[artistURL] = all }
        return all
    }

    private func next() {
        guard !busy, !waiting.isEmpty else { return }
        busy = true
        let (url, _, done) = waiting.removeFirst()
        if web == nil {
            web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 900))
            web?.customUserAgent = nil
        }
        web!.load(URLRequest(url: url))
        // Ask the page for its photos every half second (the browser check, if
        // any, finishes and brings the real page by itself), for up to 20 s.
        var tries = 0
        func look() {
            tries += 1
            web!.evaluateJavaScript("""
                (() => {
                  if (!/\\/\\+images/.test(location.pathname)) return null;
                  const imgs = [...document.querySelectorAll('.image-list-item img, .image-list img')].map((i) => i.src).filter(Boolean);
                  return imgs.length || document.querySelector('.image-list, .no-data-message, .error-page') ? imgs : null;
                })()
                """) { [weak self] r, _ in
                guard let self else { return }
                if let imgs = r as? [String] {
                    // a thumbnail's address with its size swapped for a large one
                    let big = imgs.map { $0.replacingOccurrences(of: #"/i/u/[^/]+/"#, with: "/i/u/770x0/", options: .regularExpression) }
                    self.finish(done, big)
                } else if tries < 40 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { look() }
                } else {
                    self.finish(done, [])
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { look() }
    }

    private func finish(_ done: ([String]) -> Void, _ imgs: [String]) {
        done(imgs)
        busy = false
        web?.stopLoading()
        next()
    }
}
