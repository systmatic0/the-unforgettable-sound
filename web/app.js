// The Unforgettable Sound — local library UI.
// Talks to Swift with post(cmd, args) (returns a Promise); Swift calls the
// UTS.* functions at the bottom (state, viz, toast, libraryChanged, …).
'use strict';

const post = (cmd, args = {}) => window.webkit.messageHandlers.uts.postMessage({ cmd, ...args });
const $ = (s, el = document) => el.querySelector(s);
const $$ = (s, el = document) => [...el.querySelectorAll(s)];
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
const collator = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' });
const cmp = (a, b) => collator.compare(a ?? '', b ?? '');
const sortKey = (s) => (s || '').toLowerCase().replace(/^the\s+/, '');
const fold = (s) => (s || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();
const plural = (n, w) => `${n.toLocaleString()} ${w}${n === 1 ? '' : 's'}`;
const time = (s) => {
  s = Math.max(0, Math.floor(s || 0));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), x = String(s % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2, '0')}:${x}` : `${m}:${x}`;
};
const longTime = (s) => {
  const m = Math.round((s || 0) / 60);
  return m >= 60 ? `${Math.floor(m / 60)} h ${m % 60} min` : `${m} min`;
};
// day:hour:min:sec, e.g. 3:01:31:12
const dhms = (s) => {
  s = Math.max(0, Math.round(s || 0));
  const p = (n) => String(n).padStart(2, '0');
  return `${Math.floor(s / 86400)}:${p(Math.floor((s % 86400) / 3600))}:${p(Math.floor((s % 3600) / 60))}:${p(s % 60)}`;
};
const initials =(s) => (s || '?').split(/\s+/).filter((w) => /\w/.test(w)).slice(0, 2).map((w) => [...w][0]).join('').toUpperCase() || '♫';
const pref = (k, d) => { try { return localStorage.getItem('uts.' + k) ?? d; } catch { return d; } };
const setPref = (k, v) => { try { localStorage.setItem('uts.' + k, v); } catch { /* not available */ } };

const S = {
  loaded: false,
  tracks: new Map(),          // id -> track
  albums: [], albumById: new Map(),
  artists: new Map(),         // sortKey(name) -> { key, name, albums }
  playlists: [], plById: new Map(),
  state: { id: null, playing: false, pos: 0, dur: 0, queue: [], index: -1, ctx: null, recv: 0 },
  src: 'local',               // which player the shared play bar shows: 'local' | 'spotify'
  sp: { ti: '', ar: '', art: '', pos: 0, dur: 0, playing: false, recv: 0 },   // Spotify's now playing
  detail: false,              // the song details page (F) is showing
  route: { view: 'albums' },
  history: [],
  list: null,                 // track list on screen: { ids, ctx, kind, pis? }
  sel: new Set(), anchor: -1, colsW: 0,
  sort: pref('sort', 'artist'),
  songSort: pref('songSort', 'p'),     // songs tab column (COLS); '-' prefix = reversed
  splSort: pref('splSort', ''),        // Spotify playlist pages: the same, '' = the playlist's own order
  artistSort: pref('artistSort', 't'), // artists tab column (ARTIST_COLS)
  ipod: { albums: [], playlists: [] },  // what goes on the iPod, and the connected iPod (name, room, …)
  // Spotify in this library (Library/spotify.json): your Spotify playlists,
  // albums and artists [{uri, ti, sub, img}], and Spotify songs kept in this
  // app's playlists (uri -> {ti, ar, al, art, du}).
  spLib: [], spTracks: new Map(),
  devices: [], devTracks: new Map(),   // added devices (drives, iPods), and the songs on them
  spMeta: new Map(),          // Spotify songs seen this session (search, now playing): uri -> {ti, ar, al, art, du}
  spItems: new Map(),         // playlists, albums, artists from Spotify search: uri -> {uri, ti, sub, img}
  spSearch: null,             // the last Spotify search: { q, r }
  spLists: new Map(),         // Spotify playlists opened here: uri -> { ids, img } or { error }
  spPlays: new Map(),         // Spotify songs listened to here: uri -> [count, last listen]
  spCtx: null,                // the list the Spotify song was started from (a route), for the play bar
  spWant: null,               // the Spotify song last asked for: { uri, ti }
};
// The playing Spotify song's id. Spotify sometimes plays another copy of the
// song asked for (the album's, not the playlist's: another id): it's that song.
const sameTi = (a, b) => (a || '').toLowerCase() === (b || '').toLowerCase();      // (its other copy can be spelled a bit differently)
const spNowUri = () => (S.sp.ti && S.spWant && sameTi(S.spWant.ti, S.sp.ti) ? S.spWant.uri : S.sp.uri || '');
// The list the playing Spotify song belongs to (a route): the one it was played
// from (remembered across restarts), else a Spotify playlist opened here or one
// of your playlists that has it (by id, or by title and artist).
function spCtxNow() {
  if (!S.sp.ti) return null;
  if (S.spCtx) return S.spCtx;
  const uri = spNowUri(), artist = (S.sp.ar || '').split(', ')[0];
  const has = (ids) => ids.some((id) => {
    if (id === uri) return true;
    const t = trackOf(id);
    return !!t && t.ti === S.sp.ti && t.ar.split(', ')[0] === artist;
  });
  const cur = S.route.view === 'spl' ? S.route.uri : null;
  const lists = [...S.spLists].sort(([a], [b]) => (b === cur) - (a === cur));
  for (const [u, L] of lists) if (L.ids?.length && has(L.ids)) return { view: 'spl', uri: u };
  const p = S.playlists.find((x) => x.ids.some(isSp) && has(x.ids.filter(isSp)));
  return p ? { view: 'playlist', id: p.id } : null;
}
const setSpCtx = (r) => { S.spCtx = r; setPref('spCtx', JSON.stringify(r)); };

// ---------------------------------------------------------------- library

// The library's songs; asked for one by id, it knows the connected devices' songs too
// (so they play and show in the play bar without being in the library).
class TrackMap extends Map {
  get(id) { return super.get(id) ?? S.devTracks.get(id); }
  has(id) { return super.has(id) || S.devTracks.has(id); }
}
const isDev = (id) => typeof id === 'string' && id.startsWith('dev:');
async function loadLibrary() {
  const data = JSON.parse(await post('library'));
  S.tracks = new TrackMap(data.tracks.map((t) => [t.id, t]));
  const albums = new Map();
  for (const t of data.tracks) {
    let a = albums.get(t.aid);
    if (!a) albums.set(t.aid, (a = { id: t.aid, title: t.al, artist: t.aa || t.ar, year: 0, tracks: [], added: 0, plays: 0, dur: 0, lp: 0 }));
    a.tracks.push(t);
    if (t.y) a.year = Math.max(a.year, t.y);
    a.added = Math.max(a.added, t.add);
    a.plays += t.p;
    a.dur += t.du;
    a.lp = Math.max(a.lp, t.lp || 0);
  }
  for (const a of albums.values()) {
    a.tracks.sort((x, y) => (x.dn || 1) - (y.dn || 1) || (x.n || 999) - (y.n || 999) || cmp(x.ti, y.ti));
    a.ok = a.tracks.some((t) => t.ok);
    a.discs = new Set(a.tracks.map((t) => t.dn || 1)).size;
  }
  S.albums = [...albums.values()];
  S.albumById = albums;
  S.artists = new Map();
  for (const a of S.albums) {
    const k = sortKey(a.artist);
    if (!S.artists.has(k)) S.artists.set(k, { key: k, name: a.artist, albums: [] });
    S.artists.get(k).albums.push(a);
  }
  const sp = data.spotify || {};
  S.spLib = Array.isArray(sp.library) ? sp.library : [];
  S.spTracks = new Map(Object.entries(sp.tracks || {}));
  S.spPlays = new Map(Object.entries(data.spPlays || {}));
  S.playlists = data.playlists.sort((a, b) => cmp(a.name, b.name));
  S.plById = new Map(S.playlists.map((p) => [p.id, p]));
  S.loaded = true;
}


const artistKeyOf = (t) => sortKey(S.albumById.get(t.aid)?.artist ?? t.ar);

// ---------------------------------------------------------------- Spotify in the library
// Your Spotify playlists, albums and artists sit in the tabs next to your own
// (with a small Spotify mark); clicking one opens it in the Spotify section.
// Spotify songs can be liked or put in playlists here: only here, Spotify's own
// library is never changed. A list holding both kinds plays one kind at a time.

const isSp = (id) => typeof id === 'string' && id.startsWith('spotify:');
const spType = (uri) => (uri === 'spotify:collection:tracks' ? 'playlist' : uri.split(':')[1]);
const spOfType = (type) => S.spLib.filter((x) => spType(x.uri) === type);
const spItem = (uri) => S.spLib.find((x) => x.uri === uri) || S.spItems.get(uri);
const hueOf = (s) => [...s].reduce((h, c) => (h * 31 + c.charCodeAt(0)) % 360, 0);

// A song by id: a local track, or a Spotify song shaped like one.
function trackOf(id) {
  if (!isSp(id)) return S.tracks.get(id);
  // what Spotify said this session (fresher: years, covers) over what's saved with your playlists
  const a = S.spTracks.get(id), b = S.spMeta.get(id), m = a && b ? { ...a, ...b } : a || b;
  const pl = S.spPlays.get(id);
  const p = pl?.[0] || 0;
  return m && { id, ti: m.ti || '', ar: m.ar || '', al: m.al || '', du: m.du || 0, y: m.y || 0, art: m.art || '', sp: true, ok: !m.off, p, lp: pl?.[1] || 0 };
}
// What's known about these Spotify songs, sent along when they go into a playlist.
function spMetaOf(ids) {
  const out = {};
  for (const id of ids) {
    const m = isSp(id) && (S.spMeta.get(id) || S.spTracks.get(id));
    if (m) out[id] = { ti: m.ti || '', ar: m.ar || '', al: m.al || '', art: m.art || '', du: m.du || 0, ...(m.y ? { y: m.y } : {}) };
  }
  return Object.keys(out).length ? out : undefined;
}
const like = (ids, on) => post('like', { ids, on, sp: spMetaOf(ids) });

// A Spotify playlist, album or artist opens here, as a song list like your own.
const spGo = (uri) => go({ view: 'spl', uri });
// Play a Spotify playlist, album or artist: a loaded playlist through its songs,
// otherwise from its page in the (hidden) Spotify section.
function spPlayItem(uri, shuffle = false) {
  const L = S.spLists.get(uri);
  const route = { view: 'spl', uri };
  if (L?.ids?.length) { shuffle ? spPlayTracks(shuffled(L.ids), 0, null, route, true) : spPlayTracks(L.ids, 0, uri, route); return; }
  const it = spItem(uri);
  setSpCtx(route);
  if (it) spPlayWhole(it, shuffle);
}
// Plays these Spotify songs from song i (context: the playlist or album they're
// in, so Spotify carries on through it), by Spotify's own player in its (hidden)
// page, and checks that it really started. If that player gave up, the page is
// loaded again and the song played then. Only if it can't be found (Spotify changed
// its page): the Web API, then pressing play on the song in the page.
let spPlayTok = 0, spRevivedAt = -1e9;
// Asks the hidden Spotify page (an answer always comes, or an error).
async function spAsk(op, args, ms = 15000) {
  const p = post('spApi', { op, args }).then((r) => JSON.parse(r));
  try { return await Promise.race([p, sleep(ms).then(() => ({ error: 'no answer', dead: true }))]) ?? { error: 'no answer' }; } catch (e) { return { error: String(e) }; }
}
// Loads that page again, at most once a minute.
async function spRevive() {
  if (performance.now() - spRevivedAt < 60000) return false;
  spRevivedAt = performance.now();
  toast('Reconnecting to Spotify…');
  return await post('spRevive').catch(() => false);
}
// A playlist, album or artist from its first song (or shuffled), without its songs loaded here.
async function spPlayWhole(it, shuffle) {
  const tok = ++spPlayTok;
  xQuiet();
  S.spWant = null;
  let r = await spAsk('start', { uris: [], context: it.uri, shuffle });
  if (tok !== spPlayTok || r?.ok) return;
  if (r?.noPlayer) { post('spPlay', { item: it, shuffle }); return; }
  if (await spRevive() && tok === spPlayTok) r = await spAsk('start', { uris: [], context: it.uri, shuffle, wait: 6000 }, 20000);
  if (tok === spPlayTok && !r?.ok) spCouldnt();
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function spPlayTracks(uris, i = 0, context = null, route = null, shuffle = false) {
  if (!uris.length) return;
  const tok = ++spPlayTok, want = uris[i];
  xQuiet();
  setSpCtx(route);
  S.spWant = { uri: want, ti: trackOf(want)?.ti || '' };
  post('spWant', S.spWant);              // its listens count for this id too
  markNow();
  const was = S.sp.uri;
  const ask = (op, more, ms) => spAsk(op, { uris, offset: i, context, ...more }, ms);
  // It plays: the song, or another one than before (an ad, another copy of it).
  const started = async (ms) => {
    const t0 = performance.now();
    while (performance.now() - t0 < ms && tok === spPlayTok) {
      await sleep(150);
      if (S.sp.playing && S.sp.ti && (spNowUri() === want || (S.sp.uri && S.sp.uri !== was))) return true;
    }
    return tok !== spPlayTok;        // another song was picked meanwhile: stop here
  };
  let r = await ask('start');
  if (tok !== spPlayTok || (r?.ok && await started(8000))) return;
  if (r?.ok && spNowUri() === want) {        // it's there, but not playing
    await ask('resume');
    if (tok !== spPlayTok || await started(4000)) return;
  }
  if (tok !== spPlayTok) return;
  if (!r?.noPlayer) {
    const back = await spRevive();
    if (tok !== spPlayTok) return;
    r = back ? await ask('start', { wait: 6000 }, 20000) : { error: 'not back' };
    if (tok !== spPlayTok || (r?.ok && await started(10000))) return;
  }
  if (tok !== spPlayTok) return;
  if (!r?.noPlayer) { spCouldnt(); return; }
  for (const fresh of [false, true]) {
    const w = await ask('play', { fresh });
    if (tok !== spPlayTok) return;
    if (w?.error) break;                     // refused: no point asking again
    if (await started(2000)) return;
  }
  if (tok !== spPlayTok) return;
  started(20000).then((ok) => { if (!ok) spCouldnt(); });
  const it = route?.view === 'spl' && spItem(route.uri);
  // Shuffle: Spotify's own shuffle there (it picks the first song itself).
  const list = it && S.spLists.get(route.uri)?.ids;
  if (shuffle && it) post('spPlay', { item: it, shuffle: true, track: want, index: list ? list.indexOf(want) : -1 });
  else if (it && context) post('spPlay', { item: it, track: want, index: list ? list.indexOf(want) : i });   // its place in Spotify's order (the page may be sorted)
  else post('spPlay', { item: { uri: want, ti: trackOf(want)?.ti || '', sub: '', img: '' }, track: want });
}
const spCouldnt = () => { S.spWant = null; markNow(); toast('Spotify didn’t start the song. Check that you’re signed in (Spotify section) and online.'); };
// A Spotify playlist's songs, read from Spotify (kept for this session; read
// again each time it's opened, so changes show up).
// 100 songs at a time: the first 100 show at once, the rest when all are in.
const spLoading = new Set();
async function spLoad(uri) {
  if (spLoading.has(uri)) return;
  spLoading.add(uri);
  const shown = () => S.route.view === 'spl' && S.route.uri === uri;
  const redraw = () => {
    if (shown()) {
      const sc = view.scrollTop; render(); view.scrollTop = sc;
      const r = S.scrollToNow && $('#view .row.now');
      if (r) { r.scrollIntoView({ block: 'center' }); S.scrollToNow = false; }
    }
    if (S.src === 'spotify') paintNowPlaying();     // the play bar's link may now know its list
  };
  const ids = [], added = {}, seen = new Set(), old = S.spLists.get(uri);
  let img = '', err = null;
  for (let offset = 0; offset < 10000; offset += 100) {
    let r;
    try { r = JSON.parse(await post('spApi', { op: 'list', args: { uri, offset } })); } catch (e) { r = { error: String(e) }; }
    if (r?.error || !r?.tracks) { err = r?.error || 'no answer'; break; }
    for (const t of r.tracks) if (!seen.has(t.uri)) { seen.add(t.uri); ids.push(t.uri); if (t.add) { added[t.uri] = t.add; delete t.add; } S.spMeta.set(t.uri, t); }
    img = img || r.img;
    if (r.ti && !spItem(uri)) S.spItems.set(uri, { uri, ti: r.ti, sub: r.sub || '', img: r.img || '' });      // an album opened before, after a restart
    if (!r.more) break;
    if (offset === 0 && !old?.ids?.length) { S.spLists.set(uri, { ids: [...ids], added, img, seenAt: Date.now(), partial: true }); redraw(); }
  }
  spLoading.delete(uri);
  // songs Spotify sent without a year: ask their albums (not Liked Songs: it shows no years)
  const noYear = uri === 'spotify:collection:tracks' ? [] : [...new Set(ids.map((id) => S.spMeta.get(id)).filter((m) => m && !m.y && m.alu).map((m) => m.alu))];
  if (noYear.length) post('spApi', { op: 'years', args: { albums: noYear } }).then((r) => {
    const years = JSON.parse(r)?.years || {};
    let n = 0;
    for (const id of ids) { const m = S.spMeta.get(id); if (m && !m.y && years[m.alu]) { m.y = years[m.alu]; n++; } }
    if (n) redraw();
  }).catch(() => {});
  if (err && !ids.length) setTimeout(() => { if (shown() && !spLoading.has(uri)) spLoad(uri); }, 3000);
  S.spLists.set(uri, err && !ids.length ? { error: err, ids: old?.ids || [], added: old?.added, seenAt: Date.now() } : { ids, added, img: img || old?.img, seenAt: Date.now() });
  redraw();
}
// Spotify songs next in Spotify's queue, in order: through its Web API, else by
// "Add to queue" in the hidden Spotify page (in this playlist when it's one of
// Spotify's, or on the song's own page).
async function spQueueNext(ids) {
  if (xOther(ids.filter(isSp))) { xQueue(ids.filter(isSp), true); return; }
  const route = S.route.view === 'spl' ? S.route.uri : null;
  let n = 0;
  for (const id of ids.filter(isSp)) {
    let r;
    try { r = JSON.parse(await post('spApi', { op: 'queue', args: { uri: id } })); } catch (e) { r = { error: String(e) }; }
    let ok = !r?.error;
    if (!ok) {
      const list = route && S.spLists.get(route)?.ids;
      const it = route && spItem(route);
      ok = await post('spQueue', it && list?.includes(id)
        ? { item: it, track: id, index: list.indexOf(id) }
        : { item: { uri: id, ti: trackOf(id)?.ti || '', sub: '', img: '' }, track: id });
    }
    if (ok) n++;
  }
  toast(n ? (n === 1 ? `Playing next: ${trackOf(ids.find(isSp))?.ti || 'song'}` : `${plural(n, 'song')} playing next`) : 'Couldn’t add it to Spotify’s queue');
}

// From song i: the songs of its kind (local ones in the app's player, Spotify ones in Spotify).
// shuffled: the list is already in a random order (so not Spotify's own order).
function playMixed(ids, i = 0, ctx = null, shuffledList = false) {
  if (!ids.length) return;
  const sp = isSp(ids[i]);
  const same = ids.filter((x) => isSp(x) === sp);
  const at = ids.slice(0, i).filter((x) => isSp(x) === sp).length;
  if (!sp) { playIds(same, at, ctx); return; }
  const route = ctx?.kind === 'spl' ? { view: 'spl', uri: ctx.id } : ctx?.kind === 'playlist' ? { view: 'playlist', id: ctx.id } : null;
  spPlayTracks(same, at, ctx?.kind === 'spl' && !shuffledList ? ctx.id : null, route, shuffledList);
}

// Spotify covers come in sizes; Spotify's sidebar gives small ones (60–300px).
// The 640px one of the same picture, for tiles and page headers.
const spBig = (u) => (u || '')
  .replace(/^(https:\/\/mosaic\.scdn\.co\/)(60|300)\//, '$1640/')
  .replace(/(\/image\/ab67706c0000)(d72c|da84)/, '$1bebb')
  .replace(/(\/image\/ab67706f0000)(36f3|0002)/, '$10003')
  .replace(/(\/image\/ab67616d0000)(e1a3|1e02|4851)/, '$1b273')
  .replace(/liked-songs-64\.png$/, 'liked-songs-640.png');
const spCoverHTML = (src, title, cls = '') => {
  const big = cls.includes('sm') ? src : spBig(src);     // list rows keep the small one
  return `<div class="cover ${cls}" style="--h:${hueOf(title || src || '')}"><span class="ph">${esc(initials(title))}</span>` +
    (src ? `<img src="${esc(big)}" data-small="${esc(src)}" loading="lazy" draggable="false" alt=""` +
      ` onerror="if (this.dataset.small && this.src !== this.dataset.small) this.src = this.dataset.small; else this.remove()">` : '') + '</div>';
};
const SP_KIND = { playlist: 'Playlist', album: 'Album', artist: 'Artist' };
const spTileHTML = (it) => {
  const type = spType(it.uri);
  // Playlists: their song count (no owner)
  const sub = type === 'playlist' ? spCountText(it) : it.sub || SP_KIND[type] || '';
  return `<div class="tile sp${type === 'artist' ? ' round' : ''}" data-sp="${esc(it.uri)}">` +
    spCoverHTML(it.img, it.ti).replace(/<\/div>$/, `<i class="spm"></i><button class="play" data-sp-play="${esc(it.uri)}" title="Play"></button></div>`) +
    `<div class="t" title="${esc(it.ti)}">${esc(it.ti)}</div><div class="s">${sub ? esc(sub) : '&nbsp;'}</div></div>`;
};
// How many songs a Spotify playlist has: from its songs when opened here, else
// asked of Spotify (spCountAll), kept between launches.
let spCounts = (() => { try { return new Map(Object.entries(JSON.parse(pref('spCounts', '{}')))); } catch { return new Map(); } })();
function spCountText(it) {
  const L = S.spLists.get(it.uri);
  const n = L?.ids?.length && !L.partial ? L.ids.length : spCounts.get(it.uri)
    ?? (/^(\d[\d,.\s]*) songs?$/i.exec(it.sub || '') ? parseInt(it.sub.replace(/\D/g, ''), 10) : null);
  return n == null ? '' : plural(n, 'song');
}
// Once a session, when the Playlists tab shows: every Spotify playlist's count,
// one after another, each tile updated as its number comes in.
let spCounting = false;
async function spCountAll() {
  if (spCounting) return;
  spCounting = true;
  for (const it of spOfType('playlist')) {
    let r;
    try { r = JSON.parse(await post('spApi', { op: 'count', args: { uri: it.uri } })); } catch { r = null; }
    if (typeof r?.n !== 'number') continue;
    spCounts.set(it.uri, r.n);
    const el = $(`#view .tile[data-sp="${CSS.escape(it.uri)}"] .s`);
    if (el) el.textContent = spCountText(it) || ' ';
  }
  setPref('spCounts', JSON.stringify(Object.fromEntries(spCounts)));
}

// A Spotify artist you follow with the same name as one of yours.
const spArtistFor = (key) => spOfType('artist').find((x) => sortKey(x.ti) === key);

// ---------------------------------------------------------------- routing

// A list (Albums, Artists, Playlists, Songs) keeps where it was scrolled to while you're
// in one of its pages (an album, an artist…): its tab in the sidebar, or the breadcrumb
// there, goes back to the same place.
S.listScroll = {};
const LISTS = ['albums', 'artists', 'playlists', 'songs'];
function go(route, push = true) {
  const sc = $('#view').scrollTop;
  if (push) S.history.push({ route: S.route, scroll: sc });
  if (LISTS.includes(S.route.view) && !S.route.key && !S.route.q) S.listScroll[S.route.view] = sc;
  const backTo = LISTS.includes(route.view) && Object.keys(route).length === 1 && topOf(S.route) === route.view && S.route.view !== route.view;
  if (S.history.length > 100) S.history.shift();
  S.route = route;
  if (route.view === 'lastfm') S.lfVisit++;      // its top lists load again
  S.scrollToNow = false;
  S.sel.clear();
  S.anchor = -1;
  showHome(false);              // e.g. the play bar's song title, clicked from Home
  if (route.view !== 'search') $('#search').value = '';
  setPref('route', JSON.stringify(route));
  render();
  $('#view').scrollTop = backTo ? S.listScroll[route.view] || 0 : 0;
}

function back() {
  const h = S.history.pop();
  if (!h) return;
  S.route = h.route;
  S.sel.clear();
  if (h.route.view !== 'search') $('#search').value = '';
  setPref('route', JSON.stringify(h.route));
  render();
  $('#view').scrollTop = h.scroll;
}

const topOf = (r) => (r.view === 'spl' && spType(r.uri) === 'album' ? '' : r.view === 'songs' && r.key ? 'artists' : ({ dev: 'devices', album: 'albums', artist: 'artists', playlist: 'playlists', spl: 'playlists', search: '', lfartist: 'lastfm', ipod: 'devices', icloud: 'devices' })[r.view] ?? r.view);

// Now Playing: the album, playlist or song list the playing song was started
// from (the smallest one); songs queued one by one show their album.
// The list on screen is the one playing (local or Spotify): its Play button
// always starts the list again.
const nowAny = () => (S.src === 'spotify' ? spCtxNow() : nowRoute());
const listIsNow = () => sameRoute(nowAny(), S.route);
const playBtnHTML = (ok) => {
  const now = listIsNow(), on = now && cur().playing;
  return `<button class="btn primary play-btn${now ? ' now' : ''}${on ? ' on' : ''}" data-act="play"${ok ? '' : ' disabled'}>` +
    'Play</button>';
};
function paintPlayBtn() {
  const b = $('#view .hero [data-act="play"]');
  if (b) b.outerHTML = playBtnHTML(!b.disabled);
}

function nowRoute() {
  const st = S.state, t = S.tracks.get(st.id);
  if (!t) return null;
  const c = st.ctx;
  if (c?.kind === 'album' && S.albumById.has(c.id)) return { view: 'album', id: c.id };
  if (c?.kind === 'playlist' && S.plById.has(c.id)) return { view: 'playlist', id: c.id };
  if (c?.kind === 'songs') return c.id ? { view: 'songs', key: c.id } : { view: 'songs' };
  return S.albumById.has(t.aid) ? { view: 'album', id: t.aid } : { view: 'queue' };
}
const sameRoute = (a, b) => !!a && !!b && a.view === b.view && (a.id ?? '') === (b.id ?? '') && (a.key ?? '') === (b.key ?? '') && (a.uri ?? '') === (b.uri ?? '');

function goNowPlaying() {
  const r = nowRoute();
  if (!r) { toast('Nothing is playing'); return; }
  if (!sameRoute(r, S.route)) go(r);
  $('#view .row.now')?.scrollIntoView({ block: 'center' });
}

// In a tab's own page (an album, an artist, a playlist) its tab reads as a breadcrumb,
// "Albums / Demon Days": a click goes back to the list, scrolled where it was.
function crumbOf(r) {
  if (r.view === 'album') return S.albumById.get(r.id)?.title;
  if (r.view === 'artist' || (r.view === 'songs' && r.key)) return S.artists.get(r.key)?.name;
  if (r.view === 'playlist') return S.plById.get(r.id)?.name;
  if (r.view === 'spl' && spType(r.uri) !== 'album') return spItem(r.uri)?.ti;
  return '';
}
function paintNav() {
  // the tab the page belongs to (an album: Albums; a playlist, also Spotify's: Playlists), the playing one's too
  const top = topOf(S.route), crumb = crumbOf(S.route) || '';
  $$('#top a[data-view]').forEach((a) => {
    const on = a.dataset.view === top;
    a.classList.toggle('on', on);
    const label = a.querySelector('.nav-label') || (() => {       // the tab's name, in its own span (once)
      const sp = document.createElement('span');
      sp.className = 'nav-label';
      [...a.childNodes].filter((n) => n.nodeType === 3 && n.textContent.trim()).forEach((n) => sp.append(n));
      a.append(sp);
      return sp;
    })();
    let c = a.querySelector('.nav-crumb');
    if (on && crumb) {
      if (!c) { c = document.createElement('span'); c.className = 'nav-crumb'; a.append(c); }
      c.textContent = crumb;
      a.title = `${label.textContent} / ${crumb}`;
    } else if (c) { c.remove(); a.title = ''; }
  });
  paintIPodBadge();
}
function paintIPodBadge() {
  const a = $('#top a[data-view="devices"]');
  if (!a) return;
  const p = ipodPending() || S.devices.some(drivePending);
  a.classList.toggle('badge', p);
  a.title = p ? 'Changes waiting for the next sync' : '';
}

function render() {
  paintNav();
  $('#top-info').textContent = '';      // the Songs tab fills it
  S.list = null;
  S.colsW = 0;                          // the room the columns need (headHTML): narrower, it scrolls sideways
  const v = $('#view');
  if (!S.loaded) { v.innerHTML = ''; return; }
  const r = S.route;
  if (!S.tracks.size && !['playlists', 'spl', 'search', 'queue', 'devices', 'dev', 'ipod', 'icloud', 'lastfm', 'lfartist', 'settings'].includes(r.view)) { v.innerHTML = emptyHTML(); return; }
  const oldCover = $('#view .hero > .cover');      // the same page drawn again (sorting, loading): keep its cover, no flash
  v.innerHTML = {
    albums: albumsHTML, album: albumHTML, artists: artistsHTML, artist: artistHTML,
    songs: songsHTML, playlists: playlistsHTML, playlist: playlistHTML, spl: splHTML, queue: queueHTML, search: searchHTML, devices: devicesHTML, dev: devicesHTML, ipod: devicesHTML, icloud: devicesHTML, lastfm: lastfmHTML, settings: settingsHTML, lfartist: lfArtistHTML,
  }[r.view]?.(r) ?? albumsHTML();
  v.style.setProperty('--cols-w', S.colsW + 'px');
  v.classList.toggle('cols', S.colsW > 0);
  const newCover = $('#view .hero > .cover');
  if (oldCover && newCover && oldCover.outerHTML === newCover.outerHTML) newCover.replaceWith(oldCover);
  if (r.view === 'ipod' || r.view === 'icloud') $('#dev-' + r.view)?.scrollIntoView({ block: 'start' });      // (old links: that device)
  markNow();
  paintSel();
}

// ---------------------------------------------------------------- views

const SORTS = { artist: 'Artist', year: 'Year', added: 'Recently Added', played: 'Recently Played', plays: 'Most Played', title: 'Title' };

function sortAlbums(list, by = S.sort) {
  const byArtist = (a, b) => cmp(sortKey(a.artist), sortKey(b.artist)) || a.year - b.year || cmp(a.title, b.title);
  const f = {
    artist: byArtist,
    year: (a, b) => b.year - a.year || byArtist(a, b),
    added: (a, b) => b.added - a.added || byArtist(a, b),
    played: (a, b) => b.lp - a.lp || byArtist(a, b),
    plays: (a, b) => b.plays - a.plays || byArtist(a, b),
    title: (a, b) => cmp(sortKey(a.title), sortKey(b.title)),
  }[by] ?? byArtist;
  return [...list].sort(f);
}

function coverHTML(a, cls = '', extra = '') {
  if (!a) return `<div class="cover ${cls}"><span class="ph">♫</span>${extra}</div>`;
  const hue = parseInt(a.id.slice(-3), 16) % 360;
  return `<div class="cover ${cls}" style="--h:${hue}"><span class="ph">${esc(initials(a.title))}</span>` +
    `<img src="art/${a.id}" loading="lazy" draggable="false" alt="" onerror="this.remove()">${extra}</div>`;
}

function mosaicHTML(ids, cls = '') {
  const pics = [], seen = new Set();          // local album ids, or Spotify cover URLs
  for (const id of ids) {
    const t = trackOf(id), k = t && (t.sp ? t.art : t.aid);
    if (!k || seen.has(k)) continue;
    seen.add(k);
    pics.push(t.sp ? { src: t.art } : { aid: t.aid });
    if (pics.length === 4) break;
  }
  if (pics.length < 4) {
    const p = pics[0];
    return p?.src ? spCoverHTML(p.src, '', cls) : coverHTML(S.albumById.get(p?.aid), cls);
  }
  return `<div class="cover mosaic ${cls}">` +
    pics.map((p) => `<img src="${esc(p.src || 'art/' + p.aid)}" draggable="false" alt="" onerror="this.style.visibility='hidden'">`).join('') + '</div>';
}

const tileHTML = (a) =>
  `<div class="tile${a.ok ? '' : ' off'}" data-album="${a.id}">` +
  coverHTML(a, '', `<button class="play" data-play-album="${a.id}" title="Play"></button>`) +
  `<div class="t" title="${esc(a.title)}">${esc(a.title)}</div>` +
  `<div class="s">${esc(a.artist)}${a.year ? ' · ' + a.year : ''}</div></div>`;

// Song list columns: right-click the column titles to add or remove some (kept per
// kind of list). Title always shows.
const COLS = {            // label (in the menu, if another), width it needs, what it shows
  t: { label: 'Title', w: 150 },
  a: { label: 'Artist', w: 90, cell: (t) => esc(t.ar) },
  al: { label: 'Album', w: 90, cell: (t) => esc(t.al) },
  aa: { label: 'Album Artist', w: 90, cell: (t) => esc(t.aa || '') },
  g: { label: 'Genre', w: 70, cell: (t) => esc(t.g || '') },
  tn: { label: 'Track', menu: 'Track Number', w: 44, cell: (t) => t.n || '' },
  d: { label: 'Time', w: 44, cell: (t) => (t.sp && !t.du ? '' : time(t.du)) },
  y: { label: 'Year', w: 44, cell: (t) => t.y || '' },
  p: { label: 'Plays', w: 52, cell: (t) => t.p || '' },
  lp: { label: 'Last Played', w: 96, cell: (t) => dayText(t.lp) },
  add: { label: 'Date Added', w: 96, cell: (t) => dayText(t.add) },
  sz: { label: 'Size', w: 64, cell: (t) => (t.sz ? (t.sz / 1e6).toFixed(1) + ' MB' : '') },
  ft: { label: 'Type', menu: 'File Type', w: 48, cell: (t) => esc(t.ft || '') },
};
const dayFmt = new Intl.DateTimeFormat(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
const dayText = (at) => (at ? dayFmt.format(at * 1000) : '');
const ALL_COLS = Object.keys(COLS).slice(1), USUAL_COLS = ['a', 'al', 'd', 'y', 'p'];
const COL_SETS = {        // which each kind of list offers, and shows until changed
  songs: [ALL_COLS, USUAL_COLS], playlist: [ALL_COLS, USUAL_COLS], search: [ALL_COLS, USUAL_COLS], queue: [ALL_COLS, USUAL_COLS],
  album: [ALL_COLS.filter((k) => k !== 'al'), ['d', 'p']],             // (Artist too when the songs' artists differ)
  spl: [['a', 'al', 'd', 'y', 'p', 'lp', 'add'], USUAL_COLS],            // what Spotify tells
};
S.cols = (() => { try { return JSON.parse(pref('cols', '')) || {}; } catch { return {}; } })();     // kind -> { column: shown } where changed
// { kind, has: the columns it offers, on: those shown }; not: ones this list can't have, also: ones it shows by itself
function colsOf(kind, not = [], also = []) {
  const [offer, usual] = COL_SETS[kind], mine = S.cols[kind] || {};
  const has = offer.filter((k) => !not.includes(k));
  return { kind, has, on: has.filter((k) => mine[k] ?? (usual.includes(k) || also.includes(k))) };
}
// The titles; attr, cur: they sort (the attribute a click looks for, the sort now).
function headHTML(C, attr = '', cur = '') {
  const rev = cur.startsWith('-'), key = cur.replace(/^-/, '');
  S.colsW = Math.max(S.colsW, 80 + COLS.t.w + C.on.reduce((n, k) => n + 12 + COLS[k].w, 0));
  return `<div class="row head sticky" data-cols="${C.kind}" data-has="${C.has.join()}" data-on="${C.on.join()}">` + ['t', ...C.on].map((k) =>
    attr ? `<span class="${k}${k === key ? ' on' : ''}" data-${attr}="${k}" title="Sort by ${COLS[k].label}"><b class="lbl">${COLS[k].label}</b>${k === key ? `<i class="arr${rev ? ' up' : ''}"></i>` : ''}</span>`
      : `<span class="${k}">${COLS[k].label}</span>`).join('') + '<span class="eq"></span></div>';
}
// The titles' menu. How: what toggling does (Artists has its own columns).
function colsMenu(head, x, y) {
  const kind = head.dataset.cols, has = head.dataset.has.split(',').filter(Boolean), on = head.dataset.on.split(',');
  const set = kind === 'artists' ? ARTIST_COLS : COLS;
  const redraw = () => {
    setPref('cols', JSON.stringify(S.cols));
    const top = view.scrollTop, left = view.scrollLeft;
    render();
    view.scrollTop = top; view.scrollLeft = left;
  };
  showMenu(x, y, [...has.map((k) => ({ label: set[k].menu || set[k].label, check: on.includes(k), act: () => {
    S.cols[kind] = { ...S.cols[kind], [k]: !on.includes(k) };
    // the column it was sorted by goes: by title (Spotify's own order there)
    const w = { songs: 'songSort', spl: 'splSort', artists: 'artistSort' }[kind];
    if (w && on.includes(k) && S[w].replace(/^-/, '') === k) { S[w] = kind === 'spl' ? '' : 't'; setPref(w, S[w]); }
    redraw();
  } })), '-', { label: 'Reset Columns', disabled: !S.cols[kind], act: () => { delete S.cols[kind]; redraw(); } }]);
}

function rowHTML(t, i, o) {
  return `<div class="row${o.z ? ' z' : ''}${t.ok ? '' : ' off'}${t.sp ? ' sp' : ''}${o.cls ? ' ' + o.cls : ''}" data-i="${i}" data-id="${esc(t.id)}"` +
    `${o.pi != null ? ` data-pi="${o.pi}" draggable="true"` : ''}>` +
    `<span class="t">${esc(t.ti)}</span>` +      // no number column: lists all start with the title
    o.cols.on.map((k) => `<span class="${k}">${COLS[k].cell(t)}</span>`).join('') +
    `<span class="eq"></span></div>`;
}

function emptyHTML() {
  return `<div class="empty"><div><h2>Your local library is empty</h2>
    <p>Drop music folders or songs anywhere on this window, or choose File ▸ Add to Library… (⌘O).<br>
    Your files stay where they are.</p>
    <div class="actions center"><button class="btn primary" data-act="import">Add Music…</button>
    <button class="btn" data-act="importam">Import from Apple Music…</button></div></div></div>`;
}

const gone = () => `<div class="empty"><div><h2>Not in your library any more</h2></div></div>`;

function albumsHTML() {
  // only your own albums here; Spotify's are found by searching
  return `<div class="toolbar"><span class="spacer"></span>
    <label>Sort <select id="sort">${Object.entries(SORTS).map(([k, v]) => `<option value="${k}"${k === S.sort ? ' selected' : ''}>${v}</option>`).join('')}</select></label></div>
    <div class="grid">${sortAlbums(S.albums.filter(here)).map(tileHTML).join('')}</div>`;
}

function albumHTML({ id }) {
  const a = S.albumById.get(id);
  if (!a) return gone();
  S.list = { ids: a.tracks.map((t) => t.id), ctx: { kind: 'album', id: a.id, name: a.title }, kind: 'album' };
  const multi = new Set(a.tracks.map((t) => t.ar)).size > 1;     // a compilation / soundtrack: keep the Artist column
  const C = colsOf('album', [], multi ? ['a'] : []);
  let rows = '', disc = 0, z = 0;
  a.tracks.forEach((t, i) => {
    if (a.discs > 1 && (t.dn || 1) !== disc) {
      disc = t.dn || 1;
      rows += `<div class="disc">Disc ${disc}</div>`;
      z = 0;
    }
    rows += rowHTML(t, i, { cols: C, z: z++ % 2 });
  });
  $('#top-info').textContent = `${plural(a.tracks.length, 'song')}, ${time(a.dur)} total time`;     // the status bar at the bottom
  return `<div class="hero">${coverHTML(a)}<div class="info"><h1>${esc(a.title)}</h1>
    <div class="meta"><a data-artist="${esc(sortKey(a.artist))}">${esc(a.artist)}</a>${a.year ? ' · ' + a.year : ''}</div>
    <div class="actions">${playBtnHTML(true)}<button class="btn" data-act="shuffle">Shuffle</button>${moreBtn('album', a.id)}</div></div></div>
    ${headHTML(C)}
    <div class="list">${rows}</div>`;
}

// A click on an album's (or Spotify list's) cover: the cover filling the window (not full screen);
// a click or any key closes it. Local covers come as large as they are (art/<album>?full).
function showArt(img) {
  const v = document.createElement('div');
  v.id = 'artview';
  const pic = document.createElement('img');
  pic.src = img.currentSrc || img.src;
  pic.draggable = false;
  v.append(pic);
  const m = /^(?:uts:\/\/app\/)?art\/([^?]+)$/.exec(img.getAttribute('src') || '');
  if (m) { const big = new Image(); big.onload = () => { pic.src = big.src; }; big.src = 'art/' + m[1] + '?full'; }
  const close = () => { v.remove(); removeEventListener('keydown', key, true); };
  const key = (e) => { if (e.metaKey) return; e.preventDefault(); e.stopImmediatePropagation(); close(); };
  v.addEventListener('click', close);
  addEventListener('keydown', key, true);
  document.body.append(v);
}
$('#view').addEventListener('click', (e) => {
  const c = e.target.closest('.hero > .cover');
  const img = c?.querySelector('img');
  if (img && img.naturalWidth) showArt(img);
});

const ARTIST_COLS = {
  t: { label: 'Artist', w: 150 },
  a: { label: 'Albums', w: 70, of: (r) => r.albums.length },
  s: { label: 'Songs', w: 70, of: (r) => r.albums.reduce((n, a) => n + a.tracks.length, 0) },
  p: { label: 'Plays', w: 70, of: (r) => r.albums.reduce((n, a) => n + a.plays, 0) },
  lp: { label: 'Last Played', w: 96, day: true, of: (r) => r.albums.reduce((n, a) => Math.max(n, a.lp), 0) },
  add: { label: 'Date Added', w: 96, day: true, of: (r) => r.albums.reduce((n, a) => Math.max(n, a.added), 0) },
};
// Songs and albums whose files aren't on this Mac (nor in iCloud Music) are left out
// of Songs, Albums and Artists; playlists and search still show them, greyed.
const here = (x) => x.ok;

function artistsHTML() {
  const rev = S.artistSort.startsWith('-'), key = S.artistSort.replace(/^-/, '');
  const byName = (a, b) => cmp(a.key, b.key), of = ARTIST_COLS[key]?.of;
  const f = of ? (a, b) => of(b) - of(a) : byName;
  // only your own artists (Spotify's are found by searching), and only ones with songs on this Mac
  const rows = [...S.artists.values()].filter((r) => r.albums.some(here));
  const list = rows.sort((a, b) => (rev ? -1 : 1) * f(a, b) || byName(a, b));
  const has = Object.keys(ARTIST_COLS).slice(1), on = has.filter((k) => S.cols.artists?.[k] ?? ['a', 'p'].includes(k));
  const head = ['t', ...on].map((k) => [k, ARTIST_COLS[k].label]).map(([k, label]) =>
    `<span class="${k}${k === key ? ' on' : ''}" data-asort="${k}" title="Sort by ${label}"><b class="lbl">${label}</b>${k === key ? `<i class="arr${rev ? ' up' : ''}"></i>` : ''}</span>`).join('');
  const cell = (r, k) => { const v = ARTIST_COLS[k].of(r); return ARTIST_COLS[k].day ? dayText(v) : (v || '').toLocaleString(); };
  return `<div class="artists"><div class="row head sticky" data-cols="artists" data-has="${has.join()}" data-on="${on.join()}">${head}</div><div class="list">` +
    list.map((r, i) => `<div class="row link${i % 2 ? ' z' : ''}" data-artist="${esc(r.key)}"><span class="t">${esc(r.name)}</span>` +
      on.map((k) => `<span class="${k}">${cell(r, k)}</span>`).join('') + '</div>').join('') + '</div></div>';
}

function artistHTML({ key }) {
  const r = S.artists.get(key);
  if (!r) return gone();
  const albums = sortAlbums(r.albums.filter(here), 'artist');
  return `<div class="toolbar"><h1>${esc(r.name)}</h1><span class="spacer"></span>
    <button class="btn" data-go='${esc(JSON.stringify({ view: 'songs', key }))}'>Show All Songs</button></div>
    <div class="grid">${albums.map(tileHTML).join('')}</div>`;
}

// Sorting by a column (Songs tab, Spotify playlists); click its title again to reverse.
const SONG_SORTS = {
  t: (a, b) => cmp(sortKey(a.ti), sortKey(b.ti)),
  a: (a, b) => cmp(sortKey(a.ar), sortKey(b.ar)) || cmp(sortKey(a.al), sortKey(b.al)) || (a.dn || 1) - (b.dn || 1) || (a.n || 999) - (b.n || 999),
  al: (a, b) => cmp(sortKey(a.al), sortKey(b.al)) || (a.dn || 1) - (b.dn || 1) || (a.n || 999) - (b.n || 999),
  p: (a, b) => b.p - a.p || (b.lp || 0) - (a.lp || 0),
  d: (a, b) => a.du - b.du,
  y: (a, b) => (b.y || 0) - (a.y || 0),
  lp: (a, b) => (b.lp || 0) - (a.lp || 0),
  add: (a, b) => (b.add || 0) - (a.add || 0),
  sz: (a, b) => (b.sz || 0) - (a.sz || 0),
  ft: (a, b) => !a.ft - !b.ft || cmp(a.ft, b.ft),
  g: (a, b) => !a.g - !b.g || cmp(a.g, b.g),
  aa: (a, b) => !a.aa - !b.aa || cmp(sortKey(a.aa), sortKey(b.aa)),
  tn: (a, b) => (a.n || 999) - (b.n || 999),
};
function songsHTML(route = {}) {
  const rev = S.songSort.startsWith('-'), key = S.songSort.replace(/^-/, '');
  const f = SONG_SORTS[key] ?? SONG_SORTS.p;
  const artist = route.key ? S.artists.get(route.key) : null;    // an artist's "Show All Songs"
  if (route.key && !artist) return gone();
  const all = (artist ? artist.albums.flatMap((a) => a.tracks) : [...S.tracks.values()]).filter(here);
  const list = all.sort((a, b) => (rev ? -1 : 1) * f(a, b) || SONG_SORTS.a(a, b));
  S.list = { ids: list.map((t) => t.id), ctx: { kind: 'songs', id: route.key || '', name: artist ? artist.name : 'Songs' }, kind: 'songs' };
  const C = colsOf('songs');
  // The whole library: its totals sit in the top bar, next to the tabs.
  if (!artist) $('#top-info').textContent = [
    plural(list.length, 'song'),
    dhms(list.reduce((s, t) => s + (t.du || 0), 0)) + ' total time',
    gb(list.reduce((s, t) => s + (t.sz || 0), 0)),
  ].join(', ');
  const top = artist ? `<div class="toolbar"><h1>${esc(artist.name)}</h1><span class="count">All Songs</span></div>` : '';
  return `${top}
    ${headHTML(C, 'ssort', S.songSort)}
    <div class="list">${list.map((t, i) => rowHTML(t, i, { cols: C, z: i % 2 })).join('')}</div>`;
}

function playlistsHTML() {
  const tiles = S.playlists.map((p) => {
    const dur = p.ids.reduce((s, i) => s + (trackOf(i)?.du || 0), 0);
    return `<div class="tile" data-playlist="${p.id}">` +
      mosaicHTML(p.ids).replace('</div>', `<button class="play" data-play-playlist="${p.id}" title="Play"></button></div>`) +
      `<div class="t">${esc(p.name)}</div><div class="s">${plural(p.ids.length, 'song')}${dur && p.id !== 'liked' ? ', ' + dhms(dur) : ''}</div></div>`;   // Liked Songs: the count only
  });
  return `<div class="grid"><div class="tile new" data-act="newpl"><div class="cover"><i class="ic ic-plus big"></i></div><div class="t">New Playlist</div><div class="s">&nbsp;</div></div>${tiles.join('')}${spOfType('playlist').map(spTileHTML).join('')}</div>` + (setTimeout(spCountAll, 0), '');
}

function playlistHTML({ id }) {
  const p = S.plById.get(id);
  if (!p) return gone();
  const entries = p.ids.map((tid, pi) => ({ t: trackOf(tid), pi })).filter((e) => e.t);
  S.list = { ids: entries.map((e) => e.t.id), pis: entries.map((e) => e.pi), ctx: { kind: 'playlist', id: p.id, name: p.name }, kind: 'playlist', plId: p.id };
  const dur = entries.reduce((s, e) => s + e.t.du, 0), C = colsOf('playlist');
  return `<div class="hero">${mosaicHTML(p.ids)}<div class="info"><h1>${esc(p.name)}</h1>
    <div class="meta">${plural(entries.length, 'song')}${dur ? ', ' + dhms(dur) + ' total time' : ''}</div>
    <div class="actions">${playBtnHTML(true)}<button class="btn" data-act="shuffle">Shuffle</button>
    ${moreBtn('playlist', p.id)}<button class="btn" data-act="rename">Rename…</button><button class="btn" data-act="delete">Delete…</button></div></div></div>
    ${entries.length ? '' : '<p class="note">Add songs from an album: right-click a song or use “Add to Playlist…”.</p>'}
    ${entries.length ? headHTML(C) : ''}
    <div class="list nonum">${entries.map((e, i) => rowHTML(e.t, i, { cols: C, z: i % 2, pi: e.pi })).join('')}</div>`;
}

// A Spotify playlist (or Spotify's Liked Songs), its songs read from Spotify.
function splHTML({ uri }) {
  const it = spItem(uri) || { uri, ti: spType(uri) === 'album' ? '' : 'Spotify playlist', sub: '', img: '' };
  const L = S.spLists.get(uri);
  if (!spLoading.has(uri) && (!L || !L.seenAt || Date.now() - L.seenAt > 5000)) {
    if (L) L.seenAt = Date.now();
    setTimeout(() => spLoad(uri), 0);
  }
  let ids = (L?.ids || []).filter((id) => trackOf(id));
  const track = (id) => ({ ...trackOf(id), add: L?.added?.[id] });      // when it came into this list
  // Spotify doesn't give the years of Liked Songs; an album's songs weren't added one by one
  const C = colsOf('spl', uri === 'spotify:collection:tracks' ? ['y'] : spType(uri) === 'playlist' ? [] : ['add']);
  const key = S.splSort.replace(/^-/, ''), f = SONG_SORTS[key];
  if (f) {
    const rev = S.splSort.startsWith('-') ? -1 : 1;
    ids = ids.map(track).sort((a, b) => rev * f(a, b) || SONG_SORTS.a(a, b)).map((t) => t.id);
  }
  S.list = { ids, ctx: { kind: 'spl', id: uri, name: it.ti }, kind: 'spl' };
  const dur = ids.reduce((s, id) => s + (trackOf(id)?.du || 0), 0);
  const len = `${spType(uri) === 'album' ? time(dur) : dhms(dur)} total time`;     // albums: like your own
  const meta = L && !L.error && !L.partial ? `${plural(ids.length, 'song')}${dur ? ', ' + len : ''}`
    : L?.error ? 'Spotify is loading…' : spType(uri) === 'album' ? 'Loading album…' : 'Loading playlist…';
  $('#top-info').innerHTML = `<i class="spi" title="Spotify"></i> ${esc(meta.replace(/&[a-z]+;|<[^>]+>/g, ''))}`;     // Spotify mark, songs, total time: the status bar at the bottom
  // Like an album's line (artist · year · songs, time), with the Spotify mark first.
  const by = spType(uri) === 'album' && it.sub ? `${esc(it.sub)} · ` : '';
  return `<div class="hero">${spCoverHTML(L?.img || it.img, it.ti)}<div class="info"><h1>${esc(it.ti)}</h1>
    ${by ? `<div class="meta">${by.replace(/ · $/, '')}</div>` : ''}
    <div class="actions">${playBtnHTML(ids.length)}
    <button class="btn" data-act="shuffle"${ids.length ? '' : ' disabled'}>Shuffle</button></div></div></div>
    ${ids.length ? headHTML(C, 'plsort', S.splSort) : ''}
    <div class="list nonum nosp">${ids.map((id, i) => rowHTML(track(id), i, { cols: C, z: i % 2 })).join('')}</div>`;
}

// ---------------------------------------------------------------- iPod

const onIPod = (kind, id) => S.ipod[kind === 'album' ? 'albums' : 'playlists'].includes(id);
// "⋯" after Shuffle on an album's or playlist's page: Add to iPod, Add to iCloud.
const moreBtn = (kind, id) => `<button class="btn more" data-act="more" data-kind="${kind}" data-id="${esc(id)}" title="More"><i class="ic ic-more"></i></button>`;
const ipodItem = (kind, id) => ({ label: onIPod(kind, id) ? 'Remove from iPod' : 'Add to iPod', act: () => post('ipodToggle', { kind, id }) });
const gb = (n) => (n >= 1e9 ? (n / 1e9).toFixed(2) + ' GB' : Math.round(n / 1e6) + ' MB');

// Changes chosen but not synced yet: songs to add, or songs on the iPod no longer chosen.
// The same for every device that takes songs: the iPod, and the drives added.
const onDrive = (d, kind, id) => (kind === 'album' ? d.albumIds : d.playlists).includes(id);
const deviceItems = (kind, id) => [...(S.ipod.added ? [ipodItem(kind, id)] : []), ...S.devices.filter((d) => d.sync).map((d) => ({
  label: `${onDrive(d, kind, id) ? 'Remove from' : 'Add to'} ${d.name}`, act: () => post('deviceToggle', { id: d.id, kind, item: id }) }))];
const drivePending = (d) => {
  if (!d.sync || d.busy) return false;
  const chosen = driveChosen(d), on = new Set(d.on);
  return [...chosen].some((id) => S.tracks.get(id)?.ok && !on.has(id)) || [...on].some((id) => !chosen.has(id));
};
const driveChosen = (d) => new Set([...d.albumIds.flatMap((id) => S.albumById.get(id)?.tracks.map((t) => t.id) || []), ...d.playlists.flatMap((id) => S.plById.get(id)?.ids.filter((x) => !isSp(x)) || [])]);
function ipodPending() {
  const I = S.ipod;
  if (!I || !I.added || I.busy || !I.albums) return false;
  const chosen = new Set([...I.albums.flatMap((id) => S.albumById.get(id)?.tracks.map((t) => t.id) || []),
    ...I.playlists.flatMap((id) => S.plById.get(id)?.ids || [])]);
  const on = new Set(I.ours ? I.onIPod || [] : []);
  for (const id of chosen) if (S.tracks.get(id)?.ok && !on.has(id)) return true;
  for (const id of on) if (!chosen.has(id)) return true;
  return false;
}

// Devices: one page, each device a section under the one before (the iPod, then iCloud).
// Another kind of device: its own …HTML() added to DEVICES.
const DEVICES = [['icloud', () => icloudHTML()]];
function devicesHTML() {
  const all = [...(S.ipod.added ? [['ipod', () => ipodHTML()]] : []), ...S.devices.map((d) => [d.id, () => deviceHTML(d)]), ...DEVICES];
  return `<div class="toolbar"><h1>Devices</h1><span class="spacer"></span><button class="btn primary" data-act="devadd">Add device</button></div>` +
    all.map(([k, f]) => `<section class="devsec" id="dev-${esc(k)}">${f()}</section>`).join('');
}

// ---- Added devices: USB drives, memory cards, iPods (Devices.swift)
function setDevices(info) {
  const old = new Map(S.devices.map((d) => [d.id, d]));
  S.devices = info.list;
  for (const d of S.devices) {
    d.albumIds = d.albums || [];           // chosen to sync (d.albums becomes those on it)
    d.songs ??= old.get(d.id)?.songs || [];          // a progress report comes without them
    const m = new Map();
    for (const t of d.songs) {
      if (!m.has(t.aid)) m.set(t.aid, { id: t.aid, title: t.al, artist: t.aa || t.ar, year: 0, tracks: [] });
      const a = m.get(t.aid);
      a.tracks.push(t);
      if (t.y) a.year = Math.max(a.year, t.y);
      if (!t.aa && a.artist !== t.ar && a.artist !== 'Various Artists') a.artist = 'Various Artists';
    }
    for (const a of m.values()) a.tracks.sort((x, y) => (x.dn || 1) - (y.dn || 1) || (x.n || 999) - (y.n || 999) || cmp(x.ti, y.ti));
    d.albums = [...m.values()].sort((x, y) => cmp(sortKey(x.artist), sortKey(y.artist)) || cmp(x.title, y.title));
  }
  S.devTracks = new Map(S.devices.filter((d) => d.connected).flatMap((d) => d.songs.map((t) => [t.id, t])));
}
const devPic = (d) => `<img class="ipod-pic${d.connected ? '' : ' away'}" src="device-image?id=${encodeURIComponent(d.id)}&${d.connected ? 'on' : 'off'}" alt="" draggable="false" onerror="this.remove()">`;
function deviceHTML(d) {
  const dur = d.songs.reduce((n, t) => n + (t.du || 0), 0), bytes = d.songs.reduce((n, t) => n + (t.sz || 0), 0);
  const reading = d.reading != null;
  // Synced from the library, like the iPod's: what's chosen, and what the next sync takes off.
  let sync = '', over = 0, canSync = false;
  if (d.sync) {
    const on = new Set(d.on), chosen = driveChosen(d);
    const size = (ts) => ts.reduce((n, t) => n + (t?.ok ? t.sz || 0 : 0), 0);
    const state = (ts) => { const n = ts.filter((t) => on.has(t.id)).length; return n === ts.length ? '' : n ? `${n} of ${ts.length} on it` : 'Not on it yet'; };
    const row = (kind, id, title, sub, sz, i, flag, leave) => `<div class="row link${i % 2 ? ' z' : ''}${leave ? ' leaving' : ''}" data-${kind}="${esc(id)}">` +
      `<span class="t">${esc(title)}</span><span class="a">${esc(sub)}</span><span class="flag">${esc(flag)}</span><span class="d sz">${gb(sz)}</span>` +
      `<button class="x" data-act="devtoggle" data-dev="${esc(d.id)}" data-kind="${kind}" data-id="${esc(id)}" title="${leave ? 'Keep on it' : 'Remove from it'}"><i class="ic ic-${leave ? 'plus' : 'x'}"></i></button></div>`;
    const albums = d.albumIds.map((id) => S.albumById.get(id)).filter(Boolean), lists = d.playlists.map((id) => S.plById.get(id)).filter(Boolean);
    const leaving = new Map();
    for (const id of on) { const t = !chosen.has(id) && S.tracks.get(id); if (t) leaving.set(t.aid, [...(leaving.get(t.aid) || []), t]); }
    const add = size([...chosen].filter((id) => !on.has(id)).map((id) => S.tracks.get(id)));
    over = d.connected ? add - size([...leaving.values()].flat()) - d.free + 20e6 : 0;
    canSync = chosen.size > 0 || on.size > 0;
    sync = (albums.length ? `<div class="list dev-list">${albums.map((a, i) => row('album', a.id, a.title, a.artist, size(a.tracks), i, state(a.tracks))).join('')}</div>` : '') +
      (lists.length ? `<h2 class="sect">Playlists</h2><div class="list">${lists.map((p, i) => { const ts = p.ids.map((x) => S.tracks.get(x)).filter(Boolean); return row('playlist', p.id, p.name, plural(ts.length, 'song'), size(ts), i, state(ts)); }).join('')}</div>` : '') +
      (leaving.size ? `<h2 class="sect">Removed at next sync</h2><div class="list">${[...leaving].map(([aid, ts], i) => row('album', aid, S.albumById.get(aid)?.title ?? ts[0].al, S.albumById.get(aid)?.artist ?? ts[0].ar, size(ts), i, '', true)).join('')}</div>` : '') +
      (albums.length || lists.length || !d.songs.length ? '' : '<p class="note">Add songs to sync</p>');
  }
  const status = d.busy ? esc(d.status) : over > 0 ? `Too much by ${gb(over)}: remove an album or playlist.` : d.note && d.connected ? esc(d.note) : '';
  const meta = d.kind === 'iphone' ? `${esc(d.model)}${d.on.length ? ' · ' + plural(d.on.length, 'song') + ' on it' : ''}${d.albumIds.length || d.playlists.length ? '' : ' · Add albums or playlists to sync'}`
    : reading ? 'Reading files...'
    : d.songs.length ? `${plural(d.songs.length, 'song')}${dur ? ' · ' + dhms(dur) + ' total time' : ''} · ${d.connected ? gb(d.capacity - d.free) + ' of ' + gb(d.capacity) : gb(bytes)}`
    : !d.connected ? '' : !d.sync ? 'No songs on it' : d.albumIds.length || d.playlists.length ? '' : 'Add songs to sync';
  // Everything else on it: not from here, never touched by a sync.
  const others = d.sync ? d.albums.map((a) => ({ ...a, tracks: a.tracks.filter((t) => !t.ours) })).filter((a) => a.tracks.length) : d.albums;
  const rows = others.map((a, i) => `<div class="row${i % 2 ? ' z' : ''}${d.connected ? '' : ' off'}">` +
    `<span class="t">${esc(a.title)}</span><span class="a">${esc(a.artist)}</span><span class="flag">${plural(a.tracks.length, 'song')}</span>` +
    `<span class="d sz">${gb(a.tracks.reduce((n, t) => n + (t.sz || 0), 0))}</span><span class="x-ph"></span></div>`).join('');
  return `<div class="devhead">${devPic(d)}<div class="devtext"><div class="toolbar"><h1>${esc(d.name)}</h1>${d.connected ? '' : '<span class="count">Not connected</span>'}<span class="spacer"></span>
    ${d.connected ? `${d.kind === 'iphone' ? '' : `<button class="btn" data-act="deveject" data-id="${esc(d.id)}"${d.busy ? ' disabled' : ''}>Eject</button>`}${d.sync && !d.busy && over <= 0 && canSync ? `<button class="btn primary" data-act="devsync" data-id="${esc(d.id)}">Sync</button>` : ''}` : ''}
    <button class="btn more" data-act="devmore" data-id="${esc(d.id)}" title="More"><i class="ic ic-more"></i></button></div>
    ${status || meta ? `<div class="dev-meta">${status || meta}</div>` : ''}</div></div>
    ${sync}
    ${rows ? (d.sync ? '<h2 class="sect">Also on it</h2>' : '') + `<div class="list dev-list">${rows}</div>` : ''}`;
}
// Add Device: the drives connected now; click one and it's added. The list follows
// drives being plugged in and out while it's open.
let devPick = null;
async function addDevice() {
  const m = $('#modal');
  let busy = null, err = '';
  const close = () => { devPick = null; m.hidden = true; m.innerHTML = ''; m.onclick = m.onkeydown = null; };
  const draw = async () => {
    const vols = JSON.parse(await post('deviceVolumes'));
    if (devPick !== draw) return;
    m.innerHTML = `<div class="box devpick"><h2>Add a device</h2><p>${vols.length ? 'Choose a drive, iPod or iPhone.' : 'Plug in a USB drive, memory card, iPod or iPhone. It shows up here by itself.'}</p>
      ${vols.map((v) => `<button class="dp" data-vol="${esc(v.id)}"${v.added || busy ? ' disabled' : ''}><img src="device-image?id=${encodeURIComponent(v.id)}" alt="" draggable="false">
        <span><b>${esc(v.name)}</b><small>${v.kind === 'iphone' ? esc(v.model) : `${gb(v.capacity - v.free)} of ${gb(v.capacity)} used`}</small></span><em>${busy === v.id ? 'Adding…' : v.added ? 'Added' : ''}</em></button>`).join('')}
      ${err ? `<p class="err">${esc(err)}</p>` : ''}
      <div class="btns"><button class="btn" data-r="0">${busy ? 'Close' : 'Cancel'}</button></div></div>`;
    $('[data-r]', m).focus();
  };
  devPick = draw;
  m.hidden = false;
  m.onclick = async (e) => {
    if (e.target === m || e.target.closest('[data-r]')) return close();
    const id = e.target.closest('[data-vol]')?.dataset.vol;
    if (!id || busy) return;
    busy = id; err = '';
    await draw();
    const r = await post('deviceAdd', { id });
    busy = null;
    if (devPick !== draw) return;
    if (r) { err = r; draw(); return; }
    close();
    if (S.route.view !== 'devices') go({ view: 'devices' });
    $('#dev-' + CSS.escape(id))?.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  };
  m.onkeydown = (e) => { e.stopPropagation(); if (e.key === 'Escape') close(); };
  await draw();
}
async function removeDevice(id, name) {
  if (await ask({ title: `Remove “${name}”?`, text: 'It leaves this page. Nothing on the device changes.', ok: 'Remove', input: false, danger: true })) post('deviceRemove', { id });
}

// Devices ▸ iCloud: what's in iCloud Drive's Music folder (plays on
// every Mac), by album.
function icloudHTML() {
  const byAlbum = new Map();
  for (const t of S.tracks.values()) if (t.ic) { if (!byAlbum.has(t.aid)) byAlbum.set(t.aid, []); byAlbum.get(t.aid).push(t); }
  const list = [...byAlbum].map(([aid, ts]) => ({ aid, a: S.albumById.get(aid), ts }))
    .sort((x, y) => cmp(sortKey(x.a?.artist), sortKey(y.a?.artist)) || cmp(x.a?.title, y.a?.title));
  const songs = list.reduce((n, x) => n + x.ts.length, 0), bytes = list.reduce((n, x) => n + x.ts.reduce((m, t) => m + (t.sz || 0), 0), 0);
  const dur = list.reduce((n, x) => n + x.ts.reduce((m, t) => m + (t.du || 0), 0), 0);
  const rows = list.map(({ aid, a, ts }, i) => {
    const part = a && ts.length < a.tracks.length ? `${ts.length} of ${a.tracks.length} songs` : '';
    return `<div class="row link${i % 2 ? ' z' : ''}" data-album="${esc(aid)}">` +
      `<span class="t">${esc(a?.title ?? ts[0].al)}</span><span class="a">${esc(a?.artist ?? ts[0].ar)}</span>` +
      `<span class="flag">${esc(part)}</span><span class="d sz">${gb(ts.reduce((m, t) => m + (t.sz || 0), 0))}</span>` +
      `<button class="x" data-act="icloudRemove" data-id="${esc(aid)}" title="Remove from iCloud"><i class="ic ic-x"></i></button></div>`;
  }).join('');
  return `<div class="devhead"><img class="ipod-pic" src="icloud-image" alt="" draggable="false" onerror="this.remove()">
    <div class="devtext"><div class="toolbar"><h1>iCloud</h1></div>
    ${songs ? `<div class="dev-meta">${plural(songs, 'song')}${dur ? ' · ' + dhms(dur) + ' total time' : ''} · ${gb(bytes)}</div>` : ''}</div></div>
    ${rows ? `<div class="list dev-list">${rows}</div>` : '<p class="note">Nothing here yet: use ⋯ ▸ Add to iCloud on an album or playlist.</p>'}`;
}

// Data ▸ Last.fm: connect your account; that turns on scrobbling (the app's
// Scrobbler.swift sends each listen: half the song, or 4 minutes).
// ---- Settings: the app's colour and icon (look.js lists them; the app keeps the choice)
S.look = { colour: 'mac', icon: '', mac: '#0088ff' };
const lookIcon = () => { const n = pref('visIcon', 'alien'); return LOOK_ICONS.some(([k]) => k === n) ? n : 'alien'; };
function paintFace() { document.documentElement.dataset.face = lookIcon(); }
paintFace();
function setLook(l) {
  if (l.icon) { setPref('visIcon', l.icon); paintFace(); window.UTS.visIcon?.(); }
  post('setLook', l);
}
function settingsHTML() {
  const c = S.look.colour, own = c !== 'mac' && !LOOK_COLOURS.some(([h]) => h === c);
  return `<div class="set"><h1>Settings</h1>
    <h2>Colour</h2>
    <div class="set-cols"><button class="mac${c === 'mac' ? ' on' : ''}" data-act="setColour" data-c="mac"><i style="--s:${esc(S.look.mac)}"></i>My Mac’s colour</button>
    ${LOOK_COLOURS.map(([h, n]) => `<button class="c${h === c ? ' on' : ''}" data-act="setColour" data-c="${h}" style="--s:${h}" title="${n}" aria-label="${n}"></button>`).join('')}
    <label class="own${own ? ' on' : ''}"><i class="${own ? '' : 'any'}" style="--s:${esc(c)}"></i>Other…<input type="color" id="own-colour" value="${own ? esc(c) : '#0088ff'}"></label></div>
    <h2>Icon</h2>
    <p>Your play button, the mark on the playing song, and the visualizer.</p>
    <div class="set-icons">${LOOK_ICONS.map(([k, n, f]) => `<button class="${k === lookIcon() ? 'on' : ''}" data-act="setIcon" data-k="${k}"><i style="--m:url('${f}')"></i>${n}</button>`).join('')}</div>
    <h2>Last.fm</h2>
    ${countsHTML()}
    <h2>Intro</h2>
    <div class="actions" style="margin-top:0"><button class="btn" data-act="playIntro">Play the Intro Again</button></div></div>`;
}
// Where play counts start (Library/play-counts.json, LibraryStore.CountStart): your
// Last.fm play counts, imported once, or zero; from then on listens here are added.
// Offered on the Last.fm page until chosen, and in Settings to do again.
function countsHTML(first = false) {
  const L = S.lastfm;
  if (!L) { lastfmLoad(); return ''; }
  const can = !!L.user;
  const day = (t) => new Date(t * 1000).toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' });
  const now = L.countFrom === 'lastfm' ? `Play counts started from ${esc(L.countUser)}’s Last.fm play counts on ${day(L.countAt)}, plus every listen since.`
    : L.countFrom === 'applemusic' ? `Play counts started from your Apple Music library’s play counts on ${day(L.countAt)}, plus every listen since.`
    : L.countFrom === 'zero' ? `Play counts started from zero on ${day(L.countAt)}.`
    : 'Play counts are the listens counted here (plus Apple Music’s, if you imported them).';
  const how = 'Each song gets the play count of the song on Last.fm with exactly its artist and title (capitals aside), or 0. After that, listens are counted here.';
  const btns = `<div class="actions" style="margin-top:0">
    <button class="btn${first ? ' primary' : ''}" data-act="countsImport"${can && !L.importing ? '' : ' disabled'}>${L.importing ? 'Importing…' : 'Import Play Counts from Last.fm'}</button>
    <button class="btn" data-act="countsAM"${L.importing ? ' disabled' : ''}>Import from Apple Music</button>
    <button class="btn" data-act="countsZero"${L.importing ? ' disabled' : ''}>Start from Zero</button></div>`;
  const note = L.importNote ? `<p>${esc(L.importNote)}</p>` : '';
  // Once started from Last.fm: show those counts, or only the listens played in this app.
  const local = L.countShow === 'local';
  const show = L.countFrom === 'lastfm' ? `<h2>Play Counts Shown</h2>
    <div class="actions" style="margin-top:0">
    <button class="btn${local ? '' : ' primary'}" data-act="countsShow" data-show="">Last.fm</button>
    <button class="btn${local ? ' primary' : ''}" data-act="countsShow" data-show="local">Only Played Here</button></div>
    <p>${local ? 'Showing only the listens played in this app, on any Mac or iPhone, plus Apple Music’s play counts for songs you imported them for.'
      : `Showing ${esc(L.countUser)}’s Last.fm play counts plus every listen since.`} Switching back and forth keeps both.</p>` : '';
  if (first) return `<div class="lf-start"><p class="lf-text"><b>Where should your play counts start?</b> Import them from your Last.fm account or your Apple Music library, or start from zero. ${how}</p>${btns}${note}</div>`;
  return `<p>${now}${can ? '' : ' Log in on the <a class="lf-link" data-act="goLastfm">Last.fm page</a> to import your Last.fm play counts.'}</p><p>${how}</p>${btns}${note}${show}`;
}
async function countsChoose(from) {
  const L = S.lastfm || {};
  const ok = from === 'lastfm'
    ? await ask({ title: 'Import play counts from Last.fm?', text: `Every song’s play count becomes its play count on Last.fm for ${L.user}${L.countFrom ? ', replacing the counts you have now' : ''}. Listens from now on are added to it.`, ok: 'Import', input: false })
    : await ask({ title: 'Start play counts from zero?', text: 'Every song’s play count goes back to 0. Listens from now on are counted.', ok: 'Start from Zero', input: false, danger: true });
  if (!ok) return;
  S.lastfm = { ...L, importing: from === 'lastfm', importNote: '' };
  render();
  post(from === 'lastfm' ? 'countsImport' : 'countsZero');
}
S.lastfm = null;           // { connected, viewing (only a username), canView, user, hasKey, builtIn, waiting, spotify, problem } from the app
async function lastfmLoad() {
  S.lastfm = await post('lastfm');
  if (S.route.view === 'lastfm' || S.route.view === 'settings') render();
}
function lastfmHTML() {
  const L = S.lastfm;
  if (!L) { lastfmLoad(); return ''; }
  const lf = (path, text) => `<a class="lf-link" data-act="lfOpen" data-url="https://www.last.fm/${path}">${text}</a>`;
  let meta = '', body;
  if (L.connected) {
    meta = `${L.scrobbling ? 'Scrobbling as' : 'Logged in as'} ${lf('user/' + encodeURIComponent(L.user), esc(L.user))}${L.scrobbling ? '' : ' · Not scrobbling'}`;
    body = `<div class="actions"><button class="btn" data-act="lfScrobbling">${L.scrobbling ? 'Stop Scrobbling' : 'Scrobble Songs Played Here'}</button><button class="btn" data-act="lfDisconnect">Disconnect</button></div>${L.countFrom ? '' : countsHTML(true)}${lastfmTopHTML()}`;
  } else if (L.waiting) {
    meta = 'Waiting for Last.fm…';
    body = `<p class="lf-text">Your browser opened Last.fm. Click “Yes, allow access” there, and this page carries on by itself.</p>
      <div class="actions"><button class="btn" data-act="lfCancel">Cancel</button></div>`;
  } else if (L.viewing) {
    meta = lf('user/' + encodeURIComponent(L.user), esc(L.user)) + ' · Not scrobbling';
    body = `<div class="actions">${L.hasKey ? '<button class="btn primary" data-act="lfConnect">Log in to Scrobble</button>' : ''}<button class="btn" data-act="lfDisconnect">Disconnect</button></div>${L.countFrom ? '' : countsHTML(true)}${lastfmTopHTML()}`;
  } else if (L.hasKey) {
    meta = 'Not connected';
    body = `<p class="lf-text">Log in to scrobble the songs you play here, and to see your top artists, albums and songs.</p>
      <div class="actions"><button class="btn primary" data-act="lfConnect">Log in with Last.fm</button>${L.builtIn ? '' : '<button class="btn" data-act="lfForget">Use Another API Key</button>'}</div>`;
  } else if (L.canView) {                      // a build with the key but not its secret: looking only
    meta = 'Not connected';
    body = `<p class="lf-text">Type your Last.fm username to see your top artists, albums and songs here.</p>
      <div class="lf-form"><input id="lf-user" placeholder="Last.fm username" spellcheck="false" autocomplete="off"></div>
      <div class="actions"><button class="btn primary" data-act="lfUser">Connect</button></div>`;
  } else {
    meta = 'Not connected';
    body = `<p class="lf-text">Connect your Last.fm account to scrobble the songs you play here to your profile.
      First, this app needs a Last.fm API key: ${lf('api/account/create', 'create a free one')} (any name works), then paste its key and shared secret.</p>
      <div class="lf-form"><input id="lf-key" placeholder="API key" spellcheck="false" autocomplete="off">
      <input id="lf-secret" placeholder="Shared secret" spellcheck="false" autocomplete="off"></div>
      <div class="actions"><button class="btn primary" data-act="lfConnect">Connect to Last.fm</button></div>`;
  }
  return `<div class="devsec lf"><div class="devhead"><div class="devtext"><div class="toolbar"><h1>Last.fm</h1></div>
    <div class="dev-meta">${meta}</div></div></div>
    <div class="lf-body">${L.problem ? `<p class="lf-text lf-problem">${esc(L.problem)}</p>` : ''}${body}</div></div>`;
}
// Your most played, from Last.fm: artists, albums, songs, over a time you choose
// (Last.fm's own periods, or any two dates). Asked for again each time the page
// is opened or the time changes; the last ones stay up meanwhile, breathing.
S.lfTop = null;             // { artists, albums, tracks }, the last ones loaded
S.lfVisit = 0;              // go() counts openings of the page
S.lfRange = (() => { try { return JSON.parse(pref('lfRange', '')) || {}; } catch { return {}; } })();   // { period, from, to } (from/to: 'YYYY-MM-DD')
S.lfRange.period ||= 'overall';
S.lfSince = pref('lfSince', '');      // the day you joined Last.fm ('YYYY-MM-DD'): the earliest day to choose
S.lfShut = new Set(pref('lfShut', '').split(',').filter(Boolean));      // the collapsed lists
let lfTopFor = '', lfTopLoading = false;
const LF_PERIODS = [['overall', 'All Time'], ['7day', 'Last 7 Days'], ['1month', 'Last 30 Days'], ['12month', 'Last 12 Months'], ['custom', 'Custom']];
const lfDay = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;      // the day here
// The two dates on show: the chosen ones, or the days the chosen time covers.
function lfShown() {
  const R = S.lfRange, now = new Date(), y = now.getFullYear(), m = now.getMonth(), d = now.getDate();
  if (R.period === 'custom') return [R.from || '', R.to || ''];
  const from = { '7day': new Date(y, m, d - 6), '1month': new Date(y, m, d - 29), '12month': new Date(y - 1, m, d + 1) }[R.period];
  const day = from ? lfDay(from) : S.lfSince;
  return [S.lfSince && day < S.lfSince ? S.lfSince : day, lfDay(now)];
}
function lfQuery() {
  const R = S.lfRange;
  if (R.period !== 'custom') return { period: R.period };
  if (!R.from || !R.to || R.from > R.to) return null;
  const at = (ymd) => Math.floor(new Date(ymd + 'T00:00:00').getTime() / 1000);     // midnight, here
  return { period: 'custom', from: at(R.from), to: at(R.to) + 86400 };            // the last day included
}
function lfResultsHTML() {
  const q = lfQuery(), key = S.lfVisit + JSON.stringify(q);
  if (q && lfTopFor !== key) {
    lfTopFor = key;
    lfTopLoading = true;
    post('lastfmTop', q).then((t) => {
      if (key !== lfTopFor) return;              // asked again meanwhile: that answer counts
      lfTopLoading = false;
      if (t?.since) { S.lfSince = lfDay(new Date(t.since * 1000)); setPref('lfSince', S.lfSince); }
      if (t && (t.artists || t.albums || t.tracks)) S.lfTop = t;
      lfPaint();
    });
  }
  const T = S.lfTop;
  const head = (k, title) => `<h2 class="lf-h${S.lfShut.has(k) ? ' shut' : ''}" data-act="lfFold" data-k="${k}" title="${S.lfShut.has(k) ? 'Show' : 'Hide'}">${title}<svg viewBox="0 0 10 10"><path d="M2 3.5 5 6.5 8 3.5"/></svg></h2>`;
  const SECS = [['artists', 'Top Artists', false], ['albums', 'Top Albums', true], ['tracks', 'Top Songs', true]];
  if (!q) return `<p class="lf-text">${S.lfRange.from > S.lfRange.to && S.lfRange.to ? 'The first day is after the last one.' : 'Choose the first and the last day.'}</p>`;
  if (!T) {                                       // nothing yet: grey rows shimmer where the lists go
    if (!lfTopLoading) return '<p class="lf-text">Couldn’t load your top artists, albums and songs from Last.fm. <a class="lf-link" data-act="lfRetry">Try Again</a></p>';
    const ghost = (n) => `<div class="list lf-list lf-ghost">${Array.from({ length: n }, (_, i) =>
      `<div class="row${i % 2 ? ' z' : ''}"><span class="t"><i style="width:${30 + ((i * 37) % 40)}%"></i></span><span class="d"><i></i></span></div>`).join('')}</div>`;
    return SECS.map(([k, title]) => head(k, title) + (S.lfShut.has(k) ? '' : ghost(8))).join('');
  }
  const sec = ([k, title, sub]) => head(k, title) + (S.lfShut.has(k) ? '' : !T[k] ? `<p class="lf-text lf-none">${lfTopLoading ? 'Loading…' : 'Couldn’t load from Last.fm. <a class="lf-link" data-act="lfRetry">Try Again</a>'}</p>` : !T[k].length ? '<p class="lf-text lf-none">Nothing played then.</p>' :
    `<div class="list lf-list">` + T[k].map((x, i) => `<div class="row${i % 2 ? ' z' : ''}" ${k === 'artists' ? `data-go='${esc(JSON.stringify({ view: 'lfartist', name: x.name }))}'` : `data-act="lfOpen" data-url="${esc(x.url)}"`}>` +
      `<span class="n">${i + 1}</span><span class="t">${esc(x.name)}</span><span class="a">${sub ? esc(x.artist) : ''}</span>` +
      `<span class="d">${plural(x.plays, 'play')}</span></div>`).join('') + '</div>');
  return `<div class="lf-top${lfTopLoading ? ' loading' : ''}">${SECS.map(sec).join('')}</div>`;
}
function lastfmTopHTML() {
  const [from, to] = lfShown(), lim = `min="${esc(S.lfSince)}" max="${lfDay(new Date())}"`;
  return `<div class="lf-range"><select id="lf-period" title="Time">${LF_PERIODS.map(([k, label]) =>
    `<option value="${k}"${S.lfRange.period === k ? ' selected' : ''}>${label}</option>`).join('')}</select>
    <span class="lf-dates"><input type="date" id="lf-from" title="First day" value="${esc(from)}" ${lim}><span>–</span><input type="date" id="lf-to" title="Last day" value="${esc(to)}" ${lim}></span></div>
    <div id="lf-res">${lfResultsHTML()}</div>`;
}
// The time and the lists again, without drawing the controls anew (the one in use keeps its focus).
function lfPaint() {
  const res = $('#lf-res');
  if (!res) return;
  const sc = view.scrollTop;
  res.innerHTML = lfResultsHTML();
  view.scrollTop = sc;
  $('#lf-period').value = S.lfRange.period;
  lfShown().forEach((v, i) => {
    const el = $(i ? '#lf-to' : '#lf-from');
    el.min = S.lfSince; el.max = lfDay(new Date());
    if (el !== document.activeElement && el.value !== v) el.value = v;
  });
}
function lfSetRange(r) {
  S.lfRange = { ...S.lfRange, ...r };
  setPref('lfRange', JSON.stringify(S.lfRange));
  lfPaint();
}
document.addEventListener('keydown', (e) => {
  if (e.key === 'Enter' && e.target.id === 'lf-user') { const b = $('[data-act="lfUser"]'); if (b) lastfmAction('lfUser', b); }
  if (e.key === 'Enter' && e.target.id === 'lf-secret') { const b = $('[data-act="lfConnect"]'); if (b) lastfmAction('lfConnect', b); }
});
// The time (a range, or Custom: the dates on show to begin with) and the two dates: changing
// one makes it Custom. Kept between joining Last.fm and today; a year half typed waits.
const lfDateOK = (v) => v && v <= lfDay(new Date()) && !(S.lfSince && v < S.lfSince);
document.addEventListener('change', (e) => {
  const id = e.target.id, v = e.target.value;
  if (id === 'lf-period') {
    const [from, to] = lfShown();
    lfSetRange(v === 'custom' ? { period: v, from, to } : { period: v });
  }
  if ((id === 'lf-from' || id === 'lf-to') && lfDateOK(v)) {
    const [from, to] = lfShown();
    lfSetRange({ period: 'custom', from, to, [id.slice(3)]: v });
  }
});
document.addEventListener('focusout', (e) => {        // left out of bounds: the date it counts as
  const i = ['lf-from', 'lf-to'].indexOf(e.target.id);
  if (i < 0) return;
  const el = e.target, v = el.value;
  if (v && !lfDateOK(v)) {
    const [from, to] = lfShown(), day = S.lfSince && v < S.lfSince ? S.lfSince : lfDay(new Date());
    lfSetRange({ period: 'custom', from, to, [el.id.slice(3)]: day });
  }
  el.value = lfShown()[i];
});
// An artist's page: its photo, your plays (Last.fm), a link to it on Last.fm, and its
// photo gallery (from Spotify: Last.fm gives apps no artist photos any more).
S.lfArt = new Map();         // name -> what Last.fm said (this session)
S.lfPic = new Map();         // artist name -> Spotify photo URL ('' = none found)
S.lfGal = new Map();         // artist name -> its Spotify photo gallery (URLs)
function lfArtistLoad(name) {
  if (S.lfArt.has(name)) return;
  S.lfArt.set(name, null);                         // loading
  post('lastfmArtist', { name }).then((a) => {
    S.lfArt.set(name, a && a.name ? a : {});
    if (S.route.view === 'lfartist' && S.route.name === name) { const sc = view.scrollTop; render(); view.scrollTop = sc; }
  });
}
// An artist's photo: the top artist of that name in a Spotify search.
let lfPicQueue = Promise.resolve();
function lfPhoto(name) {
  if (S.lfPic.has(name)) return S.lfPic.get(name);
  S.lfPic.set(name, '');
  lfPicQueue = lfPicQueue.then(async () => {               // one search at a time
    let r = null;
    try { r = JSON.parse(await post('spApi', { op: 'search', args: { q: name } })); } catch { /* none */ }
    if (!r || r.error) { S.lfPic.delete(name); return; }      // Spotify not ready: ask again next time
    const a = (r?.artists || []).find((x) => fold(x.ti) === fold(name)) || null;
    if (a?.uri) S.lfUri = { ...S.lfUri, [name]: a.uri };
    if (!a?.img) return;
    S.lfPic.set(name, a.img);
    $$(`[data-lfpic="${CSS.escape(name)}"]`).forEach((el) => { el.innerHTML = `<img src="${esc(a.img)}" alt="" loading="lazy">`; el.classList.remove('empty'); });
  });
  return '';
}
const lfPicHTML = (name, cls = '') => {
  const src = lfPhoto(name);
  return `<div class="cover lf-pic ${cls}${src ? '' : ' empty'}" data-lfpic="${esc(name)}">${src ? `<img src="${esc(src)}" alt="" loading="lazy">` : ''}</div>`;
};
// The artist's photo gallery on Spotify, for its page.
async function lfGallery(name) {
  if (S.lfGal.has(name)) return;
  S.lfGal.set(name, null);
  lfPhoto(name);
  await lfPicQueue;                                  // its Spotify id comes with the photo search
  // its Photos page on last.fm (many); Spotify's few when last.fm has none
  const lf = S.lfArt.get(name)?.url ? await post('lastfmPhotos', { url: S.lfArt.get(name).url }) : [];
  let r = null;
  const uri = S.lfUri?.[name];
  if (!lf?.length && uri) try { r = JSON.parse(await post('spApi', { op: 'artistPics', args: { uri } })); } catch { /* none */ }
  S.lfGal.set(name, lf?.length ? lf : r?.gallery || []);
  // no photo from Spotify: its first one from last.fm
  if (!S.lfPic.get(name) && lf?.length) {
    S.lfPic.set(name, lf[0]);
    $$(`[data-lfpic="${CSS.escape(name)}"]`).forEach((el) => { el.innerHTML = `<img src="${esc(lf[0])}" alt="">`; el.classList.remove('empty'); });
  }
  const el = $(`[data-lfgal="${CSS.escape(name)}"]`);
  if (el) el.outerHTML = lfGalleryHTML(name);
}
const lfGalleryHTML = (name) => {
  const g = S.lfGal.get(name);
  if (g === null || g === undefined) return `<div class="lf-gallery loading" data-lfgal="${esc(name)}">${'<div class="ph"></div>'.repeat(4)}</div>`;
  return g.length ? `<div class="lf-gallery" data-lfgal="${esc(name)}">${g.map((u) => `<img src="${esc(u)}" alt="" loading="lazy">`).join('')}</div>` : '';
};
const lfNum = (n) => (n >= 1e9 ? (n / 1e9).toFixed(1) + 'B' : n >= 1e6 ? (n / 1e6).toFixed(1) + 'M' : n >= 1e4 ? Math.round(n / 1e3) + 'K' : (n || 0).toLocaleString());
function lfArtistHTML({ name }) {
  lfArtistLoad(name);
  const a = S.lfArt.get(name);
  const head = (sub) => `<div class="hero lf-hero">${lfPicHTML(a?.name || name, 'round')}<div class="info">
    <h1>${esc(a?.name || name)}</h1>${sub}</div></div>`;
  if (a === null || a === undefined) return head('<div class="meta lf-loading">Loading from Last.fm…</div>');
  if (!a.name) return head(`<div class="meta">Last.fm doesn't know this artist.</div>`);
  const local = S.artists.get(sortKey(a.name));
  const meta = a.you ? `<b>${plural(a.you, 'play')}</b> by you` : 'Not played by you yet';
  lfGallery(a.name);
  const actions = `<div class="actions"><button class="btn primary" data-act="lfOpen" data-url="${esc(a.url)}">Open on Last.fm</button>` +
    (local ? `<button class="btn" data-go='${esc(JSON.stringify({ view: 'artist', key: sortKey(a.name) }))}'>In Your Library</button>` : '') + '</div>';
  return head(`<div class="meta">${meta}</div>${actions}`) + lfGalleryHTML(a.name);
}

async function lastfmAction(act, el) {
  switch (act) {
    case 'lfOpen': post('openURL', { url: el.dataset.url }); break;
    case 'lfConnect': {
      const k = $('#lf-key'), s = $('#lf-secret');
      if (s) {
        if (!(await post('lastfmKey', { key: k?.value ?? '', secret: s.value }))) {
          S.lastfm = { ...S.lastfm, problem: !k ? 'The shared secret is 32 letters and digits. Copy it from your Last.fm API account page.' : 'The API key and the shared secret are each 32 letters and digits. Copy them from your Last.fm API account page.' };
          const kv = k?.value, sv = s.value;
          render(); if (k) $('#lf-key').value = kv; $('#lf-secret').value = sv;
          return;
        }
      }
      post('lastfmConnect');
      break;
    }
    case 'lfUser': {
      const name = $('#lf-user')?.value ?? '';
      if (el.disabled) break;
      el.disabled = true;
      let bad = 'Last.fm didn’t answer.';
      try { bad = await post('lastfmUsername', { name }); } catch { /* said above */ }
      if (!bad || S.route.view !== 'lastfm' || !$('#lf-user')) break;        // in: the app sends the new state
      S.lastfm = { ...S.lastfm, problem: bad };
      render();
      const i = $('#lf-user');
      if (i) { i.value = name; i.focus(); i.select(); }
      break;
    }
    case 'lfCancel': post('lastfmCancel'); break;
    case 'lfForget': post('lastfmForgetKey'); break;
    case 'lfDisconnect': post('lastfmDisconnect'); break;
    case 'lfScrobbling': post('lastfmScrobbling', { on: !S.lastfm?.scrobbling }); break;
    case 'countsImport': countsChoose('lastfm'); break;
    case 'countsZero': countsChoose('zero'); break;
    case 'countsAM': post('countsAppleMusic'); break;      // the app asks first (how many songs and plays)
    case 'countsShow': S.lastfm = { ...S.lastfm, countShow: el.dataset.show }; render(); post('countsShow', { show: el.dataset.show }); break;
    case 'lfRetry': lfTopFor = ''; lfPaint(); break;
    case 'lfFold': {
      const k = el.dataset.k;
      if (S.lfShut.has(k)) S.lfShut.delete(k); else S.lfShut.add(k);
      setPref('lfShut', [...S.lfShut].join(','));
      const sc = view.scrollTop; render(); view.scrollTop = sc;
      break;
    }
  }
}

function ipodHTML() {
  const I = S.ipod;
  const live = !!I.connected;        // plugged in; otherwise the iPod as it was last seen
  const albums = I.albums.map((id) => S.albumById.get(id)).filter(Boolean);
  const lists = I.playlists.map((id) => S.plById.get(id)).filter(Boolean);
  const ids = new Set([...albums.flatMap((a) => a.tracks.map((t) => t.id)), ...lists.flatMap((p) => p.ids)]
    .filter((id) => S.tracks.get(id)?.ok));
  const tracks = [...ids].map((id) => S.tracks.get(id));
  const bytes = tracks.reduce((s, t) => s + Math.ceil((t.sz || 0) / 8192) * 8192 + 150e3, 0);    // 8 KB blocks + the spoken name
  const over = I.name && bytes > I.room;
  const cap = I.capacity || 1;
  // The songs really on the iPod (from its last sync by this app), plugged in or not.
  const on = new Set(I.onIPod || []);
  const known = I.ours && on.size > 0;
  const state = (ts) => {
    if (!known) return '';
    const n = ts.filter((t) => on.has(t.id)).length;
    return n === ts.length ? '' : n ? `${n} of ${ts.length} on the iPod` : 'Not on the iPod yet';
  };
  // On the iPod but no longer chosen: the next sync removes them. Grouped by album.
  const chosen = new Set([...albums.flatMap((a) => a.tracks.map((t) => t.id)), ...lists.flatMap((p) => p.ids)]);
  const leaving = new Map();
  let unknown = 0;
  for (const id of on) {
    if (chosen.has(id)) continue;
    const t = S.tracks.get(id);
    if (!t) { unknown++; continue; }
    if (!leaving.has(t.aid)) leaving.set(t.aid, []);
    leaving.get(t.aid).push(t);
  }
  const onBytes = [...on].reduce((s, id) => s + (S.tracks.get(id)?.sz || 0), 0);
  const when = (sec) => new Date(sec * 1000).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
  let status = '';
  if (I.busy) status = I.status;
  else if (I.note && live) status = I.note;
  else if (I.name && !I.ours) status = `Finder synced this iPod (${plural(I.songs || 0, 'song')}). Your first sync replaces them.`;

  // under its name, like a playlist's line: what's on it (the songs this app put there)
  const onTracks = [...on].map((id) => S.tracks.get(id)).filter(Boolean);
  const onDur = onTracks.reduce((n, t) => n + (t.du || 0), 0);
  const meta = I.name && (I.songs || onTracks.length)
    ? `${plural(I.ours && on.size ? on.size : I.songs || 0, 'song')}${onDur ? ' · ' + dhms(onDur) + ' total time' : ''} · ${gb(bytes)} of ${gb(cap)}` : '';     // your choice of its room
  const row = (kind, id, cover, title, sub, size, i, flag = '', leave = false) =>
    `<div class="row link${i % 2 ? ' z' : ''}${leave ? ' leaving' : ''}" data-${kind}="${esc(id)}">` +
    `<span class="t">${esc(title)}</span><span class="a">${esc(sub)}</span>` +
    `<span class="flag">${esc(flag)}</span><span class="d sz">${gb(size)}</span>` +
    `<button class="x" data-act="ipod" data-kind="${kind}" data-id="${esc(id)}" title="${leave ? 'Keep on the iPod' : 'Remove from iPod'}">${leave ? '<i class="ic ic-plus"></i>' : '<i class="ic ic-x"></i>'}</button></div>`;
  const size = (ts) => ts.reduce((s, t) => s + (t?.ok ? (t.sz || 0) : 0), 0);
  const leaveRows = [...leaving].map(([aid, ts], i) => {
    const a = S.albumById.get(aid);
    return row('album', aid, coverHTML(a, 'sm'), a?.title ?? ts[0].al, a?.artist ?? ts[0].ar,
      ts.reduce((s, t) => s + (t.sz || 0), 0), i, 'Removed at next sync', true);
  });
  return `<div class="devhead">${I.name ? `<img class="ipod-pic${live ? '' : ' away'}" src="ipod-image?${live ? 'on' : 'off'}" alt="" draggable="false" onerror="this.remove()">` : ''}
    <div class="devtext"><div class="toolbar"><h1>${I.name ? esc(I.name) : 'iPod'}</h1>${live ? '' : '<span class="count">Not connected</span>'}<span class="spacer"></span>
    ${live ? `<button class="btn" data-act="ipodeject"${I.busy ? ' disabled' : ''}>Eject</button>
    ${I.busy || over || !ids.size ? '' : '<button class="btn primary" data-act="ipodsync">Sync</button>'}` : ''}
    <button class="btn more" data-act="devmore" data-id="shuffle" title="More"><i class="ic ic-more"></i></button></div>
    ${I.busy ? `<div class="dev-meta">${esc(status)}</div>` : meta ? `<div class="dev-meta">${meta}</div>` : ''}
    <div class="ipod">
    ${I.name ? `${status && !I.busy ? `<p class="note status">${esc(status)}</p>` : ''}
      ${over ? `<p class="note status">Too much by ${gb(bytes - I.room)}: remove an album or playlist.</p>` : ''}
`
      : `<p class="note">Plug in your iPod shuffle. You can choose what goes on it now: ${plural(ids.size, 'song')}, ${gb(bytes)}.</p>
      ${status ? `<p class="note status">${esc(status)}</p>` : ''}`}
    </div></div></div>
    ${albums.length || lists.length || leaving.size ? '' : '<p class="note">Add songs to sync</p>'}
    ${albums.length ? `<div class="list dev-list">${albums.map((a, i) => row('album', a.id, coverHTML(a, 'sm'), a.title, a.artist, size(a.tracks), i, state(a.tracks))).join('')}</div>` : ''}
    ${lists.length ? `<h2 class="sect">Playlists</h2><div class="list">${lists.map((p, i) => {
      const ts = p.ids.map((x) => S.tracks.get(x)).filter(Boolean);
      return row('playlist', p.id, mosaicHTML(p.ids, 'sm'), p.name, plural(p.ids.length, 'song'), size(ts), i, state(ts));
    }).join('')}</div>` : ''}
    ${leaving.size || unknown ? `<h2 class="sect">Also on the iPod</h2><div class="list">${leaveRows.join('')}</div>
      ${unknown ? `<p class="note">${plural(unknown, 'song')} on it ${unknown === 1 ? 'is' : 'are'} no longer in your library.</p>` : ''}` : ''}`;
}

function queueHTML() {
  const st = S.state;
  const tracks = st.queue.map((id) => S.tracks.get(id));
  S.list = { ids: st.queue, ctx: st.ctx, kind: 'queue' };
  const ctx = st.ctx
    ? `Playing from <a data-go='${esc(JSON.stringify({ view: st.ctx.kind, id: st.ctx.id }))}'>${esc(st.ctx.name)}</a>`
    : st.queue.length ? 'Playing songs you picked' : 'Nothing queued. Play an album or a playlist.';
  const C = colsOf('queue');
  const left = tracks.slice(Math.max(0, st.index)).reduce((s, t) => s + (t?.du || 0), 0);
  return `<div class="toolbar"><h1>Queue</h1><span class="count">${st.queue.length ? plural(st.queue.length, 'song') + ', ' + longTime(left) + ' left' : ''}</span></div>
    <p class="note">${ctx}</p>
    ${tracks.length ? headHTML(C) : ''}
    <div class="list">${tracks.map((t, i) => t ? rowHTML(t, i, { cols: C, z: i % 2 }) : '').join('')}</div>`;
}

function searchHTML({ q }) {
  const words = fold(q).split(/\s+/).filter(Boolean);
  const hit = (s) => words.every((w) => s.includes(w));
  const local = [];
  for (const t of S.tracks.values()) {
    if (hit(fold(`${t.ti} ${t.ar} ${t.al}`))) local.push(t);
  }
  local.sort((a, b) => cmp(sortKey(a.ar), sortKey(b.ar)) || cmp(a.al, b.al) || (a.n || 0) - (b.n || 0));
  const shown = local.slice(0, 300);
  // Songs on Spotify: the Spotify songs kept in your playlists here that match,
  // then Spotify's own search (all of Spotify, its best matches).
  const kept = new Set(S.playlists.flatMap((p) => p.ids));
  const sp = [...S.spTracks.keys()].filter((uri) => kept.has(uri) && hit(fold(`${trackOf(uri).ti} ${trackOf(uri).ar} ${trackOf(uri).al}`)));
  const spOff = window.UTS_SPOTIFY_OFF === true;          // no Spotify (skipped in the intro): local songs only
  const sr = spOff ? { tracks: [], albums: [] } : S.spSearch?.q === q ? S.spSearch.r : null;
  if (!sr) setTimeout(() => spSearch(q), 0);
  const same = new Set(sp.map((u) => fold(`${trackOf(u).ti}\u0001${trackOf(u).ar}`)));      // one copy of each song
  for (const t of sr?.tracks || []) {
    S.spMeta.set(t.uri, t);
    const k = fold(`${t.ti}\u0001${t.ar}`);
    if (!same.has(k)) { same.add(k); sp.push(t.uri); }
  }
  // Albums on Spotify: the ones you saved there that match, then Spotify's own search.
  const albums = spOfType('album').filter((it) => hit(fold(`${it.ti} ${it.sub || ''}`)));
  const had = new Set(albums.map((it) => it.uri));
  for (const it of sr?.albums || []) {
    if (!S.spItems.has(it.uri)) S.spItems.set(it.uri, it);
    if (!had.has(it.uri)) { had.add(it.uri); albums.push(it); }
  }
  // one list (one selection, one numbering per group), so both behave the same
  S.list = { ids: [...shown.map((t) => t.id), ...sp], ctx: null, kind: 'search' };
  const n = shown.length, C = colsOf('search'), H = headHTML(C);
  const rows = (ts, from) => ts.map((t, k) => rowHTML(t, from + k, { cols: C, z: k % 2 })).join('');
  return `<div class="section">Local songs${local.length > n ? ` (first ${n} of ${local.length})` : ''}</div>` +
    (n ? `${H}<div class="list">${rows(shown, 0)}</div>` : `<p class="note">No local songs match “${esc(q)}”.</p>`) +
    (spOff ? '' : (albums.length ? `<div class="section">Albums on Spotify</div><div class="grid">${albums.slice(0, 20).map(spTileHTML).join('')}</div>` : '') +
    `<div class="section">Songs on Spotify</div>` +
    (sp.length ? `${H}<div class="list nosp">${rows(sp.map(trackOf), n)}</div>` : '') +
    (!sr ? '<p class="note">Searching Spotify…</p>' : sr.error ? `<p class="note">Spotify search isn’t available right now (${esc(sr.error)}).</p>`
      : sp.length ? '' : '<p class="note">No songs match on Spotify.</p>'));
}

// All of Spotify (Spotify's own search, through the Spotify page): its best
// matching songs, and its albums. Asked once the typing pauses; the newest search wins.
let spSearchTimer, spSearchSeq = 0;
function spSearch(q) {
  clearTimeout(spSearchTimer);
  spSearchTimer = setTimeout(async () => {
    const seq = ++spSearchSeq;
    let r;
    const ask = async (op) => { try { return JSON.parse(await post('spApi', { op, args: { q } })); } catch (e) { return { error: String(e) }; } };
    const [all, al] = await Promise.all([ask('search'), ask('searchAlbums')]);
    r = all;
    if (al?.albums?.length) r = { ...(all || {}), albums: al.albums };      // else the few among the best matches
    if (!r || (!r.error && !r.tracks)) r = { error: 'no answer' };
    if (seq !== spSearchSeq) return;
    S.spSearch = { q, r };
    if (S.route.view === 'search' && S.route.q === q) { const sc = view.scrollTop; render(); view.scrollTop = sc; }
  }, 350);
}

// ---------------------------------------------------------------- playing

function playIds(ids, i = 0, ctx = null) {
  if (!ids.length) return;
  xQuiet();
  post('play', { ids, index: i, ctx });
}

// ---------------------------------------------------------------- one queue for both players
// A song queued for the player that isn't the one playing (a local song while
// Spotify plays, or a Spotify song while a local one plays) waits here. When the
// playing one moves on to its next song, it's paused, these play, and then it
// carries on from the start of that next song. Songs for the playing player go in
// its own queue as before.
S.xq = [];            // the waiting songs (ids, in order)
S.xBack = null;       // the player to go back to afterwards: 'local' | 'spotify'
S.xLocal = false;     // the local player is playing songs from here
S.xSp = null;         // the Spotify song from here that's playing
S.xQuietUntil = 0;    // a song just started on purpose: its change isn't "moved on"
function xQuiet(ms = 5000) { S.xQuietUntil = performance.now() + ms; }
// Would these songs go to the other player than the one playing?
const xOther = (ids) => ids.length && (S.src === 'spotify' ? !!S.sp.ti && !ids.some(isSp) : !!S.state.id && ids.every(isSp));
function xQueue(ids, next) {
  if (next) S.xq.unshift(...ids); else S.xq.push(...ids);
  const t = trackOf(ids[0]);
  toast(ids.length === 1 ? `${next ? 'Playing next' : 'Added to queue'}: ${t?.ti || 'song'}` : `${plural(ids.length, 'song')} ${next ? 'playing next' : 'added to queue'}`);
  paintUpNext();
}
// Play what's at the front: local songs together, Spotify songs one at a time.
function xRun() {
  if (!S.xq.length) return false;
  const sp = isSp(S.xq[0]);
  let n = 1;
  while (!sp && n < S.xq.length && !isSp(S.xq[n])) n++;
  const items = S.xq.splice(0, n);
  if (sp) { S.xSp = items[0]; S.xLocal = false; spPlayTracks(items, 0); }
  else { S.xLocal = true; S.xSp = null; playIds(items, 0); }
  paintUpNext();
  return true;
}
function xReturn() {
  const back = S.xBack;
  S.xBack = null; S.xLocal = false; S.xSp = null;
  xQuiet();
  if (back === 'spotify') post('spResume');
  else if (back === 'local') post('localResume');
}
// Spotify went on to another song (st: now, prev: before).
function xSpotifyMoved(st, prev) {
  if (performance.now() < S.xQuietUntil) return;
  // Our queued Spotify song plays on its own (nothing after it): it's over at its
  // last second, or when skipping sends it back to its start.
  if (S.xSp && st.ti && st.ti === prev.ti && st.ti === trackOf(S.xSp)?.ti &&
      ((st.playing && st.dur && st.dur - st.pos < 1.5) || (prev.pos > 5 && st.pos < 3))) {
    S.xSp = null;
    if (!xRun()) xReturn();
    return;
  }
  if (!prev.ti || !st.ti || st.ti === prev.ti) return;
  if (S.xSp) {                                   // our queued Spotify song is over
    if (prev.ti !== trackOf(S.xSp)?.ti) return;
    S.xSp = null;
    if (!xRun()) xReturn();
  } else if (S.src === 'spotify' && S.xq.length) {
    S.xBack = S.xBack || 'spotify';
    xRun();
  }
}
// The local player went on to another song, or reached the end of its songs.
function xLocalMoved(st, prev) {
  if (performance.now() < S.xQuietUntil) return;
  if (S.xLocal) {                                // our queued local songs are over
    if (prev.playing && !st.playing && st.pos < 0.5 && st.index === st.queue.length - 1) { S.xLocal = false; if (!xRun()) xReturn(); }
  } else if (S.src === 'local' && S.xq.length && st.playing && prev.id && st.id !== prev.id) {
    S.xBack = S.xBack || 'local';
    xRun();
  }
}
// Local songs into the queue: the local player's own, or (Spotify playing) the shared one.
function enqueue(ids, next) {
  if (xOther(ids)) xQueue(ids, next);
  else post('enqueue', { ids, next });
}
function shuffled(ids) {
  const a = [...ids];
  for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; }
  return a;
}
function playAlbum(id, i = 0) {
  const a = S.albumById.get(id);
  if (a) playIds(a.tracks.map((t) => t.id), i, { kind: 'album', id: a.id, name: a.title });
}
function playPlaylist(id, shuffle = false) {
  const p = S.plById.get(id);
  if (!p) return;
  const ids = p.ids.filter((x) => trackOf(x));
  playMixed(shuffle ? shuffled(ids) : ids, 0, { kind: 'playlist', id: p.id, name: p.name });
}
function playRow(i) {
  const L = S.list;
  if (!L) return;
  if (L.kind === 'queue') { post('jump', { i }); return; }
  if (isSp(L.ids[i]) && L.kind === 'search') { const sp = L.ids.filter(isSp); spPlayTracks(sp, sp.indexOf(L.ids[i])); return; }
  if (L.kind === 'search') {        // a search hit plays its whole album, from that song
    const t = S.tracks.get(L.ids[i]);
    const a = t && S.albumById.get(t.aid);
    if (a) playAlbum(a.id, a.tracks.indexOf(t));
    return;
  }
  if (!L.ids.length) { toast('Connect the device to play it'); return; }
  playMixed(L.ids, i, L.ctx);
}

const selectedIdx = () => [...S.sel].sort((a, b) => a - b);

async function removeQueue(idx) {
  for (const i of [...idx].sort((a, b) => b - a)) await post('dequeue', { i });
}
function removeFromPlaylist(idx) {
  const L = S.list;
  if (L?.kind !== 'playlist') return;
  post('plRemove', { id: L.plId, indices: idx.map((i) => L.pis[i]) });
  S.sel.clear();
}
async function removeFromLibrary(ids) {
  const ok = await ask({
    title: ids.length > 1 ? `Remove ${ids.length} songs from the library?` : 'Remove this song from the library?',
    text: 'The files stay on your Mac; only the library entry, its play count and its place in playlists go.',
    ok: 'Remove', input: false, danger: true,
  });
  if (ok) post('remove', { ids });
}
async function newPlaylist(ids = []) {
  const name = await ask({ title: 'New playlist', value: '', placeholder: 'Name', ok: 'Create' });
  if (!name) return;
  const id = await post('plCreate', { name, ids, sp: spMetaOf(ids) });
  if (ids.length) toast(`Added ${plural(ids.length, 'song')} to “${name}”`);
  else { await refresh(); go({ view: 'playlist', id }); }
}
function addToPlaylist(id, ids) {
  const p = S.plById.get(id);
  post('plAdd', { id, ids, sp: spMetaOf(ids) });
  toast(`Added ${plural(ids.length, 'song')} to “${p?.name}”`);
}
const playlistSub = (ids) => [
  { label: 'New Playlist…', act: () => newPlaylist(ids) },
  ...(S.playlists.length ? ['-'] : []),
  ...S.playlists.map((p) => ({ label: p.name, act: () => addToPlaylist(p.id, ids) })),
];

// Songs' copies out of iCloud Drive. No question first: they go to the Trash, and
// the toast's Undo brings them back.
async function icloudRemoveIds(ids, title) {
  const n = await post('removeFromICloud', { ids });
  if (n > 0) toast(`Removed “${title}” from iCloud`, { label: 'Undo', act: async () => {
    const back = await post('undoICloudRemove');
    toast(back ? `“${title}” is back in iCloud` : 'Couldn’t put it back');
  } });
}

async function doAction(act, el) {
  if (act.startsWith('lf')) return lastfmAction(act, el);
  if (act === 'setColour') return setLook({ colour: el.dataset.c });
  if (act === 'setIcon') { setLook({ icon: el.dataset.k }); return render(); }
  if (act === 'playIntro') return post('intro');
  if (act === 'goLastfm') return go({ view: 'lastfm' });
  const L = S.list;
  switch (act) {
    case 'play': if (L) playMixed(L.ids, 0, L.ctx); break;          // always from the start (no pause here)
    case 'shuffle': if (L) playMixed(shuffled(L.ids), 0, L.ctx, true); break;
    case 'addto': if (L) { const r = el.getBoundingClientRect(); showMenu(r.left, r.bottom + 4, playlistSub(L.ids)); } break;
    case 'newpl': newPlaylist(); break;
    case 'ipod': post('ipodToggle', { kind: el.dataset.kind, id: el.dataset.id }); break;
    case 'icloudRemove': {          // Devices ▸ iCloud Music: an album's copies out of iCloud
      const a = S.albumById.get(el.dataset.id);
      const ids = (a?.tracks || []).filter((t) => t.ic).map((t) => t.id);
      if (!ids.length) break;
      icloudRemoveIds(ids, a.title);
      break;
    }
    case 'more': {
      const kind = el.dataset.kind, id = el.dataset.id, r = el.getBoundingClientRect();
      const ids = (L?.ids || []).filter((x) => S.tracks.get(x)?.ok);      // the local songs here
      // every song here already in iCloud: it offers to take them out (Undo in the toast)
      const inCloud = ids.length > 0 && ids.every((x) => S.tracks.get(x)?.ic);
      const name = kind === 'album' ? S.albumById.get(id)?.title : S.plById.get(id)?.name;
      showMenu(r.left, r.bottom + 4, [...deviceItems(kind, id), inCloud
        ? { label: 'Remove from iCloud', act: () => icloudRemoveIds(ids, name) }
        : { label: 'Add to iCloud', act: () => post('copyToICloud', { ids }), disabled: !ids.length }]);
      break;
    }
    case 'devadd': addDevice(); break;
    case 'deveject': post('deviceEject', { id: el.dataset.id }); break;
    case 'devsync': post('deviceSync', { id: el.dataset.id }); break;
    case 'devtoggle': post('deviceToggle', { id: el.dataset.dev, kind: el.dataset.kind, item: el.dataset.id }); break;
    case 'devmore': {
      const r = el.getBoundingClientRect(), id = el.dataset.id, d = S.devices.find((x) => x.id === id);
      showMenu(r.left, r.bottom + 4, [{ label: 'Remove device', act: () => removeDevice(id, d?.name || S.ipod.name || 'iPod'), disabled: d ? d.busy : S.ipod.busy }]);
      break;
    }
    case 'ipodsync': post('ipodSync'); break;
    case 'ipodeject': post('ipodEject'); break;
    case 'import': post('import'); break;
    case 'importam': post('importAppleMusic'); break;
    case 'rename': {
      const p = S.plById.get(S.route.id);
      const name = p && await ask({ title: 'Rename playlist', value: p.name, ok: 'Rename' });
      if (name) post('plRename', { id: p.id, name });
      break;
    }
    case 'delete': {
      const p = S.plById.get(S.route.id);
      if (p && await ask({ title: `Delete “${p.name}”?`, text: 'The songs stay in your library.', ok: 'Delete', input: false, danger: true })) {
        await post('plDelete', { id: p.id });
        back();
      }
      break;
    }
  }
}

// ---------------------------------------------------------------- menus

// "View on Last.fm": its page there (artist, then album, or song), in the browser.
function lfItem(artist, { album, song } = {}) {
  const part = (s) => encodeURIComponent(s.trim().replace(/\+/g, '%2B')).replace(/%20/g, '+');      // (a + in a name is written twice encoded there)
  const path = [artist, ...(song ? ['_', song] : album ? [album] : [])];
  return { label: 'View on Last.fm', act: () => post('openURL', { url: 'https://www.last.fm/music/' + path.map(part).join('/') }), disabled: path.some((p) => !p?.trim()) };
}
// Spotify names all of a song's artists ("A, B"); Last.fm files it under the first.
const spFirst = (ar) => (ar || '').split(/, (?!the creator|wind & fire)/i)[0];
const lfSong = (ids) => {                // for one song
  const t = ids.length === 1 && trackOf(ids[0]);
  return t ? ['-', lfItem(t.sp ? spFirst(t.ar) : t.ar, { song: t.ti })] : [];
};

function rowMenu(i, x, y) {
  const L = S.list;
  if (!S.sel.has(i)) { S.sel = new Set([i]); S.anchor = i; paintSel(); }
  const idx = selectedIdx();
  const ids = idx.map((k) => L.ids[k]);
  if (!ids[0]) return;                 // a device that isn't connected
  if (ids.some(isDev)) {               // songs on a device: played from it, not kept in the library
    const q = L.kind === 'queue';
    showMenu(x, y, [{ label: 'Play', act: () => playRow(idx[0]) },
      ...(q ? [{ label: 'Remove from Queue', act: () => removeQueue(idx) }]
        : [{ label: 'Play Next', act: () => enqueue(ids, true) }, { label: 'Add to Queue', act: () => enqueue(ids, false) }]),
      ...lfSong(ids), '-', { label: 'Show in Finder', act: () => post('reveal', { ids: ids.filter(isDev) }) }]);
    return;
  }
  if (ids.some(isSp)) {
    if (L.kind === 'spl') {   // a Spotify playlist: Spotify's own, nothing to remove here
      const allLiked = ids.every(isLiked);
      showMenu(x, y, [{ label: 'Play', act: () => playRow(idx[0]) }, { label: 'Play Next', act: () => spQueueNext(ids) }, '-',
        { label: allLiked ? 'Remove from Liked Songs' : 'Add to Liked Songs', act: () => like(ids, !allLiked) },
        { label: 'Add to Playlist', sub: playlistSub(ids) }, ...lfSong(ids)]);
      return;
    }       // Spotify songs: play, like, playlists (nothing that needs a file)
    const allLiked = ids.every(isLiked);
    const items = [{ label: 'Play', act: () => playRow(idx[0]) }, { label: 'Play Next', act: () => spQueueNext(ids) }, '-',
      { label: allLiked ? 'Remove from Liked Songs' : 'Add to Liked Songs', act: () => like(ids, !allLiked) },
      { label: 'Add to Playlist', sub: playlistSub(ids) }, ...lfSong(ids)];
    if (L.kind === 'playlist') items.push('-', { label: ids.length > 1 ? `Remove ${ids.length} from Playlist` : 'Remove from Playlist', act: () => removeFromPlaylist(idx) });
    showMenu(x, y, items);
    return;
  }
  const one = ids.length === 1 ? S.tracks.get(ids[0]) : null;
  const items = L.kind === 'queue'
    ? [{ label: 'Play', act: () => post('jump', { i }) }, { label: 'Remove from Queue', act: () => removeQueue(idx) }]
    : [{ label: 'Play', act: () => playRow(idx[0]) },
       { label: 'Play Next', act: () => enqueue(ids, true) },
       { label: 'Add to Queue', act: () => enqueue(ids, false) }];
  const allLiked = ids.every(isLiked);
  items.push('-', { label: allLiked ? 'Remove from Liked Songs' : 'Add to Liked Songs', act: () => like(ids, !allLiked) },
    { label: 'Add to Playlist', sub: playlistSub(ids) });
  if (one) {
    items.push('-',
      { label: 'Go to Album', act: () => go({ view: 'album', id: one.aid }) },
      { label: 'Go to Artist', act: () => go({ view: 'artist', key: artistKeyOf(one) }) },
      lfItem(one.ar, { song: one.ti }),
      { label: 'Show in Finder', act: () => post('reveal', { ids }), disabled: !one.ok });
  }
  items.push({ label: 'Copy to iCloud Music', act: () => post('copyToICloud', { ids }) });
  items.push('-', { label: 'Edit Info…', act: () => editInfo(ids) });
  if (L.kind === 'playlist') items.push('-', { label: ids.length > 1 ? `Remove ${ids.length} from Playlist` : 'Remove from Playlist', act: () => removeFromPlaylist(idx) });
  items.push('-', { label: ids.length > 1 ? `Remove ${ids.length} Songs from Library…` : 'Remove from Library…', act: () => removeFromLibrary(ids) });
  showMenu(x, y, items);
}

function albumMenu(id, x, y) {
  const a = S.albumById.get(id);
  if (!a) return;
  const ids = a.tracks.map((t) => t.id);
  showMenu(x, y, [
    { label: 'Play', act: () => playAlbum(id) },
    { label: 'Play Next', act: () => enqueue(ids, true) },
    { label: 'Add to Queue', act: () => enqueue(ids, false) },
    '-', { label: 'Add to Playlist', sub: playlistSub(ids) }, ...deviceItems('album', id),
    '-', { label: 'Edit Info…', act: () => editInfo(ids) },
    '-', { label: 'Go to Artist', act: () => go({ view: 'artist', key: sortKey(a.artist) }) },
    lfItem(a.artist, { album: a.title }),
    { label: 'Show in Finder', act: () => post('reveal', { ids: [ids[0]] }), disabled: !a.ok },
    { label: 'Copy to iCloud Music', act: () => post('copyToICloud', { ids }), disabled: !a.ok },
    '-', { label: 'Remove Album from Library…', act: () => removeFromLibrary(ids) },
  ]);
}

// An artist: yours (key), or one in the Last.fm lists (its name).
function artistMenu(key, name, x, y) {
  const r = S.artists.get(key);
  if (!r && !name) return;
  const at = S.route.view === 'artist' && S.route.key === key;      // its own page is open
  showMenu(x, y, [...(r && !at ? [{ label: 'Go to Artist', act: () => go({ view: 'artist', key }) }] : []), lfItem(name || r.name)]);
}

// A Spotify playlist, album or artist.
function spMenu(uri, x, y) {
  const it = spItem(uri), type = spType(uri), by = spFirst((it?.sub || '').replace(/^[^•]*•\s*/, ''));      // "Album • Artist"
  showMenu(x, y, [
    { label: 'Play', act: () => spPlayItem(uri) },
    { label: 'Shuffle', act: () => spPlayItem(uri, true) },
    '-', { label: 'Show Songs', act: () => spGo(uri) },
    ...(it && type === 'album' ? ['-', lfItem(by, { album: it.ti })] : it && type === 'artist' ? ['-', lfItem(it.ti)] : []),
  ]);
}

function playlistMenu(id, x, y) {
  const p = S.plById.get(id);
  if (!p) return;
  showMenu(x, y, [
    { label: 'Play', act: () => playPlaylist(id) },
    { label: 'Shuffle', act: () => playPlaylist(id, true) },
    { label: 'Add to Queue', act: () => enqueue(p.ids.filter((x) => S.tracks.has(x)), false) },
    '-', ...(deviceItems('playlist', id).length ? [...deviceItems('playlist', id), '-'] : []),
    { label: 'Rename…', act: async () => { const n = await ask({ title: 'Rename playlist', value: p.name, ok: 'Rename' }); if (n) post('plRename', { id, name: n }); } },
    { label: 'Delete…', act: async () => { if (await ask({ title: `Delete “${p.name}”?`, text: 'The songs stay in your library.', ok: 'Delete', input: false, danger: true })) post('plDelete', { id }); } },
  ]);
}

function showMenu(x, y, items) {
  closeMenu();
  place(buildPanel(items, 0), x, y);
}
function buildPanel(items, depth) {
  const p = document.createElement('div');
  p.className = 'menu';
  p.dataset.depth = depth;
  for (const it of items) {
    if (it === '-') { p.insertAdjacentHTML('beforeend', '<div class="sep"></div>'); continue; }
    const d = document.createElement('div');
    d.className = 'mi' + (it.disabled ? ' dis' : '') + (it.sub ? ' has-sub' : '') + ('check' in it ? ' ck' + (it.check ? ' on' : '') : '');
    d.textContent = it.label;
    d.addEventListener('mouseenter', () => {
      closeFrom(depth + 1);
      $$('.mi.open', p).forEach((m) => m.classList.remove('open'));
      if (!it.sub || it.disabled) return;
      d.classList.add('open');
      const r = d.getBoundingClientRect();
      place(buildPanel(it.sub, depth + 1), r.right + 2, r.top - 5, r.left - 2);
    });
    d.addEventListener('click', (e) => {
      e.stopPropagation();
      if (it.disabled || it.sub) return;
      closeMenu();
      it.act();
    });
    p.appendChild(d);
  }
  $('#menus').appendChild(p);
  return p;
}
function place(p, x, y, flipX) {
  const w = p.offsetWidth, h = p.offsetHeight;
  if (x + w > innerWidth - 6) x = (flipX ?? innerWidth - 6) - w;
  if (y + h > innerHeight - 6) y = Math.max(6, innerHeight - h - 6);
  p.style.left = Math.max(6, x) + 'px';
  p.style.top = y + 'px';
}
function closeFrom(depth) { $$('#menus .menu').forEach((m) => { if (+m.dataset.depth >= depth) m.remove(); }); }
function closeMenu() { $('#menus').innerHTML = ''; }

function ask({ title, text = '', value = '', placeholder = '', ok = 'OK', input = true, danger = false }) {
  return new Promise((resolve) => {
    const m = $('#modal');
    m.innerHTML = `<div class="box"><h2>${esc(title)}</h2>${text ? `<p>${esc(text)}</p>` : ''}
      ${input ? `<input value="${esc(value)}" placeholder="${esc(placeholder)}" spellcheck="false">` : ''}
      <div class="btns"><button class="btn" data-r="0">Cancel</button><button class="btn ${danger ? 'danger' : 'primary'}" data-r="1">${esc(ok)}</button></div></div>`;
    m.hidden = false;
    const inp = $('input', m);
    if (inp) { inp.focus(); inp.select(); } else $('[data-r="1"]', m).focus();
    const done = (yes) => {
      const v = inp ? inp.value.trim() : true;
      m.hidden = true;
      m.innerHTML = '';
      m.onclick = m.onkeydown = null;
      resolve(yes ? v || null : null);
    };
    m.onclick = (e) => { const b = e.target.closest('[data-r]'); if (b) done(b.dataset.r === '1'); else if (e.target === m) done(false); };
    m.onkeydown = (e) => {
      e.stopPropagation();
      if (e.key === 'Enter') done(true);
      if (e.key === 'Escape') done(false);
    };
  });
}

// Edit Info (⌘I): title, artist, … written into the songs' files too (TagWriter.swift).
// Several songs: a field they don't share shows "Mixed" and stays as it is unless typed in.
const EDIT_FIELDS = [['ti', 'Title', 'wide'], ['ar', 'Artist', 'wide'], ['al', 'Album', 'wide'], ['aa', 'Album Artist', 'wide'],
  ['g', 'Genre', ''], ['y', 'Year', 'num'], ['n', 'Track', 'num'], ['dn', 'Disc', 'num']];
function editInfo(ids) {
  const ts = ids.map((id) => S.tracks.get(id)).filter(Boolean);
  if (!ts.length) return;
  const one = ts.length === 1 ? ts[0] : null;
  const common = (k) => { const v = ts[0][k] ?? ''; return ts.every((t) => (t[k] ?? '') === v) ? String(v) : null; };
  const start = {};
  let rows = '';
  for (const [k, label, cls] of EDIT_FIELDS) {
    if (k === 'ti' && !one) continue;               // one title for many songs: never what's wanted
    const v = common(k);
    start[k] = v;
    rows += `<label class="ef ${cls}"><span>${label}</span><input data-k="${k}" value="${esc(v ?? '')}" placeholder="${v === null ? 'Mixed' : ''}"
      ${cls === 'num' ? 'inputmode="numeric"' : ''} spellcheck="false"></label>`;
  }
  const fn = one?.fn || '', dot = fn.lastIndexOf('.');
  const base = dot > 0 ? fn.slice(0, dot) : fn, ext = dot > 0 ? fn.slice(dot) : '';
  if (one) rows += `<label class="ef wide"><span>File name</span><div class="fname"><input data-k="fn" value="${esc(base)}" spellcheck="false"${one.ok ? '' : ' disabled'}><em>${esc(ext)}</em></div></label>`;
  const notHere = ts.filter((t) => !t.ok).length;
  const note = notHere ? (one ? 'The file isn’t on this Mac: the change is saved in the app only.' : `${notHere} of these files aren’t on this Mac: they change in the app only.`)
    : 'Saved into the ' + (one ? 'file' : 'files') + ' too, so other apps and iPods see it.';
  const m = $('#modal');
  m.innerHTML = `<div class="box edit"><h2>${one ? esc(one.ti) : `${ts.length} songs`}</h2><p>${esc(note)}</p>
    <div class="efs">${rows}</div>
    <div class="btns"><button class="btn" data-r="0">Cancel</button><button class="btn primary" data-r="1">Save</button></div></div>`;
  m.hidden = false;
  const first = $('input', m); first.focus(); first.select();
  const close = () => { m.hidden = true; m.innerHTML = ''; m.onclick = m.onkeydown = null; };
  const save = async () => {
    const fields = {};
    let name = null;
    for (const inp of $$('input', m)) {
      const k = inp.dataset.k, v = inp.value.trim();
      if (k === 'fn') { if (v !== base) name = v; continue; }
      if (start[k] === null ? v === '' : v === start[k]) continue;    // untouched
      if (['ti', 'ar', 'al'].includes(k) && !v) continue;            // every song keeps these
      fields[k] = v;
    }
    close();
    if (!Object.keys(fields).length && name === null) return;
    toast('Saving…');
    const msg = await post('editInfo', { ids: ts.map((t) => t.id), fields, name });
    if (msg) toast(msg); else $('#toast').hidden = true;
  };
  m.onclick = (e) => { const b = e.target.closest('[data-r]'); if (b) b.dataset.r === '1' ? save() : close(); else if (e.target === m) close(); };
  m.onkeydown = (e) => {
    e.stopPropagation();
    if (e.key === 'Enter') save();
    if (e.key === 'Escape') close();
  };
}

let toastTimer;
// action: { label, act } adds a button (e.g. Undo); such a toast stays a little longer.
function toast(msg, action = null) {
  const t = $('#toast');
  t.textContent = msg;
  if (action) {
    const b = document.createElement('button');
    b.className = 'toast-act';
    b.textContent = action.label;
    b.onclick = () => { t.hidden = true; action.act(); };
    t.append(b);
  }
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (t.hidden = true), msg.endsWith('…') ? 20000 : action ? 8000 : 3500);
}

// ---------------------------------------------------------------- selection

function select(i, e) {
  if (e.metaKey) {
    S.sel.has(i) ? S.sel.delete(i) : S.sel.add(i);
    S.anchor = i;
  } else if (e.shiftKey && S.anchor >= 0) {
    S.sel.clear();
    for (let k = Math.min(S.anchor, i); k <= Math.max(S.anchor, i); k++) S.sel.add(k);
  } else {
    S.sel = new Set([i]);
    S.anchor = i;
  }
  paintSel();
}
function paintSel() { $$('#view .row[data-i]').forEach((r) => r.classList.toggle('sel', S.sel.has(+r.dataset.i))); }
function markNow() {
  let id = S.src === 'local' ? S.state.id : spNowUri() || null;
  // Spotify playing another copy of a song in this list (another id): that row
  if (S.src === 'spotify' && id && S.list && !S.list.ids.includes(id)) {
    const artist = (S.sp.ar || '').split(', ')[0];
    id = S.list.ids.find((x) => { const t = isSp(x) && trackOf(x); return t && t.ti === S.sp.ti && t.ar.split(', ')[0] === artist; }) || id;
  }
  const aid = S.tracks.get(id)?.aid;
  const queue = S.route.view === 'queue';
  $$('#view .row[data-id]').forEach((r) => r.classList.toggle('now', queue ? +r.dataset.i === S.state.index : r.dataset.id === id));
  const nr = nowAny();
  $$('#view .tile[data-album]').forEach((t) => t.classList.toggle('now', t.dataset.album === aid));
  $$('#view .tile[data-playlist]').forEach((t) => t.classList.toggle('now', nr?.view === 'playlist' && nr.id === t.dataset.playlist));
  $$('#view .tile[data-sp]').forEach((t) => t.classList.toggle('now', nr?.view === 'spl' && nr.uri === t.dataset.sp));
  placeViz();
}

// ---------------------------------------------------------------- events

const view = $('#view');
// Pinned table heads (.sticky): .stuck once the list scrolls under one, so
// app.css gives it a backdrop (rows mustn't show through); otherwise it looks
// like any other table head.
function paintStuck() {
  const top = view.getBoundingClientRect().top;
  $$('#view .sticky').forEach((h) => h.classList.toggle('stuck', view.scrollTop > 0 && h.getBoundingClientRect().top <= top + 0.5));
}
view.addEventListener('scroll', paintStuck, { passive: true });
view.addEventListener('click', (e) => {
  const el = e.target;
  let m;
  // the playing one's button pauses / resumes it, like the play bar's
  if ((m = el.closest('.tile.now .play'))) { e.stopPropagation(); post('toggle'); return; }
  if ((m = el.closest('[data-play-album]'))) { e.stopPropagation(); playAlbum(m.dataset.playAlbum); return; }
  if ((m = el.closest('[data-sp-play]'))) { e.stopPropagation(); spPlayItem(m.dataset.spPlay); return; }
  if ((m = el.closest('[data-sp]'))) { spGo(m.dataset.sp); return; }
  if ((m = el.closest('[data-play-playlist]'))) { e.stopPropagation(); playPlaylist(m.dataset.playPlaylist); return; }
  if ((m = el.closest('[data-act]'))) { doAction(m.dataset.act, m); return; }
  if ((m = el.closest('[data-album]'))) { go({ view: 'album', id: m.dataset.album }); return; }
  if ((m = el.closest('[data-artist]'))) { go({ view: 'artist', key: m.dataset.artist }); return; }
  if ((m = el.closest('[data-playlist]'))) { go({ view: 'playlist', id: m.dataset.playlist }); return; }
  if ((m = el.closest('[data-go]'))) { go(JSON.parse(m.dataset.go)); return; }
  if ((m = el.closest('[data-plsort]'))) {
    // Spotify playlist: a column, reversed, then the playlist's own order again
    const k = m.dataset.plsort, cur = S.splSort;
    S.splSort = cur.replace(/^-/, '') !== k ? k : cur.startsWith('-') ? '' : '-' + k;
    setPref('splSort', S.splSort);
    const top = view.scrollTop; render(); view.scrollTop = top;
    return;
  }
  if ((m = el.closest('[data-ssort], [data-asort]'))) {
    // Songs tab (songSort) or Artists tab (artistSort): click a column to sort, again to reverse.
    const which = m.dataset.ssort ? 'songSort' : 'artistSort';
    const k = m.dataset.ssort || m.dataset.asort, cur = S[which].replace(/^-/, '');
    S[which] = k === cur ? (S[which].startsWith('-') ? k : '-' + k) : k;
    setPref(which, S[which]);
    const top = $('#view').scrollTop;
    render();
    $('#view').scrollTop = top;
    return;
  }
  if ((m = el.closest('.row[data-i]'))) { select(+m.dataset.i, e); return; }
  S.sel.clear(); paintSel();
});

// Text cut off with … in a list column: on hover it slowly scrolls to its end,
// rests, scrolls back, rests, and repeats until the mouse leaves.
const MQ_SPEED = 35;          // px per second
view.addEventListener('mouseover', (e) => {
  const cell = e.target.closest('.row:not(.head) > span.t, .row:not(.head) > span.a, .row:not(.head) > span.al, .row:not(.head) > span.aa, .row:not(.head) > span.g');
  if (!cell || cell.classList.contains('mq-on')) return;
  const over = cell.scrollWidth - cell.clientWidth;
  if (over < 2) return;
  if (!cell.firstElementChild?.classList.contains('mq')) cell.innerHTML = `<span class="mq">${esc(cell.textContent)}</span>`;
  const inner = cell.firstElementChild;
  const move = (over / MQ_SPEED) * 1000, rest = 1200, total = 2 * move + 2 * rest;
  cell.classList.add('mq-on');
  const anim = inner.animate([
    { transform: 'translateX(0)', offset: 0 },
    { transform: 'translateX(0)', offset: rest / total },
    { transform: `translateX(${-over}px)`, offset: (rest + move) / total },
    { transform: `translateX(${-over}px)`, offset: (2 * rest + move) / total },
    { transform: 'translateX(0)', offset: 1 },
  ], { duration: total, iterations: Infinity, easing: 'ease-in-out' });
  cell.addEventListener('mouseleave', () => { anim.cancel(); cell.classList.remove('mq-on'); }, { once: true });
});

view.addEventListener('dblclick', (e) => {
  const r = e.target.closest('.row[data-i]');
  if (r) playRow(+r.dataset.i);
});
view.addEventListener('contextmenu', (e) => {
  e.preventDefault();
  let m;
  if ((m = e.target.closest('.row.head[data-cols]'))) colsMenu(m, e.clientX, e.clientY);
  else if ((m = e.target.closest('.row[data-i]'))) rowMenu(+m.dataset.i, e.clientX, e.clientY);
  else if ((m = e.target.closest('[data-sp]'))) spMenu(m.dataset.sp, e.clientX, e.clientY);
  else if ((m = e.target.closest('[data-album]'))) albumMenu(m.dataset.album, e.clientX, e.clientY);
  else if ((m = e.target.closest('[data-playlist]'))) playlistMenu(m.dataset.playlist, e.clientX, e.clientY);
  else if ((m = e.target.closest('[data-artist]'))) artistMenu(m.dataset.artist, '', e.clientX, e.clientY);
  else if ((m = e.target.closest('[data-go*="lfartist"]'))) { const n = JSON.parse(m.dataset.go).name; artistMenu(sortKey(n), n, e.clientX, e.clientY); }
  // the top of an album's or artist's own page
  else if (e.target.closest('.hero') && S.route.view === 'album') albumMenu(S.route.id, e.clientX, e.clientY);
  else if (e.target.closest('.hero') && S.route.view === 'spl') spMenu(S.route.uri, e.clientX, e.clientY);
  else if (e.target.closest('.toolbar h1') && S.route.view === 'artist') artistMenu(S.route.key, '', e.clientX, e.clientY);
});
document.addEventListener('contextmenu', (e) => e.preventDefault());
view.addEventListener('change', (e) => {
  if (e.target.id === 'own-colour') setLook({ colour: e.target.value });
  if (e.target.id === 'sort') { S.sort = e.target.value; setPref('sort', S.sort); render(); }
});

// Drag songs to reorder a playlist
let dragFrom = null, dropTo = null;
const clearDrop = () => $$('.drop-before, .drop-after').forEach((r) => r.classList.remove('drop-before', 'drop-after'));
view.addEventListener('dragstart', (e) => {
  const r = e.target.closest('.row[data-pi]');
  if (!r) return;
  dragFrom = +r.dataset.pi;
  e.dataTransfer.effectAllowed = 'move';
  e.dataTransfer.setData('text/plain', r.dataset.id);
  r.classList.add('dragging');
});
view.addEventListener('dragover', (e) => {
  const r = e.target.closest('.row[data-pi]');
  if (dragFrom == null || !r) return;
  e.preventDefault();
  const b = r.getBoundingClientRect(), after = e.clientY > b.top + b.height / 2;
  clearDrop();
  r.classList.add(after ? 'drop-after' : 'drop-before');
  dropTo = +r.dataset.pi + (after ? 1 : 0);
});
view.addEventListener('drop', (e) => {
  if (dragFrom == null) return;
  e.preventDefault();
  if (dropTo != null && dropTo !== dragFrom && dropTo !== dragFrom + 1) post('plMove', { id: S.route.id, from: dragFrom, to: dropTo });
});
view.addEventListener('dragend', () => { dragFrom = dropTo = null; clearDrop(); $$('.dragging').forEach((r) => r.classList.remove('dragging')); });

// One library (local and Spotify): no Home page any more.
function showHome() {}

$('#top').addEventListener('click', (e) => {
  const a = e.target.closest('a[data-view]');
  if (!a) return;
  if (a.dataset.view === 'nowplaying') goNowPlaying(); else go({ view: a.dataset.view });
});
document.addEventListener('mousedown', (e) => { if (!e.target.closest('#menus')) closeMenu(); }, true);

let searchTimer;
$('#search').addEventListener('input', (e) => {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(() => {
    const q = e.target.value.trim();
    if (!q) { if (S.route.view === 'search') back(); return; }
    if (S.route.view === 'search') { S.route = { view: 'search', q }; render(); view.scrollTop = 0; }
    else go({ view: 'search', q });
  }, 140);
});

$('#play').addEventListener('click', () => post('toggle'));
$('#np-prev').addEventListener('click', () => post('prev'));
$('#np-next').addEventListener('click', () => post('next'));
$('#d-play').addEventListener('click', () => post('toggle'));
$('#d-prev').addEventListener('click', () => post('prev'));
$('#d-next').addEventListener('click', () => post('next'));

// Progress bars (the shared one, and the details page's): click or drag to seek
let dragFrac = null;
function seekBar(prog) {
  const fracAt = (e) => { const r = prog.getBoundingClientRect(); return Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)); };
  prog.addEventListener('mousedown', (e) => {
    if (!cur().dur) return;
    dragFrac = fracAt(e);
    prog.classList.add('drag');
    kick();
    const move = (ev) => { dragFrac = fracAt(ev); };
    const up = (ev) => {
      document.removeEventListener('mousemove', move);
      document.removeEventListener('mouseup', up);
      prog.classList.remove('drag');
      dragFrac = null;
      seekTo(fracAt(ev) * cur().dur);
    };
    document.addEventListener('mousemove', move);
    document.addEventListener('mouseup', up);
  });
}
seekBar($('#progress'));
seekBar($('#d-progress'));

document.addEventListener('keydown', (e) => {
  if (!$('#modal').hidden) return;
  const typing = e.target.matches('input, textarea');    // a focused sort menu mustn't swallow F, Space, …
  if (e.key === 'Escape') {
    if ($('#menus').children.length) closeMenu();
    else if (S.detail) post('closeDetail');
    else if (typing) e.target.blur();
    else if (S.sel.size) { S.sel.clear(); paintSel(); }
    else back();
    return;
  }
  if (typing) {
    if (e.key === 'Enter' && e.target.id === 'search') e.target.blur();
    return;
  }
  if (e.metaKey && e.key === 'i' && S.list && !S.detail && S.sel.size) {     // Edit Info
    e.preventDefault();
    const ids = selectedIdx().map((k) => S.list.ids[k]).filter((id) => S.tracks.has(id) && !isDev(id));
    if (ids.length) editInfo(ids);
    return;
  }
  if (e.metaKey && e.key === 'a' && S.list && !S.detail) {
    e.preventDefault();
    S.sel = new Set(S.list.ids.map((_, i) => i));
    paintSel();
    return;
  }
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  const L = S.detail ? null : S.list;          // the details page has no list to select in
  switch (e.key) {
    case ' ': e.preventDefault(); post('toggle'); break;
    case 'f': case 'F': e.preventDefault(); post('detail'); break;
    case 'n': case 'N': if (S.detail) break; e.preventDefault(); goNowPlaying(); break;
    case '/': if (S.detail) break; e.preventDefault(); $('#search').focus(); break;
    case 'ArrowLeft': case 'ArrowRight':
      e.preventDefault();
      if (cur().dur) seekTo(Math.max(0, curPos() + (e.key === 'ArrowLeft' ? -10 : 10)));
      break;
    case 'ArrowUp': case 'ArrowDown': {
      if (!L || !L.ids.length) return;
      e.preventDefault();
      const cur = S.sel.size ? (e.key === 'ArrowUp' ? Math.min(...S.sel) : Math.max(...S.sel)) : -1;
      const n = Math.min(L.ids.length - 1, Math.max(0, cur + (e.key === 'ArrowUp' ? -1 : 1)));
      S.sel = new Set([n]); S.anchor = n; paintSel();
      $(`#view .row[data-i="${n}"]`)?.scrollIntoView({ block: 'nearest' });
      break;
    }
    case 'Enter': if (L && S.sel.size) playRow(Math.min(...S.sel)); break;
    case 'Backspace': case 'Delete':
      if (!L || !S.sel.size) break;
      if (L?.kind === 'playlist') removeFromPlaylist(selectedIdx());
      else if (L?.kind === 'queue') { removeQueue(selectedIdx()); S.sel.clear(); }
      break;
  }
});

// ---------------------------------------------------------------- player UI

const cur = () => (S.src === 'spotify' ? S.sp : S.state);
// Seek whichever player the bar shows; the bar jumps there at once.
function seekTo(t) {
  const c = cur();
  c.pos = t; c.recv = performance.now();
  if (S.src === 'spotify') S.spSeek = { t, at: c.recv };
  lastSec = -1;
  post('seek', { t });
  kick();
}
const curPos = () => {
  const st = cur();
  const p = st.pos + (st.playing ? (performance.now() - st.recv) / 1000 : 0);
  return Math.min(p, st.dur || p);
};

// The playing song's cover in the play bar (redrawn only when the song changes).
let npArtKey = null;
function paintNpArt() {
  const t = S.src === 'local' ? S.tracks.get(S.state.id) : null;
  const key = t ? 'l:' + t.aid : S.src === 'spotify' && S.sp.ti ? 's:' + (S.sp.art || S.sp.al) : '';
  if (key === npArtKey) return;
  npArtKey = key;
  $('#np-art').innerHTML = !key ? '' : t ? coverHTML(S.albumById.get(t.aid) ?? { id: t.aid, title: t.al }, 'sm') : spCoverHTML(S.sp.art, S.sp.al || S.sp.ti, 'sm');
}

function paintNowPlaying() {
  document.documentElement.toggleAttribute('data-playing', !!cur().playing);
  paintNpArt();
  paintPlayBtn();
  renderDetail();             // only redraws when the song (or what's known about it) changed
  paintHeart();
  $('#np').classList.toggle('local', S.src === 'local' || !!spCtxNow());     // its title and artist are links
  $('#np').classList.toggle('sp', S.src === 'spotify');                  // …one link (both go to its list)
  if (S.src === 'spotify') {
    const sp = S.sp;
    $('#np').classList.toggle('idle', !sp.ti);
    $('#np-title').title = sp.ti;
    marquee($('#np-title'), sp.ti);
    marquee($('#np-sub'), [sp.ar, sp.al].filter(Boolean).join(' – '));     // second line: artist – album
    return;
  }
  const t = S.tracks.get(S.state.id);
  $('#np').classList.toggle('idle', !t);
  if (!t) return;
  $('#np-title').title = t.ti;
  marquee($('#np-title'), t.ti);
  marquee($('#np-sub'), [t.ar, t.al].filter(Boolean).join(' – '));
}

// Play bar text too long for its room: no "…"; it waits, slides to its end,
// waits, slides back, and again. Fits: still.
function marquee(el, text) {
  let m = el.firstElementChild;
  if (!m || !m.classList.contains('mq')) { el.textContent = ''; m = document.createElement('span'); m.className = 'mq'; el.append(m); }
  if (m.textContent === text && el.dataset.w === String(el.clientWidth)) return;
  m.textContent = text;
  el.dataset.w = el.clientWidth;
  m.getAnimations().forEach((a) => a.cancel());
  const d = m.scrollWidth - el.clientWidth;
  el.classList.toggle('mq-on', d > 0);
  if (d <= 0) return;
  const move = Math.max(1500, d / 30 * 1000), wait = 2500, all = 2 * (move + wait);   // 30px a second
  m.animate([
    { transform: 'translateX(0)', offset: 0 },
    { transform: 'translateX(0)', offset: wait / all, easing: 'ease-in-out' },
    { transform: `translateX(${-d}px)`, offset: (wait + move) / all },
    { transform: `translateX(${-d}px)`, offset: (2 * wait + move) / all, easing: 'ease-in-out' },
    { transform: 'translateX(0)', offset: 1 },
  ], { duration: all, iterations: Infinity });
}
// the window resized: the room changed
new ResizeObserver(() => ['#np-title', '#np-sub'].forEach((s) => { const m = $(s + ' > .mq'); if (m) marquee($(s), m.textContent); })).observe($('#np-text'));

// The heart in the play bar: the playing song in this app's Liked Songs or not.
// Spotify songs too, but only here: Spotify's own Liked Songs is never changed.
const isLiked = (id) => !!S.plById?.get('liked')?.ids.includes(id);
const nowId = () => (S.src === 'local' ? (S.tracks.has(S.state.id) && !isDev(S.state.id) ? S.state.id : null) : S.sp.ti && spNowUri() ? spNowUri() : null);
function paintHeart() {
  const id = nowId(), on = !!id && isLiked(id);
  $('#d-like').hidden = !id;
  $('#np').classList.toggle('can-like', !!id);
  for (const b of [$('#like'), $('#d-like')]) {
    b.classList.toggle('on', on);
    b.title = on ? 'Remove from Liked Songs' : 'Add to Liked Songs';
  }
}
function toggleLike() {
  const id = nowId();
  if (!id) return;
  if (isSp(id)) S.spMeta.set(id, { ti: S.sp.ti, ar: S.sp.ar, al: S.sp.al, art: S.sp.art, du: S.sp.dur });
  like([id], !isLiked(id));
}
for (const b of [$('#like'), $('#d-like')]) b.addEventListener('click', toggleLike);

let lastSec = -1, lastDur = -1;
function paintProgress() {
  const dur = cur().dur || 0;
  const pos = dragFrac != null ? dragFrac * dur : curPos();
  const f = dur ? Math.min(1, pos / dur) : 0;
  const pct = f * 100 + '%';
  $('#p-fill').style.width = pct;
  $('#p-knob').style.left = pct;
  if (S.detail) { $('#d-progress .fill').style.width = pct; $('#d-progress .knob').style.left = pct; }
  const sec = Math.floor(pos);
  if (sec !== lastSec) { lastSec = sec; $('#t-pos').textContent = $('#d-pos').textContent = time(pos); }
  if (dur !== lastDur) { lastDur = dur; $('#t-dur').textContent = $('#d-dur').textContent = time(dur); }
}

// ---------------------------------------------------------------- song details (F)
// The playing song with everything known about it. Local songs: tracks.json plus
// what Swift reads from the file (post('info'): format, bitrate, tags).
// Spotify songs: what its page shows.

const D = { key: '', info: new Map() };
const fmtDate = (sec) => (sec ? new Date(sec * 1000).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '');
const fmtDateTime = (sec) => (sec ? new Date(sec * 1000).toLocaleString(undefined, { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' }) : '');
const fmtSize = (b) => (b >= 1e9 ? (b / 1e9).toFixed(2) + ' GB' : (b / 1e6).toFixed(1) + ' MB');

// Artist and album: the name on its own line under the label (like "Up next");
// the other rows label | value.
const STACKED = new Set(['Artist', 'Album', 'Year']);
const metaHTML = (rows) => `<dl class="d-meta">${rows.filter(([, v]) => v !== '' && v != null)
  .map(([k, v]) => { const c = STACKED.has(k) ? ' class="stack"' : ''; return `<dt${c}>${k}</dt><dd${c}>${v}</dd>`; }).join('')}</dl>`;

function localDetailHTML(t) {
  const a = S.albumById.get(t.aid), inf = D.info.get(t.id) || {};
  // Same as the Spotify page (title, artist, album, next song) plus format, plays and size.
  const head = `<h1>${esc(t.ti)}</h1>`;
  const rows = [
    ['Artist', `<a data-d="artist" data-key="${esc(artistKeyOf(t))}">${esc(t.ar)}</a>`],
    ['Album', t.al ? `<a data-d="album" data-key="${esc(t.aid)}">${esc(t.al)}</a>` : ''],
    ['Year', t.y || ''],
  ];
  return { cover: coverHTML(a), info: head + metaHTML(rows) + '<div id="d-upnext"></div>' };
}

function spotifyDetailHTML() {
  const sp = S.sp, src = sp.big || sp.art;
  const cover = `<div class="cover">${src ? `<img src="${esc(src)}" alt="" draggable="false">` : '<span class="ph">♫</span>'}</div>`;
  const head = `<h1>${esc(sp.ti)}</h1>`;
  const rows = [
    ['Artist', esc(sp.ar)],
    ['Album', esc(sp.al)],
  ];
  return { cover, info: head + metaHTML(rows) + '<div id="d-upnext"></div>' };
}

// Spotify Canvas: the song's looping video, faint, behind the cover and text.
function paintCanvas() {
  const v = $('#d-canvas'), url = S.detail && S.src === 'spotify' ? S.sp.cv || '' : '';
  if ((v.getAttribute('src') || '') !== url) {
    v.classList.remove('on');
    if (url) { v.src = url; v.play().catch(() => {}); } else { v.removeAttribute('src'); v.load(); }
  }
}
$('#d-canvas').addEventListener('playing', (e) => e.target.classList.add('on'));
// Portrait: its top 60px above the cover's bottom edge, so its faded top runs under
// the cover. Landscape: the whole page.
function placeCanvas() {
  const c = S.detail && $('#d-main .cover');
  if (!c) return;
  const top = innerWidth > innerHeight ? 0 : c.getBoundingClientRect().bottom - $('#detail').getBoundingClientRect().top - 60;
  $('#detail').style.setProperty('--cv-top', Math.max(0, Math.round(top)) + 'px');
}
// Portrait: the cover as wide as the page (40px in all round), narrower only when
// the text under it (a long title, "Next song") wouldn't fit above the play bar.
function fitCover() {
  const m = $('#d-main'), c = S.detail && $('#d-main .d-cover'), info = $('#d-main .d-info');
  if (!c || !info) return;
  if (innerWidth > innerHeight) c.style.width = '';
  else {
    const cs = getComputedStyle(m), gap = parseFloat(getComputedStyle($('#d-main .d-wrap')).rowGap) || 0;
    const w = m.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
    const h = m.clientHeight - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom) - gap - info.offsetHeight;
    c.style.width = Math.max(160, Math.floor(Math.min(w, h))) + 'px';
  }
  placeCanvas();
}
addEventListener('resize', fitCover);

function renderDetail(force = false) {
  paintCanvas();
  if (!S.detail) return;
  paintUpNext();
  const sp = S.src === 'spotify';
  const t = sp ? null : S.tracks.get(S.state.id);
  const key = sp
    ? JSON.stringify(['sp', S.sp.ti, S.sp.ar, S.sp.al, S.sp.big || S.sp.art, Math.round(S.sp.dur)])
    : JSON.stringify(['local', t?.id, t?.p, t?.lp, D.info.has(t?.id)]);
  if (!force && key === D.key) return;
  D.key = key;
  const m = $('#d-main');
  if (sp ? !S.sp.ti : !t) {
    m.innerHTML = '<div class="d-empty">Nothing is playing.</div>';
  } else {
    const d = sp ? spotifyDetailHTML() : localDetailHTML(t);
    m.innerHTML = `<div class="d-wrap"><div class="d-cover">${d.cover}</div><div class="d-info">${d.info}</div></div>`;
        paintUpNext();
    fitCover();
    if (t && !D.info.has(t.id)) loadInfo(t.id);
  }
}

async function loadInfo(id) {
  D.info.set(id, null);                      // asked; null until it arrives
  try { D.info.set(id, JSON.parse(await post('info', { id }))); } catch { D.info.set(id, {}); }
  if (S.detail && S.src === 'local' && S.state.id === id) renderDetail(true);
}

// Left of the large play button: the next song in the local queue.
// Under the details table: the next song's title and artist (local queue, or
// the next row of Spotify's queue).
function paintUpNext() {
  const el = $('#d-upnext');
  if (!el) return;
  const st = S.state;
  const n = S.xq.length ? trackOf(S.xq[0]) : S.src === 'local' ? S.tracks.get(st.queue[st.index + 1]) : S.sp.nx;
  const html = n?.ti ? '<span class="d-un-lbl">Next song:</span><div class="d-un-row">' +
    `<span class="d-un-song">${esc(n.ti)}${n.ar ? ' - ' + esc(n.ar) : ''}</span>` +
    '<button id="d-reshuffle" title="Play a different song next"><span class="icon"></span></button></div>' : '';
  if (el.innerHTML !== html) { el.innerHTML = html; fitCover(); }
}

$('#d-main').addEventListener('click', (e) => {
  if (e.target.closest('#d-reshuffle')) { post('reshuffle'); return; }
  const a = e.target.closest('a[data-d]');
  if (!a) return;
  if (a.dataset.d === 'reveal') { post('reveal', { ids: [S.state.id] }); return; }
  // Artist / album: close the details and open that page in the Local section.
  post('local');
  go(a.dataset.d === 'artist' ? { view: 'artist', key: a.dataset.key } : { view: 'album', id: a.dataset.key });
});

// ---------------------------------------------------------------- spectrum analyzer
// 12 LED bars (2px dots, 1px gaps) on the Winamp green→red gradient, with
// 1px peak caps that hold, then fall. Fed ~30×/s by Swift (real FFT).

const V = { target: new Array(12).fill(0), level: new Array(12).fill(0), peak: new Array(12).fill(0), hold: new Array(12).fill(0), last: 0, peakColor: null, ctx: null };
const DOTS = 8;
// The analyzer sits in the playing song's list row, in its last column after the
// duration (the Spotify queue draws its own, in spotify-playlists.js). Lists are
// re-rendered from HTML, so this one canvas is kept here and moved into whichever
// row is playing.
const vizCanvas = document.createElement('canvas');
vizCanvas.id = 'viz';
function placeViz() {
  const cell = S.detail ? null : $('#view .row.now > .eq');
  if (!cell) vizCanvas.remove();
  else if (vizCanvas.parentNode !== cell) cell.appendChild(vizCanvas);
}
function drawViz(now) {
  const c = vizCanvas;
  if (!V.ctx) {
    const dpr = devicePixelRatio || 1;
    c.width = 47 * dpr; c.height = 25 * dpr;
    V.ctx = c.getContext('2d');
    V.ctx.scale(dpr, dpr);
  }
  if (!V.peakColor) {          // theme colours; re-read when the Mac switches light/dark
    const cs = getComputedStyle(document.documentElement);
    V.peakColor = cs.getPropertyValue('--wa-eq-peak').trim() || '#8a8a8a';
    V.barColor = cs.getPropertyValue('--wa-eq-bar').trim() || '#e8e8e8';
  }
  const live = cur().playing && now - V.last < 400;
  let any = false;
  const g = V.ctx;
  g.clearRect(0, 0, 47, 25);
  for (let i = 0; i < 12; i++) {
    const want = live ? V.target[i] : 0;
    V.level[i] = want >= V.level[i] ? want : Math.max(want, V.level[i] - 0.045);
    const dots = Math.round(V.level[i] * DOTS);
    if (dots >= V.peak[i]) { V.peak[i] = dots; V.hold[i] = now + 450; }
    else if (now > V.hold[i]) V.peak[i] = Math.max(dots, V.peak[i] - 0.12);
    const x = i * 4;
    g.fillStyle = V.barColor;
    for (let d = 0; d < dots; d++) g.fillRect(x, 25 - (d + 1) * 3 + 1, 3, 2);
    const p = Math.round(V.peak[i]);
    if (p > 0) { g.fillStyle = V.peakColor; g.fillRect(x, 25 - p * 3 - 1 < 0 ? 0 : 25 - p * 3 - 1, 3, 1); }
    if (dots || p) any = true;
  }
  return any;
}

matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => { V.peakColor = null; kick(); });

function loop(now) {
  paintProgress();
  const busy = drawViz(now);
  if (cur().playing || busy || dragFrac != null) requestAnimationFrame(loop);
  else looping = false;
}
let looping = false;
function kick() { if (!looping) { looping = true; requestAnimationFrame(loop); } }

// Play bar, local songs: the title goes to the song in its album, the artist
// to the artist's page (under the Spotify section this switches to Local first).
// From elsewhere it opens the page at the top; clicked again while already on
// that page, it scrolls to the playing song.
function npGo(route) {
  if (document.documentElement.hasAttribute('data-strip')) post('local');
  if (!sameRoute(route, S.route)) {
    go(route);
    S.scrollToNow = true;          // a Spotify list still loading scrolls there once it's in
    const r = $('#view .row.now');
    if (r) { r.scrollIntoView({ block: 'center' }); S.scrollToNow = false; }
  } else $('#view .row.now')?.scrollIntoView({ block: 'center', behavior: 'smooth' });
}
$('#np-title').addEventListener('click', () => {
  if (S.src === 'spotify') { const r = spCtxNow(); if (r) npGo(r); return; }   // the list it was played from
  const t = S.src === 'local' && S.tracks.get(S.state.id);
  if (t && S.albumById.has(t.aid)) npGo({ view: 'album', id: t.aid });
});
$('#np-sub').addEventListener('click', () => {
  if (S.src === 'spotify') { const r = spCtxNow(); if (r) npGo(r); return; }
  const t = S.src === 'local' && S.tracks.get(S.state.id);       // like the title: the song in its album
  if (t && S.albumById.has(t.aid)) npGo({ view: 'album', id: t.aid });
});

// ---------------------------------------------------------------- called by Swift

let refreshTimer;
async function refresh() {
  const sc = view.scrollTop;
  await loadLibrary();
  try { S.ipod = JSON.parse(await post('ipod')); setDevices(JSON.parse(await post('devices'))); } catch { /* keep what we had */ }
  render();
  view.scrollTop = sc;
  paintNowPlaying();
}

window.UTS = {
  home() {},
  toggleLike,                     // the Dock menu's Add to / Remove from Liked Songs
  // The chosen colour and icon (Settings, the intro); sent often, usually unchanged.
  look(l) {
    const was = JSON.stringify(S.look);
    S.look = l;
    if (l.icon && l.icon !== pref('visIcon', '')) { setPref('visIcon', l.icon); window.UTS.visIcon?.(); }
    paintFace();
    if (JSON.stringify(l) !== was && S.route.view === 'settings') render();
  },
  // The app's colour: the chosen one, or the Mac's icon tint (Appearance ▸ Icon & widget style).
  tint(hex) {
    if (!/^#[0-9a-f]{6}$/i.test(hex)) return;
    document.documentElement.style.setProperty('--sys-tint', hex);
    document.documentElement.setAttribute('data-tint', '');     // app.css: all accent colours follow it
  },
  state(st) {
    const prev = S.state;
    st.recv = performance.now();
    S.state = st;
    xLocalMoved(st, prev);
    paintNowPlaying();
    if (S.route.view === 'queue' && (st.index !== prev.index || st.queue.join() !== prev.queue.join() || JSON.stringify(st.ctx) !== JSON.stringify(prev.ctx))) {
      const sc = view.scrollTop; render(); view.scrollTop = sc;
    } else if (st.id !== prev.id || st.index !== prev.index) {
      markNow();
      paintNav();
    }
    lastSec = -1;
    paintProgress();
    kick();
  },
  // the visualizer (visualizer.js sets these)
  visualizer() {}, vizFrame() {},
  viz(bands) { if (S.src === 'local') { V.target = bands; V.last = performance.now(); kick(); } },
  detail(on) {
    S.detail = on;
    document.documentElement.toggleAttribute('data-detail', on);
    D.key = '';
    if (on) { closeMenu(); renderDetail(); } else paintCanvas();
    placeViz();
    lastSec = lastDur = -1;
    paintProgress();
    kick();
  },
  source(src) { S.src = src; lastSec = lastDur = -1; paintNowPlaying(); markNow(); paintProgress(); kick(); },
  spotify(st) {
    const now = performance.now(), prev = S.sp;
    st.recv = now;
    // Spotify's own progress bar (where its position is read from) only moves
    // about once a second and the report arrives late, so taken as is the
    // time jumps back a little every second. While the same song keeps
    // playing, keep the smooth running clock unless Spotify is clearly
    // elsewhere (a seek, or drift over 1.5 s); small leads are eased in.
    const same = prev.playing && st.playing && prev.ti === st.ti && prev.ar === st.ar && prev.dur === st.dur;
    if (same) {
      const expect = prev.pos + (now - prev.recv) / 1000;
      const sk = S.spSeek;
      if (sk && now - sk.at < 3000 && Math.abs(st.pos - sk.t) > 1.5) st.pos = expect;   // our seek hasn't reached Spotify yet
      else {
        const drift = st.pos - expect;
        if (Math.abs(drift) < 1.5) st.pos = drift < 0 ? expect : expect + drift * 0.3;
      }
    }
    // Just paused: it stays where it was heard (a far-off report is a wrong reading, not a seek)
    else if (prev.playing && !st.playing && prev.ti === st.ti && prev.dur === st.dur) {
      const expect = Math.min(prev.pos + (now - prev.recv) / 1000, st.dur || 1e9), sk = S.spSeek;
      if (Math.abs(st.pos - expect) > 3 && !(sk && now - sk.at < 3000)) st.pos = expect;
    }
    S.sp = st;
    if (st.uri && st.ti) S.spMeta.set(st.uri, { ti: st.ti, ar: st.ar, al: st.al, art: st.art, du: st.dur });
    if (S.spWant && st.ti && !sameTi(st.ti, S.spWant.ti) && sameTi(prev.ti, S.spWant.ti)) S.spWant = null;   // moved on
    if (st.ti !== prev.ti) if (S.src === 'spotify') paintNowPlaying();      // its title / artist link (spCtxNow)
    if (S.src === 'spotify') { paintNowPlaying(); lastSec = -1; paintProgress(); kick(); }
    if ((st.uri !== prev.uri || st.ti !== prev.ti) && S.src === 'spotify') markNow();
    xSpotifyMoved(st, prev);
    if (st.playing !== prev.playing || st.ti !== prev.ti) paintPlayBtn();
  },
  ipod(info) {
    S.ipod = info;
    paintIPodBadge();
    if (['devices', 'ipod', 'icloud', 'album', 'playlist'].includes(S.route.view)) { const sc = view.scrollTop; render(); view.scrollTop = sc; }
  },
  devices(info) {
    setDevices(info);
    paintIPodBadge();
    if (S.route.view === 'devices' || (S.route.view === 'dev' && info.list.some((d) => d.songs))) { const sc = view.scrollTop; render(); view.scrollTop = sc; }
  },
  volumes() { devPick?.(); },
  toast,
  lastfm(st) {
    if (st.user !== S.lastfm?.user) { S.lfTop = null; lfTopFor = ''; S.lfSince = ''; setPref('lfSince', ''); S.lfArt.clear(); }     // another account: its own lists
    S.lastfm = st; if (S.route.view === 'lastfm' || S.route.view === 'settings') render(); },
  libraryChanged() { clearTimeout(refreshTimer); refreshTimer = setTimeout(refresh, 80); },
  back,
  go,
};

(async () => {
  await loadLibrary();
  S.ipod = JSON.parse(await post('ipod'));
  setDevices(JSON.parse(await post('devices')));
  try {
    const r = JSON.parse(pref('route', 'null'));
    if (r && r.view !== 'search' && r.view !== 'queue' && r.view !== 'settings') S.route = r;
    S.spCtx = JSON.parse(pref('spCtx', 'null'));     // a Spotify playlist (spl) loads again from Spotify
  } catch { /* default route */ }
  render();
  post('tint').then((h) => UTS.tint(h)).catch(() => {});
  post('look').then((l) => UTS.look(l)).catch(() => {});
  UTS.state(JSON.parse(await post('state')));
})();
