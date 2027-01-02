'use strict';
/* ---------- helpers and requests ---------- */
const $ = (s, r) => (r || document).querySelector(s), $$ = (s, r) => [...(r || document).querySelectorAll(s)], TAU = Math.PI * 2;
const calm = matchMedia('(prefers-reduced-motion:reduce)');
const clamp = (v, a, b) => v < a ? a : v > b ? b : v;
const sleep = ms => new Promise(r => setTimeout(r, ms));
const esc = s => String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
function toHex(str) { let o = ''; new TextEncoder().encode(str).forEach(b => { o += (b < 16 ? '0' : '') + b.toString(16); }); return o; }
function fromHex(hex) {
  const n = Math.floor((hex || '').length / 2), a = new Uint8Array(n);
  for (let i = 0; i < n; i++) a[i] = parseInt(hex.substr(i * 2, 2), 16) || 0;
  return new TextDecoder('utf-8').decode(a);
}
const plain = hex => fromHex(hex).replace(/[\u0000-\u001f\u007f]/g, '\u2423');
const store = { get(k) { try { return localStorage.getItem(k); } catch (e) { return null; } }, set(k, v) { try { localStorage.setItem(k, v); } catch (e) { } } };

/* Changes are POSTs with a content type that other web sites cannot send; the scripts insist on it. */
async function api(script, params, o) {
  o = o || {};
  const body = Object.keys(params || {}).map(k => k + '=' + params[k]).join('&');
  const ctl = new AbortController(), timer = setTimeout(() => ctl.abort(), o.ms || 15000);
  try {
    const opt = { cache: 'no-store', signal: ctl.signal, method: o.post ? 'POST' : 'GET' };
    let url = '/cgi-bin/' + script + '.cgi';
    if (o.post) { opt.body = o.body || body; opt.headers = { 'Content-Type': 'application/x-homepod' }; if (o.body) url += '?' + body; }
    else if (body) url += '?' + body;
    const r = await fetch(url, opt);
    if (r.status === 404) return { ok: false, missing: true, error: 'this build does not have that' };
    const t = await r.text();
    try { const d = JSON.parse(t); if (d && typeof d === 'object') return d; } catch (e) { }
    return { ok: false, error: 'the HomePod gave an answer this page does not understand' };
  } catch (e) { return { ok: false, offline: true, error: 'the HomePod is not answering' }; }
  finally { clearTimeout(timer); }
}
const get = (s, action, o) => api(s, action ? { action } : null, o);
const post = (s, p, o) => api(s, p, Object.assign({ post: true }, o));

let toastT;
function toast(text, ms) {
  const el = $('#toast'); el.textContent = text; el.classList.add('on');
  clearTimeout(toastT); toastT = setTimeout(() => el.classList.remove('on'), ms || Math.max(3500, text.length * 80));
}
const cap = s => s ? s[0].toUpperCase() + s.slice(1) : s;
const oops = d => { toast('Not changed: ' + (d.error || 'unknown error') + '.'); return false; };
/* short button titles get capitals, like Apple's: Take Apart */
const titled = s => { s = String(s); return /[,.<]/.test(s) || s.split(' ').length > 3 ? s : s.replace(/(^| )(?!(?:a|an|and|as|at|by|for|in|of|on|or|the|to|with)\b)([a-z])/g, (m, a, b) => a + b.toUpperCase()); };
function ask(title, text, ok, red) {
  return new Promise(res => {
    const prev = document.activeElement, w = document.createElement('div');
    w.id = 'ask'; w.setAttribute('role', 'alertdialog'); w.setAttribute('aria-modal', 'true'); w.setAttribute('aria-label', title);
    w.innerHTML = `<div tabindex="-1"><h2>${esc(title)}</h2><p>${esc(text)}</p><div class="btns"><button class="btn press">Cancel</button><button class="btn press ${red ? 'red' : 'pri'}">${esc(titled(ok))}</button></div></div>`;
    const [no, yes] = $$('button', w), end = v => { w.remove(); document.removeEventListener('keydown', key, true); if (prev && prev.isConnected) prev.focus({ preventScroll: true }); res(v); };
    const key = e => { if (e.key === 'Escape') { e.stopPropagation(); end(false); } else if (e.key === 'Tab') { e.preventDefault(); (document.activeElement === no ? yes : no).focus(); } };
    no.onclick = () => end(false); yes.onclick = () => end(true); w.onclick = e => { if (e.target === w) end(false); };
    document.addEventListener('keydown', key, true); document.body.appendChild(w); (red ? w.firstChild : yes).focus({ preventScroll: true });
  });
}

/* ---------- what the page knows ---------- */
const S = { tab: 'play', sub: '', open: {}, np: null, glow: null, amb: null, snd: null, sndErr: '', rf: null, room: null, st: null, sp: null, offline: 0 };
const D = {};                       // answers for the settings pages, by script name
const mine = () => { const r = S.room; return r ? plain(r.name_hex) : S.st ? S.st.hostname : 'HomePod'; };
const roomName = () => S.room && S.room.room ? plain(S.room.room_name_hex) || 'Room' : mine();
const now = () => (S.np && S.np.now) || {};
const live = () => now().source === 'airplay' || now().source === 'bluetooth';
const playing = () => live() && now().state === 'playing';

/* ---------- color: everything takes its accent from the cover, like Sound Glow does ---------- */
const NICO = ['#ff5a3c', '#ff2e7e', '#ffb02e'];
let PAL = NICO.slice(), themePref = store.get('nicotine.theme') || 'auto';
const sysDark = matchMedia('(prefers-color-scheme:dark)');
const dark = () => themePref === 'dark' || (themePref === 'auto' && sysDark.matches);
const rgb = h => { const n = parseInt(h.slice(1), 16); return [n >> 16, n >> 8 & 255, n & 255]; };
const hex = c => '#' + c.map(v => ('0' + Math.round(clamp(v, 0, 255)).toString(16)).slice(-2)).join('');
const rgba = (h, a) => { const c = rgb(h); return `rgba(${c[0]},${c[1]},${c[2]},${a})`; };
const mix = (a, b, t) => { const x = rgb(a), y = rgb(b); return hex(x.map((v, i) => v + (y[i] - v) * t)); };
const lum = h => { const c = rgb(h).map(v => { v /= 255; return v <= .03928 ? v / 12.92 : Math.pow((v + .055) / 1.055, 2.4); }); return .2126 * c[0] + .7152 * c[1] + .0722 * c[2]; };
const contrast = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
function hsl(c) { const [r, g, b] = c.map(v => v / 255), M = Math.max(r, g, b), m = Math.min(r, g, b), d = M - m, l = (M + m) / 2; return [d ? (M === r ? ((g - b) / d + 6) % 6 : M === g ? (b - r) / d + 2 : (r - g) / d + 4) * 60 : 0, d ? d / (1 - Math.abs(2 * l - 1)) : 0, l]; }
function unhsl(h, s, l) { const c = (1 - Math.abs(2 * l - 1)) * s, x = c * (1 - Math.abs(h / 60 % 2 - 1)), m = l - c / 2, i = Math.floor(h / 60) % 6; return hex([[c, x, 0], [x, c, 0], [0, c, x], [0, x, c], [x, 0, c], [c, 0, x]][i].map(v => (v + m) * 255)); }
let acc = '#c8263f', ink = '#1d1d1f';
function theme() {
  const d = dark(), r = document.documentElement; r.classList.toggle('dark', d);
  let a = PAL[0];
  if (d) for (let i = 0; i < 24 && contrast(a, '#242427') < 6.5; i++) a = mix(a, '#ffffff', .1);
  else for (let i = 0; i < 24 && contrast(a, '#ffffff') < 5.2; i++) a = mix(a, '#000000', .08);
  acc = a; ink = d ? '#f5f5f7' : '#1d1d1f';
  const st = r.style; st.setProperty('--acc', a); st.setProperty('--on', contrast(a, '#ffffff') >= 4.5 ? '#fff' : '#000');
  st.setProperty('--wash', d ? mix(PAL[0], '#151516', .72) : mix(PAL[0], '#f5f5f7', .78)); st.setProperty('--glowc', d ? mix(PAL[0], '#000000', .55) : rgba(mix(PAL[0], '#000000', .25), .55));
  $('meta[name=theme-color]').content = d ? '#151516' : '#f5f5f7';
}
function setPal(p) { if (p.join() !== PAL.join()) { PAL = p; theme(); } }
function palFrom(img) {              // the three strongest colors of a cover
  try {
    const c = document.createElement('canvas'), n = 40; c.width = c.height = n; const g = c.getContext('2d'); g.drawImage(img, 0, 0, n, n);
    const px = g.getImageData(0, 0, n, n).data, bins = Array.from({ length: 24 }, () => [0, 0, 0, 0]);
    for (let i = 0; i < px.length; i += 4) { const c3 = [px[i], px[i + 1], px[i + 2]], [h, s, l] = hsl(c3), w = s * (1 - Math.abs(2 * l - 1)); if (w < .12) continue; const b = bins[Math.floor(h / 15) % 24]; b[0] += w; c3.forEach((v, k) => b[k + 1] += v * w); }
    const out = [];
    bins.map((b, i) => [b, i]).filter(x => x[0][0] > 6).sort((a, b) => b[0][0] - a[0][0]).forEach(([b, i]) => { if (out.length < 3 && out.every(o => Math.min(Math.abs(o[1] - i), 24 - Math.abs(o[1] - i)) > 1)) out.push([[b[1] / b[0], b[2] / b[0], b[3] / b[0]], i]); });
    if (!out.length) return ['#5a7fb0', '#8d9ab0', '#5a6f8f'];       // a grey cover: calm blue-grey
    const f = out.map(o => { const [h, s, l] = hsl(o[0]); return [h, Math.max(s, .6), clamp(l, .42, .62)]; });
    while (f.length < 3) { const [h, s, l] = f[0]; f.push([(h + (f.length === 1 ? 28 : 335)) % 360, s, clamp(l + .06, 0, .66)]); }
    return f.map(x => unhsl(...x));
  } catch (e) { return null; }
}

/* ---------- live sound level (homepod-statd, port 8081), or a quiet stand-in ---------- */
const M = { es: null, d: null, at: 0, lev: 0, bass: 0, mid: 0, treb: 0, amp: 0, wait: 4000, timer: 0 };
const metersWanted = () => !document.hidden && (S.tab === 'settings' ? S.sub === 'live' : playing() && ['play', 'lights', 'room'].includes(S.tab) && !(S.glow && S.glow.available && !S.glow.enabled && S.tab === 'play'));
function meters() {
  const w = metersWanted(), glw = w && S.tab !== 'settings'; glowLive(glw || (!document.hidden && S.tab !== 'settings' && S.glow && S.glow.enabled && S.glow.effect && S.glow.effect !== 'off'));
  if (!w || (glw && !G.none)) { if (M.es) { M.es.close(); M.es = null; } clearTimeout(M.timer); M.timer = 0; return; }
  if (M.es || M.timer) return;
  let es; try { es = new EventSource('http://' + location.hostname + ':8081/api/meters'); } catch (e) { return; }
  M.es = es;
  es.onmessage = e => { try { M.d = JSON.parse(e.data); M.at = performance.now(); M.wait = 4000; } catch (x) { } };
  es.onerror = () => { es.close(); if (M.es === es) { M.es = null; M.d = null; M.timer = setTimeout(() => { M.timer = 0; meters(); }, M.wait); M.wait = Math.min(M.wait * 2, 60000); } };
}
let clock = 0; const BP = .58;
function levels(dt) {                   // how loud it is, for everything that moves with the music
  const a = ENG.a, m = meterNow(); M.amp += ((playing() ? 1 : 0) - M.amp) * Math.min(1, dt * 4); if (!(S.glow && S.glow.enabled)) a.step(Math.min(dt, .1), false, m || QUIET);
  const l = m ? clip(a.loud) : 0; M.lev += (l - M.lev) * Math.min(1, dt * (l > M.lev ? 20 : 6)); glowStep(dt);
}
