/* ---------- drawing the page ---------- */
let root, cvs = [], lastTab = '';
const key = el => el.id || (el.dataset.a ? el.dataset.a + '|' + (el.dataset.v || '') : el.dataset.go ? 'go|' + el.dataset.go + (el.closest('.sidebar') ? 's' : '') : el.name ? 'n|' + el.name : '');
const typing = () => { const e = document.activeElement; return !!e && (e.tagName === 'SELECT' || (e.tagName === 'INPUT' && !['range', 'checkbox', 'file'].includes(e.type))) && !!e.closest('#view'); };
function put(el, html) {             // only touch the page when something changed; keep focus and typed text
  if (el._h === html) return false;
  const f = document.activeElement, k = f && el.contains(f) ? key(f) : '', vals = {};
  $$('form input', el).forEach(i => { if (i.name && i.value !== i.defaultValue) vals[i.name] = i.value; });
  el.innerHTML = html; el._h = html;
  $$('form input', el).forEach(i => { if (i.name in vals) i.value = vals[i.name]; });
  if (k) { const n = $$('button,input,select,canvas,a', el).find(x => key(x) === k); if (n) n.focus({ preventScroll: true }); }
  return true;
}
function render(force) {
  if (V.press && !force) { V.late = 1; return; } V.late = 0;      // never swap the page under a finger or a mouse button
  const tabs = c => TABS.map(t => `<button class="${c}" data-go="${t[0]}" aria-pressed="${S.tab === t[0]}">${t[2]}${t[1]}</button>`).join('');
  put($('#side'), `<div class="brand"><canvas data-draw="disc"></canvas>Nicotine</div>${tabs('nv')}${pods().length ? `<h3>${esc(S.room.room ? plain(S.room.room_name_hex) || 'Room' : 'HomePods')}</h3>${speakers().map(p => `<button class="nv" ${at('sidespk', p.id)}><canvas class="sd ${p.ext ? 'x' : ''}" data-draw="${p.ext ? 'ext' : 'pod'}" data-m="${esc(p.id)}"></canvas><span class="ell">${esc(p.name)}</span></button>`).join('')}` : ''}<div style="flex:1;min-height:18px"></div>${seg()}`);
  put($('#tabs'), tabs(''));
  const w = $('#view'), id = S.tab + '/' + S.sub, fresh = lastTab !== id;
  if (fresh || force || !(typing() || V.drag)) {
    const old = $('.sec,.play', w), y = !fresh && old ? old.scrollTop : 0;
    const html = S.tab === 'play' ? P.play() : `<div class="sec scr ${S.sub ? 'open' : ''}"><div class="pg">${P[S.tab]()}</div></div>`;
    if (put(w, html) && !fresh) { const n = $('.sec,.play', w); if (n) n.scrollTop = y; }
    if (fresh) { lastTab = id; const o = $('.scr .setl [aria-pressed=true]', w); if (o && innerWidth > 820) o.scrollIntoView({ block: 'nearest' }); const t = $('#tout'); if (t) { t.textContent = V.term || ''; t.scrollTop = 1e6; $('[name=cmd]').focus(); } const lg = $('#logtext'); if (lg) lg.scrollTop = 1e6; }
  }
  const u = coverUrl(); $('#dock').hidden = S.tab === 'play';
  put($('#dock'), `${u ? `<img class="art" src="${esc(u)}" alt="">` : `<canvas class="art disc" style="border-radius:50%" data-draw="disc"></canvas>`}<div class="nm" style="width:160px;min-width:0"><div class="ell" style="font-weight:600">${esc(titleOf())}</div><div class="dim sm ell">${esc(live() ? now().artist : roomName())}</div></div>${transport('s')}<div class="sp">${volume()}</div>`);
  document.body.classList.toggle('paused', live() && !playing()); document.title = live() ? titleOf() + (now().artist ? ', ' + now().artist : '') : roomName() + ', Nicotine';
  V.byId = {}; pods().forEach(p => { V.byId[p.id] = !p.gone && (p.me || p.inRoom); });
  cvs = $$('canvas[data-draw]'); small(); meters(); frame(performance.now(), true);
}
function small() {                   // the parts that move without redrawing the page
  const n = S.np || {}, has = typeof n.volume === 'number', v = V.volHeld ? V.vol : has ? Math.round(n.volume) : 0;
  $$('[data-a=vol]').forEach(e => { e.disabled = !has; if (!(V.volHeld && e === V.volEl)) e.value = v; e.style.setProperty('--p', v + '%'); });
  $$('[data-vol]').forEach(e => { e.textContent = !has ? '\u2013' : n.muted && !V.volHeld ? 'Muted' : v + '%'; });
  $$('[data-mute]').forEach(e => { const h = n.muted ? I.mute : I.vol; if (e._h !== h) { e.innerHTML = h; e._h = h; } e.disabled = !has; e.setAttribute('aria-label', n.muted ? 'Unmute' : 'Mute'); });
  const c = now(); if (live() && Number(c.duration) > 0) { let p = Number(c.position) || 0; if (c.state === 'playing') p += Date.now() / 1000 + skew() - (Number(c.position_at) || 0); p = clamp(p, 0, c.duration); $$('[data-prog]').forEach(b => { b.style.width = (100 * p / c.duration).toFixed(2) + '%'; }); $$('[data-pos]').forEach(b => { b.textContent = mmss(p); }); }
  if (S.tab === 'settings' && S.sub === 'live') liveText();
}
let skLo = -Infinity, skHi = Infinity; const skew = () => isFinite(skLo) && isFinite(skHi) ? (skLo + skHi) / 2 : 0;
function liveText() {
  const d = M.d && performance.now() - M.at < 2500 ? M.d : null, set = (k, t) => { const e = $('#lv-' + k); if (e && e.textContent !== t) e.textContent = t; };
  set('state', !d ? 'The live meters are not answering. Trying again now and then.' : !d.available || d.running === false ? 'The speaker service is not running.' : d.muted ? 'Muted' : V.alone >= 0 ? 'Only ' + (V.alone ? 'tweeter ' + V.alone : 'the woofer') + ' is playing' : d.playing ? 'Playing' : 'Nothing is playing');
  if (!d || !d.w) return; const db = x => x <= -119 ? 'Silent' : x.toFixed(0) + ' dB', W = w => w >= 10 ? w.toFixed(0) + ' W' : w >= .01 ? w.toFixed(w >= 1 ? 1 : 2) + ' W' : '0 W', m = !!d.model;
  set('in', db(d.in[0])); set('woof', db(d.db[0]) + ', about ' + W(d.w[0])); set('tw', 'About ' + W(d.w.slice(1).reduce((a, b) => a + b, 0))); set('x', m && d.xlim > 0 ? d.x[1].toFixed(1) + ' of ' + d.xlim.toFixed(1) + ' mm' : '\u2013'); set('pw', m ? d.p48.toFixed(0) + ' W' : '\u2013'); set('avg', m ? d.pavg.toFixed(1) + ' of ' + d.budget.toFixed(0) + ' W' : '\u2013');
  const worst = m ? Math.max(0, ...d.drc.map(x => -x)) : 0, hit = m && (d.lim[0] + d.lim[1] > 0 || d.slow < .999 || Math.min(d.pg[0], d.pg[1]) < .999); set('prot', !m ? 'Not in this profile' : hit ? 'Limiting peaks' : worst > .1 ? 'Up to ' + worst.toFixed(1) + ' dB down' : 'Resting'); set('hp', !m ? '\u2013' : d.hp <= 30.5 ? 'Full, down to 30 Hz' : 'Down to ' + d.hp.toFixed(0) + ' Hz'); set('und', String(d.underruns));
}
function fit(c) { const w = c.clientWidth, h = c.clientHeight, q = Math.min(2, devicePixelRatio || 1); if (!w || !h) return; if (c.width !== Math.round(w * q) || c.height !== Math.round(h * q)) { c.width = Math.round(w * q); c.height = Math.round(h * q); } const g = c.getContext('2d'); g.setTransform(q, 0, 0, q, 0, 0); return [g, w, h]; }
const meId = () => (pods().find(p => p.me) || {}).id;
let lastT = 0, fr = 0;
function frame(t, all) {
  const br = clamp((S.glow && S.glow.brightness) || 60, 0, 100) / 100, v = ENG.show;
  for (const c of cvs) {
    if (!c.isConnected) continue; const k = c.dataset.draw, r = c.getBoundingClientRect(); if (!r.width || r.bottom < 0 || r.top > innerHeight) continue;
    if (!all && (k === 'tile' || k === 'pod') && fr % 2) continue; if (!all && k === 'ext' && fr % 30) continue;
    const f = fit(c); if (!f) continue; const [g, w, h] = f;
    if (k === 'disc') { g.clearRect(0, 0, w, h); disc(g, w / 2, h / 2, w / 2, v, br); }
    else if (k === 'top') { g.clearRect(0, 0, w, h); const p = PIC.top, q = w / p.w; drawPod(g, 'top', whitePod(meId()), 0, 0, q, v, br, ENG.icons); }
    else if (k === 'idle') { g.clearRect(0, 0, w, h); const p = PIC.pod, q = Math.min(w / p.w, h / p.h); drawPod(g, 'pod', whitePod(meId()), (w - p.w * q) / 2, h / 2 - p.h * q / 2, q, v, br, ENG.icons); }
    else if (k === 'tile') { g.clearRect(0, 0, w, h); const t = ENG.tiles[c.dataset.m]; disc(g, w / 2, h / 2, w / 2, t ? t.v : DARK, .85); }
    else if (k === 'pod') { const id = V.ident[c.dataset.m] > clock, o = (V.byId || {})[c.dataset.m]; g.clearRect(0, 0, w, h); const q = Math.min(w / 156, h / 203); drawPod(g, 'icon', whitePod(c.dataset.m), (w - 156 * q) / 2, (h - 203 * q) / 2, q, id ? identFrame() : o ? v : null, id ? 1 : br, 0); }
    else if (k === 'ext') { g.clearRect(0, 0, w, h); plainSpk(g, w / 2, h - .5, h - 1, whitePod(c.dataset.m)); }
    else if (k === 'eq') drawEq(g, w, h); else if (k === 'stage') stage(g, w, h); else if (k === 'ring') ringLive(g, w, h);
    else if (k === 'shelf') { shelf(g, w, h); V.geo.forEach(o => { const b = $$('.spk').find(x => x.dataset.v === o[0]), l = o[1].toFixed(0) + 'px'; if (b && b.style.left !== l) { b.style.left = l; b.style.width = o[2].toFixed(0) + 'px'; } }); }
  }
}
function tick(t) {
  const dt = Math.min(.05, (t - lastT) / 1000 || 0); lastT = t; fr++;
  if (!document.hidden) { clock += dt; levels(dt); if (S.sub === 'live') ringStep(dt); V.shown = V.shown.map((v, i) => v + (V.gains[i] - v) * Math.min(1, dt * 16)); if (!calm.matches || fr % 12 === 0) frame(t); if (fr % 8 === 0) small(); const u = $('.aura'); if (u && fr % 2 === 0) u.style.opacity = (dark() ? .34 + .2 * M.lev : .3 + .16 * M.lev).toFixed(3); }
  requestAnimationFrame(tick);
}

/* ---------- asking the HomePod ---------- */
const due = {}, inFlight = {};
async function poll(k, every, fn) { const t = Date.now(); if (inFlight[k] || t < (due[k] || 0)) return; inFlight[k] = 1; due[k] = t + every; try { await fn(); } catch (e) { console.error(e); } inFlight[k] = 0; due[k] = Math.max(due[k], Date.now() + every / 2); render(); }
const again = (...ks) => { ks.forEach(k => { due[k] = 0; }); beatNow(); };
async function loadNow() {
  const t0 = Date.now() / 1000, d = await get('nowplaying', 'status', { ms: 8000 }), t1 = Date.now() / 1000;
  if (!d.ok) { S.offline = d.offline ? S.offline + 1 : 0; $('#net').hidden = S.offline < 2; return; }
  S.offline = 0; $('#net').hidden = true;
  if (typeof d.time === 'number') { const lo = d.time - t1, hi = d.time + 1 - t0; if (lo > skHi + 2 || hi < skLo - 2) { skLo = lo; skHi = hi; } else { skLo = Math.max(skLo, lo); skHi = Math.min(skHi, hi); if (skLo > skHi) { skLo = lo; skHi = hi; } } }
  const was = coverUrl(); if (V.volHeld || Date.now() < V.volAt) { d.volume = S.np ? S.np.volume : d.volume; }
  S.np = d; const u = coverUrl(); if (u !== was) { if (u) { const im = new Image(); im.onload = () => { if (coverUrl() !== u) return; const p = palFrom(im); if (p) setPal(p); render(); const c = $('.cover'); if (c) { c.classList.remove('pop'); void c.offsetWidth; c.classList.add('pop'); } }; im.onerror = () => { V.badCover = now().cover; render(); }; im.src = u; } }
  if (!coverUrl()) { const g = S.glow; setPal(live() && g && g.colors && g.colors.length > 2 ? g.colors.slice(0, 3) : NICO.slice()); }
}
async function loadGlow() { const d = await get('glow', 'status'); if (d.missing) { S.glow = { ok: true, available: false }; return; } if (!d.ok || V.busy.set) return; S.glow = d; if (d.color && !(V.colorAt > Date.now())) V.colors = d.color.split('-').map(c => '#' + c); if (d.ambient && V.ambWatch) { S.amb = await get('glow', 'ambient_jobs'); const j = S.amb || {}; if (!['discover', 'pair', 'test'].some(k => (j[k] || {}).busy)) { const w = V.ambWatch; V.ambWatch = ''; const r = j[w] || {}; V.msg.amb = r.last_rc ? ['It did not work: ' + (r.last_msg || 'no detail') + '.', 1] : w === 'discover' ? [(r.found || []).length ? '' : 'No lights found on this network.'] : w === 'pair' ? ['Paired.'] : null; if (V.msg.amb && !V.msg.amb[0]) V.msg.amb = null; } } }
V.colors = ['#ff4019', '#1a59ff', '#b21ae6'];
function takeSound(d) {
  const s = d.sound; if (!s) return; S.snd = s; S.sndErr = ''; if ('running' in d) S.sndRun = d.running; if (typeof s.front_deg === 'number') V.front = norm(s.front_deg);
  const b = s.eq_bands || [], g = Array(10).fill(0); let odd = false; b.forEach((x, i) => { if (!x) return; if (x.type === sndBandType(i) && Math.abs(x.hz - SND_HZ[i]) < .5 && Math.abs(x.q - sndBandQ(i)) < .02) g[i] = x.db; else odd = true; });
  V.gains = odd ? Array(10).fill(0) : g; V.foreign = odd ? b.slice(0, 10) : null; V.pre = s.eq_pre || 0;
}
async function loadSound() { const d = await get('sound', 'status'); if (V.busy.snd || V.drag || Date.now() < (V.sndAt || 0)) return; if (d.ok) takeSound(d); else if (!S.snd) S.sndErr = d.error; if (!('has' in V)) { const r = await get('roomfix'); V.has = !r.missing && !!r.room; if (V.has) S.rf = Object.assign(r.room, { busy: r.busy }); } else if (V.has && !V.busy.rf) { const r = await get('roomfix'); if (r.ok && r.room) S.rf = Object.assign(r.room, { busy: r.busy }); } }
async function loadRoom() { const d = await get('room', 'status'); if (!d.ok) { S.roomErr = d.error; return; } if (!d.available) S.roomErr = 'this build has no rooms'; else if (!d.running || !d.state) S.roomErr = 'the room service is not running'; else { S.roomErr = ''; if (Date.now() > R.hold) S.room = d.state; } }
const NEED = { wifi: [['wifi', 5000], ['keep', 30000]], airplay: [['airplay', 5000]], bluetooth: [['bluetooth', 3000]], limits: [['settings', 8000], ['bootsound', 5000]], backup: [['config', 10000]], keep: [['keep', 6000]], restart: [['startup', 15000]], live: [], system: [['status', 5000], ['board', 30000]], speaker: [['speaker', 4000], ['audio', 60000]], hardware: [['devices', 30000], ['board', 30000], ['network', 30000]], logs: [['logs', 60000]], look: [], terminal: [] };
const NOACT = { network: 1, devices: 1, board: 1, status: 1, audio: 1 };
const loadD = k => async () => { const d = await get(k, k === 'config' ? 'info' : k === 'logs' ? 'list' : NOACT[k] ? '' : 'status'); if (V.busy['d-' + k]) return; if (d.ok || k === 'audio' || !D[k]) D[k] = d.offline && D[k] ? D[k] : k === 'audio' ? d.status ? Object.assign(d, { ok: true }) : null : d; };
function beatNow() {
  if (document.hidden) return; const s = S.tab;
  poll('np', 3000, loadNow); poll('room', s === 'room' ? 3000 : 15000, loadRoom); poll('glow', s === 'lights' ? V.ambWatch || (S.glow && S.glow.busy) ? 1500 : 4000 : 12000, loadGlow);
  if (s === 'sound') poll('snd', S.rf && (S.rf.busy || S.rf.state === 'measuring') ? 3000 : 6000, loadSound);
  if (s === 'play' && !V.booted) { V.booted = 1; poll('config', 60000, loadD('config')); poll('keep', 60000, loadD('keep')); }
  if (s === 'settings') { (NEED[S.sub || 'wifi'] || []).forEach(x => poll(x[0], x[1], loadD(x[0]))); if (S.sub === 'live') poll('hist', 10000, async () => { try { D.hist = await (await fetch('http://' + location.hostname + ':8081/api/history', { cache: 'no-store' })).json(); } catch (e) { } }); if (S.sub === 'logs' && V.logtext == null) poll('logtext', 1000, loadLog); }
}
async function loadLog() { try { V.logtext = await (await fetch(`/cgi-bin/logs.cgi?action=read&lines=400&log=${V.log || 'kernel'}${V.stats ? '&stats=1' : ''}`, { cache: 'no-store' })).text(); } catch (e) { V.logtext = 'The HomePod is not answering.'; } render(true); const l = $('#logtext'); if (l) l.scrollTop = 1e6; }

/* ---------- things you can do ---------- */
async function sound(pairs, ok) {
  const p = { action: 'set' }; pairs.forEach((x, i) => { p['k' + (i + 1)] = x[0]; p['v' + (i + 1)] = toHex(String(x[1])); });
  V.busy.snd = (V.busy.snd || 0) + 1; const d = await post('sound', p); V.busy.snd--; V.sndAt = Date.now() + 1200;
  if (!d.ok) { oops(d); due.snd = 0; V.sndAt = 0; } else if (d.sound && !V.busy.snd && !V.drag) takeSound(d); render(); return d.ok;
}
const headOn = () => Math.abs(V.pre + sndPeakDb(V.foreign || sndLayout(V.gains))) < .06;
function sendEq(keep) { V.foreign = null; const pre = keep ? -sndPeakDb(sndLayout(V.gains)) : 0; V.pre = Math.round(pre * 10) / 10; const p = [['eq_pre', sndNum(V.pre)]]; V.gains.forEach((g, i) => p.push(['eq' + i, g ? [sndBandType(i), SND_HZ[i], sndNum(g), sndBandQ(i)].join(',') : 'off'])); if (S.snd.eq !== 1) { S.snd.eq = 1; p.push(['eq', '1']); } return sound(p); }
async function glow(p, change) {
  V.demoTill = performance.now() + 700; if (change) change(S.glow); render(); V.busy.set = (V.busy.set || 0) + 1; const d = await post('glow', p); V.busy.set--; if (!d.ok) { oops(d); } again('glow'); return d.ok; }
async function change(script, p, ok, k) { const d = await post(script, p, { ms: 60000 }); if (!d.ok) oops(d); else if (ok) toast(ok); if (d.ok && k && 'available' in d) D[k] = d; again(k || script); return d; }
let volT; async function setVol(v, el) {
  const from = S.np && typeof S.np.volume === 'number' ? S.np.volume : v;
  if (v - from > 25 && !await ask('Turn it up to ' + v + '%?', 'That is a big jump from ' + Math.round(from) + '%.', 'Turn it up')) { V.volHeld = 0; small(); return; }
  if (S.np) S.np.volume = v; V.volHeld = 0; V.volAt = Date.now() + 2500; small(); const d = await post('speaker', { action: 'volume', pct: v }); if (!d.ok) { oops(d); V.volAt = 0; } again('np');
}
async function waitJob(script, tries, k) { for (let i = 0; i < tries; i++) { await sleep(1500); const d = await get(script, 'status'); if (d.ok) { D[k || script] = d; render(); if (!d.busy) return d; } } return null; }
const A = {
  podcolor: v => { const [id, c] = v.split(' '); if (c === 'auto') delete podColor[id]; else podColor[id] = c; store.set('nicotine.pods', JSON.stringify(podColor)); render(true); },
  open: v => { S.open[v] = !S.open[v]; render(true); }, theme: v => { themePref = v; store.set('nicotine.theme', v); theme(); render(true); }, classic: () => { location.href = '/classic.html'; }, hideboot: () => { V.hideBoot = 1; render(true); },
  tp: async v => { const d = await post('nowplaying', { action: 'transport', cmd: v }); if (!d.ok) return oops(d); if (v === 'playpause' && S.np && live()) { const n = S.np.now; if (n.state === 'playing') { n.position = Number(n.position) + Date.now() / 1000 + skew() - Number(n.position_at || 0); } n.position_at = Date.now() / 1000 + skew(); n.state = n.state === 'playing' ? 'paused' : 'playing'; render(); } due.np = Date.now() + 1100; },
  mute: async () => { const m = !S.np.muted; S.np.muted = m; small(); const d = await post('speaker', { action: 'mute', state: m ? 'on' : 'off' }); if (!d.ok) oops(d); again('np'); },
  /* sound */
  eq: () => { const on = S.snd.eq !== 1; S.snd.eq = on ? 1 : 0; sound([['eq', on ? 1 : 0]]); render(); }, preset: v => { const p = SND_PRESETS.find(x => x[0] === v), k = headOn(); V.gains = p[2].slice(); sendEq(k); render(); },
  band: (v, el) => { const k = headOn(); V.gains[+v] = +el.value; sendEq(k); }, headroom: () => { const on = !headOn(); if (V.foreign) { V.pre = on ? -sndPeakDb(V.foreign) : 0; sound([['eq_pre', sndNum(V.pre)]]); } else sendEq(on); render(); },
  loud: () => { S.snd.loudness = S.snd.loudness === 'off' ? 'auto' : 'off'; sound([['loudness', S.snd.loudness]]); render(); }, bassr: () => { S.snd.reduce_bass = S.snd.reduce_bass === 1 ? 0 : 1; sound([['reduce_bass', S.snd.reduce_bass]]); render(); },
  amb: (v, el) => { S.snd.ambient_db = +el.value; sound([['ambient_db', sndNum(+el.value)]]); }, sync: (v, el) => { S.snd.sync_ms = +el.value; sound([['sync_ms', el.value]]); }, place: (v, el) => { S.snd.placement = el.value; sound([['placement', el.value]]); }, chan: (v, el) => { S.snd.channels = el.value; sound([['channels', el.value]]); },
  profile: async (v, el) => { const d = await post('speaker', { action: 'profile', name: el.value }); if (d.ok) { S.snd.profile = el.value; toast('Sound profile changed.'); } else oops(d); el.blur(); again('snd'); },
  fine: () => { V.fine = !V.fine; render(true); }, stageon: () => { const on = !(S.snd.stage_deg > 0); S.snd.stage_deg = on ? 20 : 0; sound([['stage_deg', S.snd.stage_deg]]); render(); }, stagedeg: (v, el) => { S.snd.stage_deg = +el.value; sound([['stage_deg', el.value]]); },
  solo: async v => { const d = await post('sound', { action: 'identify', slot: v }); if (!d.ok) return oops(d); V.solo = +v; render(); setTimeout(() => { V.solo = 0; render(); }, 2200); if (!playing()) toast('Play some music first, or you hear nothing.'); },
  alone: v => {                       // hear one speaker: show it at once, then ask. Only the last click counts.
    V.alone = +v; clearTimeout(V.at5); liveText(); if (M.d && !M.d.playing || !M.d && !playing()) toast('Play some music first, or you hear nothing.'); V.next = v; if (V.asking) return;
    (async () => { V.asking = 1; while (V.next != null) { const k = V.next; V.next = null; const d = await post('sound', { action: 'identify', slot: k, secs: 5, only: 1 }); if (V.next != null) continue; clearTimeout(V.at5); if (!d.ok) { V.alone = -1; oops(d); } else V.at5 = setTimeout(() => { V.alone = -1; liveText(); }, 5000); liveText(); } V.asking = 0; })();
  },
  measure: async () => { if (playing()) return toast('Pause your music first, then measure.'); rf({ action: 'measure' }); S.rf.state = 'measuring'; render(); }, unmeasure: async () => { if (await ask('Remove the room correction?', 'The sound goes back to how it was before you measured.', 'Remove', true)) rf({ action: 'undo' }); },
  rfs: () => rfSet(), rfb: () => rfSet(), rfa: () => { S.rf.avoid = !S.rf.avoid; rfSet(); render(); }, rfm: () => { S.rf.auto = !S.rf.auto; rfSet(); render(); },
  /* lights */
  glow: async () => { const on = !S.glow.enabled; V.busy.glow = 1; S.glow.enabled = on; render(); const d = await post('glow', { action: on ? 'on' : 'off' }); if (d.ok) { const r = await waitJob('glow', 14, 'x'); if (r) { S.glow = r; if (r.last_rc) toast('Not switched: ' + (r.last_msg || 'no detail') + '.'); } } else oops(d); V.busy.glow = 0; again('glow'); },
  touch: async () => { const on = S.glow.touch !== 'on'; V.busy.glow = 1; S.glow.touch = on ? 'on' : 'off'; render(); const d = await post('glow', { action: 'touch', state: on ? 'on' : 'off' }); if (d.ok) await waitJob('glow', 14, 'x'); else oops(d); V.busy.glow = 0; again('glow'); },
  bright: (v, el) => glow({ action: 'set', brightness: el.value }, g => { g.brightness = +el.value; }), palette: v => { if (v === 'custom' && !S.glow.color) return A.sendcolors(); glow({ action: 'set', palette: v }, g => { g.palette = v; }); },
  mode: v => glow(Object.assign({ action: 'set', mode: v }, S.glow.effect && S.glow.effect !== 'off' ? { effect: 'off' } : {}), g => { g.mode = v; g.effect = 'off'; }), effect: v => glow({ action: 'set', effect: v }, g => { g.effect = v; }),
  color: (v, el) => { V.colors[+v] = el.value; A.latercolors(); }, coloradd: () => { V.colors.push('#ffffff'); render(true); A.latercolors(); }, colordel: () => { V.colors.pop(); render(true); A.latercolors(); },
  latercolors: () => { V.colorAt = Date.now() + 6000; clearTimeout(V.ct); V.ct = setTimeout(A.sendcolors, 900); }, sendcolors: () => { V.colorAt = Date.now() + 3000; glow({ action: 'set', color: V.colors.map(c => c.slice(1)).join('-') }, g => { g.palette = 'custom'; g.colors = V.colors.slice(); g.color = V.colors.map(c => c.slice(1)).join('-'); }); },
  syms: () => { const on = S.glow.lights === false; glow({ action: 'lights', state: on ? 'on' : 'off' }, g => { g.lights = on; }); }, bootanim: () => { const on = !S.glow.bootanim; glow({ action: 'bootanim', state: on ? 'on' : 'off' }, g => { g.bootanim = on; }); }, bootplay: () => glow({ action: 'bootanim', state: 'play' }),
  share: v => glow({ action: 'sync_share', share: v }, g => { g.sync.share = v; }), recv: v => glow({ action: 'sync_receive', pref: v }, g => { g.sync.pref = v; }),
  'amb-on': () => { const a = S.glow.ambient; glow({ action: 'ambient_set', on: a.on ? 'off' : 'on' }, () => { a.on = !a.on; }); }, 'amb-beat': () => { const a = S.glow.ambient; glow({ action: 'ambient_set', beat: a.beat ? 'off' : 'on' }, () => { a.beat = !a.beat; }); },
  'amb-bright': (v, el) => glow({ action: 'ambient_set', bright: el.value }, g => { g.ambient.bright = +el.value; }), 'amb-restore': (v, el) => glow({ action: 'ambient_set', restore: el.value }, g => { g.ambient.restore_s = +el.value; }), 'amb-idle': (v, el) => glow({ action: 'ambient_set', idle_off: el.value }, g => { g.ambient.idle_off_s = +el.value; }),
  'amb-mode': (v, el) => { el.blur(); glow({ action: 'ambient_set', mode: el.value }, g => { g.ambient.mode = el.value; }); }, 'amb-fx': (v, el) => { el.blur(); glow({ action: 'ambient_fx', slot: v, fx: el.value }, g => { g.ambient.targets.forEach(t => { if (String(t.slot) === v) t.fx = el.value === 'default' ? '' : el.value; }); }); },
  'amb-dev': (v, el) => glow({ action: 'ambient_devbright', slot: v, value: +el.value ? el.value : 'default' }, g => { g.ambient.targets.forEach(t => { if (String(t.slot) === v) t.bright = +el.value; }); }),
  'amb-rm': async v => { if (await ask('Remove this light?', 'It stops following the music. You can pair it again later.', 'Remove', true)) glow({ action: 'ambient_remove', slot: v }); },
  'amb-scan': () => job('ambient_discover', 'discover', 'Looking for lights, a few seconds.'), 'amb-test': () => job('ambient_test', 'test', 'Red, then green, then blue.'), 'amb-pair': v => { const [k, ip] = v.split(' '); pair(k, ip); }, nop: () => { },
  /* room */
  pickspk: v => { V.sel = v; render(true); }, sidespk: v => { V.sel = v; go('room'); }, ident: async v => { V.ident[v] = clock + 2.4; const d = await post('room', { action: 'identify', unit: v }); if (!d.ok) { V.ident[v] = 0; oops(d); } },
  role: (v, el) => { R.role[v] = el.value; if (el.value === 'custom' && !R.mix[v]) R.mix[v] = [100, 0, 0, 0, 0, 0, 0, 0]; el.blur(); render(true); }, fill: (v, el) => { R.fill[v] = el.value; el.blur(); render(true); },
  mix: (v, el) => { const [id, i] = v.split(' '); (R.mix[id] = R.mix[id] || Array(8).fill(0))[+i] = clamp(parseInt(el.value, 10) || 0, 0, 255); if (exts().d[id]) editExt(); else R.role[id] = 'custom'; setTimeout(render, 250); },
  rname: (v, el) => { R.name = el.value; }, exton: () => { const e = editExt(); e.on = !e.on; render(true); if (e.on && !R.found.length && !Object.keys(e.d).length) A.extscan(); },
  extadd: v => { const e = editExt(); e.d[v].part = 'stereo'; V.sel = v; render(true); $('.sec').scrollTo({ top: 0, behavior: 'smooth' }); }, xpart: (v, el) => { const e = editExt(); e.d[v].part = el.value; if (el.value === 'custom' && !R.mix[v]) R.mix[v] = [100, 100, 0, 0, 0, 0, 0, 0]; if (!el.value) V.sel = ''; el.blur(); render(true); }, xfill: (v, el) => { editExt().d[v].fill = el.value; el.blur(); render(true); },
  xlevel: (v, el) => { editExt().d[v].level = +el.value; render(true); }, xtrim: (v, el) => { editExt().d[v].trim = +el.value; render(true); },
  extscan: async () => { V.busy.scan = 1; V.msg.ext = null; render(true); const d = await api('room', { action: 'scan' }, { ms: 60000 }); V.busy.scan = 0; if (d.ok) { R.found = d.speakers || []; const e = editExt(); R.found.forEach(f => { if (!e.d[f.id]) e.d[f.id] = { part: '', fill: 'auto', trim: 0, level: 0, name: plain(f.name_hex) }; }); if (!R.found.length) V.msg.ext = ['No other AirPlay speakers found.']; } else V.msg.ext = [cap(d.error) + '.', 1]; render(true); },
  roomundo: () => { clearR(); render(true); }, roomapply: saveRoom, dissolve: async () => { if (!await ask('Take this room apart?', 'Every HomePod in it goes back to playing by itself.', 'Take apart', true)) return; const d = await post('room', { action: 'dissolve' }, { ms: 60000 }); if (!d.ok) return oops(d); clearR(); R.hold = Date.now() + 2500; toast('The room is gone.'); setTimeout(() => again('room'), 2600); },
  /* settings */
  scan: async () => { V.busy.wscan = 1; render(true); const d = await post('wifi', { action: 'scan' }, { ms: 25000 }); V.busy.wscan = 0; if (d.ok) V.nets = d.networks; else oops(d); render(true); }, netpick: v => { const [h] = v.split(' '); const f = $('[data-f=join]'); V.netHex = h; f.ssid.value = plain(h); f.psk.focus(); },
  netforget: async v => { const [id, h, c] = v.split(' '); if (!await ask('Forget ' + plain(h) + '?', c === '1' ? 'The HomePod is using this network right now. It goes offline unless another saved network is in range.' : 'It will not join this network by itself any more.', 'Forget', true)) return; change('wifi', Object.assign({ action: 'forget', id, ssid: h }, c === '1' ? { confirm: 'current' } : {}), 'Forgotten.'); },
  ap: async v => { if (v === 'stop' && !await ask('Stop AirPlay?', 'The HomePod disappears from the AirPlay menu.', 'Stop', true)) return; const d = await post('airplay', { action: v }); if (!d.ok) return oops(d); D.airplay.busy = true; render(); await waitJob('airplay', 20); },
  pair: () => change('bluetooth', { action: D.bluetooth.pairing ? 'pair_stop' : 'pair' }), btforget: async v => { const x = D.bluetooth.devices.find(q => q.addr === v); if (await ask('Forget ' + (plain(x.name_hex) || v) + '?', 'It has to pair again before it can play.', 'Forget', true)) change('bluetooth', { action: 'forget', addr: v.replace(/:/g, '-') }, 'Forgotten.'); },
  startvol: (v, el) => { el.blur(); set1({ startup_volume: el.value === 'last' ? 'last' : 30 }); }, startpct: (v, el) => set1({ startup_volume: el.value }), maxvol: (v, el) => set1({ volume_limit: el.value }), idle: (v, el) => { el.blur(); set1({ idle_standby: el.value }); },
  bsnd: () => change('bootsound', { action: 'set', enabled: D.bootsound.enabled ? 'off' : 'on' }, '', 'bootsound'), bsplay: () => change('bootsound', { action: 'play' }), bsreset: () => change('bootsound', { action: 'reset' }, 'Back to the built-in sound.', 'bootsound'), bsfile: (v, el) => { if (el.files[0]) ownSound(el.files[0]); },
  export: doExport, import: (v, el) => { if (el.files[0]) doImport(el.files[0]); },
  keep: async () => { const on = !D.keep.enabled; if (!on && !await ask('Stop keeping settings here?', 'The stored copy is deleted. After a power cut the HomePod starts with the built-in settings.', 'Stop', true)) return; keepDo(on ? 'on' : 'off'); }, keepsave: () => keepDo('save', 'Saved.'), keepreplace: async () => { if (await ask('Delete the crash report?', 'Your settings are kept in its place. Download the report first if you want it.', 'Delete it', true)) keepDo('replace', 'Saved.'); },
  dfu: async (v, el) => { const on = el.value === 'on'; el.blur(); if (on && !await ask('Wait in DFU at every power-up?', 'It will not start audioOS by itself until you switch this back or restore it. Do not pull the power while it is switching.', 'Switch', true)) return render(true); V.busy.dfu = 1; V.busy['d-startup'] = 1; render(true); const d = await post('startup', { action: on ? 'dfu_on' : 'dfu_off' }, { ms: 70000 }); V.busy.dfu = 0; V.busy['d-startup'] = 0; if (d.ok) { D.startup = d; toast(d.dfu === 'on' ? 'It now waits in DFU whenever it gets power.' : 'It starts by itself again.'); } else oops(d); render(true); },
  restart: async v => { const f = v === 'restart_dfu'; if (!await ask(f ? 'Restart into DFU?' : 'Restart this HomePod?', 'Nicotine stops until you boot it again from HomePod Hospital.', 'Restart', true)) return; const d = await post('startup', { action: v }); if (d.ok) toast('Restarting. This page stops answering now.', 6000); else oops(d); },
  amp: v => change('speaker', { action: 'amp', state: v }), svc: async v => { if (v === 'stop' && !await ask('Stop the speaker service?', 'The amplifiers switch off and AirPlay goes silent.', 'Stop', true)) return; const d = await post('speaker', { action: v }); if (!d.ok) return oops(d); D.speaker.busy = true; render(); await waitJob('speaker', 30); },
  log: (v, el) => { V.log = el.value; V.logtext = null; el.blur(); due.logtext = 0; beatNow(); }, logload: () => { V.logtext = null; due.logtext = 0; beatNow(); }, logstats: () => { V.stats = !V.stats; V.logtext = null; due.logtext = 0; beatNow(); }
};
const set1 = p => change('settings', Object.assign({ action: 'set' }, p), 'Saved.', 'settings');
async function keepDo(a, ok) { V.busy.keep = 1; render(true); const d = await post('keep', { action: a }, { ms: 45000 }); V.busy.keep = 0; if (d.ok) { D.keep = d; if (ok) toast(ok); } else oops(d); render(true); }
async function rf(p) { V.busy.rf = 1; const d = await post('roomfix', p, { ms: 30000 }); V.busy.rf = 0; if (d.ok && d.room) S.rf = Object.assign(d.room, { busy: d.busy }); else oops(d); V.sndAt = 0; again('snd'); }
function rfSet() { const v = (a, d) => { const e = $(`[data-a=${a}]`); return e ? e.value : d; }; S.rf.strength = +v('rfs', S.rf.strength); S.rf.bass = +v('rfb', S.rf.bass); rf({ action: 'set', strength: S.rf.strength, bass: S.rf.bass, avoid: S.rf.avoid ? 1 : 0, ...('auto' in S.rf ? { auto: S.rf.auto ? 1 : 0 } : {}) }); }
async function job(a, w, t) { V.msg.amb = [t]; V.ambWatch = w; const d = await post('glow', { action: a }); if (!d.ok) { V.ambWatch = ''; V.msg.amb = [cap(d.error) + '.', 1]; } render(true); setTimeout(() => again('glow'), 1200); }
async function pair(kind, ip) { const t = S.glow.ambient.targets, slot = [1, 2, 3, 4].find(s => !t.some(x => x.slot === s)); V.msg.amb = ['Pairing.']; V.ambWatch = 'pair'; const d = await post('glow', { action: 'ambient_pair', kind, ip, slot }); if (!d.ok) { V.ambWatch = ''; V.msg.amb = [cap(d.error) + '.', 1]; } render(true); setTimeout(() => again('glow'), 1200); }
function clearR() { R.role = {}; R.fill = {}; R.mix = {}; R.name = null; R.ext = null; }
async function saveRoom() {
  const st = S.room, mem = pods().map(p => [p.id, wire(p.id, p.part), p.fill]).filter(m => m[1]), e = exts(), dst = Object.keys(e.d).filter(k => e.d[k].part).map(k => [k, wire(k, e.d[k].part), e.d[k]]), on = e.on && dst.length > 0;
  if (mem.length < 2 && !on) return toast('Give at least two HomePods something to play first.'); if (!mem.some(m => m[0] === st.unit)) return toast('The HomePod you are on has to be part of the room. Open the page of one that is.', 5000);
  const all = mem.concat(on ? dst : []), pr = { fp: ['fl', 'fr'], sp: ['sl', 'sr'], hp: ['hl', 'hr'] };
  if (!all.some(m => ['stereo', 'mono', 'left', 'right'].includes(m[1]))) { const lost = CHN.filter((n, i) => !all.some(m => m[1] === CH[i] || (pr[m[1]] || []).includes(CH[i]) || (isMix(m[1]) && unmix(m[1])[i] > 0))); if (lost.length && !await ask('Some channels have no speaker', 'Nothing plays ' + lost.join(', ') + ', so sound mixed there will not be heard.', 'Save anyway')) return; }
  const num = v => (v < 0 ? 'n' : '') + Math.abs(v), name = (R.name !== null ? R.name : st.room ? plain(st.room_name_hex) : '').trim() || 'Room'; V.busy.room = 1; render(true);
  const d = await post('room', { action: 'push', name: toHex(name).slice(0, 120), members: mem.map(m => m[0] + '-' + m[1]).join('.'), stereo: mem.filter(m => single(m[1]) && m[2] !== 'auto').map(m => m[0] + '-' + m[2]).join('.'), ext: e.on ? 'on' : 'off', dests: dst.map(x => [x[0], x[1], num(x[2].trim), num(x[2].level), toHex(x[2].name).slice(0, 160), single(x[1]) ? x[2].fill : 'auto'].join('-')).join('.') }, { ms: 60000 });
  V.busy.room = 0; if (!d.ok) { oops(d); return render(true); }
  const miss = Object.keys(d.pushed || {}).filter(u => !d.pushed[u]); setTimeout(() => { clearR(); again('room'); }, 3500); R.hold = Date.now() + 3000; toast(miss.length ? 'Saved, but ' + miss.join(', ') + ' did not answer. Save again when it is back.' : 'Saved. The room is ready in a few seconds.', 5000); render(true);
}
async function join(f) {
  const typed = f.ssid.value, h = V.netHex && plain(V.netHex) === typed ? V.netHex : toHex(typed), psk = f.psk.value, say = (t, bad) => { V.msg.join = [t, bad]; render(true); };
  if (!h) return say('Type a network name.', 1); if (h.length > 64) return say('That name is too long.', 1);
  if (psk) { if (psk.length === 64 ? !/^[0-9a-fA-F]{64}$/.test(psk) : !/^[\x20-\x7e]{8,63}$/.test(psk)) return say('The password must be 8 to 63 letters, digits or symbols.', 1); } else if (!await ask('Join ' + typed + ' without a password?', 'Only do this for an open network.', 'Join')) return;
  V.busy.join = 1; say('Joining.'); const d = await post('wifi', Object.assign({ action: 'join', ssid: h }, psk ? { psk: toHex(psk) } : {})); if (!d.ok) { V.busy.join = 0; return say(cap(d.error) + '.', 1); }
  let r = null, lost = 0; for (let i = 0; i < 30 && !r; i++) { await sleep(2000); const s = await get('wifi', 'status'); if (!s.ok) lost++; else { D.wifi = s; if (s.join && s.join.state !== 'pending') r = s; } }
  V.busy.join = 0; if (!r) return say(lost ? 'The HomePod stopped answering. If it joined the new network it has a new address; if not, it goes back within 30 seconds.' : 'No result yet. Check the network above.', 1);
  if (r.join.state === 'ok') { f = $('[data-f=join]'); if (f) f.reset(); say('Connected to ' + plain(r.join.ssid_hex) + (r.ip ? ' at ' + r.ip : '') + '.'); } else say('Could not join: ' + r.join.detail + '.', 1);
}
async function rename(f) {
  const n = f.name.value, b = new TextEncoder().encode(n).length, bad = !b ? 'Type a name.' : b > 63 ? 'That name is too long.' : /["'\\$\u0000-\u001f\u007f]/.test(n) ? 'Leave out quotes, backslashes and dollar signs.' : n !== n.trim() ? 'Remove the space at the start or end.' : '';
  if (bad) { V.msg.rename = [bad, 1]; return render(true); } const d = await post('airplay', { action: 'rename', name: toHex(n) }); if (!d.ok) { V.msg.rename = [cap(d.error) + '.', 1]; return render(true); }
  V.msg.rename = [d.unchanged ? 'It already has that name.' : d.restarting ? 'Renamed. AirPlay is restarting.' : 'Renamed.']; document.activeElement.blur(); render(true); if (d.restarting) { await waitJob('airplay', 20); V.msg.rename = ['Renamed.']; render(true); }
}
async function doExport() {
  V.busy.exp = 1; V.msg.cfg = null; render(true); try { const r = await fetch('/cgi-bin/config.cgi?action=export', { cache: 'no-store' }), b = await r.blob(); if (/json/.test(r.headers.get('Content-Type') || '')) throw JSON.parse(await b.text()).error; const m = /filename="([^"]+)"/.exec(r.headers.get('Content-Disposition') || ''), a = document.createElement('a'); a.href = URL.createObjectURL(b); a.download = m ? m[1] : 'homepod-config.tar.gz'; document.body.appendChild(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(a.href), 60000); V.msg.cfg = ['Backup downloaded. Keep it private, it holds your WiFi key.']; } catch (e) { V.msg.cfg = [typeof e === 'string' ? cap(e) + '.' : 'The HomePod did not send the backup.', 1]; }
  V.busy.exp = 0; again('config'); render(true);
}
async function doImport(f) {
  if (f.size < 20 || f.size > 6291456) { V.msg.cfg = ['That file is not a HomePod backup.', 1]; return render(true); } if (!await ask('Restore ' + f.name + '?', 'The settings in the file replace the ones on the HomePod. WiFi and Bluetooth may drop for a few seconds.', 'Restore')) return;
  V.busy.imp = 1; V.report = ''; V.msg.cfg = ['Restoring. This can take a minute.']; render(true); const b = await get('config', 'info'), t0 = b.ok ? b.last_import_epoch || 0 : 0; let d = await post('config', { action: 'import' }, { body: await f.arrayBuffer(), ms: 170000 });
  if (d.offline) { V.msg.cfg = ['Lost contact, checking how it went.']; render(true); d = null; for (let i = 0; i < 30 && !d; i++) { await sleep(3000); const s = await get('config', 'info'); if (s.ok && !s.busy && (s.last_import_epoch || 0) > t0) d = { ok: s.last_import_result !== 'refused', partial: s.last_import_result === 'partial', output_hex: s.last_output_hex, error: 'the backup was refused' }; } }
  V.busy.imp = 0; if (!d) V.msg.cfg = ['No answer. Reload this page to see whether it went through.', 1]; else { V.report = report(d.output_hex); V.msg.cfg = d.ok ? [d.partial ? 'Restored, but one part did not go through.' : 'Everything is restored.'] : ['Nothing was changed: ' + d.error + '.', 1]; } again('config', 'keep'); render(true);
}
async function ownSound(f) {                    // any audio file -> 16 bit stereo 48 kHz WAV
  const say = (t, b) => { V.msg.bs = [t, b]; render(true); }; say('Getting it ready.');
  try {
    const C = window.OfflineAudioContext || window.webkitOfflineAudioContext, buf = await new C(2, 48000, 48000).decodeAudioData(await f.arrayBuffer()), mx = D.bootsound.max_seconds; if (buf.duration > mx) return say('That is ' + Math.round(buf.duration) + ' seconds long. The limit is ' + mx + '.', 1);
    const n = Math.ceil(buf.duration * 48000), o = new C(2, n, 48000), src = o.createBufferSource(); src.buffer = buf; src.connect(o.destination); src.start(); const out = await o.startRendering(), l = out.getChannelData(0), r = out.getChannelData(1), v = new DataView(new ArrayBuffer(44 + n * 4)), s = (p, t) => { for (let i = 0; i < 4; i++) v.setUint8(p + i, t.charCodeAt(i)); };
    s(0, 'RIFF'); v.setUint32(4, 36 + n * 4, true); s(8, 'WAVE'); s(12, 'fmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 2, true); v.setUint32(24, 48000, true); v.setUint32(28, 192000, true); v.setUint16(32, 4, true); v.setUint16(34, 16, true); s(36, 'data'); v.setUint32(40, n * 4, true); for (let i = 0; i < n; i++) { v.setInt16(44 + i * 4, clamp(l[i], -1, 1) * 32767, true); v.setInt16(46 + i * 4, clamp(r[i], -1, 1) * 32767, true); }
    const d = await post('bootsound', { action: 'upload' }, { body: v.buffer, ms: 60000 }); if (!d.ok) return say(cap(d.error) + '.', 1); D.bootsound = d; say('It plays the next time the HomePod starts.');
  } catch (e) { say('This browser cannot read that file.', 1); }
}
async function run(f) { const c = f.cmd.value.trim(); if (!c) return; f.cmd.value = ''; const out = t => { V.term = ((V.term || '') + t).slice(-200000); const e = $('#tout'); if (e) { e.textContent = V.term; e.scrollTop = 1e6; } }; if (c === 'clear') { V.term = ''; return out(''); } out('# ' + c + '\n'); const d = await post('exec', { cmd: toHex(c) }); const r = d.ok ? fromHex(d.output_hex) : cap(d.error) + '.'; out(r + (r && !r.endsWith('\n') ? '\n' : '')); }
const FORMS = { join, rename, term: run, 'amb-add': f => { const ip = f.ip.value.trim(); if (!/^(\d{1,3}\.){3}\d{1,3}$/.test(ip)) { V.msg.amb = ['Type an address like 192.168.1.50.', 1]; return render(true); } pair($('select', f).value, ip); f.reset(); } };

/* ---------- wiring ---------- */
function go(to) { if (location.hash.slice(1) === to) route(); else location.hash = to; }
function route() { if (V.drag) V.drag = ''; const [t, s] = location.hash.slice(1).split('/'); S.tab = TABS.some(x => x[0] === t) ? t : 'play'; S.sub = S.tab === 'settings' && Q[s] ? s : ''; if (S.tab === 'settings' && !S.sub && innerWidth > 820) S.sub = 'wifi'; if (S.sub === 'logs') { V.logtext = null; due.logtext = 0; } if (S.tab === 'sound') due.snd = 0; if (S.tab === 'lights') due.glow = 0; if (S.tab === 'room') due.room = 0; V.msg = V.busy.join || V.busy.imp ? V.msg : {}; if (document.activeElement && document.activeElement.closest('#view')) document.activeElement.blur(); render(true); beatNow(); }
const ang = (e, c) => { const r = c.getBoundingClientRect(); return norm(Math.atan2(e.clientX - r.left - r.width / 2, -(e.clientY - r.top - r.height / 2 - 6)) * 180 / Math.PI); };
const snap = f => V.fine ? norm(f) : norm(Math.round(norm(f) / SND_STEP) * SND_STEP);
function eqAt(e, c) { const r = c.getBoundingClientRect(), x = e.clientX - r.left, y = e.clientY - r.top; let b = 0, bd = 1e9; if (V.drag === 'eq') b = V.eqi; else SND_HZ.forEach((h, i) => { const q = Math.abs(eqX(h, r.width) - x); if (q < bd) { bd = q; b = i; } }); V.eqi = b; V.gains[b] = Math.round(clamp(EQ.top - (y - EQ.t) / (r.height - EQ.t - EQ.b) * (EQ.top - EQ.bot), -12, 6) * 2) / 2; if (Math.abs(V.gains[b]) < .6) V.gains[b] = 0; V.shown[b] = V.gains[b]; }
document.addEventListener('click', e => {
  const g = e.target.closest('[data-go]'); if (g) { e.preventDefault(); return go(g.dataset.go); }
  const b = e.target.closest('button[data-a]'); if (b && !b.disabled && A[b.dataset.a]) A[b.dataset.a](b.dataset.v, b);
});
document.addEventListener('input', e => {
  const el = e.target; if (el.type !== 'range' || !el.dataset.a) return; const a = el.dataset.a, v = +el.value; el.style.setProperty('--p', (100 * (v - el.min) / (el.max - el.min)).toFixed(1) + '%');
  if (a === 'vol') { V.volHeld = 1; V.volEl = el; V.vol = v; return small(); } V.drag = 'range';
  const t = $(`[data-t="${CSS.escape(a + (el.dataset.v || ''))}"]`), F = { amb: v => sndDb(v) + ' dB', rfb: v => sndDb(v) + ' dB', sync: v => v + ' ms', xtrim: v => (v > 0 ? '+' : '') + v + ' ms', xlevel: v => (v > 0 ? '+' : '') + v, stagedeg: v => v + '\u00b0', 'amb-restore': secs, 'amb-idle': secs, 'amb-dev': v => v ? v + '%' : 'Same' }; if (t) t.textContent = (F[a] || (v => v + '%'))(v);
  if (a === 'bright' && S.glow) S.glow.brightness = v; if (a === 'amb' && S.snd) S.snd.ambient_db = v; if (a === 'stagedeg') S.snd.stage_deg = v;
});
document.addEventListener('change', e => { const el = e.target, a = el.dataset.a; if (!a) return; V.drag = ''; if (a === 'vol') return setVol(+el.value, el); if (A[a] && (el.tagName === 'SELECT' || el.tagName === 'INPUT')) A[a](el.dataset.v, el); if (el.type === 'file') el.value = ''; });
document.addEventListener('input', e => { if (e.target.id === 'rname') { R.name = e.target.value; if (!$('.apply')) { const p = e.target.selectionStart; render(true); const n = $('#rname'); n.focus(); n.setSelectionRange(p, p); } } });
document.addEventListener('submit', e => { e.preventDefault(); const f = FORMS[e.target.dataset.f]; if (f) f(e.target); });
const lift = () => setTimeout(() => { V.press = 0; if (V.late) render(); }, 80);      // whatever changed meanwhile shows now, not at the next refresh
document.addEventListener('click', () => { V.press = 0; }, true);
document.addEventListener('pointerdown', () => { V.press = 1; }, true); document.addEventListener('pointerup', lift, true); document.addEventListener('pointercancel', lift, true); addEventListener('blur', lift);
document.addEventListener('pointerdown', e => {
  if (e.button || !e.target.dataset) return; const c = e.target, k = c.dataset.draw; if ((k !== 'eq' && k !== 'stage') || !S.snd) return; e.preventDefault(); c.setPointerCapture(e.pointerId); if (k === 'stage') c.focus({ preventScroll: true });
  const keep = headOn(); if (k === 'eq') { if (V.foreign) { V.foreign = null; } eqAt(e, c); } V.drag = k; if (k === 'stage') V.front = snap(toScreen(ang(e, c)));
  const mv = ev => { if (k === 'eq') eqAt(ev, c); else V.front = snap(toScreen(ang(ev, c))); }, end = () => { c.removeEventListener('pointermove', mv); c.removeEventListener('pointerup', end); c.removeEventListener('pointercancel', end); V.drag = ''; V.eqi = -1; if (k === 'eq') sendEq(keep); else sendFront(); render(); };
  c.addEventListener('pointermove', mv); c.addEventListener('pointerup', end); c.addEventListener('pointercancel', end);
});
const onRing = e => { const c = e.target, r = c.getBoundingClientRect(); return ringAt(e.clientX - r.left, e.clientY - r.top, r.width, r.height); };
document.addEventListener('pointermove', e => { const on = e.target.dataset && e.target.dataset.draw === 'ring' && e.pointerType === 'mouse'; RING.hover = on ? onRing(e) : -1; if (on) e.target.style.cursor = RING.hover < 0 ? 'default' : 'pointer'; });
document.addEventListener('click', e => { if (e.target.dataset && e.target.dataset.draw === 'ring') { const k = onRing(e); if (k >= 0) A.alone(String(k)); } });
const sendFront = () => { let v = Math.round(norm(V.front) * 10) / 10; if (v >= 360) v = 0; S.snd.front_deg = v; sound([['front_deg', sndNum(v)]]); };
document.addEventListener('keydown', e => {
  const t = e.target; if (t.dataset && t.dataset.draw === 'stage' && /^Arrow/.test(e.key)) { e.preventDefault(); const s = (e.key === 'ArrowRight' || e.key === 'ArrowDown' ? -1 : 1) * (V.fine ? 5 : SND_STEP); V.front = snap(V.front + s); clearTimeout(V.ft); V.ft = setTimeout(sendFront, 500); return; }
  if (e.key === ' ' && !/^(INPUT|SELECT|TEXTAREA|BUTTON|A)$/.test(t.tagName) && !$('#ask') && S.np && S.np.can && S.np.can.playpause) { e.preventDefault(); A.tp('playpause'); }
});
document.addEventListener('visibilitychange', () => { meters(); if (!document.hidden) { due.np = 0; beatNow(); } });
addEventListener('hashchange', route); addEventListener('resize', () => { if (S.tab === 'settings' && !S.sub && innerWidth > 820) route(); });
sysDark.addEventListener && sysDark.addEventListener('change', () => { theme(); render(true); });
root = $('#app'); theme(); route(); setInterval(beatNow, 1000); requestAnimationFrame(tick);
fetch('/classic.html', { method: 'HEAD' }).then(r => { S.classic = r.ok; render(); }).catch(() => { });
