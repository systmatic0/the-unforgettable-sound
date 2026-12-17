// Song length as the queue's third column (custom.css section 6).
// Spotify's queue rows don't show it, but each row's React props carry the
// song (item.duration.milliseconds). Written as data-wa-dur on the row's text
// block, so no elements are added inside Spotify's own markup.
(() => {
  const HEAD = '[class*="legacy-list-row__header"]:not([class*="legacy-list-row__header-side"])';

  // Looks through a few levels of the row's props for the song's length.
  function findMs(o, depth, seen) {
    if (!o || typeof o !== 'object' || depth > 5 || seen.has(o) || o instanceof Node) return 0;
    seen.add(o);
    const d = o.duration;
    if (d && typeof d === 'object' && +d.milliseconds > 0) return +d.milliseconds;
    for (const k in o) {
      if (k === '_owner' || k === '_store') continue;
      let v;
      try { v = o[k]; } catch { continue; }
      const ms = findMs(v, depth + 1, seen);
      if (ms) return ms;
    }
    return 0;
  }
  function lengthOf(li) {
    const key = Object.keys(li).find((k) => k.startsWith('__reactFiber$'));
    const seen = new WeakSet();
    for (let f = key && li[key], i = 0; f && i < 4; f = f.return, i++) {
      const ms = findMs(f.memoizedProps, 0, seen);
      if (ms) return ms;
    }
    return 0;
  }
  const fmt = (ms) => {
    const s = Math.round(ms / 1000), h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60, ss = String(s % 60).padStart(2, '0');
    return h ? `${h}:${String(m).padStart(2, '0')}:${ss}` : `${m}:${ss}`;
  };

  function paint() {
    document.querySelectorAll('#queue-panel li[role="row"]').forEach((li) => {
      const head = li.querySelector(HEAD);
      if (!head) return;
      const ms = lengthOf(li), text = ms ? fmt(ms) : '';
      if (text) { if (head.getAttribute('data-wa-dur') !== text) head.setAttribute('data-wa-dur', text); }
      else head.removeAttribute('data-wa-dur');
    });
  }

  let queued = false;
  const later = () => { if (!queued) { queued = true; requestAnimationFrame(() => { queued = false; paint(); }); } };
  const start = () => new MutationObserver(later).observe(document.body, { childList: true, subtree: true });
  if (document.body) start(); else document.addEventListener('DOMContentLoaded', start);
  setInterval(paint, 2000);     // rAF doesn't run while the window is hidden
})();
