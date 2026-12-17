// Tint the skin with the current album cover's main colour.
// Overrides the --wa-* colour tokens from custom.css (section 4) for both
// light and dark mode. Grey/black-and-white covers fall back to periwinkle.
(() => {
  const STYLE_ID = "wa-album-style";
  const COVER = '[data-testid="now-playing-widget"] img, [data-testid="cover-art-image"]';
  const SCOPE = '[data-testid="root"] > div:has(> #main-view)';
  let lastSrc = "";

  function rgbToHsv(r, g, b) {
    const max = Math.max(r, g, b), min = Math.min(r, g, b), d = max - min;
    let h = 0;
    if (d) {
      if (max === r) h = ((g - b) / d) % 6;
      else if (max === g) h = (b - r) / d + 2;
      else h = (r - g) / d + 4;
      h *= 60;
      if (h < 0) h += 360;
    }
    return [h, max ? d / max : 0, max / 255];
  }

  // Dominant colourful hue: 36 hue buckets weighted by saturation x brightness.
  function pickColor(img) {
    const N = 32, c = document.createElement("canvas");
    c.width = c.height = N;
    const ctx = c.getContext("2d", { willReadFrequently: true });
    ctx.drawImage(img, 0, 0, N, N);
    const px = ctx.getImageData(0, 0, N, N).data;
    const w = new Array(36).fill(0), hx = new Array(36).fill(0),
          hy = new Array(36).fill(0), sat = new Array(36).fill(0);
    let total = 0;
    for (let i = 0; i < px.length; i += 4) {
      const [h, s, v] = rgbToHsv(px[i], px[i + 1], px[i + 2]);
      if (s < 0.18 || v < 0.15) continue;
      const k = Math.floor(h / 10) % 36, wt = s * v;
      w[k] += wt; sat[k] += s * wt;
      hx[k] += Math.cos(h * Math.PI / 180) * wt;
      hy[k] += Math.sin(h * Math.PI / 180) * wt;
      total += wt;
    }
    if (total < N * N * 0.03) return null;            // mostly grey cover
    // best bucket plus its neighbours
    let best = 0, bestW = -1;
    for (let k = 0; k < 36; k++) {
      const s = w[k] + 0.5 * (w[(k + 35) % 36] + w[(k + 1) % 36]);
      if (s > bestW) { bestW = s; best = k; }
    }
    const h = (Math.atan2(hy[best], hx[best]) * 180 / Math.PI + 360) % 360;
    return { h: Math.round(h), s: sat[best] / w[best] };
  }

  function css(c) {
    const h = c.h, s = Math.min(c.s, 0.8);
    const L = `
      --wa-bg: hsl(${h} ${Math.round(s * 75)}% 88%) !important;
      --wa-bar-bg: hsl(${h} ${Math.round(s * 75)}% 92%) !important;
      --wa-zebra: hsl(${h} 60% 25% / 0.07) !important;
      --wa-hover: hsl(${h} 60% 25% / 0.14) !important;
      --wa-active: hsl(${h} 60% 25% / 0.22) !important;
      --wa-text: hsl(${h} 60% 11%) !important;
      --wa-text-dim: hsl(${h} 35% 30%) !important;
      --wa-accent: hsl(${h} 85% 36%) !important;
      --wa-track: hsl(${h} 60% 30% / 0.22) !important;
      --wa-eq-peak: hsl(${h} 35% 30%) !important;`;
    const D = `
      --wa-bg: hsl(${h} ${Math.round(s * 50)}% 11%) !important;
      --wa-bar-bg: hsl(${h} ${Math.round(s * 45)}% 15%) !important;
      --wa-zebra: hsl(${h} 80% 85% / 0.05) !important;
      --wa-hover: hsl(${h} 80% 85% / 0.11) !important;
      --wa-active: hsl(${h} 80% 85% / 0.18) !important;
      --wa-text: hsl(${h} 60% 93%) !important;
      --wa-text-dim: hsl(${h} 35% 72%) !important;
      --wa-accent: hsl(${h} 90% 76%) !important;
      --wa-track: hsl(${h} 70% 80% / 0.22) !important;
      --wa-eq-peak: #d8d8d8 !important;`;
    return `html ${SCOPE} {${L}}
@media (prefers-color-scheme: dark) { html ${SCOPE} {${D}} }`;
  }

  function apply(color) {
    let st = document.getElementById(STYLE_ID);
    if (!color) { st && st.remove(); return; }
    if (!st) {
      st = document.createElement("style");
      st.id = STYLE_ID;
    }
    st.textContent = css(color);
    // keep it last so it beats custom.css
    if (document.head && st !== document.head.lastElementChild) document.head.appendChild(st);
  }

  function check() {
    const el = document.querySelector(COVER);
    const src = el && (el.currentSrc || el.src);
    if (!src || src === lastSrc) return;
    lastSrc = src;
    const img = new Image();
    img.crossOrigin = "anonymous";
    img.onload = () => { try { apply(pickColor(img)); } catch (e) { apply(null); } };
    img.onerror = () => apply(null);
    img.src = src;
  }

  setInterval(check, 1000);
})();
