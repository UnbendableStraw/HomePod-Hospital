/* ---------- Sound Glow, for real ----------
   A line for line port of the pod's own light program (/opt/led/glowd.py: Anim and Fx), with the same 19 LED
   positions, palettes, timing and gamma table. The page either shows the frames the pod is sending to its LEDs
   right now, or runs this same program on the pod's own sound meter. */
const LED_GAMMA = [[0,29,58,87,116,145,174,203,232,262,291,320,349,378,407,436,465,494,523,552,581,610,639,668,697,726,755,784,814,843,872,901,930,959,988,1017,1046,1075,1104,1133,1162,1191,1220,1249,1278,1307,1336,1365,1394,1423,1452,1482,1511,1540,1569,1598,1627,1656,1685,1714,1743,1772,1801,1830,1859,1917,1975,2033,2091,2149,2208,2266,2324,2382,2440,2498,2556,2614,2672,2730,2788,2846,2905,2963,3021,3079,3137,3195,3253,3311,3369,3428,3486,3544,3602,3660,3718,3834,3951,4067,4183,4300,4416,4532,4649,4765,4881,4998,5114,5231,5347,5464,5580,5697,5813,5930,6046,6163,6280,6396,6513,6630,6747,6863,6980,7097,7214,7331,7448,7682,7916,8150,8384,8619,8853,9088,9323,9558,9793,10028,10264,10500,10735,10971,11208,11444,11681,11917,12154,12391,12628,12866,13103,13341,13579,13818,14056,14295,14533,14772,15012,15491,15971,16451,16933,17416,17899,18383,18869,19355,19842,20330,20819,21309,21800,22292,22784,23278,23773,24269,24765,25263,25761,26261,26762,27263,27766,28269,28773,29279,29785,30293,30801,31821,32844,33871,34903,35938,36977,38019,39066,40117,41171,42230,43292,44359,45429,46504,47583,48666,49753,50846,51942,53044,54150,55262,56379,57501,58630,59764,60904,62052,63206,64367,65535],
  [0,32,64,96,128,160,192,224,256,288,320,352,384,416,448,480,512,544,576,608,640,672,704,736,768,800,832,864,896,928,960,992,1024,1056,1088,1120,1152,1184,1216,1248,1280,1312,1344,1376,1408,1440,1472,1504,1536,1568,1600,1632,1664,1696,1728,1760,1792,1824,1856,1888,1920,1952,1984,2016,2048,2112,2176,2240,2304,2368,2432,2496,2560,2624,2688,2752,2816,2880,2944,3008,3072,3136,3200,3264,3328,3392,3456,3520,3584,3648,3712,3776,3840,3904,3968,4032,4096,4224,4352,4480,4608,4736,4864,4992,5120,5248,5376,5504,5632,5760,5888,6016,6144,6272,6400,6528,6656,6784,6912,7040,7168,7296,7424,7552,7680,7808,7936,8064,8192,8448,8704,8960,9216,9472,9728,9984,10240,10496,10752,11008,11264,11520,11776,12032,12288,12544,12800,13056,13312,13568,13824,14080,14336,14592,14848,15104,15360,15616,15872,16128,16384,16896,17408,17920,18432,18944,19456,19968,20480,20992,21504,22016,22528,23040,23552,24064,24576,25088,25600,26112,26624,27136,27648,28160,28672,29184,29696,30208,30720,31232,31744,32256,32768,33792,34816,35840,36864,37888,38912,39936,40960,41984,43008,44032,45056,46080,47104,48128,49152,50176,51200,52224,53248,54272,55296,56320,57344,58368,59392,60416,61440,62464,63488,64512,65535],
  [0,33,67,100,134,167,201,234,268,301,335,368,401,435,468,502,535,569,602,635,669,702,736,769,803,836,869,903,936,970,1003,1037,1070,1103,1137,1170,1204,1237,1270,1304,1337,1371,1404,1437,1471,1504,1538,1571,1604,1638,1671,1705,1738,1771,1805,1838,1871,1905,1938,1972,2005,2038,2072,2105,2138,2205,2272,2339,2405,2472,2539,2605,2672,2739,2805,2872,2939,3005,3072,3139,3205,3272,3339,3405,3472,3539,3605,3672,3738,3805,3872,3938,4005,4071,4138,4204,4271,4404,4537,4670,4803,4936,5069,5202,5335,5468,5601,5734,5867,5999,6132,6265,6398,6530,6663,6796,6929,7061,7194,7326,7459,7591,7724,7857,7989,8121,8254,8386,8519,8783,9048,9313,9577,9841,10106,10370,10634,10898,11162,11425,11689,11953,12216,12480,12743,13006,13269,13532,13795,14058,14321,14584,14846,15109,15371,15634,15896,16158,16420,16682,16944,17467,17991,18513,19036,19558,20079,20601,21122,21642,22162,22682,23202,23721,24240,24758,25276,25794,26311,26828,27344,27861,28376,28892,29407,29922,30436,30950,31464,31977,32490,33002,33515,34538,35560,36580,37599,38616,39632,40647,41660,42672,43682,44690,45698,46703,47708,48711,49712,50712,51710,52707,53703,54697,55690,56681,57671,58659,59646,60631,61615,62597,63578,64558,65535]];
const LED = (() => {
  const X = [0xc7e7, 0xe238, 0xe238, 0xc7e7, 0x9a51, 0x65af, 0x3819, 0x1dc8, 0x1dc8, 0x3819, 0x65af, 0x9a51, 0x9a51, 0xb4a2, 0x9a51, 0x65af, 0x4b5d, 0x65af, 0x8000];
  const Y = [0xc7e7, 0x9a51, 0x65af, 0x3819, 0x1dc8, 0x1dc8, 0x3819, 0x65af, 0x9a51, 0xc7e7, 0xe238, 0xe238, 0xad95, 0x8000, 0x526b, 0x526b, 0x8000, 0xad95, 0x8000];
  const R = Math.hypot(X[0] - 0x8000, Y[0] - 0x8000), x = X.map(v => (v - 0x8000) / R), y = Y.map(v => (v - 0x8000) / R);
  const mod = (a, n) => ((a % n) + n) % n, frac = x.map((v, i) => mod(Math.atan2(y[i], v), TAU) / TAU), rank = {};
  [...Array(12).keys()].sort((a, b) => frac[a] - frac[b]).forEach((i, n) => { rank[i] = n; });
  /* same tables as Dev.set_level() makes, at full level: 1025 steps per color, 0..1 of full PWM */
  const lut = LED_GAMMA.map(t => { const o = new Float32Array(1025); for (let i = 0; i < 1025; i++) { const q = i / 1024 * 224, k = Math.floor(q); o[i] = Math.floor(t[k] + (t[Math.min(k + 1, 224)] - t[k]) * (q - k)) / 65535; } return o; });
  return { x, y, frac, rank, lut, mod };
})();
const c3 = (...a) => a, GLOW_PAL = {
  nicotine: [c3(1, .25, .1), c3(.1, .35, 1), c3(.7, .1, .9)], aurora: [c3(.1, 1, .45), c3(.05, .55, 1), c3(.55, .2, 1)], sunset: [c3(1, .45, .05), c3(1, .12, .3), c3(.6, .1, .8)],
  ocean: [c3(0, .45, 1), c3(0, .9, .8), c3(.25, .15, .9)], ember: [c3(1, .15, .02), c3(1, .5, .05), c3(.9, .05, .15)], white: [c3(1, .8, .6), c3(1, .9, .8), c3(.9, .75, .6)]
};
const hex3 = h => rgb(h).map(v => v / 255);
function customPal(cols) {
  cols = cols.map(c => c.slice()); if (!cols.length) return GLOW_PAL.nicotine; if (cols.length > 3) return cols;
  if (cols.length === 1) { const c = cols[0], m = Math.max(...c); return [c, c.map(v => Math.min(1, v * .55 + .45 * m)), c.map(v => v * .55)]; }
  while (cols.length < 3) cols.push(cols[cols.length - 1]); return cols;
}
const mix3 = (a, b, t) => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t], clip = x => x < 0 ? 0 : x > 1 ? 1 : x, cd = (a, b) => { const d = Math.abs(a - b) % 1; return d < .5 ? d : 1 - d; };
const FLOOR = 6e-5, FLOOR_BAND = 4e-5, FLOOR_HIGH = 2.5e-5, exp = Math.exp, sin = Math.sin, cos = Math.cos;
class Anim {
  constructor() {
    this.th = [0, 2.1, 4.2]; this.w = [.23, -.17, .12]; this.ph = [0, 1.7, 3.9]; this.f = [.13, .19, .16]; this.spin = [0, 0, 0]; this.kick = [.9, -.7, .5];
    this.pal = GLOW_PAL.nicotine; this.col = this.pal.map(c => c.slice()); this.target = this.pal.map(c => c.slice()); this.rot = 0; this.resetLevel();
    this.loud = this.low = this.mid = this.high = this.beat = this.master = 0; this.cx = [0, 0, 0]; this.cy = [0, 0, 0]; this.k = [0, 0, 0]; this.amp = [0, 0, 0]; this.key = '';
  }
  resetLevel() { this.ref = FLOOR; this.refl = this.refm = FLOOR_BAND; this.refh = FLOOR_HIGH; }
  palette(cols, snap) { const k = cols.join(';'); if (k !== this.key) { this.key = k; this.pal = cols; this.rot = 0; } this.targets(snap); }
  targets(snap) { const n = this.pal.length, b = n > 3 ? Math.floor(this.rot) % n : 0; for (let k = 0; k < 3; k++) { this.target[k] = this.pal[(b + k) % n].slice(); if (snap) this.col[k] = this.target[k].slice(); } }
  step(dt, active, m) {
    const d = exp(-dt / 10); let r = this.ref * d; this.ref = m.rms > r ? m.rms : Math.max(r, FLOOR); r = this.refl * d; const rl = this.refl = m.low > r ? m.low : Math.max(r, FLOOR_BAND); r = this.refm * d; const rm = this.refm = m.mid > r ? m.mid : Math.max(r, FLOOR_BAND); r = this.refh * d; const rh = this.refh = m.high > r ? m.high : Math.max(r, FLOOR_HIGH);
    const up = 1 - exp(-dt * 22), dn = 1 - exp(-dt * 3.8), go = (k, x) => { this[k] += (x - this[k]) * (x > this[k] ? up : dn); };
    go('loud', m.rms / this.ref); go('low', (m.low / rl) ** 2); go('mid', m.mid / rm); go('high', m.high / rh);
    let b = this.beat - dt * 3.5; if (m.onset > b) { if (m.onset > .3 && b < .15) for (let k = 0; k < 3; k++) this.spin[k] += this.kick[k] * m.onset; b = m.onset; } this.beat = b = b > 0 ? b : 0;
    this.master = active ? Math.min(1, this.master + dt / .8) : Math.max(0, this.master - dt / 2.5); const mm = this.master, loud = this.loud, drift = 1 + 1.2 * loud, sd = exp(-dt * 4), env = [this.low, this.mid, this.high];
    for (let k = 0; k < 3; k++) {
      this.spin[k] *= sd; this.th[k] = LED.mod(this.th[k] + dt * (this.w[k] * drift + this.spin[k]), TAU); this.ph[k] = LED.mod(this.ph[k] + dt * this.f[k], TAU);
      const rho = .55 + .25 * sin(this.ph[k]); this.cx[k] = rho * cos(this.th[k]); this.cy[k] = rho * sin(this.th[k]); const e = env[k], s = k ? .46 * (.9 + .25 * e) : .5 * (.85 + .45 * e + .2 * b);
      this.k[k] = 1 / (2 * s * s); let a = .3 + .7 * (.35 * loud + .65 * e); if (!k) a += .15 * b; this.amp[k] = mm * Math.min(1, a);
    }
    if (this.pal.length > 3) { const o = Math.floor(this.rot); this.rot += dt / 6; if (Math.floor(this.rot) !== o) this.targets(); }
    const g = 1 - exp(-dt * 2); for (let k = 0; k < 3; k++) for (let j = 0; j < 3; j++) this.col[k][j] += (this.target[k][j] - this.col[k][j]) * g;
  }
  render(v) {
    for (let i = 0; i < 19; i++) { let R = 0, G = 0, B = 0; for (let k = 0; k < 3; k++) { const dx = LED.x[i] - this.cx[k], dy = LED.y[i] - this.cy[k], u = Math.floor((dx * dx + dy * dy) * this.k[k] * 256 / 6) * 6 / 256, w = u < 6 ? exp(-u) * this.amp[k] : 0, c = this.col[k]; R += w * c[0]; G += w * c[1]; B += w * c[2]; } led(v, i, [R, G, B], 1); }
  }
}
function led(v, i, c, a) { for (let j = 0; j < 3; j++) v[3 * i + j] = LED.lut[j][Math.floor(clip(c[j] * a) * 1024)]; }
class Fx {
  constructor(rnd) { this.sp = Array(19).fill(0); this.sc = Array(19).fill(0); this.rnd = rnd || Math.random; this.ang = 0; this.clock = 0; this.prev = 0; this.hit = -9; this.rip = []; this.fl = 0; this.fi = 0; }
  beatHit(a) { const b = a.beat, h = b > .3 && b > this.prev + .05 && this.clock - this.hit >= .34; this.prev = b; if (h) this.hit = this.clock; return h; }
  dots(n) { return Math.floor(n) + (this.rnd() < n - Math.floor(n) ? 1 : 0); }
  mode(name, a, v, dt) {
    const [c0, c1, c2] = a.col, m = a.master, loud = clip(a.loud), F = LED.frac; this.clock += dt;
    if (name === 'pulse') { const q = m * (.18 + .82 * clip(loud * 1.1 + .25 * a.beat)), c = mix3(c0, c1, clip(a.high)); for (let i = 0; i < 18; i++) led(v, i, c, q); led(v, 18, c2, Math.min(1, q * 1.2)); }
    else if (name === 'meter') { const lit = clip(loud * 1.25) * 12; for (let i = 0; i < 12; i++) { const r = LED.rank[i], t = r / 11; led(v, i, t < .5 ? mix3(c0, c1, t * 2) : mix3(c1, c2, t * 2 - 1), m * (.05 + .95 * clip(lit - r))); } const e = clip(a.mid * 1.2); for (let i = 12; i < 18; i++) led(v, i, c1, m * (.06 + .94 * e)); led(v, 18, c2, m * (.06 + .94 * clip(a.low + .4 * a.beat))); }
    else if (name === 'bands') { for (let i = 0; i < 12; i++) led(v, i, c0, m * (.08 + .92 * clip(a.low))); for (let i = 12; i < 18; i++) led(v, i, c1, m * (.08 + .92 * clip(a.mid))); led(v, 18, c2, m * (.08 + .92 * clip(a.high))); }
    else if (name === 'sparkle') { for (let n = this.dots(dt * (2 + 14 * loud + 30 * a.beat)); n > 0; n--) { const i = Math.floor(this.rnd() * 19); this.sp[i] = 1; this.sc[i] = Math.floor(this.rnd() * 3); } const d = exp(-dt * 4.5); for (let i = 0; i < 19; i++) { this.sp[i] *= d; led(v, i, a.col[this.sc[i]], m * (.04 + .96 * this.sp[i])); } }
    else if (name === 'spin') {
      this.ang = LED.mod(this.ang + dt * (.06 + .55 * loud + .9 * a.beat), 1); const g = .35 + .65 * loud;
      for (let i = 0; i < 12; i++) { const d = LED.mod(this.ang - F[i], 1), w = exp(-d * 6), w2 = .6 * exp(-LED.mod(this.ang + .5 - F[i], 1) * 6); led(v, i, mix3(c0, c1, clip(d * 2.5)), m * (.04 + .96 * Math.max(w, w2) * g)); }
      const h = LED.mod(-this.ang * 1.5, 1), e = .3 + .7 * clip(a.mid); for (let i = 12; i < 18; i++) led(v, i, mix3(c2, c1, clip(a.high)), m * (.05 + .95 * exp(-LED.mod(h - F[i], 1) * 4) * e)); led(v, 18, c1, m * (.06 + .94 * clip(a.low + .4 * a.beat)));
    } else if (name === 'ripple') {
      if (this.beatHit(a) && this.rip.length < 4) this.rip.push(0); this.rip = this.rip.filter(x => x < 1).map(x => x + dt); let e0 = 0, e1 = 0, e2 = 0;
      this.rip.forEach(x => { e0 += exp(-((x / .13) ** 2)); e1 += exp(-(((x - .16) / .13) ** 2)); e2 += exp(-(((x - .34) / .15) ** 2)); }); const b = .04 + .12 * loud;
      for (let i = 0; i < 12; i++) led(v, i, c0, m * (b + (1 - b) * clip(e2))); for (let i = 12; i < 18; i++) led(v, i, c1, m * (b + (1 - b) * clip(e1))); led(v, 18, c2, m * (b + (1 - b) * clip(e0)));
    } else if (name === 'spectrum') {
      const lo = clip(a.low), mi = clip(a.mid), hi = clip(a.high); for (let i = 0; i < 18; i++) { const wl = clip(1 - cd(F[i], 1 / 6) * 5), wm = clip(1 - cd(F[i], .5) * 5), wh = clip(1 - cd(F[i], 5 / 6) * 5), t = wl + wm + wh || 1; led(v, i, [0, 1, 2].map(j => (c0[j] * wl + c1[j] * wm + c2[j] * wh) / t), m * (.05 + .95 * clip(wl * lo + wm * mi + wh * hi) * (i < 12 ? 1 : .8))); }
      led(v, 18, mix3(c0, c2, hi), m * (.06 + .94 * loud));
    } else if (name === 'flash') { if (this.beatHit(a)) { this.fl = 1; this.fi = (this.fi + 1) % 3; } this.fl *= exp(-dt * 5); for (let i = 0; i < 19; i++) led(v, i, a.col[this.fi], m * (.04 + .14 * loud + .82 * this.fl)); }
    else a.render(v);
  }
  effect(name, t, dt, a, v) {
    const C = a.col, [c0, c1, c2] = C, m = a.master, F = LED.frac, all = (c, q) => { for (let i = 0; i < 19; i++) led(v, i, c, q); };
    switch (name) {
      case 'breathe': { const x = .5 - .5 * cos(TAU * t / 5); all(mix3(c0, c1, x), m * (.12 + .88 * x)); break; }
      case 'rainbow': for (let i = 0; i < 19; i++) { const h = LED.mod(F[i] + t * .07, 1) * 6, k = Math.floor(h), f = h - k; led(v, i, [[1, f, 0], [1 - f, 1, 0], [0, 1, f], [0, 1 - f, 1], [f, 0, 1], [1, 0, 1 - f]][k % 6], m * .8); } break;
      case 'comet': { const h = LED.mod(t * .18, 1), h2 = LED.mod(-t * .12, 1); for (let i = 0; i < 12; i++) { const d = LED.mod(h - F[i], 1); led(v, i, mix3(c0, c1, clip(d * 3)), m * (.03 + .97 * exp(-d * 9))); } for (let i = 12; i < 18; i++) led(v, i, c2, m * (.03 + .6 * exp(-LED.mod(F[i] - h2, 1) * 5))); led(v, 18, c1, m * (.25 + .2 * sin(t * 2))); break; }
      case 'fire': for (let i = 0; i < 19; i++) { const n = .5 + .5 * (.5 * sin(t * 7.3 + i * 1.7) + .3 * sin(t * 12.1 + i * 4.1) + .2 * sin(t * 3.3 + i * 2.3)); let h = clip(n) ** 1.5; if (i >= 12) h = Math.min(1, h * 1.25); led(v, i, [1, .35 * h ** 1.6, .02 * h ** 3], m * .95 * (.1 + .9 * h)); } break;
      case 'twinkle': { for (let n = this.dots(dt * 5); n > 0; n--) { const i = Math.floor(this.rnd() * 19); if (this.sp[i] <= 0) { this.sp[i] = 1; this.sc[i] = Math.floor(this.rnd() * 3); } } for (let i = 0; i < 19; i++) { let q = 0; if (this.sp[i] > 0) { q = sin(Math.PI * (1 - this.sp[i])); this.sp[i] = Math.max(0, this.sp[i] - dt / 1.4); } led(v, i, C[this.sc[i]], m * (.05 + .95 * q)); } break; }
      case 'wave': for (let i = 0; i < 19; i++) { const q = F[i] * TAU, r = i < 12 ? 0 : i < 18 ? .8 : 1.6, s1 = .5 + .5 * sin(2 * q - t * .9 + r), s2 = .5 + .5 * sin(q + t * .5); led(v, i, mix3(mix3(c0, c1, s1), c2, .5 * s2), m * (.3 + .7 * s2)); } break;
      case 'heartbeat': { const p = (t % 1.25) / 1.25, e = clip(exp(-(((p - .08) / .05) ** 2)) + .7 * exp(-(((p - .26) / .06) ** 2))); all(mix3(c0, c1, e), m * (.06 + .94 * e)); break; }
      case 'chase': { for (let i = 0; i < 12; i++) { let T = 0; const s = [0, 0, 0]; for (let k = 0; k < 3; k++) { const w = exp(-((cd(F[i], (t * .16 + k / 3) % 1) / .055) ** 2)); T += w; for (let j = 0; j < 3; j++) s[j] += C[k][j] * w; } led(v, i, T > 1e-6 ? s.map(x => x / T) : c0, m * (.03 + .97 * Math.min(1, T))); } const h = LED.mod(-t * .22, 1); for (let i = 12; i < 18; i++) led(v, i, c1, m * (.04 + .9 * Math.max(exp(-((cd(F[i], h) / .12) ** 2)), exp(-((cd(F[i], (h + .5) % 1) / .12) ** 2))))); led(v, 18, c2, m * (.35 + .25 * sin(t * 1.5))); break; }
      case 'ripples': { const p = t % 2.6, k = Math.floor(t / 2.6) % 3, e0 = exp(-((p / .22) ** 2)), e1 = exp(-(((p - .35) / .22) ** 2)), e2 = exp(-(((p - .75) / .25) ** 2)); for (let i = 0; i < 12; i++) led(v, i, C[k], m * (.04 + .96 * e2)); for (let i = 12; i < 18; i++) led(v, i, C[(k + 1) % 3], m * (.04 + .96 * e1)); led(v, 18, C[(k + 2) % 3], m * (.04 + .96 * e0)); break; }
      case 'candle': { const n = clip(.5 + .5 * (.5 * sin(t * 5.1) + .3 * sin(t * 8.3 + 1) + .2 * sin(t * 2.3 + 2))); for (let i = 0; i < 19; i++) { const q = clip(n + .12 * sin(t * 6.7 + i * 2.1)); led(v, i, [1, .42 + .12 * q, .05 * q], m * (i === 18 ? 1 : i >= 12 ? .85 : .6) * (.35 + .55 * q)); } break; }
      case 'scanner': { const p = .5 - .5 * cos(TAU * t / 3), c = mix3(c0, c1, p); for (let i = 0; i < 19; i++) led(v, i, c, m * (.03 + .97 * exp(-(((LED.x[i] + 1 - 2 * p) / .3) ** 2)))); break; }
      case 'gradient': for (let i = 0; i < 19; i++) { const x = ((F[i] + t * .04) % 1) * 3, k = Math.floor(x); let f = x - k; f = f * f * (3 - 2 * f); led(v, i, mix3(C[k % 3], C[(k + 1) % 3], f), m * (i === 18 ? .7 : .85)); } break;
      case 'lava': { const bx = [.62 * sin(t * .31), .62 * sin(t * .23 + 2.1), .62 * sin(t * .37 + 4.2)], by = [.62 * cos(t * .27 + 1), .62 * cos(t * .19 + 3.3), .62 * cos(t * .33 + 5.5)]; for (let i = 0; i < 19; i++) { const s = [0, 0, 0]; for (let k = 0; k < 3; k++) { const w = exp(-((LED.x[i] - bx[k]) ** 2 + (LED.y[i] - by[k]) ** 2) / .28); for (let j = 0; j < 3; j++) s[j] += C[k][j] * w; } led(v, i, s, m * .9); } break; }
      default: all(c0, m * .9);                    // solid
    }
  }
}
const frameOf = () => new Float32Array(57), DARK = frameOf();

/* the pod's sound meter and LED frames, 30 a second, from glowlive.cgi */
const G = { es: null, m: null, at: 0, frame: null, fat: 0, wait: 3000, timer: 0, none: 0 };
function glowLive(want) {
  if (!want) { if (G.es) { G.es.close(); G.es = null; } clearTimeout(G.timer); G.timer = 0; return; }
  if (G.es || G.timer || G.none) return;
  const es = G.es = new EventSource('/cgi-bin/glowlive.cgi'); let got = 0;
  es.onmessage = e => {
    got = 1; G.wait = 3000; const p = e.data.split(' '), t = performance.now(); if (p[0] !== '-') { G.m = { playing: p[0] === '1', rms: +p[1], low: +p[2], mid: +p[3], high: +p[4], onset: +p[5] }; G.at = t; }
    if (p[6] && p[6].length === 236) { const f = G.frame || (G.frame = frameOf()), lv = G.level || 1; for (let i = 0; i < 57; i++) f[i] = parseInt(p[6].substr(8 + 4 * i, 4), 16) / 65535 / lv; G.icons = Math.max(parseInt(p[6].substr(0, 4), 16), parseInt(p[6].substr(4, 4), 16)) / 65535; G.fat = t; }
  };
  es.onerror = () => { es.close(); if (G.es !== es) return; G.es = null; if (!got && ++G.miss > 2) { G.none = 1; meters(); return; } G.timer = setTimeout(() => { G.timer = 0; meters(); }, G.wait); G.wait = Math.min(60000, G.wait * 2); };
}
G.miss = 0;
/* ---------- running it ---------- */
const ENG = { a: new Anim(), fx: new Fx(), v: frameOf(), show: DARK, demo: new Anim(), tiles: {}, acc: 0, t: 0, icons: 0 };
const isFx = n => n in EFFECTS;
function podPalette() { const d = S.glow || {}; if (d.palette === 'custom') return customPal(V.colors.map(hex3)); if (d.palette && d.palette !== 'auto') return GLOW_PAL[d.palette] || GLOW_PAL.nicotine; if (live() && d.colors && d.colors.length === 3 && d.source && d.source !== 'default') return d.colors.map(hex3); return coverUrl() ? PAL.map(hex3) : GLOW_PAL.nicotine; }
function demoMeter(t) { const b = (t % .5) / .5, bar = Math.floor(t / .5) % 4, k = exp(-7 * b) * (bar === 3 ? .75 : 1), h = exp(-10 * ((t * 4) % 1)); return { playing: true, rms: .05 + .11 * k + .02 * sin(t * .9), low: .02 + .2 * k, mid: .045 + .035 * sin(t * 2.1) * sin(t * .7) + .04 * exp(-5 * (((t + .5) % 1))), high: .008 + .03 * h, onset: b < .07 ? .8 * (bar === 3 ? .6 : 1) : 0 }; }
function meterNow() {
  const n = performance.now(); if (G.m && n - G.at < 700) return G.m.playing ? G.m : null;
  if (!playing()) return null; const d = M.d; if (d && d.available !== false && d.in && n - M.at < 1500) { if (!d.playing) return null; const L = x => Math.pow(10, x / 20), tw = L(Math.max(...d.db.slice(1))), lo = L(d.db[0]), on = lo > 1.6 * (M.lo || lo) ? .7 : 0; M.lo = lo; return { rms: L(d.in[0]), low: lo, mid: tw, high: tw * .6, onset: on }; }
  return demoMeter(ENG.t);
}
const QUIET = { rms: 0, low: 0, mid: 0, high: 0, onset: 0 };
function glowStep(dt) {
  ENG.acc += Math.min(dt, .2); if (ENG.acc < 1 / 32) return; const h = ENG.acc; ENG.acc = 0; ENG.t += h;
  const d = S.glow || {}, on = !!(d.available && d.enabled), e = d.effect && d.effect !== 'off' ? d.effect : '', m = meterNow(), a = ENG.a, pal = podPalette(); G.level = LEVEL(d.brightness || 60);
  a.palette(pal); a.step(h, on && !!(m || e), m || QUIET); const v = ENG.v; if (a.master > 0) { if (e) ENG.fx.effect(e, ENG.t, h, a, v); else ENG.fx.mode(d.mode || 'blobs', a, v, h); } else v.fill(0);
  ENG.show = G.frame && performance.now() - G.fat < 4000 && !(V.demoTill > performance.now()) ? on ? G.frame : DARK : v;
  const want = on && d.lights !== false && d.touch === 'on' && a.master > 0 ? 1 : 0; ENG.icons += (want - ENG.icons) * Math.min(1, h * 4);
  if (S.tab === 'lights') {          // the tiles run the same program, on your music if there is any
    const q = ENG.demo; q.palette(pal); q.step(h, true, m || demoMeter(ENG.t)); q.master = 1;
    const vis = $$('canvas[data-draw=tile]'); vis.forEach(c => { const n = c.dataset.m, t = ENG.tiles[n] || (ENG.tiles[n] = { fx: new Fx(), v: frameOf() }); if (isFx(n)) t.fx.effect(n, ENG.t, h, q, t.v); else t.fx.mode(n, q, t.v, h); });
  }
}
const LEVEL = p => Math.min(.4, .4 * (clamp(p, 1, 100) / 100) ** 2);

/* ---------- how 19 LEDs look through the frosted top ---------- */
/* Distances are in units of the outer LED circle, 10.6 mm. A point of light behind the diffuser is 3.35 mm wide (sigma), plus a faint wide glow. */
const SPREAD = .32, NEAR = 1.55, FAR = 1.8, fields = {};      // NEAR: close-ups. FAR: on a HomePod, where it has to be gone before the plus and minus (they start at 1.84)
function weights(n, edge) {
  const key = n + '/' + edge; if (fields[key]) return fields[key]; const w = new Float32Array(n * n * 19); let top = 0;
  for (let y = 0, k = 0; y < n; y++) for (let x = 0; x < n; x++) { const px = ((x + .5) / n * 2 - 1) * edge, py = ((y + .5) / n * 2 - 1) * edge, far = edge > 1.7, sp = far ? .27 : SPREAD, z = clip((1.62 - Math.hypot(px, py)) / .62), fade = far ? z * z * (3 - 2 * z) : 1; let s = 0; for (let i = 0; i < 19; i++, k++) { const q = (px - LED.x[i]) ** 2 + (py - LED.y[i]) ** 2; s += w[k] = fade * (exp(-q / (2 * sp * sp)) + (far ? .03 : .1) * exp(-q / .8)); } top = Math.max(top, s); }
  for (let i = 0; i < w.length; i++) w[i] *= 1.12 / top; return fields[key] = w;
}
/* Every light gets a picture of its own. Safari reads a picture later than it is told to, so one shared by all of them showed the next effect. */
const own = new WeakMap();
function buffer(v, n, edge) {
  let m = own.get(v); if (!m) own.set(v, m = {}); const k = n + '/' + edge; if (m[k]) return m[k];
  const c = document.createElement('canvas'); c.width = c.height = n; const g = c.getContext('2d'); return m[k] = { c, g, im: g.createImageData(n, n), at: -1 };
}
const SRGB = new Uint8ClampedArray(2049); for (let i = 0; i <= 2048; i++) { const x = i / 2048; SRGB[i] = 255 * (x <= .0031308 ? 12.92 * x : 1.055 * Math.pow(x, 1 / 2.4) - .055); }
/* light only, as an image with alpha; br = brightness slider 0..1 */
function field(v, n, br, edge = NEAR) {
  const f = buffer(v, n, edge), d = f.im.data, w = weights(n, edge), ex = 1.25 + 1.25 * br; if (f.at === ENG.t && f.br === br) return f.c; f.at = ENG.t; f.br = br;
  for (let p = 0, k = 0; p < d.length; p += 4) {
    let R = 0, G2 = 0, B = 0; for (let i = 0; i < 19; i++, k++) { const q = w[k]; R += q * v[3 * i]; G2 += q * v[3 * i + 1]; B += q * v[3 * i + 2]; }
    const m0 = Math.max(R, G2, B) * ex, m = 1 - exp(-1.25 * m0), z = m0 > 0 ? m / m0 * ex : 0; R *= z; G2 *= z; B *= z;      // soft shoulder, like an eye or a camera
    if (m < 1e-5) { d[p + 3] = 0; continue; }
    const h = .16 * m * m * m, a = SRGB[Math.min(2048, m * 2048 | 0)], s = 1 / m;        // color at full strength, brightness in alpha, a touch of white where it is hottest
    d[p] = SRGB[Math.min(2048, (R * s + h) * 2048 | 0)]; d[p + 1] = SRGB[Math.min(2048, (G2 * s + h) * 2048 | 0)]; d[p + 2] = SRGB[Math.min(2048, (B * s + h) * 2048 | 0)]; d[p + 3] = Math.max(a, 1);
  }
  f.g.putImageData(f.im, 0, 0); return f.c;
}
const mean = v => { let r = 0, g = 0, b = 0; for (let i = 0; i < 19; i++) { r += v[3 * i]; g += v[3 * i + 1]; b += v[3 * i + 2]; } const m = Math.max(r, g, b, 1e-6), e = x => SRGB[Math.min(2048, x * 2048 | 0)]; return { c: hex([e(r / m), e(g / m), e(b / m)]), a: Math.pow(clip(m / 11), .45) }; };
/* the light seen from right above, close up: for small round pictures of an animation */
function disc(g, x, y, r, v, br) {
  g.save(); g.beginPath(); g.arc(x, y, r, 0, TAU); g.clip(); const b = g.createRadialGradient(x, y - r * .5, r * .1, x, y, r); b.addColorStop(0, '#1b1b1e'); b.addColorStop(1, '#0c0c0e'); g.fillStyle = b; g.fillRect(x - r, y - r, 2 * r, 2 * r);
  g.imageSmoothingEnabled = true; g.imageSmoothingQuality = 'high'; g.drawImage(field(v, r > 60 ? 56 : 30, br), x - r, y - r, 2 * r, 2 * r); g.restore();
}
