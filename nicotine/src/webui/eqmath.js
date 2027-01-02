const SND_STEP = 360 / 7;                 // tweeter k (TDM slot 1..7) sits at (k-1) x SND_STEP from slot 1
const SND_FS = 48000;
const SND_HZ = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
const SND_HZ_LABEL = ['31', '62', '125', '250', '500', '1k', '2k', '4k', '8k', '16k'];
const SND_Q_PEAK = 1.41, SND_Q_SHELF = 0.71;
const SND_PRESETS = [
  ['flat', 'Flat', [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]],
  ['bass_boost', 'Bass boost', [5, 4, 3, 1.5, 0, 0, 0, 0, 0, 0]],
  ['bass_cut', 'Bass cut', [-6, -5, -3, -1.5, 0, 0, 0, 0, 0, 0]],
  ['vocal', 'Vocal', [-2, -2, -1, 0, 1, 2, 3, 2, 0, -1]],
  ['treble', 'Treble lift', [0, 0, 0, 0, 0, 0, 1, 2, 3, 4]],
  ['night', 'Late night', [-8, -6, -4, -2, 0, 0, 1, 1, 0, -1]],
  ['rock', 'Rock', [4, 3, 1.5, -1, -2, -0.5, 1.5, 3, 3.5, 3]],
  ['pop', 'Pop', [-1, 1, 2.5, 3, 2, 0, -1, -1, 0, 0]],
  ['hiphop', 'Hip-hop', [5, 4.5, 2, 0.5, -0.5, 0, 0.5, 0, 1, 1.5]],
  ['electronic', 'Electronic', [4.5, 3.5, 1, 0, -1.5, 0.5, 0, 1.5, 3, 3.5]],
  ['jazz', 'Jazz', [2, 1.5, 0.5, 1, -1, -1, 0, 1, 2, 2.5]],
  ['classical', 'Classical', [3, 2, 1.5, 1, 0, 0, 0, 0.5, 1.5, 2.5]],
  ['acoustic', 'Acoustic', [3, 2.5, 2, 0.5, 1, 1, 1.5, 2, 2.5, 2]],
  ['speech', 'Podcast / speech', [-6, -5, -3, 0, 1.5, 3, 3.5, 2.5, 0, -2]],
  ['warm', 'Warm (softer highs)', [2, 2, 1.5, 1, 0, -1, -2, -3, -4, -5]],
  ['bright', 'Bright', [-2, -1.5, -1, 0, 0, 1, 2, 3.5, 4.5, 5]],
  ['smile', 'Loudness smile', [4, 3, 1, -1, -2, -2, -0.5, 1.5, 3.5, 4.5]],
];
// ---- filter maths: RBJ Audio EQ Cookbook, Q form, as the speaker runs them
function sndBiquad(type, f0, db, q, fs) {
  fs = fs || SND_FS;
  const A = Math.pow(10, db / 40), w0 = 2 * Math.PI * f0 / fs, cw = Math.cos(w0), al = Math.sin(w0) / (2 * q);
  let b0, b1, b2, a0, a1, a2;
  if (type === 'peak') {
    b0 = 1 + al * A; b1 = -2 * cw; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * cw; a2 = 1 - al / A;
  } else {
    const k = 2 * Math.sqrt(A) * al;
    if (type === 'lowshelf') {
      b0 = A * ((A + 1) - (A - 1) * cw + k); b1 = 2 * A * ((A - 1) - (A + 1) * cw); b2 = A * ((A + 1) - (A - 1) * cw - k);
      a0 = (A + 1) + (A - 1) * cw + k; a1 = -2 * ((A - 1) + (A + 1) * cw); a2 = (A + 1) + (A - 1) * cw - k;
    } else {
      b0 = A * ((A + 1) + (A - 1) * cw + k); b1 = -2 * A * ((A - 1) + (A + 1) * cw); b2 = A * ((A + 1) + (A - 1) * cw - k);
      a0 = (A + 1) - (A - 1) * cw + k; a1 = 2 * ((A - 1) - (A + 1) * cw); a2 = (A + 1) - (A - 1) * cw - k;
    }
  }
  return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0];
}
// |H(e^jw)| in dB of normalized coefficients [b0, b1, b2, a1, a2]
// (the cookbook's sin^2 form, which stays accurate at low frequencies where cos(w) is close to 1)
function sndMagDb(c, f, fs) {
  const s = Math.sin(Math.PI * f / (fs || SND_FS)), p = s * s;
  const [b0, b1, b2, a1, a2] = c, bs = b0 + b1 + b2, as = 1 + a1 + a2;
  const num = bs * bs - 4 * (b0 * b1 + 4 * b0 * b2 + b1 * b2) * p + 16 * b0 * b2 * p * p;
  const den = as * as - 4 * (a1 + 4 * a2 + a1 * a2) * p + 16 * a2 * p * p;
  return 10 * Math.log10(num / den);
}
// bands -> function f -> dB of the whole equalizer including the pre-gain
function sndCurve(bands, pre) {
  const cs = (bands || []).filter(b => b && b.db).map(b => sndBiquad(b.type, b.hz, b.db, b.q));
  return f => cs.reduce((s, c) => s + sndMagDb(c, f), pre || 0);
}
function sndResponse(bands, pre, f) { return sndCurve(bands, pre)(f); }
function sndBandType(i) { return i === 0 ? 'lowshelf' : i === 9 ? 'highshelf' : 'peak'; }
function sndBandQ(i) { return i === 0 || i === 9 ? SND_Q_SHELF : SND_Q_PEAK; }
function sndLayout(gains) {
  return gains.map((g, i) => g ? { type: sndBandType(i), hz: SND_HZ[i], db: g, q: sndBandQ(i) } : null);
}
function sndNum(v) { return String(Math.round(v * 10) / 10); }
function sndDb(v) { v = Math.round(v * 10) / 10; return (v > 0 ? '+' : v < 0 ? '−' : '') + Math.abs(v).toFixed(1); }
// Highest point of the combined curve (bands overlap, so it can be above the largest single
// boost), rounded UP to 0.1 dB; the pre-gain that keeps it at or below full scale is minus this.
function sndPeakDb(bands) {
  let m = 0;
  if (!bands.some(b => b && b.db > 0)) return 0;
  const h = sndCurve(bands, 0);
  // DC to half the sample rate: a log grid from 1 Hz, then a closer look around each grid peak
  const N = 800, fr = i => Math.pow(SND_FS / 2, i / N), v = [];
  for (let i = 0; i <= N; i++) v.push(h(fr(i)));
  m = Math.max(h(0), ...v);
  for (let i = 0; i <= N; i++) {
    if ((i > 0 && v[i] < v[i - 1]) || (i < N && v[i] < v[i + 1])) continue;
    const lo = fr(Math.max(0, i - 1)), hi = fr(Math.min(N, i + 1));
    for (let j = 0; j <= 64; j++) m = Math.max(m, h(lo * Math.pow(hi / lo, j / 64)));
  }
  return Math.min(12, Math.ceil(m * 10 - 1e-6) / 10);
}
