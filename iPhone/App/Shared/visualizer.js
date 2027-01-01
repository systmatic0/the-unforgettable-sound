// The visualizer (V, View ▸ Visualizer): fills the window with an icon, in your Mac's colour
// (or the cover's, or another), that moves to the local song playing: its head bangs to the
// tempo and it shines outward, the spectrum all around it. The app sends what's being heard
// 60 times a second (Visualizer.swift). Without sound it melts slowly and gathers again.
//
// How it draws (WebGL): the last picture is moved outward a little and faded, and the icon is
// poured in again, so everything it gives off streams away. Esc or V closes it; right-click
// for its icon, colour and motion. The window's edges are like liquid glass: what reaches them
// is squeezed into a soft rim (not cut off), which swells and ripples along as it fills up. Each icon has its own look: the alien the Tunnel (that one),
// the wizard the Arcane, the hero the Blast. A click changes how the head moves: Headbang,
// Groove (side to side on the beat), Float (a slow drift, for music without a hard beat).
'use strict';
(() => {
  const BANDS = 64, PTS = 256;
  const still = matchMedia('(prefers-reduced-motion: reduce)');

  // ---------------------------------------------------------------- the page
  const root = document.createElement('div');
  root.id = 'vis';
  root.hidden = true;
  root.innerHTML = '<canvas></canvas><div class="vis-note"></div><div class="vis-name"></div>';
  document.body.append(root);
  const canvas = root.querySelector('canvas'), note = root.querySelector('.vis-note'), name = root.querySelector('.vis-name');

  // ---------------------------------------------------------------- what's heard
  const A = {
    bands: new Float32Array(BANDS), want: new Float32Array(BANDS),
    at: 0, bass: 0, mid: 0, treb: 0, avg: 0.3, slow: 0.3, beat: 0, hit: 0, pos: -1, got: 0, rough: 0, fine: -1e9, err: '', snare: 0, hat: 0, low: 0, pop: new Float32Array(BANDS), ray: new Float32Array(BANDS), energy: 0,
  };
  function frame(b64) {
    try { frame1(b64); A.got++; } catch (e) { A.err = String(e) + ' ' + (e.stack || '').slice(0, 300); }
  }
  // The backup: the audio engine's own levels (12 bands, 10 a second), when no frames come.
  function coarse(b) {
    const now = performance.now();
    if (A.got && now - A.fine < 600) return;
    for (let i = 0; i < BANDS; i++) {
      const x = i / (BANDS - 1) * (b.length - 1), k = Math.floor(x), t = x - k;
      A.want[i] = b[k] * (1 - t) + (b[Math.min(b.length - 1, k + 1)] ?? 0) * t;
    }
    A.pos = curPos();
    A.rough++;
    hear(Math.min(0.2, (now - A.at) / 1000), true);
    A.at = now;
  }
  function frame1(b64) {
    const s = atob(b64);
    if (s.length < BANDS + 2 * PTS) return;
    for (let i = 0; i < BANDS; i++) A.want[i] = s.charCodeAt(i) / 255;
    if (s.length >= BANDS + 2 * PTS + 4) {           // where in the song this is heard
      const o = BANDS + 2 * PTS, v = new DataView(new Uint8Array([0, 1, 2, 3].map((k) => s.charCodeAt(o + k))).buffer);
      A.pos = v.getFloat32(0, true);
    }
    const now = performance.now();
    A.fine = now;
    hear(Math.min(0.1, (now - A.at) / 1000));
    A.at = now;
  }
  // What stands out right now. Loud music is loud all the time (its levels hardly move), so every
  // band is measured against its own last second or so: `pop` is how far it's above that.
  // A hit (drums, mostly): many bands jump at once, more than they've been jumping lately.
  const N = { mu: new Float32Array(BANDS).fill(0.3), dev: new Float32Array(BANDS).fill(0.05), r: [0, 1, 2].map(() => new Float32Array(BANDS)), k: 0,
    m: 0.05, v: 0.004, armed: true, last: -1e9, hm: 0.05 };
  function hear(dt, slow) {
    if (dt > (slow ? 0.19 : 0.09)) { N.k = 0; N.m = 0.08; N.v = 0.004; }      // the sound has just (re)started
    const now = performance.now(), a = Math.min(1, dt / 1.25), R = N.r[N.k % 3], old = N.r[(N.k + 1) % 3];      // old: two frames ago
    let flux = 0, low = 0, high = 0;
    for (let i = 0; i < BANDS; i++) {
      const w = A.want[i], x = (w - N.mu[i]) / (2.2 * N.dev[i] + 0.035);
      R[i] = Math.max(-1, Math.min(2, x));
      N.mu[i] += (w - N.mu[i]) * a;
      N.dev[i] += (Math.abs(w - N.mu[i]) - N.dev[i]) * a;
      const up = N.k > 2 ? Math.max(0, R[i] - old[i]) : 0;
      if (i > 0 && i < 60) flux += up / 59;
      if (i > 0 && i < 14) low += up / 13;
      if (i > 45 && i < 63) high += up / 17;
      const pop = Math.max(0, Math.min(1, x)) * Math.min(1, w * 5);
      if (pop > A.pop[i]) A.pop[i] = pop;
    }
    const thr = N.m + 1.9 * Math.sqrt(N.v) + 0.05;
    if (N.k > 20 && flux > thr && N.armed && now - N.last > 150) {
      N.last = now; N.armed = false;
      A.hit = Math.min(1.3, 0.6 + (flux - thr) / (thr + 0.05));
      A.beat = Math.max(A.beat, A.hit);
      A.snare = low < flux * 0.8 ? A.hit : A.snare;            // not much bass in it: a snare, a clap
    }
    if (flux < thr * 0.6) N.armed = true;
    N.m += (flux - N.m) * Math.min(1, dt / 1.33); N.v += ((flux - N.m) ** 2 - N.v) * Math.min(1, dt / 1.33);
    if (high > N.hm * 2.2 + 0.06) A.hat = 1;
    N.hm += (high - N.hm) * a;
    N.k++;
  }
  function listen(now, dt) {
    const live = now - A.at < 300;
    for (let i = 0; i < BANDS; i++) {
      const w = live ? A.want[i] : 0, v = A.bands[i];
      A.bands[i] = w > v ? v + (w - v) * Math.min(1, dt * 30) : v + (w - v) * Math.min(1, dt * 8);
    }
    const mean = (a, b) => { let t = 0; for (let i = a; i < b; i++) t += A.bands[i]; return t / (b - a); };
    const bass = mean(2, 14);
    A.slow += ((live ? mean(0, BANDS) : 0.3) - A.slow) * Math.min(1, dt * 0.25);      // the last few seconds' loudness
    A.mid = mean(18, 40); A.treb = mean(42, 62); A.energy = mean(0, BANDS);
    A.avg += (bass - A.avg) * Math.min(1, dt * 1.2);
    A.bass = bass;
    A.beat *= Math.exp(-dt * 6.5); A.snare *= Math.exp(-dt * 8); A.hat *= Math.exp(-dt * 13);
    let low = 0;
    for (let i = 0; i < BANDS; i++) {
      A.pop[i] *= Math.exp(-dt * 8.5);
      A.ray[i] = Math.min(1, 0.22 * A.bands[i] + 0.95 * A.pop[i]);
      if (i > 0 && i < 14) low += A.pop[i] / 13;
    }
    A.low = low;
    const hit = A.hit;
    A.hit = 0;
    return live ? hit : 0;
  }

  // ---------------------------------------------------------------- colours
  // Your choice (right-click ▸ Colours): the app's colour (Settings; the Mac's own unless
  // another was chosen, followed as it changes), the cover's, a fixed one, or all of them.
  const COLOURS = [['mac', 'App Colour'], ['cover', 'Album Cover'], ['rainbow', 'Rainbow'], '-',
    ...LOOK_COLOURS];
  const colourName = () => { const c = pref('visColour', 'mac'); return COLOURS.some((x) => x[0] === c) ? c : 'mac'; };
  const P = { now: [[0.4, 0.6, 1], [0.7, 0.4, 1], [0.3, 0.9, 0.9]], to: null, key: '', spread: 1 };
  P.to = P.now.map((c) => [...c]);
  const hsv = (h, s, v) => [5, 3, 1].map((n) => { const k = (n + h * 6) % 6; return v - v * s * Math.max(0, Math.min(k, 4 - k, 1)); });
  const toHSV = ([r, g, b]) => {
    const mx = Math.max(r, g, b), ch = mx - Math.min(r, g, b);
    return [ch < 0.001 ? 0 : ((mx === r ? (g - b) / ch : mx === g ? (b - r) / ch + 2 : (r - g) / ch + 4) / 6 + 1) % 1, mx ? ch / mx : 0, mx];
  };
  // One colour as three close ones: itself, a lighter neighbour, a deeper neighbour.
  function shades(hex) {
    const m = String(hex || '').trim().match(/^#(..)(..)(..)$/);
    const [h, sat, v] = toHSV(m ? m.slice(1).map((x) => parseInt(x, 16) / 255) : [0, 0.53, 1]);
    if (sat < 0.12) return [[0.95, 0.95, 1], [0.6, 0.63, 0.7], [0.8, 0.8, 0.85]];      // graphite
    return [hsv(h, sat, Math.max(0.9, v)), hsv((h + 0.045) % 1, sat * 0.72, 1), hsv((h + 0.955) % 1, Math.min(1, sat * 1.12), 0.82)];
  }
  const macTint = () => document.documentElement.style.getPropertyValue('--sys-tint').trim();
  const tint = () => shades(macTint());
  function colours(src) {
    if (!src) { P.to = tint(); return; }
    const img = new Image();
    img.onload = () => {
      if (P.key !== src) return;
      try {
        const c = document.createElement('canvas');
        c.width = c.height = 32;
        const g = c.getContext('2d', { willReadFrequently: true });
        g.drawImage(img, 0, 0, 32, 32);
        const d = g.getImageData(0, 0, 32, 32).data, bins = new Float32Array(24), sat = new Float32Array(24);
        for (let i = 0; i < d.length; i += 4) {
          const r = d[i] / 255, gr = d[i + 1] / 255, b = d[i + 2] / 255;
          const mx = Math.max(r, gr, b), ch = mx - Math.min(r, gr, b);
          if (mx < 0.12 || ch < 0.08) continue;
          const h = ((mx === r ? (gr - b) / ch : mx === gr ? (b - r) / ch + 2 : (r - gr) / ch + 4) / 6 + 1) % 1;
          const k = Math.floor(h * 24) % 24;
          bins[k] += ch * ch; sat[k] = Math.max(sat[k], ch / mx);
        }
        const pick = [...bins.keys()].filter((k) => bins[k] > 0.25).sort((x, y) => bins[y] - bins[x]);
        if (!pick.length) { P.to = [[0.95, 0.95, 1], [0.6, 0.65, 0.75], [0.8, 0.8, 0.85]]; return; }      // a grey cover
        const far = (k, l) => Math.min(Math.abs(k - l), 24 - Math.abs(k - l));
        const out = [pick[0]];
        for (const k of pick) if (out.length < 3 && out.every((l) => far(k, l) > 3)) out.push(k);
        while (out.length < 3) out.push((out[0] + (out.length === 1 ? 4 : 20)) % 24);      // one-colour cover: its neighbours
        P.to = out.map((k) => hsv((k + 0.5) / 24, Math.max(0.45, Math.min(0.9, sat[k] || sat[pick[0]])), 1));
      } catch { P.to = tint(); }
    };
    img.onerror = () => { if (P.key === src) P.to = tint(); };
    img.src = src;
  }

  // ---------------------------------------------------------------- drawing
  let gl = null, pr = {}, fb = [], size = [0, 0], big = [0, 0], flip = 0, rims = null;
  const VS = `#version 300 es
    in vec2 p; out vec2 v; void main(){ v = p*.5+.5; gl_Position = vec4(p,0.,1.); }`;
  // The glass rim. The picture is drawn OVER times larger than the window; near the window's edge
  // that margin is squeezed into view. How full the rim is, all the way around (by angle, RIM
  // points: x how full, y how fast that changes, z the light arriving), is a wave of its own (FLOW).
  const OVER = 1.16, RIM = 128;
  const GLASS = `
    uniform sampler2D rim;
    // where in the picture (0…1 is the window) is seen at v; u: 0 inside … 1 at the edge; f: the rim here
    vec2 glass(vec2 v, float asp, out float u, out vec3 f){
      float m = min(1.,asp); vec2 hf = .5*vec2(asp,1.), p = (v-.5)*vec2(asp,1.);
      vec2 g = p/hf; float at = atan(g.y,g.x+(g.x==0.?1e-5:0.))/6.2831853, st = 1./${RIM}.;
      f = texture(rim,vec2(at,.5)).xyz;
      float slope = texture(rim,vec2(at+st*2.,.5)).x - texture(rim,vec2(at-st*2.,.5)).x;
      float fill = clamp(f.x,0.,1.3), R = .16*m;
      vec2 q = abs(p)-hf+R, c = max(q,0.); float l = length(c);
      float d = R - l - min(max(q.x,q.y),0.);                    // how far from the (rounded) edge
      vec2 n = sign(p)*(l>1e-5 ? c/l : q.x>q.y ? vec2(1.,0.) : vec2(0.,1.));
      u = clamp(1.-d/(m*(.055+.075*fill)),0.,1.);
      p += m*u*u*(n*(.022+.036*fill) + vec2(-n.y,n.x)*clamp(slope*.22,-.028,.028));
      return p/vec2(asp,1.)+.5;
    }`;
  const FLOW = `#version 300 es
    precision highp float; in vec2 v; out vec4 o;
    uniform sampler2D tex, rim; uniform float dt;
    void main(){
      float st = 1./${RIM}., a = v.x*6.2831853;
      vec3 s = texture(rim,vec2(v.x,.5)).xyz;
      float l = texture(rim,vec2(v.x-st,.5)).x, r = texture(rim,vec2(v.x+st,.5)).x;
      // the light arriving at this part of the edge
      vec2 e = vec2(cos(a),sin(a)); e /= max(abs(e.x),abs(e.y));
      float L = 0.;
      for (int i=0;i<5;i++){ vec3 c = texture(tex, e*(.41+.018*float(i))+.5).rgb; L += max(max(c.r,c.g),c.b)*.2; }
      s.z += (1.-exp(-5.*L)-s.z)*(1.-exp(-dt*14.));
      // it gives way softly, and what's too much runs along to both sides
      float over = max(s.x-.55,0.);
      s.y += dt*(3600.*(l+r-2.*s.x) + 70.*(s.z-s.x) - 90.*over*over - 5.5*s.y);
      s.x = clamp(s.x+dt*s.y,-.3,1.5);
      o = vec4(s,1.);
    }`;
  const WARP = `#version 300 es
    precision highp float; in vec2 v; out vec4 o;
    uniform sampler2D tex; uniform float t, dt, asp, bass, mid, treb, beat, hue, ox, oy, zoom;
    void main(){
      vec2 p = (v-.5)*vec2(asp,1.)/zoom-vec2(ox,oy); float r = length(p)+1e-4; float k = dt*60.;
      // into the distance, turning, with ripples from the middle
      p *= 1. - k*(.006 + .022*bass + .012*beat);
      float a = k*(.0035*sin(t*.21) + .006*mid*sin(t*.13+r*3.));
      p = mat2(cos(a),-sin(a),sin(a),cos(a))*p;
      p += (p/r)*k*.0014*sin(r*26.-t*4.)*(mid+.3*beat);
      vec2 uv = (p+vec2(ox,oy))*zoom/vec2(asp,1.)+.5;
      vec2 e = step(vec2(0.),uv)*step(uv,vec2(1.));
      vec3 c = texture(tex,uv).rgb*e.x*e.y;
      // the colour turns a little as it travels
      float h = hue*k, ch = cos(h), sh = sin(h);
      c = max(c*ch + cross(vec3(.57735),c)*sh + vec3(.57735)*dot(vec3(.57735),c)*(1.-ch), 0.);
      o = vec4(max(c*pow(.955,k)-.0007*k, 0.),1.);
    }`;
  const SHOW = `#version 300 es
    precision highp float; in vec2 v; out vec4 o;
    uniform sampler2D tex; uniform float asp;
    ${GLASS}
    vec3 pic(vec2 at){ return texture(tex, clamp((at-.5)/${OVER}+.5,0.,1.)).rgb; }
    vec3 tone(vec3 c){                     // bright parts level off, keeping their colour
      float m = max(max(c.r,c.g),c.b);
      c *= (1.-exp(-2.7*m))/max(m,1e-4);
      c *= 1.-.45*dot(v-.5,v-.5)*2.;
      return pow(c,vec3(.82));
    }
    void main(){
      float u; vec3 f; vec2 s = glass(v,asp,u,f), bend = s-v;
      vec3 c = vec3(pic(v+bend*.88).r, pic(s).g, pic(v+bend*1.12).b);      // glass splits the colours a little
      // a soft glow
      vec2 px = vec2(1./asp,1.)*.006; vec3 g = vec3(0.);
      for (int i=0;i<8;i++){ float a = float(i)*.785398; g += pic(s+px*vec2(cos(a),sin(a))); }
      // the rim catches the light that's in it: along its inner side, and at the very edge
      float fill = clamp(f.x,0.,1.2), inner = smoothstep(0.,.10,u)*(1.-smoothstep(.10,.42,u));
      c += g*.125*(inner*.55 + pow(u,4.)*1.5)*(.25+fill) + vec3(.10)*pow(u,9.)*f.z*fill;
      c = tone(c+g*.045);
      o = vec4(c,1.);
    }`;
  // The icon as a body of the tunnel's own light. It's poured into the moving picture a little
  // every frame, never drawn on top, so it has no edge: it streams away as it's poured (part 0). Only
  // its eyes are cut out on the screen itself, sharp (part 1); they close as it melts.
  const ICON = `#version 300 es
    precision highp float; in vec2 v; out vec4 o;
    uniform sampler2D field; uniform float t, asp, zoom, rate, melt, size, live, beat, snare, hat; uniform float bands[64]; uniform vec3 ru, rv, rn; uniform vec2 off, gaze; uniform int part; uniform vec3 c0, c1, c2;
    ${GLASS}
    float h(vec3 p){ p = fract(p*.3183099+.1); p *= 17.; return fract(p.x*p.y*p.z*(p.x+p.y+p.z)); }
    float n(vec3 x){ vec3 i=floor(x), f=fract(x); f=f*f*(3.-2.*f);
      return mix(mix(mix(h(i),h(i+vec3(1,0,0)),f.x),mix(h(i+vec3(0,1,0)),h(i+vec3(1,1,0)),f.x),f.y),
                 mix(mix(h(i+vec3(0,0,1)),h(i+vec3(1,0,1)),f.x),mix(h(i+vec3(0,1,1)),h(i+vec3(1,1,1)),f.x),f.y),f.z); }
    vec3 col(float f){ f=fract(f)*3.; return f<1.?mix(c0,c1,f):f<2.?mix(c1,c2,f-1.):mix(c2,c0,f-2.); }
    void main(){
      vec2 v1 = v;                                             // the eyes are drawn on the screen: through the glass
      if (part==1) { float gu; vec3 gf; v1 = glass(v,asp,gu,gf); }
      // the point of the (tilted, shifted) head seen here
      vec3 cam = vec3(0.,0.,1.5), ray = vec3((v1-.5)*vec2(asp,1.)/zoom,-1.5), ctr = vec3(off,0.);
      vec3 at3 = cam + ray*(dot(ctr-cam,rn)/min(dot(ray,rn),-.05)) - ctr;
      vec2 p = vec2(dot(at3,ru),dot(at3,rv));
      float S = .50*min(1.,asp)*size, r = length(p)+1e-4;     // the icon is half of S
      // the music around its rim: bass at the bottom, up both sides to the highs on top
      float at = abs(atan(p.x,-p.y))/3.14159265*63.; int bi = int(at);
      float B = mix(bands[min(bi,63)],bands[min(bi+1,63)],fract(at))*live;
      vec2 dir = p/r;
      // threads running outward, like the tunnel's streams (plain liquid in the very middle)
      float a = n(vec3(dir*6., log(r)*1.6-t*.9)), b = n(vec3(dir*15.+3.7, log(r)*2.4-t*1.5));
      float liquid = n(vec3(p*16.,t*.7));
      float thread = mix(liquid, a*.62+b*.38, smoothstep(.05,.20,r));
      // the whole shape sways like something wet
      vec2 sway = vec2(n(vec3(p*7.,t*.5)),n(vec3(p*7.+41.,t*.45)))-.5;
      vec2 q0 = (p + sway*S*(.028*(1.-.75*live)+.20*melt))/S+.5;
      // its rim runs out along the threads (the eyes don't)
      vec2 q = q0 - dir*((.011*(1.-.5*live)+.18*melt)*smoothstep(.35,.85,thread) + .016*B*B*thread);
      vec2 in01 = step(vec2(0.),q)*step(q,vec2(1.))*step(vec2(0.),q0)*step(q0,vec2(1.));
      if (in01.x*in01.y<.5) { o = vec4(0.); return; }
      if (part==1) {
        float e = texture(field,q0-gaze*.016).g + .13*smoothstep(.08,.9,melt)*(1.-.55*live) - live*.011*beat, w = max(fwidth(e)*.75, 1e-5);
        o = vec4(0.,0.,0., 1.-smoothstep(-w,w,e));
        return;
      }
      vec2 F = texture(field,q).rg;
      float soft = .007-.0035*live+.055*melt;
      float body = 1.-smoothstep(-soft,soft,F.r);
      // the colours in folds that well up and flow outward, catching the light like oil
      vec2 fold = vec2(n(vec3(p*5.,t*.34)), n(vec3(p*5.+17.,t*.29)))-.5;
      float wave = n(vec3((p+fold*.32)*6.5, t*.42));
      float turn = wave*1.15 + fold.x*.5 - log(r+.16)*.34 - t*.13 + (thread-.5)*.30*smoothstep(.03,.18,r) + B*.22;
      vec3 c = mix(col(turn), col(turn+.33+wave*.4), smoothstep(.45,.9,thread)*.55);
      float m1 = max(max(c.r,c.g),c.b), g1 = dot(c,vec3(.3333));
      c = max(mix(vec3(g1),c,1.28),0.)*(m1/max(max(max(c.r,c.g),c.b),1e-3));      // a bit more vivid
      vec3 lit = c*(.34+.36*live+(.62-.40*live)*thread*thread+.30*exp(-abs(F.r)*46.)+.35*live*exp(-abs(F.r+.006)*150.)) + vec3(.10)*pow(thread,4.);
      lit *= 1.+live*(.40*beat+.45*B*B*exp(-abs(F.r)*22.)) + .9*dot(p/S,gaze);      // lit from where it looks
      lit += vec3(.20)*snare;                                  // a snare flashes it
      float k = body;
      // right outside, the light thins out quickly, so the shape stays readable while it streams
      float thin = (.34+.58*live)*(1.-melt)*exp(-max(F.r,0.)*(15.-3.*live))*(1.-k);
      // rays shining out of its edge: the spectrum, each as long and bright as its part of the music jumps
      vec2 bx = smoothstep(vec2(0.),vec2(.10),min(q,1.-q));
      float out1 = max(F.r,0.), ray2 = .40+.60*smoothstep(.30,.85,thread);
      float spark = pow(n(vec3(dir*34.,t*5.+log(r)*9.)),5.)*hat*5.;
      vec3 ring = c*live*(1.-k)*bx.x*bx.y*(ray2*(.02+.66*B*B+.07*beat)*exp(-out1*(26.-20.*B)) + spark*exp(-out1*34.)*.6);
      o = vec4(lit*k*rate + ring*rate, (k+thin)*rate);         // premultiplied
    }`;
  // The other looks (a click goes to the next). Each draws the whole picture from the icon's
  // distances, the same head, colours and spectrum; the last picture fades under it.
  const LOOK_OF = { alien: 'tunnel', wizard: 'arcane', hero: 'blast' };
  const LOOK_TOP = `#version 300 es
    precision highp float; in vec2 v; out vec4 o;
    uniform sampler2D field, prev; uniform float t, asp, zoom, fade, keep, melt, size, live, beat, snare, hat; uniform float bands[64]; uniform vec3 ru, rv, rn; uniform vec2 off, gaze; uniform vec3 c0, c1, c2;
    float h(vec3 p){ p = fract(p*.3183099+.1); p *= 17.; return fract(p.x*p.y*p.z*(p.x+p.y+p.z)); }
    float n(vec3 x){ vec3 i=floor(x), f=fract(x); f=f*f*(3.-2.*f);
      return mix(mix(mix(h(i),h(i+vec3(1,0,0)),f.x),mix(h(i+vec3(0,1,0)),h(i+vec3(1,1,0)),f.x),f.y),
                 mix(mix(h(i+vec3(0,0,1)),h(i+vec3(1,0,1)),f.x),mix(h(i+vec3(0,1,1)),h(i+vec3(1,1,1)),f.x),f.y),f.z); }
    vec3 col(float f){ f=fract(f)*3.; return f<1.?mix(c0,c1,f):f<2.?mix(c1,c2,f-1.):mix(c2,c0,f-2.); }
    float band(float x){ x = clamp(x,0.,1.)*62.; int i = int(x); return mix(bands[i],bands[min(i+1,63)],fract(x))*live; }
    float low(){ return band(.03); }
    // the point of the (tilted, shifted) head seen here, in icon squares (the icon fills -.25 … .25)
    float unit(){ return .50*min(1.,asp)*size; }
    vec2 headAt(vec2 v){
      vec3 cam = vec3(0.,0.,1.5), ray = vec3((v-.5)*vec2(asp,1.)/zoom,-1.5), ctr = vec3(off,0.);
      vec3 a = cam + ray*(dot(ctr-cam,rn)/min(dot(ray,rn),-.05)) - ctr;
      return vec2(dot(a,ru),dot(a,rv))/unit();
    }
    // how far from the icon's edge (x) and its holes' (y); inside: negative
    vec2 sd(vec2 p){ vec2 q = p+.5, c = clamp(q,0.,1.); float far = length(q-c); vec2 e = vec2(texture(field,c).r, texture(field,clamp(c-gaze*.016,0.,1.)).g); return e+far; }
    vec2 sway(vec2 p){ return (vec2(n(vec3(p*3.5,t*.5)),n(vec3(p*3.5+41.,t*.45)))-.5)*(.012+.16*melt); }
    void done(vec3 c){ vec3 b = texture(prev,v).rgb; o = vec4(mix(b, max(c, b*keep), fade),1.); }
  `;
  const LOOK_FS = {
    // The wizard's: circles of runes turning around him, a star drawn across the outer one,
    // sparks spiralling out; he is a body of slowly swirling light with shining eyes.
    arcane: `
    float seg(vec2 p, vec2 a, vec2 b){ vec2 pa = p-a, ba = b-a; return length(pa-ba*clamp(dot(pa,ba)/dot(ba,ba),0.,1.)); }
    void main(){
      vec2 p = headAt(v); p += sway(p);
      float r = length(p)+1e-4, a = atan(p.y,p.x), ang = abs(atan(p.x,-p.y))/3.14159265, B = band(ang);
      vec2 e = sd(p); float d = e.x - .018*B*smoothstep(-.02,.10,e.x) - .010*beat, x = max(d,0.);
      float w = fwidth(d)*.8+.0006, body = 1.-smoothstep(-w,w,d), eye = 1.-smoothstep(-w,w,max(d,e.y));
      float glow = .75+.25*sin(t*.8)*(1.-live)+.6*beat, outside = smoothstep(0.,.04,x);
      vec3 c = vec3(0.);
      // the circles: two lines with runes between them, each turning its own way, lit by its part of the music
      for (int k=0;k<4;k++){
        float fk = float(k), R = .46+.19*fk+.012*beat, L = band(.06+fk*.24);
        float dir = mod(fk,2.)*2.-1., n1 = 16.+fk*6.;
        float u = (a/6.2831853+.5)*n1 + dir*t*(.25+.08*fk)*(1.+.8*live), cell = floor(u), fr = fract(u), rh = h(vec3(cell,fk,3.));
        float lines = exp(-abs(r-R)*240.) + .8*exp(-abs(r-R-.05)*300.);
        float band1 = step(R+.009,r)*step(r,R+.041);
        float rune = band1*(step(abs(fr-.5),.045+.09*step(.55,rh)) + step(.72,rh)*step(abs(r-R-.025),.004)*step(.2,fr)*step(fr,.8));
        c += col(fk*.23+t*.03)*(lines*.9+rune*.85)*(.16+.20*(1.-live)+1.25*L+.25*beat)*outside;
      }
      // a five-pointed star across the outer circle, turning slowly
      float rot = t*.05*(1.+live), sr = 1.03, st = 1e3;
      for (int k=0;k<5;k++){
        float a0 = rot+float(k)*2.5132741+1.5707963, a1 = a0+2.5132741;
        st = min(st, seg(p, sr*vec2(cos(a0),sin(a0)), sr*vec2(cos(a1),sin(a1))));
      }
      c += col(.5+t*.02)*(exp(-st*320.)+.25*exp(-st*60.))*(.14+.18*(1.-live)+.9*band(.03)+.3*beat)*outside;
      // sparks spiralling out, catching the hi-hats
      vec2 q = vec2((a/6.2831853)*14.+log(r)*3.5-t*.35, log(r)*7.-t*1.1);
      vec2 id = floor(q), f = fract(q)-.5; float rr = h(vec3(id,1.));
      float spark = pow(max(0.,1.-length(f)*3.2),4.)*step(.86,rr)*(.25+1.6*hat+.7*B);
      c += mix(col(rr*3.),vec3(1.),.4)*spark*outside*smoothstep(.0,.15,x);
      // him: slowly swirling light, a bright rim, shining eyes
      float neb = n(vec3(p*5.+vec2(n(vec3(p*2.5,t*.2)),n(vec3(p*2.5+9.,t*.2)))*1.4, t*.3));
      c = mix(c, col(neb*1.2+t*.05)*(.28+.62*neb+.35*beat+.25*low()), body);
      c += mix(col(.1+t*.05),vec3(1.),.45)*(exp(-abs(d)*220.)+.3*exp(-abs(d)*40.))*glow;
      c = mix(c, mix(vec3(1.),col(.6+t*.05),.35)*(.85+1.6*snare+.5*beat), eye);
      done(c);
    }`,
    // The hero's: a comic book. A burst of rays behind him, as long as their part of the music,
    // printed in halftone dots; a shockwave on each beat, a blast on the snare. He is flat colour,
    // inked, his shades glossy with a glint sliding over them.
    blast: `void main(){
      vec2 p = headAt(v); p += sway(p)*.5;
      float r = length(p)+1e-4, a = atan(p.y,p.x);
      vec2 e = sd(p); float d = e.x - .010*beat, x = max(d,0.);
      float w = fwidth(d)*.8+.0006, body = 1.-smoothstep(-w,w,d), eye = 1.-smoothstep(-w,w,max(d,e.y));
      // the rays: two colours in turn, slowly turning
      float N = 22., sa = (a/6.2831853+.5)*N + t*.12*(1.+live), id = floor(sa), on = mod(id,2.);
      float L = band(fract(id*.6180339)*.9+.05);
      vec3 bg = mix(col(t*.02), col(.38+t*.02), on)*(.20+.10*(1.-live)+.70*L+.25*beat);
      bg *= exp(-max(r-.55,0.)*(1.5-1.1*L));
      // a jagged blast on the snare
      float spikes = .5+.14*n(vec3(a*3.,t*2.,0.))+.28*pow(abs(sin(a*6.+t*.7)),3.);
      float blast = (1.-smoothstep(-.02,.02,r-spikes*(.55+.9*snare)))*snare;
      bg = mix(bg, mix(vec3(1.,.95,.7), col(.15), .35), clamp(blast*1.2,0.,1.));
      // halftone: dots bigger where it's brighter
      float lum = dot(bg,vec3(.3,.5,.2));
      vec2 g = mat2(.7071,-.7071,.7071,.7071)*((v-.5)*vec2(asp,1.)*${85 * OVER}), gc = fract(g)-.5;
      float R = sqrt(clamp(lum*1.5,0.,1.))*.62, aa = fwidth(g.x)*.7+.02;
      float dots = 1.-smoothstep(R-aa,R+aa,length(gc));
      vec3 c = bg*(.30+.95*dots);
      // a shockwave on each beat
      c += mix(col(.6),vec3(1.),.4)*exp(-abs(r-(.55+(1.-beat)*1.3))*35.)*beat*.9*step(0.,x);
      // him: flat colour lit from above, a thick ink line, glossy shades
      float lit = smoothstep(-.35,.3,p.y-.25*p.x);
      vec3 skin = col(.08+t*.01)*(.45+.55*lit) + vec3(.10)*beat + vec3(.25)*snare*.5;
      c = mix(c, skin, body);
      float ink = 1.-smoothstep(.010,.016,min(abs(d),abs(e.y)+step(0.,d)));
      c = mix(c, vec3(.01), ink);
      float glint = exp(-pow(p.x-p.y*.6-(fract(t*.13)*1.6-.8),2.)*500.);
      c = mix(c, vec3(.03)+mix(col(.5),vec3(1.),.5)*(.12+glint*(.8+snare)), eye*(1.-ink));
      done(c);
    }`,
  };
  function program(vs, fs) {
    const p = gl.createProgram();
    for (const [type, src] of [[gl.VERTEX_SHADER, vs], [gl.FRAGMENT_SHADER, fs]]) {
      const s = gl.createShader(type);
      gl.shaderSource(s, src); gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
      gl.attachShader(p, s);
    }
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
    const u = {};
    for (let i = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS) - 1; i >= 0; i--) { const n = gl.getActiveUniform(p, i).name; u[n] = gl.getUniformLocation(p, n); }
    return { p, u, a: { p: gl.getAttribLocation(p, 'p'), c: gl.getAttribLocation(p, 'c') } };
  }
  function setup() {
    gl = canvas.getContext('webgl2', { alpha: false, antialias: false, powerPreference: 'high-performance' });
    if (!gl) throw new Error('no WebGL');
    const half = gl.getExtension('EXT_color_buffer_float') || gl.getExtension('EXT_color_buffer_half_float');
    pr = { looks: {}, warp: program(VS, WARP), show: program(VS, SHOW), flow: program(VS, FLOW), icon: program(VS, ICON), half: !!half };
    const quad = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, quad);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    pr.quad = quad;
    size = [0, 0]; fb = []; rims = null; I.texF = null;
  }
  canvas.addEventListener('webglcontextlost', (e) => { e.preventDefault(); gl = null; });
  function fit() {
    const dpr = Math.min(devicePixelRatio || 1, 2);
    const w = Math.max(2, Math.round(root.clientWidth * dpr)), h = Math.max(2, Math.round(root.clientHeight * dpr));
    if (w === size[0] && h === size[1]) return;
    size = [w, h];
    // (a very large window: no more points than the window has, to keep 60 frames a second)
    big = size.map((x) => Math.round(x * (w * h > 3e6 ? 1 : OVER)));
    canvas.width = w; canvas.height = h;
    for (const f of fb) { gl.deleteTexture(f.tex); gl.deleteFramebuffer(f.f); }
    fb = [0, 1].map(() => target(...big));
    rims ||= [0, 1].map(() => target(RIM, 1, gl.REPEAT));
  }
  // A picture to draw into, black.
  function target(w, h, wrap = gl.CLAMP_TO_EDGE) {
    const tex = gl.createTexture(), f = gl.createFramebuffer();
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texImage2D(gl.TEXTURE_2D, 0, pr.half ? gl.RGBA16F : gl.RGBA8, w, h, 0, gl.RGBA, pr.half ? gl.HALF_FLOAT : gl.UNSIGNED_BYTE, null);
    for (const k of [gl.TEXTURE_MIN_FILTER, gl.TEXTURE_MAG_FILTER]) gl.texParameteri(gl.TEXTURE_2D, k, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, wrap);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.bindFramebuffer(gl.FRAMEBUFFER, f);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
    gl.clearColor(0, 0, 0, 1); gl.clear(gl.COLOR_BUFFER_BIT);
    return { tex, f };
  }
  // The rim's wave, moved on by dt (in small steps, or it would blow up); left on texture unit 2.
  function flow(pic, dt) {
    const steps = pr.half ? Math.ceil(dt * 120) : 0;      // (without half floats the rim just stays still)
    gl.viewport(0, 0, RIM, 1);
    for (let i = 0; i < steps; i++) {
      bindRim();
      gl.bindFramebuffer(gl.FRAMEBUFFER, rims[1].f);
      full(pr.flow, pic, { tex: 0, rim: 2, dt: dt / steps });
      rims.reverse();
    }
    bindRim();
  }
  function bindRim() { gl.activeTexture(gl.TEXTURE2); gl.bindTexture(gl.TEXTURE_2D, rims[0].tex); gl.activeTexture(gl.TEXTURE0); }
  function clear() { if (gl) for (const f of [...fb, ...(rims || [])]) { gl.bindFramebuffer(gl.FRAMEBUFFER, f.f); gl.clear(gl.COLOR_BUFFER_BIT); } }
  function full(q, tex, set) {
    gl.useProgram(q.p);
    gl.disable(gl.BLEND);
    gl.bindBuffer(gl.ARRAY_BUFFER, pr.quad);
    gl.enableVertexAttribArray(q.a.p);
    gl.vertexAttribPointer(q.a.p, 2, gl.FLOAT, false, 0, 0);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, tex);
    for (const [k, v] of Object.entries(set)) if (q.u[k] !== undefined) (k === 'tex' || k === 'rim' ? gl.uniform1i(q.u[k], v) : gl.uniform1f(q.u[k], v));
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  // Right-click picks the icon (one colour on a see-through background): the app's, everywhere.
  const ICONS = LOOK_ICONS;
  const I = { field: null, texF: null, live: 0, melt: 0 };
  const iconName = lookIcon;
  function loadIcon() {
    const n = iconName(), a = new Image();
    changed = performance.now();
    a.onload = () => putIcon(a);
    a.src = ICONS.find(([k]) => k === n)[2];
  }
  // The icon's visible part, centred, filling the middle half of a square; and how far every
  // point of that square is from its edge with the holes filled, and from its holes' (eyes)
  // edges (inside: negative), in squares.
  const G = 512;
  function putIcon(img) {
    const N = 512, k = N / Math.max(img.naturalWidth || N, img.naturalHeight || N);
    const w = Math.max(1, Math.round((img.naturalWidth || N) * k)), h = Math.max(1, Math.round((img.naturalHeight || N) * k));
    const canv = (a, b) => { const c = document.createElement('canvas'); c.width = a; c.height = b; return c; };
    const c = canv(w, h), g = c.getContext('2d', { willReadFrequently: true });
    g.drawImage(img, 0, 0, w, h);
    const d = g.getImageData(0, 0, w, h).data;
    let x0 = w, y0 = h, x1 = -1, y1 = -1;
    for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
      const i = (y * w + x) * 4;
      if (d[i + 3] < 24) continue;
      x0 = Math.min(x0, x); x1 = Math.max(x1, x); y0 = Math.min(y0, y); y1 = Math.max(y1, y);
    }
    if (x1 < 0) return;
    const bw = x1 - x0 + 1, bh = y1 - y0 + 1;
    const place = (c2, size) => {                  // the visible part in the middle half
      const m = size / 2 / Math.max(bw, bh), q = c2.getContext('2d', { willReadFrequently: true });
      q.imageSmoothingQuality = 'high';
      q.drawImage(c, x0, y0, bw, bh, (size - bw * m) / 2, (size - bh * m) / 2, bw * m, bh * m);
      return q;
    };
    const a = place(canv(G, G), G).getImageData(0, 0, G, G).data;
    // holes: see-through points that can't be reached from the square's border
    const open = new Uint8Array(G * G), todo = [0];
    open[0] = 1;
    while (todo.length) {
      const i = todo.pop(), x = i % G;
      for (const n of [x > 0 ? i - 1 : -1, x < G - 1 ? i + 1 : -1, i - G, i + G]) {
        if (n >= 0 && n < G * G && !open[n] && a[n * 4 + 3] < 128) { open[n] = 1; todo.push(n); }
      }
    }
    for (let k = 0; k < 3; k++) {                    // with its half-see-through rim
      const was = open.slice();
      for (let i = G; i < G * (G - 1); i++) if (!was[i] && (was[i - 1] || was[i + 1] || was[i - G] || was[i + G])) open[i] = 1;
    }
    const body = edge((i) => (open[i] ? a[i * 4 + 3] / 255 : 1)), hole = edge((i) => (open[i] ? 0 : 1 - a[i * 4 + 3] / 255));
    I.field = new Float32Array(G * G * 2);
    for (let y = 0; y < G; y++) for (let x = 0; x < G; x++) {
      const i = y * G + x, o = ((G - 1 - y) * G + x) * 2;
      I.field[o] = body[i];
      I.field[o + 1] = hole[i];
    }
    if (gl && I.texF) gl.deleteTexture(I.texF);
    I.texF = null;                                 // to the graphics card at the next frame
  }
  // Distance to a shape's edge, exact to a part of a point (its soft rim tells where the edge runs).
  function edge(cover) {
    const o = new Float64Array(G * G), n = new Float64Array(G * G), d = new Float32Array(G * G);
    for (let i = 0; i < G * G; i++) {
      const c = cover(i);
      o[i] = c > 0.99 ? 0 : c < 0.01 ? 1e9 : Math.max(0, 0.5 - c) ** 2;
      n[i] = c > 0.99 ? 1e9 : c < 0.01 ? 0 : Math.max(0, c - 0.5) ** 2;
    }
    distances(o); distances(n);
    for (let i = 0; i < G * G; i++) d[i] = Math.max(-1, Math.min(1, (Math.sqrt(o[i]) - Math.sqrt(n[i])) / G));
    return d;
  }
  // Squared distances, in place (Felzenszwalb & Huttenlocher).
  function distances(f) {
    const line = new Float64Array(G), v = new Int32Array(G), z = new Float64Array(G + 1);
    const pass = (at, step) => {
      for (let q = 0; q < G; q++) line[q] = f[at + q * step];
      let k = 0;
      v[0] = 0; z[0] = -1e20; z[1] = 1e20;
      for (let q = 1; q < G; q++) {
        let x;
        do { const r = v[k]; x = (line[q] + q * q - line[r] - r * r) / (2 * q - 2 * r); } while (x <= z[k] && --k > -1);
        k++;
        v[k] = q; z[k] = x; z[k + 1] = 1e20;
      }
      k = 0;
      for (let q = 0; q < G; q++) { while (z[k + 1] < q) k++; f[at + q * step] = (q - v[k]) * (q - v[k]) + line[v[k]]; }
    };
    for (let x = 0; x < G; x++) pass(x, G);
    for (let y = 0; y < G; y++) pass(y * G, 1);
  }
  function iconTexture() {
    I.texF = gl.createTexture();
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, I.texF);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RG16F, G, G, 0, gl.RG, gl.FLOAT, I.field);
    for (const x of [gl.TEXTURE_MIN_FILTER, gl.TEXTURE_MAG_FILTER]) gl.texParameteri(gl.TEXTURE_2D, x, gl.LINEAR);
    for (const x of [gl.TEXTURE_WRAP_S, gl.TEXTURE_WRAP_T]) gl.texParameteri(gl.TEXTURE_2D, x, gl.CLAMP_TO_EDGE);
    gl.activeTexture(gl.TEXTURE0);
  }
  // The three colours, each wandering around its own hue at its own pace (a chosen colour: only a little).
  function drift(t) {
    return P.now.map(([r, g, b], i) => {
      const [h, sat, mx] = toHSV([r, g, b]);
      if (sat < 0.04) return [r, g, b];
      const w = 0.085 * Math.sin(t * [0.31, 0.23, 0.39][i] + i * 2.1) + 0.04 * Math.sin(t * [0.83, 0.71, 0.97][i] + i);
      return hsv((h + w * P.spread + 1) % 1, Math.min(1, sat * 1.1), mx);
    });
  }
  // The head: it turns toward the cursor (and back to the middle when the mouse rests), and
  // bangs to the song's tempo, toward wherever it's looking.
  const H = { tx: 0, ty: 0, moved: -1e9, gx: 0, gy: 0, b: 0, v: 0, bx: 0, by: -1, r: 0, amp: 0, id: null, beats: null, sw: 0, ph: 0, ey: 0, ep: 0, dx: 0, dy: 0 };
  // The song's beats, from its file (Beats.swift): the head keeps the tempo, whatever the fills do.
  function beatsFor(id) {
    if (H.id === id) return;
    H.id = id; H.beats = null;
    if (!id) return;
    Promise.resolve(post('beats', { id })).then((r) => {
      if (H.id === id && r && r.times && r.times.length > 8) H.beats = { t: r.times, s: r.strength, bpm: r.bpm, i: 0 };
    }).catch(() => {});
  }
  // Where in the nod it is now: 1 down (exactly on the beat), -0.2 up between two; and which beat's next.
  function nod(pos) {
    const B = H.beats;
    if (!B || pos < 0) return null;
    let i = B.i;
    if (pos < B.t[i] || i + 1 >= B.t.length) i = 0;
    while (i + 1 < B.t.length && B.t[i + 1] <= pos) i++;
    B.i = i;
    let a = B.t[i], b = B.t[i + 1];
    if (pos < a) { b = a; a = b - 60 / B.bpm; i--; }           // before the first
    else if (b === undefined || b - a > 2.6 * 60 / B.bpm) { if (pos - a > 60 / B.bpm) return null; b = a + 60 / B.bpm; }      // a break, the end
    const f = Math.max(0, Math.min(1, (pos - a) / (b - a))), ease = (x) => x * x * (3 - 2 * x);
    const y = f < 0.58 ? 1 - 1.2 * ease(f / 0.58) : -0.2 + 1.2 * Math.pow((f - 0.58) / 0.42, 1.8);      // back up slowly, down fast
    const s0 = B.s[Math.max(0, i)] ?? 0.5, s1 = B.s[Math.min(B.s.length - 1, i + 1)] ?? 0.5;
    const odd = ((i % 2) + 2) % 2 ? -1 : 1;
    return { y, s: f < 0.58 ? s0 : s1, tilt: odd * (f < 0.5 ? 1 : 0) + -odd * (f >= 0.5 ? 1 : 0), i, f };
  }
  function head(dt, now, hit, live, calm) {
    const there = now - H.moved < 6000 ? 1 : 0, f = 1 - Math.exp(-dt * 7);
    H.gx += (H.tx * there - H.gx) * f;
    H.gy += (H.ty * there - H.gy) * f;
    beatsFor(S.src === 'local' ? S.state.id : null);
    const x = H.gx * 0.8, y = -1 + 0.5 * H.gy, l = Math.hypot(x, y);
    H.bx = x / l; H.by = y / l;                                // toward wherever it's looking
    const since = now - A.fine > 300 ? Math.min(0.3, (now - A.at) / 1000) : 0;      // (the backup comes only 10 times a second)
    const n = nod(A.pos < 0 ? -1 : A.pos + since + 0.045);              // early by what the smoothing and the screen take
    const mo = motion(), k = (r) => 1 - Math.exp(-dt * r);
    const loud = Math.max(0, Math.min(1.15, (A.energy - 0.08) / 0.38));
    let ey = 0, ep = 0, dx = 0, dy = 0;                         // what the motion adds: turn, nod, drift
    if (mo === 'bang') {
      if (n && calm === 1) {
        // as deep as the part of the song is loud, deeper on the stronger beats
        const loud = Math.max(0, Math.min(1.15, (A.energy - 0.08) / 0.38));
        H.amp += ((0.10 + 0.17 * loud * (0.7 + 0.5 * n.s)) * live - H.amp) * (1 - Math.exp(-dt * 4));
        H.b += (H.amp * n.y - H.b) * (1 - Math.exp(-dt * 42));
        H.r += (0.055 * n.tilt * H.amp / 0.27 - H.r) * (1 - Math.exp(-dt * 5));
        H.v = 0;
      } else {                                                   // no beat known: the bass leans on it
        H.amp *= Math.exp(-dt * 4); H.r *= Math.exp(-dt * 4);
        for (let k = 0; k < 2; k++) { H.v += (-120 * (H.b - 0.12 * A.low * live * calm) - 16 * H.v) * dt / 2; H.b += H.v * dt / 2; }
      }
    } else if (mo === 'groove') {
      // Groove: over to one side on a beat, the other on the next, dipping a little on each
      if (n && calm === 1) {
        H.amp += ((0.10 + 0.15 * loud * (0.7 + 0.5 * n.s)) * live - H.amp) * k(4);
        const side = Math.cos(Math.PI * (n.i + n.f));
        H.sw += (side - H.sw) * k(9);
        H.b += (H.amp * 0.35 * Math.max(0, n.y) - H.b) * k(18);
      } else {                                                 // no beat known: a slow sway with the bass
        H.ph += dt * (1.4 + 1.2 * A.low * live) * calm;
        H.amp += ((0.07 + 0.08 * loud) * (0.5 + 0.5 * live) - H.amp) * k(2);
        H.sw += (Math.sin(H.ph) - H.sw) * k(6);
        H.b += (0.04 * A.low * live - H.b) * k(6);
      }
      H.v = 0;
      H.r += (0.24 * H.sw * H.amp / 0.27 - H.r) * k(8);
      ey = 0.32 * H.sw * H.amp / 0.27; dx = 0.05 * H.sw * H.amp / 0.27;
    } else {
      // Float: a slow figure of eight, wider and quicker as the song gets louder; no beat needed
      const big = 0.55 + 0.55 * Math.min(1, loud) * live + 0.25 * (1 - live);
      H.ph += dt * (0.32 + 0.45 * A.energy * live) * calm;
      H.amp *= Math.exp(-dt * 3); H.b *= Math.exp(-dt * 3); H.v = 0;
      H.r += (0.09 * big * Math.sin(H.ph * 0.7) - H.r) * k(3);
      ey = 0.24 * big * Math.sin(H.ph); ep = 0.13 * big * Math.sin(H.ph * 2 + 0.6);
      dx = 0.035 * big * Math.sin(H.ph * 0.9 + 1); dy = 0.025 * big * Math.sin(H.ph * 1.8);
    }
    // the motions run into each other when changed
    H.ey += (ey - H.ey) * k(5); H.ep += (ep - H.ep) * k(5); H.dx += (dx - H.dx) * k(5); H.dy += (dy - H.dy) * k(5);
    const yaw = H.gx * 0.62 + H.bx * H.b * 1.0 + H.ey, pitch = H.gy * 0.50 + H.by * H.b * 1.7 + H.ep;
    const cy = Math.cos(yaw), sy = Math.sin(yaw), cp = Math.cos(pitch), sp = Math.sin(pitch);
    const ru = [cy, 0, -sy], rn = [sy * cp, sp, cy * cp];
    const rv = [rn[1] * ru[2] - rn[2] * ru[1], rn[2] * ru[0] - rn[0] * ru[2], rn[0] * ru[1] - rn[1] * ru[0]];
    const cr = Math.cos(H.r), sr = Math.sin(H.r);
    const tu = ru.map((x, i) => x * cr + rv[i] * sr), tv = rv.map((x, i) => x * cr - ru[i] * sr);
    return { ru: tu, rv: tv, rn, off: [H.gx * 0.030 + H.bx * H.b * 0.06 + H.dx, H.gy * 0.026 + H.by * H.b * 0.17 + H.dy],
      gaze: [H.gx + H.bx * H.b * 0.6, H.gy + H.by * H.b * 0.6] };
  }
  function iconPass(part, t, asp, rate, melt, m) {
    const q = pr.icon;
    gl.useProgram(q.p);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.bindBuffer(gl.ARRAY_BUFFER, pr.quad);
    gl.enableVertexAttribArray(q.a.p);
    gl.vertexAttribPointer(q.a.p, 2, gl.FLOAT, false, 0, 0);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, I.texF);
    gl.activeTexture(gl.TEXTURE0);
    gl.uniform1i(q.u.field, 1); gl.uniform1i(q.u.rim, 2); gl.uniform1i(q.u.part, part);
    for (const [k, x] of Object.entries({ t, asp, zoom: part ? m.zoom : m.zoom / OVER, rate, melt, size: m.size, live: m.live, beat: m.beat, snare: A.snare * m.live, hat: A.hat * m.live })) gl.uniform1f(q.u[k], x);
    gl.uniform1fv(q.u['bands[0]'], A.ray);
    for (const k of ['ru', 'rv', 'rn']) gl.uniform3fv(q.u[k], m[k]);
    gl.uniform2fv(q.u.off, m.off); gl.uniform2fv(q.u.gaze, m.gaze);
    const pal = drift(t);
    gl.uniform3fv(q.u.c0, pal[0]); gl.uniform3fv(q.u.c1, pal[1]); gl.uniform3fv(q.u.c2, pal[2]);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  const lookName = () => LOOK_OF[iconName()] || 'tunnel';
  function lookPass(name, prev, fade, t, asp, melt, m) {
    const q = pr.looks[name] ||= program(VS, LOOK_TOP + LOOK_FS[name]);
    gl.useProgram(q.p);
    gl.disable(gl.BLEND);
    gl.bindBuffer(gl.ARRAY_BUFFER, pr.quad);
    gl.enableVertexAttribArray(q.a.p);
    gl.vertexAttribPointer(q.a.p, 2, gl.FLOAT, false, 0, 0);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, I.texF);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, prev);
    gl.uniform1i(q.u.field, 1); gl.uniform1i(q.u.prev, 0);
    const keep = Math.pow({ arcane: 0.62, blast: 0.20 }[name], m.dt * 60);
    for (const [k, x] of Object.entries({ t, asp, zoom: m.zoom / OVER, fade, keep, melt, size: m.size, live: m.live, beat: m.beat, snare: A.snare * m.live, hat: A.hat * m.live })) gl.uniform1f(q.u[k], x);
    gl.uniform1fv(q.u['bands[0]'], A.ray);
    for (const k of ['ru', 'rv', 'rn']) gl.uniform3fv(q.u[k], m[k]);
    gl.uniform2fv(q.u.off, m.off); gl.uniform2fv(q.u.gaze, m.gaze);
    const pal = drift(t);
    gl.uniform3fv(q.u.c0, pal[0]); gl.uniform3fv(q.u.c1, pal[1]); gl.uniform3fv(q.u.c2, pal[2]);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  // Another icon: its look fades in over the last picture (in the Tunnel that streams away).
  let changed = -1e9;
  // How the head moves; a click goes to the next (Shift: the one before). Each suits other music.
  const MOTIONS = [['bang', 'Headbang'], ['groove', 'Groove'], ['float', 'Float']];
  const motion = () => { const k = pref('visMotion', 'bang'); return MOTIONS.some((x) => x[0] === k) ? k : 'bang'; };
  function setMotion(k) {
    if (k === motion()) return;
    setPref('visMotion', k);
    tell(MOTIONS.find((x) => x[0] === k)[1]);
  }
  const nextMotion = (d = 1) => setMotion(MOTIONS[(MOTIONS.findIndex((x) => x[0] === motion()) + d + MOTIONS.length) % MOTIONS.length][0]);
  let telling = 0;
  function tell(text) {
    name.textContent = text;
    name.classList.add('on');
    clearTimeout(telling);
    telling = setTimeout(() => name.classList.remove('on'), 1300);
  }
  function iconMenu(x, y) {
    const is = iconName(), set = (n) => setLook({ icon: n });
    const row = ([n, label]) => ({ label: (n === is ? '✓ ' : '') + label, act: () => set(n) });
    const col = colourName();
    showMenu(x, y, [
      { label: 'Motion', sub: MOTIONS.map(([k, label]) => ({ label: (k === motion() ? '✓ ' : '') + label, act: () => setMotion(k) })) },
      { label: 'Colours', sub: COLOURS.map((o) => (o === '-' ? '-' : { label: (o[0] === col ? '✓ ' : '') + o[1], act: () => setPref('visColour', o[0]) })) },
      { label: 'Icon', sub: ICONS.map(row) },
    ]);
  }
  let idle = 0, on = false, raf = 0, prev = 0, clock = 0, idleAt = 0;
  function draw(now) {
    raf = 0;
    if (!on) return;
    const de = document.documentElement;
    if (de.hasAttribute('data-mini') || de.hasAttribute('data-strip')) { close(); return; }
    raf = requestAnimationFrame(draw);
    A.draws++;
    const dt = Math.min(0.05, Math.max(0.001, (now - prev) / 1000 || 0.016));
    prev = now;
    const calm = still.matches ? 0.35 : 1;         // Reduce Motion: slower, no beats
    clock += dt * calm * (0.6 + A.energy);
    song();
    try {
      if (!gl) setup();
      fit();
    } catch (err) { note.textContent = 'This Mac can’t draw the visualizer (' + err.message + ').'; return; }
    const flat = root.classList.contains('flat');
    if (!I.field) return;
    const hit = listen(now, dt);
    for (let i = 0; i < 3; i++) for (let j = 0; j < 3; j++) P.now[i][j] += (P.to[i][j] - P.now[i][j]) * Math.min(1, dt * 1.5);
    if (calm < 1) A.beat = 0;

    const [w, h] = size, asp = w / h, src = fb[flip], dst = fb[1 - flip];
    flip = 1 - flip;
    bindRim();
    gl.viewport(0, 0, ...big);
    gl.bindFramebuffer(gl.FRAMEBUFFER, dst.f);
    if (!I.texF) iconTexture();
    const ease = (x) => x * x * (3 - 2 * x), lim = (x, a, b) => Math.max(a, Math.min(b, x));
    I.live += ((flat ? 0 : 1) - I.live) * (1 - Math.exp(-dt * 2.5));      // sound and silence run into each other
    const live = I.live, beat = A.beat * live * (calm < 1 ? 0 : 1);
    // without sound: every nine seconds or so it melts away into the tunnel, and gathers again
    const c = (idle / 9) % 1, up = lim((c - 0.45) / 0.33, 0, 1), down = lim((c - 0.80) / 0.20, 0, 1);
    // with sound: it keeps its shape (only a breath of looseness in a louder part)
    const want = lim((A.energy / (A.slow + 0.04) - 1.1) * 0.25, 0, 0.07);
    I.melt += (want - I.melt) * (1 - Math.exp(-dt * (want > I.melt ? 15 : 3)));
    const melt = ease(up) * (1 - ease(down)) * (1 - live) + I.melt * live;
    idle += dt * calm * (1 + live * (0.2 + 1.2 * A.low + 1.6 * beat));
    // in a small window it's seen from closer: the head fills it
    const side = Math.min(root.clientWidth, root.clientHeight), zoom = 1 + 1.45 * ease(lim((640 - side) / 430, 0, 1));
    const m = { live, beat, zoom, dt, size: 1 + live * 0.03 * A.low + 0.045 * beat,
      ...head(dt, now, hit, live, calm) };
    const look = lookName();
    if (look !== 'tunnel') lookPass(look, src.tex, Math.min(1, (now - changed) / 500), idle, asp, melt, m);
    else {
    full(pr.warp, src.tex, { tex: 0, t: idle * 1.2, dt: dt * calm, asp, zoom: zoom / OVER, beat: beat * 0.4,
      bass: (0.34 + 0.46 * melt) * (1 - live) + (0.16 + 0.55 * A.low + 0.45 * beat) * live, ox: m.off[0], oy: m.off[1],
      mid: (0.35 + 0.35 * melt) * (1 - live) + (0.15 + 0.9 * A.mid) * live, treb: A.treb,
      hue: (0.010 + 0.012 * melt + 0.016 * A.treb * live) * P.spread });
    iconPass(0, idle, asp, 1 - Math.exp(-dt * calm * (20 + 16 * live - 16.5 * melt)), melt, m);
    }
    gl.disable(gl.BLEND);
    flow(dst.tex, dt * calm);
    gl.viewport(0, 0, w, h);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    full(pr.show, dst.tex, { tex: 0, rim: 2, asp });
    if (look === 'tunnel') iconPass(1, idle, asp, 1, melt, m);
    if (now > idleAt) root.classList.add('quiet');
  }

  // ---------------------------------------------------------------- the song, opening and closing
  function song() {
    const t = S.src === 'local' ? S.tracks.get(S.state.id) : null;
    const key = t ? 'art/' + t.aid : '-';
    const c = colourName(), want = c === 'cover' ? key : c === 'mac' ? 'mac' + macTint() : c;
    if (c === 'rainbow') P.to = [0, 1, 2].map((i) => hsv((clock * 0.03 + idle * 0.03 + i / 3) % 1, 0.75, 1));
    if (P.key !== want) {
      P.key = want;
      P.spread = c === 'cover' || c === 'rainbow' ? 1 : 0.3;      // a chosen colour stays that colour
      if (c === 'cover') colours(t ? key : '');
      else if (c !== 'rainbow') P.to = c === 'mac' ? tint() : shades(c);
    }
    // no sound arriving (nothing playing, paused, Spotify, not there yet): the icon alone. The
    // picture isn't wiped in between: one melts into the other.
    const none = S.src !== 'local' || performance.now() - A.at > 700;
    root.classList.toggle('flat', none);
    // a song plays and nothing comes, or only the backup: say so once (the app writes it down)
    if (!S.state.playing || S.src !== 'local') A.quiet = performance.now();
    else if (!A.told && performance.now() - A.quiet > 5000 && performance.now() - A.fine > 4000) {
      A.told = true;
      post('visReport', { page: { got: A.got, rough: A.rough, err: A.err, src: S.src, playing: S.state.playing, pos: A.pos, cur: curPos(), visible: document.visibilityState,
        reduceMotion: still.matches, beats: !!H.beats, fps: Math.round(A.draws / Math.max(1, (performance.now() - A.opened) / 1000)), agent: navigator.userAgent } });
    }
  }
  function show(ms = 3500) { root.classList.remove('quiet'); idleAt = performance.now() + ms; }
  function open() {
    const de = document.documentElement;
    if (on || de.hasAttribute('data-mini') || de.hasAttribute('data-strip')) return;
    on = true;
    closeMenu();
    root.hidden = false;
    document.activeElement?.blur?.();
    show();
    A.at = -1e9;                                   // the icon until sound arrives
    A.quiet = A.opened = performance.now(); A.told = false; A.draws = 0;
    root.classList.add('flat');
    clear();
    prev = performance.now();
    post('visualizer', { on: true });
    if (!raf) raf = requestAnimationFrame(draw);
  }
  function close() {
    on = false;
    if (raf) { cancelAnimationFrame(raf); raf = 0; }
    root.hidden = true;
    post('visualizer', { on: false });
  }
  const toggle = () => (on ? close() : open());

  // Keys first here while it's open: the list behind must not get them (Delete removes songs!).
  document.addEventListener('keydown', (e) => {
    if (!$('#modal').hidden || e.metaKey || e.ctrlKey || e.altKey) { if (on && e.metaKey && e.key === 'a') { e.preventDefault(); e.stopImmediatePropagation(); } return; }
    if (!on) {
      if ((e.key === 'v' || e.key === 'V') && !e.target.matches?.('input, textarea, select')) { e.preventDefault(); e.stopImmediatePropagation(); open(); }
      return;
    }
    if (e.key === ' ' || e.key === 'ArrowLeft' || e.key === 'ArrowRight') return;      // play / pause, back / forward 10 s as always
    if (e.key === 'Escape' && $('#menus').children.length) { e.stopImmediatePropagation(); closeMenu(); return; }
    e.preventDefault();
    e.stopImmediatePropagation();
    if (e.key === 'Escape' || e.key === 'v' || e.key === 'V') close();
    else if ((e.key === 'f' || e.key === 'F') && !e.repeat) post('visOnTop');      // on top of other windows, or not
  }, true);
  root.addEventListener('mousemove', (e) => {
    show();
    H.tx = Math.max(-1, Math.min(1, e.clientX / root.clientWidth * 2 - 1));
    H.ty = Math.max(-1, Math.min(1, 1 - e.clientY / root.clientHeight * 2));
    H.moved = performance.now();
  });
  // A click (not the one that closes a menu, not a drag): the next motion; with Shift the one before.
  let down = null;
  addEventListener('mousedown', (e) => { down = on && e.button === 0 && !e.ctrlKey && root.contains(e.target) && !$('#menus').children.length ? [e.clientX, e.clientY] : null; }, true);
  root.addEventListener('click', (e) => {
    if (!down || e.ctrlKey || Math.hypot(e.clientX - down[0], e.clientY - down[1]) > 4) return;
    down = null;
    nextMotion(e.shiftKey ? -1 : 1);
  });
  root.addEventListener('contextmenu', (e) => { e.preventDefault(); e.stopPropagation(); iconMenu(e.clientX, e.clientY); });

  window.UTS.visualizer = toggle;
  window.UTS.closeVisualizer = () => { if (on) close(); };
  window.UTS.visIcon = loadIcon;
  window.UTS.vizFrame = frame;
  const viz0 = window.UTS.viz;
  window.UTS.viz = (b) => { viz0(b); if (on && S.src === 'local') coarse(b); };
  loadIcon();
  post('visualizer', { on: false });             // the page was reloaded while it was open
})();
