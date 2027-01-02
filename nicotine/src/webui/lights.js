/* ---------- the light on top: sketches of Nicotine's own animations and effects ---------- */
const MODES = { blobs: 'Blobs', pulse: 'Pulse', meter: 'Level ring', bands: 'Bass, mid, treble', sparkle: 'Sparkle', spin: 'Spin', ripple: 'Beat ripples', spectrum: 'Spectrum arcs', flash: 'Beat flash' };
const EFFECTS = { solid: 'Solid', breathe: 'Breathing', rainbow: 'Rainbow', comet: 'Comet', fire: 'Fire', twinkle: 'Twinkle', wave: 'Aurora wave', heartbeat: 'Heartbeat', chase: 'Chase', ripples: 'Ripples', candle: 'Candle', scanner: 'Scanner', gradient: 'Color sweep', lava: 'Lava lamp' };
const PALS = { auto: 'From the cover', nicotine: 'Nicotine', aurora: 'Aurora', sunset: 'Sunset', ocean: 'Ocean', ember: 'Ember', white: 'Warm white', custom: 'Your colors' };
function rrect(g, x, y, w, h, r) { r = Math.min(r, w / 2, h / 2); g.beginPath(); g.moveTo(x + r, y); g.arcTo(x + w, y, x + w, y + h, r); g.arcTo(x + w, y + h, x, y + h, r); g.arcTo(x, y + h, x, y, r); g.arcTo(x, y, x + w, y, r); g.closePath(); }
function halo(g, x, y, r0, r1, c, a) { const q = g.createRadialGradient(x, y, r0, x, y, r1); q.addColorStop(0, rgba(c, a)); q.addColorStop(.5, rgba(c, a * .38)); q.addColorStop(1, rgba(c, 0)); g.fillStyle = q; g.fillRect(x - r1, y - r1, 2 * r1, 2 * r1); }

/* ---------- soundstage: seen from above, cord at the top. Tweeter 1 is opposite the cord and
   the numbers run counterclockwise (measured with the pod's own microphones). ---------- */
const FT = '-apple-system,system-ui,"Segoe UI",sans-serif', rad = d => (d - 90) * Math.PI / 180, norm = d => ((d % 360) + 360) % 360;
const toScreen = f => norm(180 - f);      // its own inverse
const BEAM = .24;                         // half the width of the left and right beams: one tweeter each
function stage(g, w, h) {
  const s = S.snd; g.clearRect(0, 0, w, h); if (!s) return;
  const x = w / 2, y = h / 2 + 6, r = Math.min(w, h) * .305, L = !dark(), P = PAL, l = M.lev, f = toScreen(V.front);
  const side = s.stage_deg > 0 ? s.stage_deg : s.placement === 'wall' || s.placement === 'book' ? (S.rf && S.rf.amb) || 130 : 90, single = s.channels && !['stereo', 'mono'].includes(s.channels);
  const lobe = (a, wd, len, c, al) => { a = rad(a); const R = r * (1 + (len - .62) * (.62 + .22 * l)), q = g.createRadialGradient(x, y, r * .4, x, y, R); q.addColorStop(0, rgba(c, al)); q.addColorStop(1, rgba(c, 0)); g.fillStyle = q; g.beginPath(); g.moveTo(x, y); g.arc(x, y, R, a - wd, a + wd); g.fill(); };
  const amb = clamp(1 + (s.ambient_db || 0) / 14, .35, 1.4), nr = side < 45;
  if (nr) lobe(f, .6, 1.38, P[0], .8);
  lobe(f + side, BEAM, .72 + .36 * amb, P[1], .8); lobe(f - side, BEAM, .72 + .36 * amb, P[2], .8);
  if (!nr) lobe(f, .6, 1.38, P[0], .8);
  g.save(); g.shadowColor = 'rgba(0,0,0,.28)'; g.shadowBlur = r * .16; g.shadowOffsetY = r * .05; const b = g.createLinearGradient(0, y - r * .66, 0, y + r * .66); b.addColorStop(0, L ? '#fff' : '#3a3a3f'); b.addColorStop(1, L ? '#ececf0' : '#1c1c1f'); g.fillStyle = b; g.beginPath(); g.arc(x, y, r * .66, 0, TAU); g.fill(); g.restore();
  g.textAlign = 'center'; g.textBaseline = 'middle';
  for (let k = 1; k <= 7; k++) { const a = toScreen((k - 1) * SND_STEP), q = rad(a), near = Math.abs(((a - f) % 360 + 540) % 360 - 180) < 26, on = V.solo === k; g.fillStyle = on || near ? P[0] : L ? '#bfc0c8' : '#6a6a72'; g.beginPath(); g.arc(x + Math.cos(q) * r * .52, y + Math.sin(q) * r * .52, r * (on ? .1 : near ? .07 + .03 * l : .052), 0, TAU); g.fill(); }
  g.strokeStyle = L ? '#9a9aa2' : '#85858d'; g.lineWidth = 4; g.lineCap = 'round'; g.beginPath(); g.moveTo(x, y - r * .71); g.lineTo(x, y - r * .85); g.stroke();
  g.fillStyle = L ? '#626267' : '#a5a5ab'; g.font = '500 12.5px ' + FT; g.fillText('Cord', x, y - r * .88 - 9);
  if (s.channels !== 'mono') { g.font = '600 12.5px ' + FT; g.fillStyle = ink; const lr = typeof s.stage_deg === 'number' ? 1 : -1;      // builds without the correction layer play left and right swapped
    [['L', f + lr * side], ['R', f - lr * side]].forEach(([n, a]) => { a = rad(a); g.fillText(n, x + Math.cos(a) * r * .8, y + Math.sin(a) * r * .8); }); }
  g.font = '600 12.5px ' + FT; g.fillStyle = ink; g.fillText('Room', x + Math.cos(rad(f)) * r * (1.17 + .2 * Math.abs(Math.cos(rad(f)))), y + Math.sin(rad(f)) * r * 1.17);
  const a = rad(f), hx = x + Math.cos(a) * r * .86, hy = y + Math.sin(a) * r * .86, k = V.drag === 'stage' ? 15 : 12;
  g.save(); g.shadowColor = 'rgba(0,0,0,.35)'; g.shadowBlur = 8; g.shadowOffsetY = 2; g.fillStyle = '#fff'; g.beginPath(); g.arc(hx, hy, k, 0, TAU); g.fill(); g.restore(); g.fillStyle = P[0]; g.beginPath(); g.arc(hx, hy, k * .5, 0, TAU); g.fill();
}
/* ---------- equalizer ---------- */
const EQ = { top: 9, bot: -14, l: 34, r: 10, t: 10, b: 28 };
const eqX = (hz, w) => EQ.l + (Math.log10(hz) - Math.log10(22)) / (Math.log10(20000) - Math.log10(22)) * (w - EQ.l - EQ.r), eqY = (db, h) => EQ.t + (EQ.top - clamp(db, EQ.bot, EQ.top)) / (EQ.top - EQ.bot) * (h - EQ.t - EQ.b);
const eqGains = () => V.gains.map((v, i) => V.shown[i]);
/* the line you see goes through the points (a smooth curve that never overshoots them), flat past the first and last */
function eqLine(v) {
  const x = SND_HZ.map(h => Math.log10(h)), n = v.length, d = [], m = []; for (let i = 0; i < n - 1; i++) d[i] = (v[i + 1] - v[i]) / (x[i + 1] - x[i]);
  for (let i = 0; i < n; i++) m[i] = i === 0 || i === n - 1 ? 0 : d[i - 1] * d[i] <= 0 ? 0 : 2 * d[i - 1] * d[i] / (d[i - 1] + d[i]);
  return hz => { const q = Math.log10(hz); if (q <= x[0]) return v[0]; if (q >= x[n - 1]) return v[n - 1]; let i = 0; while (q > x[i + 1]) i++; const k = x[i + 1] - x[i], t = (q - x[i]) / k, a = t * t * (3 - 2 * t); return v[i] * (1 - a) + v[i + 1] * a + k * (m[i] * t * (1 - t) * (1 - t) - m[i + 1] * t * t * (1 - t)); };
}
function drawEq(g, w, h) {
  g.clearRect(0, 0, w, h); if (!S.snd) return;
  g.font = '11.5px ' + FT; g.textAlign = 'right'; g.textBaseline = 'middle';
  [6, 0, -6, -12].forEach(v => { g.strokeStyle = rgba(ink, v ? .1 : .26); g.lineWidth = 1; g.beginPath(); g.moveTo(EQ.l, eqY(v, h)); g.lineTo(w - EQ.r, eqY(v, h)); g.stroke(); g.fillStyle = rgba(ink, .62); g.fillText((v > 0 ? '+' : v < 0 ? '\u2212' : '') + Math.abs(v), EQ.l - 8, eqY(v, h)); });
  const f = V.foreign ? sndCurve(V.foreign, 0) : eqLine(V.shown), n = 180;
  const path = () => { g.beginPath(); for (let i = 0; i <= n; i++) { const hz = 22 * Math.pow(20000 / 22, i / n); g[i ? 'lineTo' : 'moveTo'](eqX(hz, w), eqY(f(hz), h)); } };
  path(); g.lineTo(w - EQ.r, h - EQ.b); g.lineTo(EQ.l, h - EQ.b); g.closePath(); const q = g.createLinearGradient(0, 0, 0, h - EQ.b); q.addColorStop(0, rgba(PAL[0], .42)); q.addColorStop(1, rgba(PAL[0], 0)); g.fillStyle = q; g.fill();
  path(); g.strokeStyle = acc; g.lineWidth = 2.5; g.lineJoin = 'round'; g.stroke(); g.textAlign = 'center';
  SND_HZ.forEach((hz, i) => { const x = eqX(hz, w), y = eqY(V.foreign ? f(hz) : V.shown[i], h); g.save(); g.shadowColor = 'rgba(0,0,0,.28)'; g.shadowBlur = 4; g.fillStyle = '#fff'; g.beginPath(); g.arc(x, y, V.eqi === i ? 9 : 6.5, 0, TAU); g.fill(); g.restore(); g.fillStyle = acc; g.beginPath(); g.arc(x, y, V.eqi === i ? 4.6 : 3.4, 0, TAU); g.fill(); g.fillStyle = rgba(ink, .66); g.fillText(SND_HZ_LABEL[i], x, h - 10);
    if (V.eqi === i) { g.font = '600 13px ' + FT; g.fillStyle = ink; g.fillText(sndDb(V.gains[i]) + ' dB', clamp(x, EQ.l + 22, w - 34), y < 34 ? y + 22 : y - 19); g.font = '11.5px ' + FT; } });
}
/* ---------- HomePods: pictures of Nic's own 3D model (quiet/), the light is drawn on top live ----------
   Per picture: size, body box, center of the light, one LED circle radius across and down, and the plus and minus
   signs (minus x, plus x, y, half width, half height, line). All from his anchors.json. */
const PIC = {
  pod: { w: 892, h: 826, body: [175, 38, 542, 709], at: [446, 76.9], u: [40.8, 12.3], pm: [356.6, 535.4, 79.4, 14.4, 4.4, 2.5] },
  top: { w: 1172, h: 750, body: [28, 26, 1116, 724], at: [586, 344], u: [85.4, 67], pm: [399.1, 772.9, 347.5, 30.2, 23.7, 5.2] },
  icon: { w: 156, h: 203, body: [0, 0, 156, 203], at: [78, 13.6], u: [11.7, 3.4] }
};
/* any other AirPlay speaker: a plain one, two drivers in a box. x = middle, by = where it stands */
function plainSpk(g, x, by, h, white) {
  const w = h * .64, l = x - w / 2, t = by - h, c = white ? ['#fbfbfc', '#d9dade', '#c3c4ca', '#8e9098', '#e9eaed'] : ['#4a4b51', '#2b2b30', '#1b1b1f', '#0e0e10', '#3b3c42']; g.save();
  if (h > 60) { g.save(); g.translate(x, by); g.scale(1, .13); const s = g.createRadialGradient(0, 0, w * .3, 0, 0, w * .78); s.addColorStop(0, `rgba(0,0,0,${white ? .5 : .75})`); s.addColorStop(1, 'rgba(0,0,0,0)'); g.fillStyle = s; g.fillRect(-w, -w, 2 * w, 2 * w); g.restore(); }
  let q = g.createLinearGradient(l, t, l + w * .35, by); q.addColorStop(0, c[0]); q.addColorStop(1, c[1]); g.fillStyle = q; rrect(g, l, t, w, h, w * .13); g.fill(); g.strokeStyle = white ? 'rgba(0,0,0,.12)' : 'rgba(255,255,255,.14)'; g.lineWidth = Math.max(.6, h * .006); g.stroke();
  [[.27, .15], [.66, .33]].forEach(([y, r]) => { y = t + h * y; r *= w; g.fillStyle = c[2]; g.beginPath(); g.arc(x, y, r * 1.12, 0, TAU); g.fill(); q = g.createRadialGradient(x, y + r * .25, r * .1, x, y, r); q.addColorStop(0, c[3]); q.addColorStop(1, white ? '#6f7179' : '#232327'); g.fillStyle = q; g.beginPath(); g.arc(x, y, r, 0, TAU); g.fill(); g.fillStyle = c[4]; g.globalAlpha *= .55; g.beginPath(); g.arc(x, y, r * .34, 0, TAU); g.fill(); g.globalAlpha /= .55; });
  g.restore();
}
const pics = {};
function pic(kind, white) { const n = kind + (white ? '-white' : '-gray'); if (!pics[n]) { const i = pics[n] = new Image(); i.onload = () => frame(performance.now(), true); i.src = 'quiet/' + n + '.webp'; } return pics[n]; }
/* x, y = top left of the picture, k = scale. v = the 19 LEDs, or nothing for no light */
function drawPod(g, kind, white, x, y, k, v, br, icons) {
  const p = PIC[kind], i = pic(kind, white); if (!i.complete || !i.naturalWidth) return false; g.imageSmoothingEnabled = true; g.imageSmoothingQuality = 'high'; g.drawImage(i, x, y, p.w * k, p.h * k); if (!v || !p.at) return true;
  const cx = x + p.at[0] * k, cy = y + p.at[1] * k, rx = p.u[0] * FAR * k, ry = p.u[1] * FAR * k, f = field(v, 56, br, FAR); g.drawImage(f, cx - rx, cy - ry, 2 * rx, 2 * ry);
  if (icons > .03 && p.pm) { const [a, b, sy, hx, hy, lw] = p.pm, c = white ? '128,130,140' : '255,255,255'; g.save(); g.strokeStyle = `rgba(${c},${.9 * icons})`; g.shadowColor = `rgba(${c},${.5 * icons})`; g.shadowBlur = hx * .3 * k; g.lineWidth = Math.max(.9, lw * k); g.lineCap = 'round'; const Y = y + sy * k; g.beginPath(); [a, b].forEach(m => { g.moveTo(x + (m - hx) * k, Y); g.lineTo(x + (m + hx) * k, Y); }); g.moveTo(x + b * k, Y - hy * k); g.lineTo(x + b * k, Y + hy * k); g.stroke(); g.restore(); }
  return true;
}
const whitePod = id => { const c = podColor[id]; return c ? c === 'white' : !dark(); };
let podColor = {}; try { podColor = JSON.parse(store.get('nicotine.pods') || '{}') || {}; } catch (e) { }
function shelf(g, w, h) {
  const L = !dark(), fy = h - 62, list = speakers(), n = Math.max(1, list.length); let q = g.createLinearGradient(0, 0, 0, h);
  (L ? [[0, '#fbfbfd'], [.62, '#eceef2'], [.8, '#e3e4e9'], [1, '#f3f3f6']] : [[0, '#17171a'], [.6, '#212125'], [.8, '#2a2a2f'], [1, '#1b1b1e']]).forEach(s => q.addColorStop(s[0], s[1])); g.fillStyle = q; g.fillRect(0, 0, w, h);
  const sp = Math.min(264, (w - 20) / n), x0 = w / 2 - sp * (n - 1) / 2, H0 = Math.min(h - 100, 272, sp * 1.16), br = clamp((S.glow && S.glow.brightness) || 60, 0, 100) / 100;
  const geo = list.map((p, i) => { V.z[p.id] = (V.z[p.id] || 0) + ((p.id === V.sel ? 1 : 0) - (V.z[p.id] || 0)) * .14; const z = V.z[p.id]; return { p, i, z, x: x0 + sp * i, H: H0 * (p.ext ? .66 : 1) * (.88 + .12 * z) }; });
  const lit = p => !p.ext && !p.gone && (p.me || p.inRoom), M1 = mean(ENG.show);
  geo.forEach(({ p, i, z, x, H }) => {
    const b = PIC.pod, k = H / b.body[3], by = fy + 6 * z, X = x - (b.body[0] + b.body[2] / 2) * k, Y = by - (b.body[1] + b.body[3]) * k, id = V.ident[p.id] > clock, on = id || lit(p), v = id ? identFrame() : on ? ENG.show : null, wh = whitePod(p.id); g.save(); if (p.gone) g.globalAlpha = .4;
    if (p.ext) plainSpk(g, x, by, H, wh); else drawPod(g, 'pod', wh, X, Y, k, v, id ? 1 : br, id ? 0 : ENG.icons);
    if (on && !p.ext) { const mn = id ? mean(v) : M1, u = b.u[0] * k; if (mn.a > .02) { g.save(); g.globalCompositeOperation = L ? 'source-over' : 'lighter'; halo(g, x, Y + b.at[1] * k, 0, u * 2.2, mn.c, (L ? .1 : .16) * mn.a); g.restore(); } }
    if (id) for (let j = 0; j < 3; j++) { const f = ((clock % BP) / BP + j) / 3; g.strokeStyle = rgba(PAL[i % PAL.length], .8 * (1 - f)); g.lineWidth = 2.5; g.beginPath(); g.arc(x, by - H * .5, H * .6 + f * 34, 0, TAU); g.stroke(); }
    g.restore();
    g.fillStyle = rgba(ink, .62 + .38 * z); g.font = (z > .5 ? 650 : 500) + ' ' + (sp < 100 ? 12.5 : 14.5) + 'px ' + FT; g.textAlign = 'center'; g.textBaseline = 'alphabetic'; let t = p.name; while (t.length > 3 && g.measureText(t).width > sp - 8) t = t.slice(0, -2).trimEnd() + '\u2026'; g.fillText(t, x, h - 16);
  });
  V.geo = geo.map(o => [o.p.id, o.x - sp / 2, sp]);
}
const identV = frameOf(), identA = new Anim(); function identFrame() { identA.palette(podPalette(), true); identA.master = 1; new Fx().effect('ripples', clock * 1.6, 0, identA, identV); return identV; }
/* ---------- live meters ---------- */
/* each speaker lights up with what it plays; click one to hear it alone. The scale follows how loud it is, so quiet music shows too. */
const RING = { v: Array(8).fill(0), top: 1e-5, hover: -1 };
function ringStep(dt) {
  const d = M.d && performance.now() - M.at < 1500 && M.d.available !== false && M.d.w && M.d.playing && !M.d.muted ? M.d : null, t = d ? Math.max(...d.w.slice(1)) : 0;
  RING.top = Math.max(1e-5, t, RING.top * Math.exp(-dt / 4));
  for (let k = 0; k < 8; k++) { let q = 0; if (d) q = k ? d.w[k] > 0 ? clip(1 + Math.log10(d.w[k] / RING.top) / 2) : 0 : d.model && d.xlim > 0 ? clip(Math.sqrt(d.x[1] / d.xlim)) : clip((d.db[0] + 60) / 60); RING.v[k] += (q - RING.v[k]) * Math.min(1, dt * (q > RING.v[k] ? 30 : 9)); }
}
const ringGeo = (w, h) => ({ x: w / 2, y: h / 2 + 6, r: Math.min(w, h) / 2 - 22 });
function ringAt(px, py, w, h) {          // which speaker is there: 0 the woofer, 1..7 a tweeter, -1 none
  const { x, y, r } = ringGeo(w, h), q = Math.hypot(px - x, py - y) / r; if (q <= .66) return 0; if (q > 1.02) return -1;
  const a = Math.atan2(py - y, px - x) * 180 / Math.PI + 90, f = toScreen(a); return Math.round(norm(f) / SND_STEP) % 7 + 1;
}
function ringLive(g, w, h) {
  g.clearRect(0, 0, w, h); const { x, y, r } = ringGeo(w, h), only = V.alone, f = document.activeElement, foc = f && f.dataset && f.dataset.a === 'alone' && f.matches(':focus-visible') ? +f.dataset.v : -1;
  g.textAlign = 'center'; g.textBaseline = 'middle'; g.lineCap = 'butt';
  for (let k = 1; k <= 7; k++) {
    const a = rad(toScreen((k - 1) * SND_STEP)), s = TAU / 14 - .035, arc = (c, lw) => { g.strokeStyle = c; g.lineWidth = lw || r * .26; g.beginPath(); g.arc(x, y, r * .84, a - s, a + s); g.stroke(); }, on = only === k, off = only >= 0 && !on;
    arc(rgba(ink, on ? .2 : RING.hover === k ? .2 : .1)); if (!off && RING.v[k] > .01) arc(rgba(PAL[(k - 1) % 3], .95 * RING.v[k])); 
    if (on || foc === k) { g.strokeStyle = acc; g.lineWidth = 2.5; g.beginPath(); g.arc(x, y, r * .97, a - s, a + s); g.arc(x, y, r * .71, a + s, a - s, true); g.closePath(); g.stroke(); }
    const tx = x + Math.cos(a) * r * .84, ty = y + Math.sin(a) * r * .84; g.font = '600 13px ' + FT; const c = (/[\d.]+,[\d.]+,[\d.]+/.exec(rgba(PAL[(k - 1) % 3], 1).replace(/ /g, '')) || ['128,128,128'])[0].split(',').map(Number), q = off ? 0 : .95 * RING.v[k], lt = (.3 * c[0] + .6 * c[1] + .1 * c[2]) * q + (dark() ? 50 : 235) * (1 - q); g.fillStyle = lt > 140 ? `rgba(0,0,0,${off ? .55 : .85})` : `rgba(255,255,255,${off ? .6 : .95})`; g.fillText(k, tx, ty);
  }
  const on = only === 0, off = only > 0; g.fillStyle = rgba(ink, RING.hover === 0 || on ? .1 : .05); g.beginPath(); g.arc(x, y, r * .62, 0, TAU); g.fill(); g.strokeStyle = on || foc === 0 ? acc : rgba(ink, .25); g.lineWidth = on || foc === 0 ? 2.5 : 1.5; g.stroke();
  g.fillStyle = PAL[0] ? rgba(PAL[0], off ? .25 : .9) : acc; g.beginPath(); g.arc(x, y, r * (.1 + .5 * (off ? 0 : RING.v[0])), 0, TAU); g.fill();
  g.font = '600 13px ' + FT; g.fillStyle = rgba(ink, off ? .45 : .9); g.save(); g.shadowColor = dark() ? 'rgba(0,0,0,.6)' : 'rgba(255,255,255,.8)'; g.shadowBlur = 4; g.fillText('Woofer', x, y + r * .4); g.restore();
  g.strokeStyle = rgba(ink, .4); g.lineWidth = 4; g.lineCap = 'round'; g.beginPath(); g.moveTo(x, y - r * 1.02); g.lineTo(x, y - r * 1.1); g.stroke(); g.fillStyle = rgba(ink, .66); g.font = '500 12.5px ' + FT; g.textBaseline = 'alphabetic'; g.fillText('Cord', x + 24, y - r * 1.04);
}
