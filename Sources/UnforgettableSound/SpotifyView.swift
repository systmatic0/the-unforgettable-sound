import AppKit
import WebKit

/// The Spotify section: open.spotify.com with the Winamp skin from
/// spotify-css/ (the same files the Chrome extension uses).
final class SpotifyController: NSObject, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    unowned let app: AppDelegate
    var webView: WKWebView!
    static let startURL = URL(string: "https://open.spotify.com/")!

    /// spotify-css/ while developing, else the copy inside the app.
    let cssDir: String = {
        if let p = Bundle.main.object(forInfoDictionaryKey: "SpotifyCSSDir") as? String,
           FileManager.default.fileExists(atPath: p + "/custom.css") { return p }
        return Bundle.main.resourceURL!.appendingPathComponent("spotify").path
    }()

    var cssEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "cssEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "cssEnabled") }
    }

    private(set) var isPlaying = false
    /// Spotify was playing when the app quit: press play once its player is ready.
    var resumeOnLoad = false
    private(set) var title = ""
    /// The playing song's Spotify URI ("spotify:track:…"), when known.
    private(set) var uri: String?

    init(app: AppDelegate) {
        self.app = app
        super.init()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()                       // stays logged in
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.isElementFullscreenEnabled = true
        // This page works while out of sight (the local library is in front): don't slow or suspend it.
        config.preferences.inactiveSchedulingPolicy = .none
        for (set, key) in [("_setHiddenPageDOMTimerThrottlingEnabled:", "hiddenPageDOMTimerThrottlingEnabled"),
                           ("_setPageVisibilityBasedProcessSuppressionEnabled:", "pageVisibilityBasedProcessSuppressionEnabled")]
        where config.preferences.responds(to: NSSelectorFromString(set)) {
            config.preferences.setValue(false, forKey: key)
        }
        config.userContentController.add(self, name: "app")
        installUserScripts(config.userContentController)

        webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        watchHealth()
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        webView.underPageBackgroundColor = .clear
        if app.spotifyOn { webView.load(URLRequest(url: Self.startURL)) }       // (off: nothing until you log in)
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.pollState() }
    }

    func installUserScripts(_ ucc: WKUserContentController? = nil) {
        let ucc = ucc ?? webView.configuration.userContentController
        ucc.removeAllUserScripts()
        func add(_ src: String, _ time: WKUserScriptInjectionTime) {
            ucc.addUserScript(WKUserScript(source: src, injectionTime: time, forMainFrameOnly: true))
        }
        add("document.documentElement.toggleAttribute('data-wa-mini', \(app.alwaysOnTop));", .atDocumentStart)

        // In this app the shared play bar (local webview, bottom strip) replaces
        // Spotify's own player bar. No album colours: one fixed theme.
        let css = cssEnabled ? ((try? String(contentsOfFile: cssDir + "/custom.css", encoding: .utf8)) ?? "") + Self.inAppCSS : ""
        add("""
        (() => {
          const css = \(json([css]))[0];
          if (!css || location.hostname !== 'open.spotify.com') return;   // never skin login pages
          const put = () => {
            if (document.getElementById('spotify-mini-css')) return;
            const s = document.createElement('style');
            s.id = 'spotify-mini-css';
            s.textContent = css;
            (document.head || document.documentElement).appendChild(s);
          };
          put();
          document.addEventListener('DOMContentLoaded', put);
          new MutationObserver(() => {     // keep our sheet last so it wins ties
            const s = document.getElementById('spotify-mini-css');
            if (!s) put();
            else if (document.head && s !== document.head.lastElementChild) document.head.appendChild(s);
          }).observe(document.documentElement, { childList: true, subtree: true });
        })();
        """, .atDocumentStart)

        if cssEnabled {         // shared with the Chrome extension
            for name in ["lyrics.js", "no-song-menu.js", "queue-duration.js"] {
                guard let src = try? String(contentsOfFile: cssDir + "/" + name, encoding: .utf8) else { continue }
                add("if (location.hostname === 'open.spotify.com') {\n\(src)\n}", .atDocumentEnd)
            }
        }
        // App only: open on a list of your playlists (web/spotify-playlists.js).
        // With the skin off it adds nothing to Spotify's page ("headless"): it only
        // reads your library for the local one and opens or plays what's picked there.
        if let src = try? String(contentsOf: LocalController.webRootURL.appendingPathComponent("spotify-playlists.js"), encoding: .utf8) {
            add("window.__utsHeadless = \(!cssEnabled);\n" + src, .atDocumentEnd)
        }

        // html[data-wa-playing] while audio plays (drives the skin's animations),
        // and tell the app so it can pause the local player.
        add("""
        (() => {
          const media = new Set();
          window.__utsMedia = media;      // Spotify's audio element(s): the exact position, for the play bar
          const origPlay = HTMLMediaElement.prototype.play;
          HTMLMediaElement.prototype.play = function (...a) { media.add(this); return origPlay.apply(this, a); };
          const update = () => {
            const ms = navigator.mediaSession && navigator.mediaSession.playbackState;
            let on = ms === 'playing';
            if (!on) for (const m of media) if (!m.paused && !m.ended) { on = true; break; }
            document.querySelectorAll('audio,video').forEach((m) => { if (!m.paused && !m.ended) on = true; });
            const root = document.documentElement;
            if (on !== root.hasAttribute('data-wa-playing')) {
              root.toggleAttribute('data-wa-playing', on);
              window.webkit.messageHandlers.app.postMessage({ playing: on });
            }
          };
          ['play', 'playing', 'pause', 'ended'].forEach((ev) => document.addEventListener(ev, update, true));
          setInterval(update, 500);
        })();
        """, .atDocumentStart)

        // Spotify Canvas (the looping video some songs have), for the details page.
        // Spotify only fetches it for its Now Playing panel, which would replace
        // the queue panel, so ask for it the same way: the playing track from its
        // player-state responses, Spotify's own request headers, and the canvas
        // query's id read from its code. window.__utsCanvas() = the video URL or ''.
        add("""
        (() => {
          if (location.hostname !== 'open.spotify.com') return;
          let hdr = null, hash = null, uri = '', device = '';
          const cv = new Map();                       // track URI → video URL ('' = none)
          const origFetch = window.fetch;
          window.fetch = function (...a) {
            const p = origFetch.apply(this, a);
            try {
              const u = String(a[0]?.url || a[0]);
              // this web player's Connect device id (to play songs on it)
              const dm = u.match(/\\/track-playback\\/v1\\/devices\\/([^/?]+)/) || u.match(/\\/connect-state\\/v1\\/devices\\/hobs_([^/?]+)/);
              if (dm) device = dm[1];
              if (u.includes('/pathfinder/')) {
                const h = new Headers(a[1]?.headers || (a[0] instanceof Request ? a[0].headers : undefined));
                if (h.get('authorization')) hdr = {
                  authorization: h.get('authorization'), 'client-token': h.get('client-token') || '',
                  'app-platform': h.get('app-platform') || 'WebPlayer', 'spotify-app-version': h.get('spotify-app-version') || '',
                };
              } else if (/\\/track-playback\\/v1\\/devices\\/[^/]+\\/state/.test(u)) {
                p.then((r) => r.clone().json()).then((j) => {
                  const sm = j.state_machine, i = j.updated_state_ref?.state_index;
                  const t = sm?.tracks?.[sm?.states?.[i]?.track]?.metadata?.uri;
                  if (t) setTrack(t);
                }).catch(() => {});
              }
            } catch (e) {}
            return p;
          };
          async function findHash() {
            const js = [...new Set(performance.getEntriesByType('resource').map((e) => e.name).filter((n) => /\\.js(\\?|$)/.test(n)))]
              .sort((a, b) => b.includes('web-player') - a.includes('web-player'));
            for (const s of js) {
              try {
                const m = (await (await origFetch(s)).text()).match(/["']canvas["']\\s*,\\s*["']query["']\\s*,\\s*["']([0-9a-f]{64})["']/);
                if (m) return m[1];
              } catch (e) {}
            }
            return null;
          }
          async function setTrack(t) {
            if (t === uri) return;
            uri = t;
            if (cv.has(t) || !t.startsWith('spotify:track:')) return;
            cv.set(t, '');
            for (let k = 0; !hdr && k < 20; k++) await new Promise((r) => setTimeout(r, 500));
            hash = hash || await findHash();
            if (!hdr || !hash) { cv.delete(t); if (uri === t) uri = ''; return; }
            try {
              const r = await origFetch('https://api-partner.spotify.com/pathfinder/v2/query', {
                method: 'POST',
                headers: { ...hdr, 'content-type': 'application/json;charset=UTF-8', accept: 'application/json' },
                body: JSON.stringify({ variables: { trackUri: t }, operationName: 'canvas',
                  extensions: { persistedQuery: { version: 1, sha256Hash: hash } } }),
              });
              if (!r.ok) throw new Error(r.status);
              const c = (await r.json())?.data?.trackUnion?.canvas;
              cv.set(t, c && /^VIDEO/.test(c.type || '') && c.url ? c.url : '');
            } catch (e) { cv.delete(t); if (uri === t) uri = ''; }   // try again on the next state update
          }
          window.__utsCanvas = () => cv.get(uri) || '';
          window.__utsUri = () => uri;

          // Spotify's own queries (the ones its web player sends), by name: their
          // ids are read from its code, the same way as the canvas query above.
          const ops = {}, readJS = new Set();
          async function opHash(name) {
            if (ops[name]) return ops[name];
            const js = [...new Set(performance.getEntriesByType('resource').map((e) => e.name).filter((n) => /\\.js(\\?|$)/.test(n)))];
            for (const s of js) {
              if (readJS.has(s)) continue;
              readJS.add(s);
              try {
                const t = await (await origFetch(s)).text();
                for (const m of t.matchAll(/["']([A-Za-z0-9]+)["']\\s*,\\s*["'](?:query|mutation)["']\\s*,\\s*["']([0-9a-f]{64})["']/g)) ops[m[1]] = ops[m[1]] || m[2];
              } catch (e) {}
              if (ops[name]) break;
            }
            return ops[name];
          }
          // The sign-in Spotify's requests carry lasts about an hour, and this page
          // makes none while it sits hidden: when it has run out (401), let the page
          // load something (Spotify renews its sign-in first) and take the new one.
          async function renewSignIn() {
            const old = hdr?.authorization;
            history.pushState({}, '', location.pathname === '/' ? '/search' : '/');
            dispatchEvent(new PopStateEvent('popstate', { state: {} }));
            for (let k = 0; k < 60 && (!hdr || hdr.authorization === old); k++) await new Promise((r) => setTimeout(r, 250));
            return !!hdr && hdr.authorization !== old;
          }
          async function pf(name, variables, again = true) {
            for (let k = 0; !hdr && k < 20; k++) await new Promise((r) => setTimeout(r, 500));
            if (!hdr) throw new Error('Spotify isn’t signed in');
            const h = await opHash(name);
            if (!h) throw new Error('Spotify’s ' + name + ' isn’t available');
            const r = await origFetch('https://api-partner.spotify.com/pathfinder/v2/query', {
              method: 'POST',
              headers: { ...hdr, 'content-type': 'application/json;charset=UTF-8', accept: 'application/json' },
              body: JSON.stringify({ variables, operationName: name, extensions: { persistedQuery: { version: 1, sha256Hash: h } } }),
            });
            if (r.status === 401 && again && await renewSignIn()) return pf(name, variables, false);
            if (!r.ok) throw new Error('Spotify answered ' + r.status);
            return r.json();
          }
          window.__utsPF = pf;

          // For the local page (SpotifyController.api): search Spotify and play
          // a list of songs, through Spotify's Web API with the web player's own
          // sign-in. Nothing in your Spotify library is changed.
          async function web(method, path, body, again = true) {
            for (let k = 0; !hdr && k < 20; k++) await new Promise((r) => setTimeout(r, 500));
            if (!hdr) throw new Error('Spotify isn’t signed in');
            const r = await origFetch('https://api.spotify.com/v1' + path, {
              method, headers: { authorization: hdr.authorization, 'content-type': 'application/json' },
              body: body ? JSON.stringify(body) : undefined,
            });
            if (r.status === 401 && again && await renewSignIn()) return web(method, path, body, false);
            if (!r.ok) throw new Error('Spotify answered ' + r.status);
            const t = await r.text();
            return t ? JSON.parse(t) : null;
          }
          const pic = (imgs) => {          // the smallest cover at least 160px wide
            const l = (imgs || []).filter((i) => i && i.url).sort((a, b) => (a.width || 640) - (b.width || 640));
            return (l.find((i) => (i.width || 640) >= 160) || l[l.length - 1])?.url || '';
          };
          const names = (l) => (l || []).map((x) => x.name).join(', ');
          async function findDevice() {
            const j = await web('GET', '/me/player/devices');
            const wp = (j?.devices || []).filter((d) => /web player/i.test(d.name || ''));
            return (wp.find((d) => d.is_active) || wp[0])?.id || '';
          }
          // Spotify's own player in this page: the object its buttons call (play, pause,
          // addToQueue, getState; _harmony: its connection). Found through React's tree.
          let own = null, startNo = 0, startLine = Promise.resolve();
          function player() {
            if (own) return own;
            const el = document.querySelector('[data-testid="control-button-playpause"]');
            const key = el && Object.keys(el).find((k) => k.startsWith('__reactFiber$'));
            const seen = new Set(), skip = ['return', 'child', 'sibling', 'alternate', 'stateNode', '_owner'];
            const look = (o, depth) => {
              if (own || !o || typeof o !== 'object' || seen.has(o) || depth > 4 || seen.size > 60000 || o instanceof Node || o === window) return;
              seen.add(o);
              try {
                if (typeof o.play === 'function' && typeof o.skipToNext === 'function' && typeof o.addToQueue === 'function' && typeof o.getState === 'function') { own = o; return; }
                const vs = o instanceof Map ? [...o.values()] : Object.keys(o).filter((k) => !skip.includes(k)).map((k) => o[k]);
                for (const v of vs.slice(0, 150)) look(v, depth + 1);
              } catch (e) {}
            };
            for (let f = key && el[key]; f && !own; f = f.return) { look(f.memoizedProps, 0); look(f.memoizedState, 0); }
            return own;
          }
          // It gave up (its connection was dropped, the Mac slept…): from then on it refuses
          // every play until the page is loaded again.
          const dead = () => { const h = player()?._harmony; return !!h && (h._localPlayerEnabled === false || !h._streamer); };
          async function ready(ms) {
            for (let t = 0; t < ms && (!player() || dead()); t += 250) await new Promise((r) => setTimeout(r, 250));
            return !!player() && !dead();
          }
          const within = (p, ms) => Promise.race([p, new Promise((_, no) => setTimeout(() => no(new Error('Spotify didn’t answer')), ms))]);
          // Playing on another device (the Spotify app, a phone): bring it here first.
          async function here() {
            const h = player()._harmony;
            const remote = [...document.querySelectorAll('button')].some((b) => /^playing on /i.test((b.textContent || '').trim()));
            if (remote && h?.transfer) await within(h.transfer('@local', { paused: true }), 5000).catch(() => {});
          }
          // Songs, albums, artists and playlists anywhere in a query's answer
          // (found by their type, so small changes in Spotify's answers don't matter).
          const pic2 = (l) => pic((l || []).map((x) => ({ url: x.url, width: x.width })));
          // The first value deeper in o that test() returns (covers, lengths: their
          // place differs between Spotify's queries).
          function deep(o, test, depth = 0) {
            if (!o || typeof o !== 'object' || depth > 7) return undefined;
            const r = test(o);
            if (r !== undefined) return r;
            for (const k in o) { const v = deep(o[k], test, depth + 1); if (v !== undefined) return v; }
            return undefined;
          }
          const anyPic = (o) => pic2(deep(o, (x) => Array.isArray(x.sources) && x.sources.some((y) => y?.url) ? x.sources : undefined) || []);
          const anyMs = (o) => deep(o, (x) => typeof x.totalMilliseconds === 'number' ? x.totalMilliseconds : typeof x.milliseconds === 'number' ? x.milliseconds : undefined) || 0;
          const isDate = (x) => (typeof x.isoString === 'string' && /^\\d{4}/.test(x.isoString) ? x.isoString
            : typeof x.year === 'number' && x.year > 1800 ? String(x.year) : undefined);
          const songOf = (d) => ({
            uri: d.uri, ti: d.name || '',
            ar: (d.artists?.items || []).map((x) => x.profile?.name).filter(Boolean).join(', '),
            al: d.albumOfTrack?.name || '', alu: d.albumOfTrack?.uri || '', art: anyPic(d.albumOfTrack) || anyPic(d),
            du: anyMs(d.trackDuration || d.duration || d) / 1000,
            // the year: its album's release date
            y: parseInt((deep(d.albumOfTrack, isDate) || deep(d, isDate))?.slice(0, 4), 10) || 0,
            ...(d.playability && d.playability.playable === false ? { off: d.playability.reason || 'unavailable' } : {}),
          });
          function walk(o, out, depth = 0) {
            if (!o || typeof o !== 'object' || depth > 14) return;
            if (Array.isArray(o)) { for (const x of o) walk(x, out, depth + 1); return; }
            // a song in Liked Songs: { _uri, data: { __typename: 'Track', … } }
            if (typeof o._uri === 'string' && o.data && typeof o.data === 'object' && !o.data.uri) o.data.uri = o._uri;
            const t = o.__typename;
            if (typeof o.uri === 'string' && out[t] && !out.seen.has(o.uri)) {
              out.seen.add(o.uri);
              out[t].push(o);
              if (t === 'Track') return;
            }
            for (const k in o) walk(o[k], out, depth + 1);
          }
          const found = (o) => { const out = { Track: [], Album: [], Artist: [], Playlist: [], seen: new Set() }; walk(o, out); return out; };
          // 100 songs of a playlist (or of Spotify's Liked Songs) from offset;
          // more: there may be more after them.
          async function listPage(uri, offset) {
            const type = uri.split(':')[1];
            if (type === 'album') {
              const j = await pf('getAlbum', { uri, locale: '', offset, limit: 100 });
              const al = j?.data?.albumUnion, art = anyPic(al?.coverArt);
              // an album's songs come as { track: { uri, name, … } }, without a __typename, album or year
              const page = al?.tracksV2 || al?.tracks;
              const own = (page?.items || []).map((x) => x?.track).filter((x) => /^spotify:track:/.test(x?.uri || ''));
              const y = parseInt(deep(al?.date, isDate)?.slice(0, 4), 10) || 0;
              const tracks = (own.length ? own : found(page || al).Track).map(songOf)
                .map((t) => ({ ...t, al: t.al || al?.name || '', alu: t.alu || uri, art: t.art || art, y: t.y || y }));
              return { tracks, more: tracks.length >= 100, img: offset ? '' : art, ti: al?.name || '',
                sub: (al?.artists?.items || []).map((y) => y.profile?.name).filter(Boolean).join(', ') };
            }
            if (type === 'artist') {            // its popular songs
              const j = await pf('queryArtistOverview', { uri, locale: '', includePrerelease: false });
              const a = j?.data?.artistUnion;
              return { tracks: found(a?.discography?.topTracks || a).Track.map(songOf), more: false, img: anyPic(a?.visuals?.avatarImage) };
            }
            const liked = uri === 'spotify:collection:tracks';
            const j = liked
              ? await pf('fetchLibraryTracks', { offset, limit: 100 })
              : await pf('fetchPlaylist', { uri, offset, limit: 100, enableWatchFeedEntrypoint: false });
            const page = liked ? j?.data : j?.data?.playlistV2?.content;
            // when each came into the list (Date Added)
            const items = deep(page, (x) => (Array.isArray(x.items) && x.items.some((y) => y?.addedAt?.isoString) ? x.items : undefined)) || [];
            const added = new Map(items.map((x) => [found(x).Track[0]?.uri, Date.parse(x?.addedAt?.isoString) / 1000 || 0]));
            const tracks = found(page).Track.map(songOf).map((t) => (added.get(t.uri) ? { ...t, add: added.get(t.uri) } : t));
            const n = liked ? tracks.length : (page?.items || []).length;
            return { tracks, more: n >= 100, img: offset || liked ? '' : anyPic(j?.data?.playlistV2?.images) };
          }
          window.__utsApi = async (op, a) => {
            try {
              if (op === 'list') return await listPage(a.uri, a.offset || 0);
              if (op === 'years') {         // { albums: [uri] }: each album's year (songs that came without one)
                const out = {};
                for (const uri of (a.albums || []).slice(0, 40)) {
                  try {
                    const j = await pf('getAlbum', { uri, locale: '', offset: 0, limit: 1 });
                    const y = parseInt(deep(j?.data?.albumUnion, isDate)?.slice(0, 4), 10);
                    if (y) out[uri] = y;
                  } catch (e) {}
                }
                return { years: out };
              }
              if (op === 'count') {         // how many songs a playlist has (one song asked for, not all)
                const liked = a.uri === 'spotify:collection:tracks';
                const j = liked ? await pf('fetchLibraryTracks', { offset: 0, limit: 1 })
                  : await pf('fetchPlaylist', { uri: a.uri, offset: 0, limit: 1, enableWatchFeedEntrypoint: false });
                const n = deep(liked ? j?.data : j?.data?.playlistV2?.content, (x) => (typeof x.totalCount === 'number' ? x.totalCount : undefined));
                return { n: n ?? null };
              }
              if (op === 'search') {
                const j = await pf('searchModalResults', {
                  searchTerm: a.q || '', offset: 0, limit: 10, numberOfTopResults: 5, includeAudiobooks: false,
                  includePreReleases: false, includeLocalConcertsField: false, includeArtistHasConcertsField: false, includeAuthors: false,
                });
                const f = found(j?.data);
                return {
                  tracks: f.Track.slice(0, 10).map(songOf),
                  albums: f.Album.slice(0, 10).map((x) => ({ uri: x.uri, ti: x.name || '', sub: (x.artists?.items || []).map((y) => y.profile?.name).filter(Boolean).join(', '), img: anyPic(x) })),
                  artists: f.Artist.slice(0, 6).map((x) => ({ uri: x.uri, ti: x.profile?.name || x.name || '', sub: '', img: anyPic(x) })),
                  playlists: f.Playlist.slice(0, 10).map((x) => ({ uri: x.uri, ti: x.name || '', sub: x.ownerV2?.data?.name || '', img: anyPic(x) })),
                };
              }
              if (op === 'searchAlbums') {   // { q }: albums only (search gives a few of everything)
                // Its id is in the code of Spotify's search page, which loads when that's first opened:
                // open it once (nothing shows, what's playing plays on).
                if (!await opHash('searchAlbums') && !window.__utsSearchOpened) {
                  window.__utsSearchOpened = true;
                  history.pushState({}, '', '/search/' + encodeURIComponent(a.q || 'a') + '/albums');
                  dispatchEvent(new PopStateEvent('popstate', { state: {} }));
                  for (let k = 0; k < 24 && !await opHash('searchAlbums'); k++) await new Promise((r) => setTimeout(r, 250));
                }
                const j = await pf('searchAlbums', {
                  searchTerm: a.q || '', offset: 0, limit: 20, numberOfTopResults: 20, includeAudiobooks: false,
                  includePreReleases: false, includeAuthors: false,
                });
                return { albums: (j?.data?.searchV2?.albumsV2?.items || []).map((x) => x?.data || x).filter((x) => /^spotify:album:/.test(x?.uri || ''))
                  .map((x) => ({ uri: x.uri, ti: x.name || '', sub: (x.artists?.items || []).map((y) => y.profile?.name).filter(Boolean).join(', '), img: anyPic(x) })) };
              }
              if (op === 'artistPics') {     // { uri }: an artist's photos (its profile picture, then its gallery)
                const j = await pf('queryArtistOverview', { uri: a.uri, locale: '', preReleaseV2: false });
                const v = j?.data?.artistUnion?.visuals || {};
                const big = (x) => [...(x?.sources || [])].sort((p, q) => (q.width || 0) - (p.width || 0))[0]?.url || '';
                return { avatar: big(v.avatarImage), gallery: (v.gallery?.items || []).map(big).filter(Boolean) };
              }
              if (op === 'health') return { player: !!player(), dead: dead(), up: performance.now() / 1000 };
              // { uris, offset, context? }, by Spotify's own player: what its Play buttons do.
              // dead: the page has to be loaded again first; noPlayer: not found (Spotify changed it?).
              if (op === 'start') {
                // One at a time, in order; one that has been overtaken by a newer click doesn't play.
                const mine = ++startNo, before = startLine;
                let done; startLine = new Promise((r) => { done = r; });
                try {
                await within(before, 9000).catch(() => {});
                if (mine !== startNo) return { ok: true, overtaken: true };
                await ready(a.wait || 1500);
                if (!player()) return { error: 'no player', noPlayer: true };
                if (dead()) return { error: 'player gone', dead: true };
                const all = a.uris || [], at = Math.max(0, Math.min(a.offset || 0, all.length - 1));
                await here();
                const opt = { shuffle: !!a.shuffle };
                if (a.context && (!all.length || /^spotify:(playlist|album|collection):/.test(a.context))) {
                  await within(player().play({ uri: a.context }, { featureIdentifier: 'playlist' }, all.length ? { ...opt, skipTo: { uri: all[at] } } : opt), 7000);
                } else {
                  const from = Math.max(0, at - 250), items = all.slice(from, from + 500).map((uri) => ({ uri }));
                  await within(player().play({ uri: a.context || all[at], pages: [{ items }] }, { featureIdentifier: 'playlist' }, { ...opt, skipTo: { index: at - from, uri: all[at] } }), 7000);
                }
                // until Spotify's player has taken it: a newer play sent sooner can lose to this one
                const id0 = player().getState()?.item?.uid + player().getState()?.playbackId;
                for (let t = 0; t < 1500; t += 50) { const s = player().getState(); if (s?.item?.uid + s?.playbackId !== id0) break; await new Promise((r) => setTimeout(r, 50)); }
                return { ok: true };
                } finally { done(); }
              }
              if (op === 'resume') { await ready(a.wait || 1500); if (dead() || !player()) return { error: 'player gone', dead: true }; await within(player().resume(), 5000); return { ok: true }; }
              if (op === 'queue' && player() && !dead()) {
                await here();
                await within(player().addToQueue([{ uri: a.uri }]), 5000);
                return { ok: true };
              }
              if (op === 'queue') {         // { uri }: next in Spotify's queue
                if (!device) device = await findDevice().catch(() => '');
                await web('POST', '/me/player/queue?uri=' + encodeURIComponent(a.uri) + (device ? '&device_id=' + device : ''));
                return { ok: true };
              }
              // { uris, offset, context? }: in a playlist, from that song (Spotify then
              // carries on through the playlist); otherwise these songs, from that one.
              if (op === 'play') {
                const all = a.uris || [], at0 = Math.max(0, Math.min(a.offset || 0, all.length - 1));
                if (a.fresh || !device) device = await findDevice().catch(() => '') || device;
                const q = '/me/player/play' + (device ? '?device_id=' + device : '');
                if (a.context && /^spotify:(playlist|album):/.test(a.context)) {
                  await web('PUT', q, { context_uri: a.context, offset: { uri: all[at0] } });
                } else {
                  const from = Math.max(0, at0 - 250), uris = all.slice(from, from + 500);
                  await web('PUT', q, { uris, offset: { position: at0 - from } });
                }
                return { ok: true };
              }
              return { error: 'unknown ' + op };
            } catch (e) { return { error: String(e?.message || e) }; }
          };
        })();
        """, .atDocumentStart)

        // Now-playing info for the shared play bar: posted on change, and every
        // second while playing (position).
        add("""
        (() => {
          if (location.hostname !== 'open.spotify.com') return;
          let last = '', lastAt = 0;
          // Where the song is. Spotify's slider snaps to 5 s steps and its time text
          // to whole seconds (and only updates every 2 s while the view is hidden),
          // so read the audio element Spotify plays through; fall back to the text.
          // Paused, none is playing: the one that played last (Spotify keeps others, such as
          // the next song loaded ahead, near 0:00; taking one of those put the bar at the start).
          let heard = null;
          const position = (r) => {
            const els = [...(window.__utsMedia || [])].filter((m) => !m.ended && m.duration > 0);
            const on = els.find((m) => !m.paused);
            if (on) heard = on;
            const m = on || (els.includes(heard) ? heard : null);
            if (m) return m.currentTime;
            const t = document.querySelector('[data-testid="playback-position"]')?.textContent.trim();
            if (t && /^\\d+(:\\d\\d)+$/.test(t)) return t.split(':').reduce((a, b) => a * 60 + +b, 0);
            return r ? +r.value / 1000 : 0;
          };
          setInterval(() => {
            // Spotify's now-playing widget: "-v2" (title in context-item-link, artists
            // as links in the byline) or the older one (context-item-info-*).
            const w = document.querySelector('[data-testid="now-playing-widget-v2"], [data-testid="now-playing-widget"]');
            const r = document.querySelector('[data-testid="playback-progressbar"] input[type=range]');
            const playing = document.documentElement.hasAttribute('data-wa-playing');
            const by = w?.querySelector('[data-testid="now-playing-widget-v2-byline"]');
            const artists = by ? [...by.querySelectorAll('a')] : [...(w?.querySelectorAll('[data-testid="context-item-info-artist"]') || [])];
            // The largest cover the media session offers (up to 640px), for the details page.
            const big = [...(navigator.mediaSession?.metadata?.artwork || [])]
              .sort((a, b) => (parseInt(b.sizes) || 0) - (parseInt(a.sizes) || 0))[0]?.src || '';
            // The next song: the first row after "now playing" in Spotify's queue panel
            // (only there while the queue is open; otherwise no "Up next").
            const nr = document.querySelector('#queue-panel > div > div:nth-child(2) li[role="row"]');
            const nx = nr ? {
              ti: nr.querySelector('[data-encore-id="listRowTitle"]')?.textContent || '',
              // the artist links only: the subtitle also holds the "E" (explicit) badge
              ar: (() => {
                const sub = nr.querySelector('[data-encore-id="listRowSubtitle"]');
                const links = [...(sub?.querySelectorAll('a') || [])].map((a) => a.textContent);
                return links.length ? links.join(', ') : (sub?.textContent || '');
              })(),
            } : null;
            const st = {
              ti: w?.querySelector('[data-testid="context-item-info-title"], [data-testid="context-item-link"]')?.textContent || '',
              ar: artists.length ? artists.map((a) => a.textContent).join(', ') : (by?.textContent || ''),
              al: navigator.mediaSession?.metadata?.album || '',
              art: w?.querySelector('[data-testid="cover-art-image"]')?.src || '',
              big, nx, cv: window.__utsCanvas?.() || '',
              uri: (() => {
                const h = w?.querySelector('a[href*="highlight=spotify"]')?.getAttribute('href') || '';
                const m = h.match(/highlight=(spotify(?::|%3A)track(?::|%3A)[A-Za-z0-9]+)/);
                return m ? decodeURIComponent(m[1]) : (window.__utsUri?.() || '');
              })(),
              pos: position(r), dur: r ? +r.max / 1000 : 0, playing,
            };
            const key = JSON.stringify([st.ti, st.ar, st.al, st.art, st.big, st.nx, st.cv, st.uri, st.dur, st.playing]);
            const now = Date.now();
            if (key !== last || (playing && now - lastAt > 950) || now - lastAt > 5000) {
              last = key; lastAt = now;
              window.webkit.messageHandlers.app.postMessage({ sp: st });
            }
          }, 250);
        })();
        """, .atDocumentEnd)

        // F = song details page (the local page takes over the window).
        add("""
        document.addEventListener('keydown', (e) => {
          if (e.key !== 'f' && e.key !== 'F') return;
          if (e.metaKey || e.ctrlKey || e.altKey) return;
          const t = e.target;
          if (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName)) return;
          e.preventDefault(); e.stopPropagation();
          window.webkit.messageHandlers.app.postMessage('toggleDetail');
        }, true);
        """, .atDocumentStart)
    }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        if let s = message.body as? String {
            if s == "toggleDetail" { app.toggleDetail(nil) }
            if s == "home" { app.showHome(nil) }
            if s == "local" { app.showTab("local") }    // back from a playlist opened in the local library
        } else if let d = message.body as? [String: Any] {
            if let on = d["playing"] as? Bool {
                isPlaying = on
                if on { app.spotifyStartedPlaying() }
            }
            if let items = d["spLibrary"] as? [[String: Any]] { app.spotifyLibrary(items) }
            if let st = d["sp"] as? [String: Any] {
                if let t = st["ti"] as? String, let a = st["ar"] as? String, !t.isEmpty { title = "\(t) • \(a)" }
                uri = (st["uri"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                noteListen(st)
                app.local?.spotifyState(st)
                if resumeOnLoad, (st["ti"] as? String)?.isEmpty == false {
                    resumeOnLoad = false
                    if st["playing"] as? Bool != true { playPause() }
                }
            }
        }
    }

    /// Listens, the same rule as local songs (Player): once half the song, or 4
    /// minutes, has played. Starting the song again counts again.
    private var listen: (uri: String, start: Date, last: Double, counted: Bool)?
    /// The song last asked for from the library: Spotify may play another copy of
    /// it (another id); its listens count for the one asked for.
    var want: (uri: String, ti: String)?
    private func noteListen(_ st: [String: Any]) {
        guard var u = uri, let pos = (st["pos"] as? NSNumber)?.doubleValue,
              let dur = (st["dur"] as? NSNumber)?.doubleValue, dur > 30 else { return }
        if let w = want, !w.uri.isEmpty, w.ti.lowercased() == (st["ti"] as? String)?.lowercased() { u = w.uri }
        if listen?.uri != u || (pos < 10 && pos + 5 < (listen?.last ?? 0)) {
            listen = (u, Date().addingTimeInterval(-pos), pos, false)
        }
        listen?.last = pos
        let meta: [String: Any] = ["ti": st["ti"] ?? "", "ar": st["ar"] ?? "", "al": st["al"] ?? "", "du": dur]
        if listen?.counted == false, st["playing"] as? Bool == true, pos >= min(dur / 2, 240) {
            listen?.counted = true
            app.spotifyListened(u, at: listen!.start, meta: meta)
        }
    }

    // Login popups (Google/Apple/Facebook): open in the same view.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    // Links leaving Spotify open in the default browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url,
           let host = url.host, !host.hasSuffix("spotify.com") {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // The page must never need a refresh by hand: its process ended, it couldn't load
    // (offline), or its player gave up (health, below).
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        NSLog("Spotify's page ended: loading it again")
        resumeOnLoad = isPlaying
        isPlaying = false
        reload()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        guard e.domain == NSURLErrorDomain, e.code != NSURLErrorCancelled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, !self.webView.isLoading, self.webView.url?.host != "open.spotify.com" || self.webView.title?.isEmpty != false else { return }
            self.goHome()
        }
    }
    private var lastRevive = Date.distantPast
    private var deadChecks = 0
    /// Every half minute, and after the Mac wakes: a player that gave up (twice in a row,
    /// nothing playing) is brought back before you press play.
    private func watchHealth() {
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.checkHealth() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            for s in [8.0, 14.0] { DispatchQueue.main.asyncAfter(deadline: .now() + s) { self?.checkHealth() } }
        }
    }
    private func checkHealth() {
        guard webView.url?.host == "open.spotify.com", !webView.isLoading else { deadChecks = 0; return }
        api("health", [:]) { [weak self] s in
            guard let self, let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            let gone = o["dead"] as? Bool == true && (o["up"] as? NSNumber)?.doubleValue ?? 0 > 25
            self.deadChecks = gone ? self.deadChecks + 1 : 0
            if self.deadChecks >= 2, !self.isPlaying, Date().timeIntervalSince(self.lastRevive) > 300 { self.revive { _ in } }
        }
    }
    /// Loads Spotify's page again and waits until its player is ready (true), at most 25 s.
    func revive(_ done: @escaping (Bool) -> Void) {
        NSLog("Spotify's player gave up: loading its page again")
        lastRevive = Date()
        deadChecks = 0
        installUserScripts()
        if webView.url?.host == "open.spotify.com" { webView.load(URLRequest(url: Self.startURL)) } else { done(false); return }
        let until = Date().addingTimeInterval(25)
        func look() {
            guard Date() < until else { done(false); return }
            api("health", [:]) { s in
                let o = s.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                if o["player"] as? Bool == true, o["dead"] as? Bool == false, (o["up"] as? NSNumber)?.doubleValue ?? 99 < 27 { done(true); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { look() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { look() }
    }

    func reload() { installUserScripts(); webView.reload() }
    func goHome() { webView.load(URLRequest(url: Self.startURL)) }
    func logIn() {
        webView.load(URLRequest(url: URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!))
    }
    func setMini(_ on: Bool) {
        webView.evaluateJavaScript("document.documentElement.toggleAttribute('data-wa-mini', \(on))")
        installUserScripts()
    }

    // MARK: Player buttons (hidden by the skin, still clickable)

    func click(_ selector: String) {
        let js = "(() => { const b = document.querySelector(\(json([selector]))[0]); if (b) b.click(); return !!b; })()"
        webView.evaluateJavaScript(js) { r, _ in
            if (r as? Bool) != true { NSSound.beep() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.pollState() }
        }
    }
    /// Seek by setting Spotify's (visually hidden) progress range input.
    func seek(_ t: Double) {
        webView.evaluateJavaScript("""
        (() => {
          const r = document.querySelector('[data-testid="playback-progressbar"] input[type=range]');
          if (!r) return;
          const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
          set.call(r, String(Math.round(\(t) * 1000)));
          r.dispatchEvent(new Event('input', { bubbles: true }));
          r.dispatchEvent(new Event('change', { bubbles: true }));
        })()
        """)
    }

    func playPause() {
        let was = isPlaying
        click(#"[data-testid="control-button-playpause"]"#)
        guard !was else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {       // it didn't start because its player gave up: bring it back
            guard !self.isPlaying else { return }
            self.api("health", [:]) { s in
                guard s.contains("\"dead\":true") else { return }
                self.revive { ok in if ok { self.api("resume", ["wait": 4000]) { _ in } } }
            }
        }
    }
    func next() { click(#"[data-testid="control-button-skip-forward"]"#) }
    func previous() { click(#"[data-testid="control-button-skip-back"]"#) }
    /// Runs window.__utsApi(op, args) in the Spotify page (search, play songs):
    /// its answer as a JSON string, or {"error": …}.
    func api(_ op: String, _ args: [String: Any], done: @escaping (String) -> Void) {
        let js = """
        if (!window.__utsApi) return JSON.stringify({ error: 'Spotify is still loading' });
        return JSON.stringify(await window.__utsApi(op, args));
        """
        webView.callAsyncJavaScript(js, arguments: ["op": op, "args": args], in: nil, in: .page) { r in
            switch r {
            case .success(let v): done(v as? String ?? "null")
            case .failure(let e): done(json(["error": e.localizedDescription]))
            }
        }
    }
    /// A playlist, album or artist from the local library: its page in this section…
    func open(_ item: [String: Any]) {
        webView.callAsyncJavaScript("window.utsOpen?.(item)", arguments: ["item": item], in: nil, in: .page)
    }
    /// A song into Spotify's queue by its "Add to queue" (when the Web API refuses):
    /// in its playlist (item, its place index) or on its own page.
    func queue(_ item: [String: Any], track: String, index: Int, done: @escaping (Bool) -> Void) {
        webView.callAsyncJavaScript("return await (window.utsQueue?.(item, track, index) ?? false)",
                                    arguments: ["item": item, "track": track, "index": index], in: nil, in: .page) { r in
            if case .success(let v) = r { done(v as? Bool ?? false) } else { done(false) }
        }
    }
    /// …or played without leaving the local library.
    func play(_ item: [String: Any], shuffle: Bool, track: String? = nil, index: Int = -1) {
        webView.callAsyncJavaScript("window.utsPlay?.(item, shuffle, track, index)",
                                    arguments: ["item": item, "shuffle": shuffle, "track": track ?? "", "index": index], in: nil, in: .page)
    }
    /// The play queue (web/spotify-playlists.js's Queue view).
    func openQueue() { webView.evaluateJavaScript("window.utsShowQueue?.(); 0") }
    /// A different song next: shuffle off and on again makes Spotify reshuffle
    /// the rest of the queue (shuffle off: just turn it on). Its button flips
    /// at once but Spotify syncs its state back seconds later, so two quick
    /// clicks can end up off: click, wait, and keep checking until it holds.
    /// (Timed from here: the hidden page's own timers are throttled.)
    func reshuffle() {
        shuffleLabel { was in
            guard !was.isEmpty else { NSSound.beep(); return }
            self.clickShuffle()
            if was.lowercased().hasPrefix("enable shuffle") { return }
            self.settleShuffle(at: was, checks: 6, held: 0)
        }
    }
    private static let shuffleJS = """
    (() => {
      const pp = document.querySelector('[data-testid="control-button-playpause"]');
      const box = pp && (pp.closest('[data-testid="player-controls"]') || pp.parentElement.parentElement);
      return box && [...box.querySelectorAll('button')].find((b) => /shuffle/i.test(b.getAttribute('aria-label') || ''));
    })()
    """
    private func shuffleLabel(_ done: @escaping (String) -> Void) {
        webView.evaluateJavaScript("\(Self.shuffleJS)?.getAttribute('aria-label') || ''") { r, _ in done(r as? String ?? "") }
    }
    private func clickShuffle() { webView.evaluateJavaScript("\(Self.shuffleJS)?.click(); 0") }
    private func settleShuffle(at target: String, checks: Int, held: Int) {
        guard checks > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.shuffleLabel { now in
                if now == target {
                    if held < 1 { self.settleShuffle(at: target, checks: checks - 1, held: held + 1) }
                    else { self.pollState() }
                } else {
                    self.clickShuffle()
                    self.settleShuffle(at: target, checks: checks - 1, held: 0)
                }
            }
        }
    }
    func pauseIfPlaying() {
        webView.evaluateJavaScript("""
        if (document.documentElement.hasAttribute('data-wa-playing'))
          document.querySelector('[data-testid="control-button-playpause"]')?.click();
        """)
    }

    static let inAppCSS = """

    /* ---- The Unforgettable Sound: the app's shared play bar replaces Spotify's ---- */
    [data-testid="root"] > div:has(> #main-view) > div:has([data-testid="now-playing-bar"]) { display: none !important; }

    /* ---- The Mac's icon tint (main.swift sets --sys-tint and data-tint): same as app.css ---- */
    html[data-tint], html[data-tint] [data-testid="root"] > div:has(> #main-view) {
      --wa-accent: var(--sys-tint);
      --wa-select: color-mix(in srgb, var(--sys-tint) 88%, black);
      --wa-now: color-mix(in srgb, var(--sys-tint) 28%, white);
      --wa-on-now: color-mix(in srgb, var(--sys-tint) 25%, black);
    }
    @media (prefers-color-scheme: dark) {
      html[data-tint], html[data-tint] [data-testid="root"] > div:has(> #main-view) {
        --wa-accent: color-mix(in srgb, var(--sys-tint) 80%, white);
        --wa-select: color-mix(in srgb, var(--sys-tint) 80%, black);
        --wa-now: color-mix(in srgb, var(--sys-tint) 35%, #2a2a2a);
        --wa-on-now: #f4f4f4;
      }
    }
    html[data-tint] :is(#uts-pl, #uts-head) { --select: var(--wa-select); --on-select: #fff; }
    """

    // Cached for the Dock menu, which must be built instantly.
    func pollState() {
        let js = """
        JSON.stringify({ p: document.documentElement.hasAttribute('data-wa-playing'), t: document.title })
        """
        webView.evaluateJavaScript(js) { r, _ in
            guard let s = r as? String, let d = s.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            self.isPlaying = o["p"] as? Bool ?? false
            self.title = o["t"] as? String ?? ""
        }
    }
}
