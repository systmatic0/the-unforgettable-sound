// The Unforgettable Sound, Spotify section (app only, not the Chrome extension):
// it opens on a list of your playlists. Click one to see its songs (Spotify's
// playlist page, stripped down to the cover, name, Play and Shuffle); the song
// that's playing is marked; the queue (Queue ›) jumps to it. "‹ Playlists" (or Esc) goes back.
//
// Spotify has no full-page list of playlists, so the list is read from its
// Your Library sidebar (which the skin hides): the sidebar is briefly shown
// under our list and scrolled through, because it only draws rows on screen.
(() => {
  if (location.hostname !== 'open.spotify.com' || window.__utsPlaylists) return;
  window.__utsPlaylists = true;
  // Skin off (SpotifyView.swift): Spotify's own page, untouched. Only the
  // library is read (for the local library) and utsOpen / utsPlay work.
  const headless = !!window.__utsHeadless;
  const root = document.documentElement;
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
  const load = (k, d) => { try { return JSON.parse(localStorage.getItem('uts.' + k)) ?? d; } catch { return d; } };
  const save = (k, v) => { try { localStorage.setItem('uts.' + k, JSON.stringify(v)); } catch { /* private mode */ } };

  // Your Library: playlists, followed artists and saved albums, read from the sidebar.
  let items = load('spLibrary', null) ?? load('spPlaylists', []);      // [{uri, ti, sub, img}]
  const KINDS = { playlists: 'Playlists', artists: 'Artists', albums: 'Albums' };
  let kind = load('spKind', 'playlists');   // the tab showing
  if (!KINDS[kind]) kind = 'playlists';
  const kindOf = (uri) => uri.startsWith('spotify:artist:') ? 'artists' : uri.startsWith('spotify:album:') ? 'albums' : 'playlists';
  const goHome = () => window.webkit?.messageHandlers?.app?.postMessage('home');
  const HOME = '<button data-home class="home" title="Home"><i></i></button>';
  let current = load('spCurrent', null);    // the playlist opened last
  let scanning = false;
  let queueFrom = 'list';                   // the view the queue goes back to
  let fromLocal = false;                    // opened from the local library: ‹ goes back there
  // The app keeps a copy (Library/spotify.json) so the local library lists these too.
  const report = () => window.webkit?.messageHandlers?.app?.postMessage({ spLibrary: items });
  if (items.length) report();

  const css = document.createElement('style');
  css.id = 'uts-playlists-css';
  css.textContent = `
    #uts-pl, #uts-head {
      --bg: #ececec; --text: #1c1c1c; --dim: #5c5c5c; --zebra: rgba(0,0,0,.035); --hover: rgba(0,0,0,.07);
      --select: #3e6fb3; --on-select: #fff;
      font: 14px/1.3 -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
      color: var(--text); background: var(--bg); -webkit-font-smoothing: antialiased;
    }
    @media (prefers-color-scheme: dark) {
      #uts-pl, #uts-head { --bg: #2a2a2a; --text: #ebebeb; --dim: #a6a6a6; --zebra: rgba(255,255,255,.035); --hover: rgba(255,255,255,.07); --on-select: #f2f6ff; }
    }
    #uts-pl { position: fixed; inset: 0; z-index: 2147483000; overflow-y: auto; display: none; }
    html[data-uts-view="playlists"] #uts-pl { display: block; }
    #uts-pl .top { display: flex; align-items: center; padding: 14px 10px 8px 16px; }
    #uts-pl h1 { margin: 0; font-size: 22px; font-weight: 800; letter-spacing: -0.01em; }
    #uts-pl .top button { all: unset; margin-left: auto; font-weight: 600; color: var(--dim); padding: 4px 8px; border-radius: 12px; cursor: default; }
    #uts-pl .top button:hover { color: var(--text); background: var(--hover); }
    #uts-pl .row { display: flex; align-items: center; gap: 12px; height: 56px; padding: 0 16px; cursor: default; }
    #uts-pl .row:nth-child(even) { background: var(--zebra); }
    #uts-pl .row:hover { background: var(--hover); }
    #uts-pl .row.now { background: var(--select); color: var(--on-select); }
    #uts-pl .row.now .s { color: var(--on-select); opacity: .85; }
    #uts-pl img, #uts-pl .ph { width: 40px; height: 40px; border-radius: 3px; object-fit: cover; flex: 0 0 40px; background: var(--hover); }
    #uts-pl .t { flex: 1 1 50%; min-width: 0; font-weight: 500; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    #uts-pl .s { flex: 1 1 40%; min-width: 0; color: var(--dim); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    #uts-pl .note { padding: 8px 16px; color: var(--dim); }
    #uts-pl .row.artist img { border-radius: 50%; }
    /* tabs, like the local section's: Home, Playlists, Artists, Albums */
    #uts-pl .top { gap: 2px; padding-left: 12px; }
    #uts-pl .top .tab, #uts-pl .top .home, #uts-head .home { margin-left: 0; padding: 4px 11px; border-radius: 13px; }
    #uts-pl .top .tab.on { background: var(--hover); color: var(--text); }
    #uts-pl .top [data-queue] { margin-left: auto; }
    .home { display: inline-grid !important; place-items: center; width: 30px; height: 26px; padding: 0 !important; box-sizing: border-box; }
    .home i { display: block; width: 16px; height: 16px; background: currentColor;
      -webkit-mask: url("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'><path d='M12 3.2 2.5 11h2.7v9.3h5.3v-6h3v6h5.3V11h2.7z'/></svg>") center / contain no-repeat; }

    #uts-head { position: fixed; top: 0; left: 0; right: 0; height: 36px; z-index: 2147483000; display: none;
      align-items: center; padding: 0 10px; box-sizing: border-box; }
    html[data-uts-view="list"] #uts-head, html[data-uts-view="queue"] #uts-head { display: flex; }
    #uts-head .r { margin-left: auto; }
    /* ---- Queue: the skin's own full-window queue, under the top bar ---- */
    html[data-uts-view="queue"]:not([data-wa-mini]) [data-testid="root"] > div:has(> #main-view) {
      margin-top: 36px !important; height: calc(100vh - 36px) !important;
    }
    #uts-head button { all: unset; font-weight: 600; color: var(--dim); padding: 4px 8px; border-radius: 12px; cursor: default; }
    #uts-head button:hover { color: var(--text); background: var(--hover); }
    html[data-wa-mini] #uts-pl, html[data-wa-mini] #uts-head { display: none !important; }

    /* ---- Song list: Spotify's playlist page instead of the queue ---- */
    html[data-uts-view="list"]:not([data-wa-mini]) [data-testid="root"] > div:has(> #main-view) {
      margin-top: 36px !important; height: calc(100vh - 36px) !important;
    }
    html[data-uts-view="list"]:not([data-wa-mini]) [data-testid="root"] > div:has(> #main-view) > #main-view#main-view#main-view {
      display: flex !important; flex-direction: column !important; order: 1 !important; flex: 1 1 auto !important;
      width: 100% !important; min-height: 0 !important; margin: 0 !important; grid-area: auto !important;
      border-radius: 0 !important;
    }
    html[data-uts-view="list"]:not([data-wa-mini]) [data-testid="root"] > div:has(> #main-view) > div:has(#Desktop_PanelContainer_Id) {
      display: none !important;
    }
    html[data-uts-view="list"] #main-view {
      --background-base: var(--wa-bg); --background-highlight: var(--wa-hover); --background-press: var(--wa-active);
      --background-tinted-base: var(--wa-hover); --background-tinted-highlight: var(--wa-active);
      --text-base: var(--wa-text); --text-subdued: var(--wa-text-dim); --text-bright-accent: var(--wa-text);
      --essential-base: var(--wa-text); --essential-subdued: var(--wa-text-dim);
      background: var(--wa-bg) !important; color: var(--wa-text) !important;
      font-family: var(--wa-font-family) !important;
    }
    html[data-uts-view="list"] #main-view div { background-image: none !important; }
    html[data-uts-view="list"] #main-view :is([data-testid="playlist-page"], [data-testid="album-page"], [data-testid="artist-page"]),
    html[data-uts-view="list"] #main-view :is([data-testid="playlist-page"], [data-testid="album-page"], [data-testid="artist-page"]) div:not([data-testid="tracklist-row"]):not([data-uts-now] *) {
      background-color: transparent !important;
    }
    /* gone: Spotify's top bar, header and action bar (our own header replaces them),
       column headers, per-song buttons, "Recommended" and the footer */
    html[data-uts-view="list"] #main-view [data-testid="topbar"],
    html[data-uts-view="list"] #main-view [data-testid="entity-header"],
    html[data-uts-view="list"] #main-view [data-testid="action-bar"],
    html[data-uts-view="list"] #main-view [data-testid="playlist-toolbar"],
    html[data-uts-view="list"] #main-view [data-testid="playlist-tracklist"] > div:first-child:has([role="columnheader"]),
    html[data-uts-view="list"] #main-view [role="row"]:has(> [role="columnheader"]),
    html[data-uts-view="list"] #main-view [data-testid="recommended-track"],
    html[data-uts-view="list"] #main-view [data-testid="footer-div"] {
      display: none !important;
    }
    html[data-uts-view="list"] #main-view * { border-color: transparent !important; box-shadow: none !important; }
    html[data-uts-view="list"] #main-view [data-testid="playlist-tracklist"], html[data-uts-view="list"] #main-view [data-testid="playlist-tracklist"] * { margin-left: 0 !important; margin-right: 0 !important; }
    html[data-uts-view="list"] #main-view div:has([data-testid="playlist-tracklist"]), html[data-uts-view="list"] #main-view [data-testid="playlist-tracklist"] { padding-left: 0 !important; padding-right: 0 !important; max-width: none !important; }
    html[data-uts-view="list"] #main-view [data-testid="playlist-tracklist"], html[data-uts-view="list"] #main-view [data-testid="playlist-tracklist"] * { border-width: 0 !important; }

    /* header: exactly the app's album page (.hero) */
    #uts-hero { display: flex; gap: 20px; align-items: flex-end; padding: 18px 16px 14px;
      font: 13px/1.35 var(--wa-font-family); color: var(--wa-text); -webkit-font-smoothing: antialiased; }
    #uts-hero .cover { position: relative; width: 176px; flex: 0 0 176px; aspect-ratio: 1; border-radius: 4px; overflow: hidden;
      background: var(--wa-active); box-shadow: 0 1px 3px rgba(0,0,0,.18); }
    #uts-hero .cover img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; display: block; }
    #uts-hero .info { min-width: 0; }
    #uts-hero h1 { margin: 4px 0 6px; font-size: 28px; line-height: 1.12; font-weight: 800; letter-spacing: -0.015em; overflow-wrap: anywhere; color: var(--wa-text); font-family: inherit; }
    #uts-hero .meta { color: var(--wa-text-dim); }
    #uts-hero .actions { display: flex; gap: 8px; margin-top: 14px; flex-wrap: wrap; }
    #uts-hero .btn { all: unset; height: 28px; line-height: 28px; padding: 0 14px; border-radius: 14px; font-weight: 600;
      background: var(--wa-zebra); color: var(--wa-text); cursor: default; }
    #uts-hero .btn:hover { background: var(--wa-hover); }
    #uts-hero .btn.primary { background: var(--wa-select); color: var(--wa-on-select); }
    #uts-hero .btn.primary:hover { filter: brightness(1.08); }

    /* rows: exactly the app's playlist rows: cover, title, artist, album, time */
    html[data-uts-view="list"] #main-view [data-testid="playlist-tracklist"] { padding-bottom: 28px !important; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] {
      display: flex !important; align-items: center !important; gap: 12px !important;
      height: 56px !important; padding: 0 16px !important; border-radius: 0 !important;
      font: 14px/1.35 var(--wa-font-family) !important; background: transparent;
    }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="1"], html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="4"],
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="2"] > div > span:not(:last-child),
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex] button, html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] button { display: none !important; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="2"], html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="2"] > div { display: contents !important; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="2"] > img { flex: 0 0 40px !important; width: 40px !important; height: 40px !important; border-radius: 3px !important; order: 1; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] [data-testid="internal-track-link"] { flex: 1 1 45% !important; min-width: 0 !important; order: 2; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="2"] > div > span:last-child { flex: 1 1 28% !important; min-width: 0 !important; order: 3; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="3"] { flex: 1 1 28% !important; min-width: 0 !important; order: 4; display: block !important; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="5"] { flex: 0 0 44px !important; order: 5; display: flex !important; justify-content: flex-end !important;
      font-variant-numeric: tabular-nums !important; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] *, html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] a { font-size: 14px !important; font-weight: 400 !important; color: var(--wa-text-dim) !important; text-decoration: none !important;
      white-space: nowrap !important; overflow: hidden; text-overflow: ellipsis !important; -webkit-line-clamp: unset !important; display: revert; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="2"] > div > span:last-child, html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="2"] > div > span:last-child * { display: inline !important; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] [data-testid="internal-track-link"], html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] [data-testid="internal-track-link"] * { color: var(--wa-text) !important; font-weight: 500 !important; display: block; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="3"] *, html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="5"] > div { display: inline !important; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="5"], html[data-uts-view="list"] #main-view [data-testid="tracklist-row"] > [aria-colindex="5"] > div { overflow: visible !important; text-overflow: clip !important; }
    html[data-uts-view="list"] #main-view [role="row"][data-uts-z] [data-testid="tracklist-row"] { background-color: var(--wa-zebra) !important; }
    html[data-uts-view="list"] #main-view [data-testid="tracklist-row"]:hover { background-color: var(--wa-hover) !important; }
    /* the playing song: the blue bar */
    html[data-uts-view="list"] #main-view [role="row"][data-uts-now] [data-testid="tracklist-row"] { background-color: var(--wa-now) !important; }
    html[data-uts-view="list"] #main-view [role="row"][data-uts-now] [data-testid="tracklist-row"] *,
    html[data-uts-view="list"] #main-view [role="row"][data-uts-now] [data-testid="tracklist-row"] a { color: var(--wa-on-now) !important; }
    html[data-uts-view="list"] #main-view [role="row"][data-uts-now] [data-testid="internal-track-link"] * { font-weight: 700 !important; }

    /* Queue: a last column after the duration (custom.css section 6) for the
       analyzer. Every row keeps the space; only the playing song's row draws in it. */
    #queue-panel [class*="legacy-list-row__header"]:not([class*="legacy-list-row__header-side"]) {
      padding-right: 115px !important;    /* 56px time + 12px gap + 47px analyzer */
    }
    #queue-panel [class*="legacy-list-row__header"][data-wa-dur]:not([class*="legacy-list-row__header-side"])::after {
      right: 59px !important;             /* 47px analyzer + 12px gap */
    }
    #uts-viz { position: absolute; right: 0; top: 50%; transform: translateY(-50%); width: 47px; height: 25px; pointer-events: none; }

    /* no tooltips anywhere in Spotify */
    [role="tooltip"], [data-tippy-root], .tippy-box { display: none !important; }

    /* While reading the library: draw the sidebar (under our list) so it renders its rows */
    html[data-uts-scan][data-uts-view="playlists"] [data-testid="root"] > div:has(> #main-view) > #Desktop_LeftSidebar_Id#Desktop_LeftSidebar_Id#Desktop_LeftSidebar_Id {
      display: flex !important; position: fixed !important; top: 0 !important; left: 0 !important;
      width: 420px !important; height: 100vh !important; z-index: 1 !important;
    }
  `;

  const list = document.createElement('div');
  list.id = 'uts-pl';
  const head = document.createElement('div');
  head.id = 'uts-head';

  function render() {
    const rows = items.map((it, i) => kindOf(it.uri) !== kind ? '' :
      `<div class="row${current && current.uri === it.uri ? ' now' : ''}${kind === 'artists' ? ' artist' : ''}" data-i="${i}">` +
      (it.img ? `<img src="${esc(it.img)}" alt="" draggable="false">` : '<span class="ph"></span>') +
      `<span class="t">${esc(it.ti)}</span>${kind === 'albums' && it.sub ? `<span class="s">${esc(it.sub)}</span>` : ''}</div>`).join('');
    const tabs = Object.entries(KINDS).map(([k, label]) => `<button class="tab${k === kind ? ' on' : ''}" data-kind="${k}">${label}</button>`).join('');
    list.innerHTML = `<div class="top">${HOME}${tabs}<button data-queue>Queue ›</button></div>` +
      (rows || `<p class="note">${scanning ? 'Reading your library…' : `No ${KINDS[kind].toLowerCase()} in your library.`}</p>`);
    // Top bar: step 2 (songs) goes back to the list or on to the queue; the queue goes back to
    // where it was opened from (the songs, or the list).
    const label = KINDS[current ? kindOf(current.uri) : kind];
    const back = queueFrom === 'playlists' ? `<button data-back>‹ ${KINDS[kind]}</button>` : `<button data-songs>‹ ${esc(current?.ti || 'Songs')}</button>`;
    head.innerHTML = root.dataset.utsView === 'queue'
      ? `${HOME}${back}<button data-reshuffle class="r">Reshuffle</button>`
      : `${HOME}<button data-back>‹ ${fromLocal ? 'Library' : label}</button><button data-queue class="r">Queue ›</button>`;
  }

  function setView(v) {
    if (v === 'queue' && root.dataset.utsView !== 'queue') queueFrom = root.dataset.utsView === 'playlists' ? 'playlists' : 'list';
    root.dataset.utsView = v;
    render();
    if (v === 'playlists') scan();
    if (v === 'queue') { showQueue(); lastQueue = null; queueNow(); }
  }

  // Step 3, the play queue: the skin's own layout (Spotify's queue panel, full
  // window). The playing song is always its first row, so jump back up to it
  // whenever the song changes.
  function showQueue() {
    if (document.querySelector('#queue-panel')) return;
    const b = document.querySelector('[data-testid="control-button-queue"]');
    if (b && b.getAttribute('aria-pressed') !== 'true') b.click();
  }
  let lastQueue = null;
  function queueNow() {
    if (root.dataset.utsView !== 'queue') return;
    const md = navigator.mediaSession && navigator.mediaSession.metadata;
    const key = md ? md.title + '\u0001' + md.artist : '';
    const first = document.querySelector('#queue-panel li[role="row"]');
    if (!first || key === lastQueue) return;
    lastQueue = key;
    first.scrollIntoView({ block: 'start', behavior: 'smooth' });
  }

  // Your Library rows: playlists and Liked Songs, in the library's order.
  async function scan() {
    const sb = document.getElementById('Desktop_LeftSidebar_Id');
    if (scanning || !sb) return;
    scanning = true;
    if (!items.length) render();
    root.toggleAttribute('data-uts-scan', true);
    try {
      await sleep(400);
      const vp = sb.querySelector('[data-overlayscrollbars-viewport]');
      if (!vp) return;
      if (!vp.clientHeight) { setTimeout(() => { if (root.dataset.utsView === 'playlists') scan(); }, 2000); return; }   // section not on screen yet
      const found = new Map();
      const grab = () => sb.querySelectorAll('[role="row"]').forEach((r) => {
        const g = r.querySelector('[aria-labelledby^="listrow-title-"]');
        if (!g) return;
        const uri = g.getAttribute('aria-labelledby').split(' ')[0].slice('listrow-title-'.length);
        if (found.has(uri)) return;
        const sub = (r.querySelector('[data-encore-id="listRowSubtitle"]')?.innerText || '').trim();
        found.set(uri, {
          uri, i: +r.getAttribute('aria-rowindex') || 0,
          ti: (r.querySelector('[data-encore-id="listRowTitle"]')?.innerText || '').trim(),
          sub: sub.replace(/^(Playlist|Album|Single|EP|Compilation|Artist)\s*•\s*/i, ''),
          img: r.querySelector('img')?.src || '',
        });
      });
      vp.scrollTop = 0;
      await sleep(250);
      grab();
      for (let k = 0; k < 80 && vp.scrollTop + vp.clientHeight < vp.scrollHeight - 2; k++) {
        if (root.dataset.utsView !== 'playlists') return;     // a playlist was opened: stop, keep the old list
        vp.scrollTop += Math.max(200, vp.clientHeight * 0.8);
        await sleep(160);
        grab();
      }
      vp.scrollTop = 0;
      const next = [...found.values()].sort((a, b) => a.i - b.i)
        .filter((x) => /^spotify:(playlist|artist|album):/.test(x.uri) || x.uri === 'spotify:collection:tracks')
        .map(({ uri, ti, sub, img }) => ({ uri, ti, sub, img }));
      // Only a complete read replaces the list (a cut-short one would drop playlists).
      const total = +(sb.querySelector('[role="grid"]')?.getAttribute('aria-rowcount') || 0);
      if (next.length && (!total || found.size >= total - 2)) { items = next; save('spLibrary', items); report(); }
    } finally {
      root.removeAttribute('data-uts-scan');
      scanning = false;
      if (root.dataset.utsView === 'playlists') render();
    }
  }

  // Show the playlist's page (Spotify's own song list).
  function open(it) {
    current = it;
    save('spCurrent', it);
    render();
    const [, type, id] = it.uri.split(':');
    const path = it.uri === 'spotify:collection:tracks' ? '/collection/tracks' : `/${type}/${id}`;   // /playlist, /album, /artist
    if (location.pathname !== path) {
      history.pushState({}, '', path);
      dispatchEvent(new PopStateEvent('popstate', { state: {} }));
    }
    setView('list');
  }
  // ‹ from a playlist opened in the local library: back to the local library.
  function backToLocal() {
    fromLocal = false;
    setView('playlists');
    window.webkit?.messageHandlers?.app?.postMessage('local');
  }

  // The playing song: blue bar (no scrolling here; the queue, step 3, jumps to it).
  function markNow() {
    if (headless || root.dataset.utsView !== 'list') return;
    const md = navigator.mediaSession && navigator.mediaSession.metadata;
    const title = md ? md.title : '', artist = md ? md.artist : '';
    let hit = null;
    document.querySelectorAll('#main-view [role="row"]:has(> [data-testid="tracklist-row"])').forEach((row) => {
      row.toggleAttribute('data-uts-z', (+row.getAttribute('aria-rowindex') || 0) % 2 === 1);
      const r = row.querySelector('[data-testid="tracklist-row"]');
      const t = r.querySelector('[data-testid="internal-track-link"]')?.innerText.trim();
      const a = [...r.querySelectorAll('a[href^="/artist/"]')].map((x) => x.innerText.trim());
      const on = !!title && t === title && (!a.length || a.some((x) => artist.includes(x)));
      row.toggleAttribute('data-uts-now', on && !hit);
      if (on && !hit) hit = row;
    });
  }
  setInterval(() => { hero(); markNow(); queueNow(); }, 700);

  // Our header (cover, name, songs + length, Play and Shuffle) in place of Spotify's.
  const heroEl = document.createElement('div');
  heroEl.id = 'uts-hero';
  let heroKey = '';
  function hero() {
    if (headless || root.dataset.utsView !== 'list') return;
    const bar = document.querySelector('#main-view [data-testid="action-bar"]');
    if (!bar) return;
    const eh = document.querySelector('#main-view [data-testid="entity-header"]');
    const name = eh?.querySelector('[data-testid="entityTitle"] h1')?.innerText.trim() || current?.ti || '';
    const img = eh?.querySelector('img')?.src || current?.img || '';
    const bits = [...(eh?.querySelectorAll('span') || [])].map((x) => x.innerText.trim());
    const songs = bits.find((t) => /^\d[\d,.\s]*songs?$/i.test(t)) || '';
    const dur = bits.find((t) => /\b(hr|min|sec)\b/.test(t) && t.length < 30) || '';
    const key = [location.pathname, name, img, songs, dur].join('|');
    if (key !== heroKey) {
      heroKey = key;
      heroEl.innerHTML = `<div class="cover">${img ? `<img src="${esc(img)}" alt="" draggable="false">` : ''}</div>` +
        `<div class="info"><h1>${esc(name)}</h1><div class="meta">${esc([songs, dur].filter(Boolean).join(', '))}</div>` +
        `<div class="actions"><button class="btn primary" data-play>Play</button><button class="btn" data-shuffle>Shuffle</button></div></div>`;
    }
    if (heroEl.nextElementSibling !== bar) bar.parentElement.insertBefore(heroEl, bar);
  }
  // Spotify's shuffle button: the one player control without a test id. Off is
  // drawn subdued; shuffle and smart shuffle use the accent colour. Clicking
  // goes off → shuffle (→ smart shuffle, where offered) → off.
  const shuffleBtn = () => document.querySelector('[data-testid="player-controls"] button:not([data-testid])');
  const shuffleOn = (b) => !b.classList.contains('encore-internal-color-text-subdued');
  async function setShuffle(on) {
    for (let k = 0; k < 3; k++) {
      const b = shuffleBtn();
      if (!b || shuffleOn(b) === on) return;
      const was = b.className;
      b.click();
      for (let t = 0; t < 20 && shuffleBtn()?.className === was; t++) await sleep(100);
    }
  }
  // Reshuffle the queue: shuffle off, then on again (Spotify draws a new order).
  let reshuffling = false;
  async function reshuffle() {
    if (reshuffling) return;
    reshuffling = true;
    try {
      await setShuffle(false);
      await setShuffle(true);
      lastQueue = null;          // back to the top of the new queue
      queueNow();
    } finally { reshuffling = false; }
  }
  async function play(shuffle) {
    await setShuffle(shuffle);
    const b = document.querySelector('#main-view [data-testid="action-bar-row"] [data-testid="play-button"]');
    if (b && !/^pause/i.test(b.getAttribute('aria-label') || '')) b.click();
  }
  heroEl.addEventListener('click', (e) => {
    if (e.target.closest('[data-play]')) play(false);
    if (e.target.closest('[data-shuffle]')) play(true);
  });

  // No tooltips: drop title attributes before the browser shows them.
  if (!headless) document.addEventListener('mouseover', (e) => {
    for (let el = e.target; el && el !== document; el = el.parentNode) if (el.removeAttribute && el.hasAttribute('title')) el.removeAttribute('title');
  }, true);

  list.addEventListener('click', (e) => {
    fromLocal = false;
    if (e.target.closest('[data-home]')) { goHome(); return; }
    const k = e.target.closest('[data-kind]');
    if (k) { kind = k.dataset.kind; save('spKind', kind); render(); list.scrollTop = 0; return; }
    if (e.target.closest('[data-queue]')) { setView('queue'); return; }
    const r = e.target.closest('.row[data-i]');
    if (r) open(items[+r.dataset.i]);
  });
  head.addEventListener('click', (e) => {
    if (e.target.closest('[data-home]')) { fromLocal = false; goHome(); return; }
    if (e.target.closest('[data-back]') && fromLocal && root.dataset.utsView === 'list') { backToLocal(); return; }
    if (e.target.closest('[data-back]')) {
      if (current && root.dataset.utsView === 'list') { kind = kindOf(current.uri); save('spKind', kind); }   // back to the tab it came from
      setView('playlists');
    }
    if (e.target.closest('[data-queue]')) setView('queue');
    if (e.target.closest('[data-songs]')) setView('list');
    if (e.target.closest('[data-reshuffle]')) reshuffle();
  });
  // Clicking a song's name or artist in the list would open its page: keep the list.
  document.addEventListener('click', (e) => {
    if (!headless && root.dataset.utsView === 'list' && e.target.closest('#main-view [data-testid="tracklist-row"] a')) e.preventDefault();
  }, true);
  document.addEventListener('keydown', (e) => {
    const v = root.dataset.utsView;
    if (headless || e.key !== 'Escape' || (v !== 'list' && v !== 'queue') || e.metaKey || e.ctrlKey || e.altKey) return;
    const t = e.target;
    if (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName)) return;
    if (document.querySelector('[role="dialog"]')) return;
    e.preventDefault();
    if (v === 'list' && fromLocal) backToLocal();
    else setView(v === 'queue' ? queueFrom : 'playlists');
  }, true);
  window.utsShowPlaylists = () => setView('playlists');
  // From the local library (SpotifyController.open / .play): a playlist, album
  // or artist ({uri, ti, sub, img}) shown here, or played from its page here
  // while the local library stays on screen.
  window.utsOpen = (it) => { if (it?.uri) { open(it); fromLocal = true; render(); } };
  // The row of a song (by id) in the page's song list. Spotify only draws the
  // rows on screen, so scroll to its place (index: its place in the list) first.
  async function findRow(id, index) {
    const sel = () => document.querySelector(`#main-view [data-testid="tracklist-row"]:has(a[href*="/track/${id}"])`);
    let row = sel();
    if (row || !(index >= 0)) return row;
    // the page's scroller: the tallest one in the main view
    const vp = [...document.querySelectorAll('#main-view [data-overlayscrollbars-viewport]')].sort((a, b) => b.scrollHeight - a.scrollHeight)[0];
    for (let k = 0; vp && !row && k < 40; k++) {
      // the rows on screen now, by their place in the list (not in page order;
      // Spotify keeps some others drawn, away from where they'd be)
      const vr = vp.getBoundingClientRect();
      const drawn = [...document.querySelectorAll('#main-view [role="row"][aria-rowindex]:has([data-testid="tracklist-row"])')]
        .map((r) => [+r.getAttribute('aria-rowindex'), r]).sort((x, y) => x[0] - y[0]);
      const onScreen = drawn.filter(([, r]) => { const b = r.getBoundingClientRect(); return b.bottom > vr.top && b.top < vr.bottom; });
      // Spotify fetches the songs as the list scrolls: once there, wait for them to come in
      if (k && !onScreen.length) { await sleep(250); row = sel(); continue; }
      const rows = onScreen.length > 1 ? onScreen : drawn;
      if (!rows.length) { await sleep(200); continue; }
      const [ia, a] = rows[0], [ib, b] = rows[rows.length - 1];
      const h = (ib > ia ? (b.getBoundingClientRect().top - a.getBoundingClientRect().top) / (ib - ia) : 0) || 56;
      // row 1 is the column titles; aim a third of the way down
      // there (its place is on screen) but not this song: Spotify's list differs a little; sweep around
      if (rows === onScreen && ia <= index + 2 && index + 2 <= ib) break;
      vp.scrollTop += a.getBoundingClientRect().top - vp.getBoundingClientRect().top + (index + 2 - ia) * h - vp.clientHeight / 3;
      await sleep(200);
      row = sel();
    }
    const base = vp ? vp.scrollTop : 0;
    for (const step of [1, -1, 2, -2, 3, -3, 4, -4, 6, -6]) {
      if (row || !vp) break;
      vp.scrollTop = base + step * vp.clientHeight * 0.8;
      for (let w = 0; w < 12 && !(row = sel()); w++) {
        await sleep(250);
        const vr = vp.getBoundingClientRect();
        const shown = [...document.querySelectorAll('#main-view [data-testid="tracklist-row"]')]
          .some((r) => { const b = r.getBoundingClientRect(); return b.bottom > vr.top && b.top < vr.bottom; });
        if (shown && (row = sel()) == null && w > 1) break;      // songs loaded here, not this one
      }
    }
    return row;
  }
  // Spotify playing on another device ("Playing on My iMac": the Spotify app,
  // a phone): our clicks would play it there. Move it here first ("Connect to this
  // device: This web browser" in Spotify's device menu).
  async function useThisDevice() {
    const remote = () => [...document.querySelectorAll('button')].some((b) => /^playing on\b/i.test((b.textContent || '').trim()));
    if (!remote()) return;
    const pick = document.querySelector('[aria-label="Connect to a device"]');
    if (!pick) return;
    pick.click();
    let here = null;
    for (let k = 0; k < 20 && !(here = [...document.querySelectorAll('li')].find((li) => /this web browser/i.test(li.textContent || ''))); k++) await sleep(150);
    if (here) {
      (here.querySelector('button, [role="button"]') || here).click();
      for (let k = 0; k < 20 && remote(); k++) await sleep(200);
    }
    if (document.querySelector('#device-picker-panel, [data-testid*="device-picker"]')) pick.click();    // close the menu
  }
  window.utsUseThisDevice = useThisDevice;

  // The playing song back to its start (Spotify's position slider, as the app's seek does).
  function restart() {
    const r = document.querySelector('[data-testid="playback-progressbar"] input[type=range]');
    if (!r) return;
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(r, '0');
    r.dispatchEvent(new Event('input', { bubbles: true }));
    r.dispatchEvent(new Event('change', { bubbles: true }));
  }
  // "Add to queue" from a song's "More options" menu: its row in the playlist
  // (it: the playlist, index: the song's place), or its own page (it: the song).
  window.utsQueue = async (it, track, index) => {
    if (!it?.uri || !track) return false;
    await useThisDevice();
    const path = it.uri === 'spotify:collection:tracks' ? '/collection/tracks' : '/' + it.uri.split(':').slice(1).join('/');
    const moved = location.pathname !== path;
    open(it);
    fromLocal = true;
    render();
    if (moved) await sleep(800);
    const label = (b) => b.getAttribute('aria-label') || '';
    let more = null;
    if (it.uri.startsWith('spotify:track:')) {
      for (let k = 0; k < 40 && !(more = document.querySelector('#main-view [data-testid="action-bar-row"] [data-testid="more-button"]')); k++) await sleep(200);
    } else {
      const row = await findRow(track.split(':')[2], index);
      more = row && [...row.querySelectorAll('button')].find((b) => /^more options/i.test(label(b)));
    }
    if (!more) return false;
    more.click();
    let mi = null;
    for (let k = 0; k < 20 && !(mi = [...document.querySelectorAll('[role="menuitem"], [role="menu"] button')].find((x) => /add to queue/i.test(x.textContent || ''))); k++) await sleep(150);
    if (!mi) { document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); return false; }
    mi.click();
    return true;
  };
  // track: start at that song (its row's play button), index: its place in the list.
  window.utsPlay = async (it, shuffle, track, index) => {
    if (!it?.uri) return;
    await useThisDevice();
    const moved = location.pathname !== (it.uri === 'spotify:collection:tracks' ? '/collection/tracks' : '/' + it.uri.split(':').slice(1).join('/'));
    open(it);
    fromLocal = true;
    render();
    if (moved) await sleep(800);           // let Spotify swap in the new page first
    for (let k = 0; k < 40 && !document.querySelector('#main-view [data-testid="action-bar-row"] [data-testid="play-button"]'); k++) await sleep(200);
    const id = track && track.split(':')[2];
    const row = id && await findRow(id, index);
    const btn = row && [...row.querySelectorAll('button')].find((b) => /^(play|pause)/i.test(b.getAttribute('aria-label') || ''));   // "Pause …": it's the one playing
    if (btn) {
      await setShuffle(!!shuffle);
      if (/^pause/i.test(btn.getAttribute('aria-label') || '')) restart();   // already playing: from its start again
      else btn.click();
    } else await play(!!shuffle);
  };
  window.utsShowQueue = () => setView('queue');          // the play bar's song title

  // Queue analyzer: the app's 12 LED bars, in the playing song's row, last column
  // after the duration. Spotify's audio can't be analysed, so the bars wander.
  const viz = document.createElement('canvas');
  viz.id = 'uts-viz';
  const VZ = { level: new Array(12).fill(0), peak: new Array(12).fill(0), hold: new Array(12).fill(0), target: new Array(12).fill(0), last: 0, ctx: null, running: false };
  const FAKE = new Array(12).fill(0).map((_, i) => ({ p: Math.random() * 6, f: 0.9 + Math.random() * 1.6, base: 0.62 - i * 0.03 }));
  function placeViz() {
    if (headless) return;
    const head = document.querySelector('#queue-panel > div > div:first-child li[role="row"] [class*="legacy-list-row__header"]:not([class*="legacy-list-row__header-side"])');
    if (!head) { viz.remove(); return; }
    if (viz.parentNode !== head) head.appendChild(viz);
    vizKick();
  }
  function drawQueueViz(now) {
    if (!VZ.ctx) {
      const dpr = devicePixelRatio || 1;
      viz.width = 47 * dpr; viz.height = 25 * dpr;
      VZ.ctx = viz.getContext('2d');
      VZ.ctx.scale(dpr, dpr);
    }
    const playing = root.hasAttribute('data-wa-playing');
    if (playing && now - VZ.last > 70) {
      const t = now / 1000;
      VZ.target = FAKE.map((b) => Math.max(0.05, Math.min(1, b.base + 0.28 * Math.sin(t * b.f * 2.1 + b.p) + 0.2 * (Math.random() - 0.5))));
      VZ.last = now;
    }
    const cs = getComputedStyle(viz);
    const bar = cs.getPropertyValue('--wa-eq-bar').trim() || '#e8e8e8', peak = cs.getPropertyValue('--wa-eq-peak').trim() || '#8a8a8a';
    const g = VZ.ctx;
    g.clearRect(0, 0, 47, 25);
    let any = false;
    for (let i = 0; i < 12; i++) {
      const want = playing ? VZ.target[i] : 0;
      VZ.level[i] = want >= VZ.level[i] ? want : Math.max(want, VZ.level[i] - 0.045);
      const dots = Math.round(VZ.level[i] * 8);
      if (dots >= VZ.peak[i]) { VZ.peak[i] = dots; VZ.hold[i] = now + 450; }
      else if (now > VZ.hold[i]) VZ.peak[i] = Math.max(dots, VZ.peak[i] - 0.12);
      const x = i * 4;
      g.fillStyle = bar;
      for (let d = 0; d < dots; d++) g.fillRect(x, 25 - (d + 1) * 3 + 1, 3, 2);
      const p = Math.round(VZ.peak[i]);
      if (p > 0) { g.fillStyle = peak; g.fillRect(x, Math.max(0, 25 - p * 3 - 1), 3, 1); }
      if (dots || p) any = true;
    }
    return any || playing;
  }
  function vizFrame(now) {
    if (viz.isConnected && drawQueueViz(now)) requestAnimationFrame(vizFrame);
    else VZ.running = false;
  }
  function vizKick() { if (!VZ.running && viz.isConnected) { VZ.running = true; requestAnimationFrame(vizFrame); } }
  new MutationObserver(vizKick).observe(root, { attributes: true, attributeFilter: ['data-wa-playing'] });
  let vizQueued = false;
  const vizLater = () => { if (!vizQueued) { vizQueued = true; requestAnimationFrame(() => { vizQueued = false; placeViz(); }); } };

  const mount = () => {
    if (!document.body || headless) return;
    if (!css.isConnected) document.body.appendChild(css);     // after the skin's sheet in <head>
    if (!list.isConnected) document.body.appendChild(list);
    if (!head.isConnected) document.body.appendChild(head);
  };
  render();
  root.dataset.utsView = 'playlists';
  const start = () => {
    mount();
    new MutationObserver(mount).observe(document.body, { childList: true });
    new MutationObserver(vizLater).observe(document.body, { childList: true, subtree: true });
    setInterval(placeViz, 2000);     // rAF doesn't run while the window is hidden
    // Read the library once Spotify has drawn its sidebar.
    const wait = setInterval(() => {
      if (document.querySelector('#Desktop_LeftSidebar_Id [role="row"] [aria-labelledby^="listrow-title-"]')) {
        clearInterval(wait);
        scan();
      }
    }, 500);
  };
  if (document.body) start(); else document.addEventListener('DOMContentLoaded', start);
})();
