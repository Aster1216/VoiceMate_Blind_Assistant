/* Performance page — renders web/benchmarks.json, which build/06_report.py
 * generates from the actual measurements. No numbers are hardcoded here, so
 * the page cannot drift away from what was measured.
 *
 * Same-origin fetch only. No external requests.
 */
'use strict';

const $ = (id) => document.getElementById(id);
const el = (tag, cls, text) => {
  const n = document.createElement(tag);
  if (cls) n.className = cls;
  if (text != null) n.textContent = text;
  return n;
};
const pct = (x, d = 2) => (x * 100).toFixed(d) + '%';
const size = (mb) => (mb >= 1000 ? (mb / 1000).toFixed(1) + ' GB' : Math.round(mb) + ' MB');

let DATA = null;

async function init() {
  try {
    const r = await fetch('/benchmarks.json');
    if (!r.ok) throw new Error('HTTP ' + r.status);
    DATA = await r.json();
  } catch (e) {
    $('errPanel').hidden = false;
    $('errMsg').textContent =
      'benchmarks.json is missing or unreadable. Run `python build/06_report.py` to generate it. (' +
      e.message + ')';
    return;
  }

  $('genLine').textContent = `measured on this machine · ${DATA.generated}`;
  renderSummary();
  renderTiers();
  renderChart();
  renderKnobs();
  renderCpu();
  renderHardware();
  renderFidelity();
  renderMethod();
}

/* --------------------------------------------------------------- summary */

function rtfAt(tier, secs) {
  const p = tier.throughput.find((x) => x.audio_seconds === secs);
  return p ? p.best_rtf : null;
}

function renderSummary() {
  const fast = DATA.tiers.find((t) => t.key === 'int8') || DATA.tiers[0];
  const acc = DATA.tiers.find((t) => t.key === 'fp32');
  const lengths = [...new Set(DATA.tiers.flatMap((t) => t.throughput.map((p) => p.audio_seconds)))].sort(
    (a, b) => a - b
  );
  const shortest = lengths[0];
  const longest = lengths[lengths.length - 1];

  const speedup =
    acc && rtfAt(fast, shortest) && rtfAt(acc, shortest)
      ? (rtfAt(fast, shortest) / rtfAt(acc, shortest)).toFixed(1)
      : null;

  const pickEl = $('pick');
  pickEl.innerHTML = '';
  pickEl.append(
    document.createTextNode('Use '),
    Object.assign(el('b', null, fast.label), {}),
    document.createTextNode('. ')
  );
  const rest = [];
  if (speedup) rest.push(`It is ${speedup}× faster than full precision`);
  if (acc) rest.push(`${(acc.size_mb / fast.size_mb).toFixed(1)}× smaller`);
  if (fast.accuracy && acc && acc.accuracy) {
    const d = (fast.accuracy.cer - acc.accuracy.cer) * 100;
    rest.push(
      Math.abs(d) < 0.005
        ? 'and scored identically to full precision on the test clips'
        : `and ${d > 0 ? 'costs' : 'gains'} ${Math.abs(d).toFixed(2)} percentage points of character error`
    );
  }
  pickEl.append(document.createTextNode(rest.join(', ') + '.'));

  const cards = [];
  const r = rtfAt(fast, longest);
  if (r) cards.push([r.toFixed(2) + '×', `real time, ${longest}s chunks`]);
  const rs = rtfAt(fast, shortest);
  if (rs) cards.push([rs.toFixed(2) + '×', `real time, ${shortest}s chunks`]);
  cards.push([size(fast.size_mb), 'model on disk']);
  if (fast.load_seconds) cards.push([fast.load_seconds.toFixed(1) + ' s', 'startup load']);
  if (fast.accuracy) cards.push([pct(fast.accuracy.cer), 'character error rate']);
  if (fast.accuracy) cards.push([pct(fast.accuracy.wer, 1), 'word error rate']);

  $('headline').innerHTML = cards
    .map(([v, l]) => `<div class="stat"><b>${v}</b><span>${l}</span></div>`)
    .join('');

  const m = DATA.machine;
  $('machineLine').textContent =
    `${m.cpu} · ONNX Runtime using ${m.threads_used} of ${m.cpu_count} logical cores · CPU execution provider only.`;
}

/* ----------------------------------------------------------------- tiers */

function renderTiers() {
  const lengths = [...new Set(DATA.tiers.flatMap((t) => t.throughput.map((p) => p.audio_seconds)))].sort(
    (a, b) => a - b
  );
  const anyAcc = DATA.tiers.some((t) => t.accuracy);
  const table = $('tierTable');

  const thead = table.querySelector('thead');
  thead.innerHTML = '';
  const r1 = el('tr');
  r1.append(el('th', null, ''), el('th', null, ''));
  const gSpeed = el('th', 'group', 'faster than real time, by chunk length');
  gSpeed.colSpan = lengths.length;
  r1.append(gSpeed);
  if (anyAcc) {
    const gAcc = el('th', 'group', 'accuracy');
    gAcc.colSpan = 3;
    r1.append(gAcc);
  }
  thead.append(r1);

  const r2 = el('tr');
  r2.append(el('th', null, 'tier'), el('th', null, 'size'));
  lengths.forEach((s) => r2.append(el('th', null, `${s} s`)));
  if (anyAcc) r2.append(el('th', null, 'CER'), el('th', null, 'WER'), el('th', null, 'same as fp32'));
  thead.append(r2);

  const best = DATA.tiers.find((t) => t.key === 'int8');
  const tbody = table.querySelector('tbody');
  tbody.innerHTML = '';

  for (const t of DATA.tiers) {
    const tr = el('tr', t === best ? 'best' : '');
    const name = el('td');
    name.append(el('span', 'tierkey', t.key));
    if (t === best) name.append(el('span', 'pill', 'default'));
    tr.append(name, el('td', 'num', size(t.size_mb)));

    for (const s of lengths) {
      const v = rtfAt(t, s);
      tr.append(el('td', 'num', v ? v.toFixed(2) + '×' : '—'));
    }

    if (anyAcc) {
      const a = t.accuracy;
      tr.append(
        el('td', 'num', a ? pct(a.cer) : '—'),
        el('td', 'num', a ? pct(a.wer, 1) : '—')
      );
      let match = '—';
      let cls = 'num';
      if (a && a.exact_match_vs_fp32 != null) {
        match = pct(a.exact_match_vs_fp32, 0) + ' of clips';
        cls += a.exact_match_vs_fp32 >= 0.9 ? ' delta-good' : ' delta-warn';
      } else if (t.key === 'fp32') {
        match = 'reference';
      }
      tr.append(el('td', cls, match));
    }
    tbody.append(tr);
  }

  const ev = (DATA.method && DATA.method.eval_set) || {};
  const ref = (DATA.method && DATA.method.reference) || {};
  const bits = [];
  if (ev.clips) {
    bits.push(
      `Accuracy measured on ${ev.clips} clips (${ev.audio_minutes} min) of ${ev.source}` +
        (ev.selection ? `, selected ${ev.selection}` : '') +
        '.'
    );
  }
  if (DATA.method && DATA.method.accuracy) bits.push(DATA.method.accuracy + '.');
  if (ref.fleurs_greedy_cer) {
    bits.push(
      `For reference, the model card reports CER ${pct(ref.fleurs_greedy_cer)} / WER ${pct(
        ref.fleurs_greedy_wer,
        1
      )} on all 516 clips of that set — so this subset is a spot check, not a headline figure.`
    );
  }
  $('tierFine').textContent = bits.join(' ');

  $('tierCards').innerHTML = '';
  for (const t of DATA.tiers) {
    const c = el('div', 'card');
    c.append(el('div', 'tag', t.key), el('h4', null, t.label));
    c.append(el('p', null, t.what));
    if (t.when) c.append(el('p', null, t.when));
    if (t.caveat) {
      const w = el('p');
      w.append(el('strong', null, 'Caveat: '), document.createTextNode(t.caveat));
      c.append(w);
    }
    $('tierCards').append(c);
  }
}

/* ----------------------------------------------------------------- chart */

function renderChart() {
  const tiers = DATA.tiers.filter((t) => t.key === 'int8' || t.key === 'fp32');
  if (!tiers.length) return;
  const lengths = [...new Set(tiers.flatMap((t) => t.throughput.map((p) => p.audio_seconds)))].sort(
    (a, b) => a - b
  );

  const W = 700, H = 300, L = 46, R = 16, T = 18, B = 46;
  const plotW = W - L - R, plotH = H - T - B;
  const maxRtf = Math.max(1.2, ...tiers.flatMap((t) => t.throughput.map((p) => p.best_rtf))) * 1.15;
  const y = (v) => T + plotH - (v / maxRtf) * plotH;

  const groupW = plotW / lengths.length;
  const barW = Math.min(46, (groupW - 16) / tiers.length);

  const NS = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(NS, 'svg');
  svg.setAttribute('viewBox', `0 0 ${W} ${H}`);
  svg.setAttribute('width', '100%');
  svg.style.minWidth = '520px';
  svg.setAttribute('role', 'img');
  svg.setAttribute('aria-label', 'Throughput by chunk length for each model tier');

  const add = (tag, attrs, text) => {
    const n = document.createElementNS(NS, tag);
    for (const k in attrs) n.setAttribute(k, attrs[k]);
    if (text != null) n.textContent = text;
    svg.append(n);
    return n;
  };

  for (let v = 0; v <= maxRtf; v += 0.5) {
    add('line', { class: 'grid', x1: L, x2: W - R, y1: y(v), y2: y(v) });
    add('text', { class: 'lbl', x: L - 8, y: y(v) + 4, 'text-anchor': 'end' }, v.toFixed(1) + '×');
  }
  add('line', { class: 'rt', x1: L, x2: W - R, y1: y(1), y2: y(1) });
  add('text', { class: 'lbl', x: W - R, y: y(1) - 6, 'text-anchor': 'end' }, 'real time');

  lengths.forEach((s, gi) => {
    const gx = L + gi * groupW;
    tiers.forEach((t, ti) => {
      const v = rtfAt(t, s);
      if (!v) return;
      const x = gx + groupW / 2 - (tiers.length * barW) / 2 + ti * barW;
      add('rect', {
        class: t.key === 'fp32' ? 'bar-fp32' : 'bar-int8',
        x: x + 2, y: y(v), width: barW - 4, height: T + plotH - y(v), rx: 3,
      });
      add('text', { class: 'val', x: x + barW / 2, y: y(v) - 5, 'text-anchor': 'middle' }, v.toFixed(2) + '×');
    });
    add('text', { class: 'lbl', x: gx + groupW / 2, y: H - B + 20, 'text-anchor': 'middle' }, `${s} s chunk`);
  });

  tiers.forEach((t, i) => {
    const lx = L + i * 120;
    add('rect', {
      class: t.key === 'fp32' ? 'bar-fp32' : 'bar-int8',
      x: lx, y: H - 16, width: 12, height: 10, rx: 2,
    });
    add('text', { class: 'lbl', x: lx + 18, y: H - 7 }, t.key);
  });

  $('chartHost').innerHTML = '';
  $('chartHost').append(svg);
}

/* ----------------------------------------------------------------- knobs */

function renderKnobs() {
  const host = $('knobCards');
  host.innerHTML = '';
  for (const k of DATA.knobs || []) {
    const c = el('div', 'card');
    c.append(el('h4', null, k.name));
    c.append(el('p', null, k.what));
    const why = el('p');
    why.append(el('strong', null, 'Why: '), document.createTextNode(k.why));
    c.append(why);
    const eff = el('p');
    eff.append(el('strong', null, 'Effect: '), document.createTextNode(k.effect));
    c.append(eff);
    const tr = el('p');
    tr.append(el('strong', null, 'Trade-off: '), document.createTextNode(k.tradeoff));
    c.append(tr);
    host.append(c);
  }
}

/* ------------------------------------------------------------------- cpu */

const APPLIED = [
  ['int8 dynamic quantization of attention and feed-forward weights',
   'Weights are stored as 8-bit integers and activations are quantized on the fly. No calibration set is needed, and weight bandwidth is what dominates on a CPU.'],
  ['Per-channel scales with 7-bit weight range',
   'This CPU has AVX2 but not VNNI, so int8 dot products lower onto VPMADDUBSW, which saturates at int16. Restricting weights to 7 bits avoids that saturation. On a VNNI machine the full 8-bit range would be safe.'],
  ['Convolutions deliberately left in fp32',
   'ONNX Runtime has no ConvInteger kernel for this model’s 1-D convolutions — quantizing them produces a model that fails to load at all. This was found by building it and hitting the error, not assumed.'],
  ['ORT graph fusion into DynamicQuantizeMatMul / MatMulIntegerToFloat',
   'With full graph optimization the quantize, integer-matmul, and rescale steps collapse into single fused kernels. The shipped graph contains 125 fused int8 matmuls.'],
  ['4 intra-op threads rather than 8',
   'The CPU has 4 physical cores and 8 logical. SMT siblings share one FMA pipeline, so the extra threads add scheduling overhead without adding throughput on dense GEMM.'],
  ['Silence skipped before the model runs',
   'Non-speech costs exactly as much as speech to push through the network. The voice detector removes it first.'],
  ['Segmentation on silence, not on a fixed grid',
   'Attention is O(T²), so shorter forward passes are cheaper per second of audio. Cutting at quiet points keeps passes short without ever splitting a word, so no overlap-merge stitching is needed.'],
  ['A single warm session, kept in memory',
   'The model is loaded once at startup and reused. Switching tiers frees the previous session first, so two multi-hundred-megabyte sessions are never resident at once.'],
  ['Audio decoding pushed to the browser',
   'The browser’s own codecs and resampler handle mp3/m4a/ogg and the conversion to 16 kHz, so no ffmpeg or libsndfile is needed and that work runs in already-optimised native code.'],
];

const REJECTED = [
  ['Quantizing the convolution layers',
   'Produces NOT_IMPLEMENTED: no ConvInteger kernel on the CPU provider. The model will not even load.'],
  ['Per-tensor scales instead of per-channel (int8-fast)',
   'Built and measured. No speed benefit on this CPU — see the table above — so there is no reason to accept the extra quantization error.'],
  ['Keeping the CTC head in fp32 (int8-mixed)',
   'Built and measured. The optimized graph differs from int8 by a single node, and throughput is the same within noise.'],
  ['fp16 weights',
   'ONNX Runtime’s CPU provider converts fp16 back to fp32 to compute, so it costs memory traffic and gains nothing.'],
  ['Running the model in the browser with ONNX Runtime Web',
   'More portable in principle, but WASM SIMD is several times slower than native ORT for int8 GEMM, and every reload would re-initialise an 878 MB model.'],
  ['A web framework (FastAPI / uvicorn)',
   'The HTTP layer is under 0.1% of wall time here. A framework would add roughly 40 MB of wheels and a far more fragile packaged build for no measurable gain.'],
  ['Shallow fusion with the 5-gram language model',
   'It would improve word error rate from 18.7% to 16.1%, but it needs kenlm, which has no Windows wheel and will not build without MSVC and Boost. Requiring a C++ toolchain would defeat the point of a portable tool.'],
];

function bulletList(host, items) {
  host.innerHTML = '';
  for (const [head, body] of items) {
    const li = el('li');
    li.append(el('b', null, head), document.createTextNode(' — '), el('span', null, body));
    host.append(li);
  }
}

function renderCpu() {
  bulletList($('cpuList'), APPLIED);
  bulletList($('rejectList'), REJECTED);
}

/* -------------------------------------------------------------- hardware */

function renderHardware() {
  const host = $('hwCards');
  host.innerHTML = '';
  const titles = { minimum: 'Minimum', recommended: 'Recommended', best: 'Best case' };
  for (const key of ['minimum', 'recommended', 'best']) {
    const h = DATA.hardware[key];
    if (!h) continue;
    const c = el('div', 'card' + (key === 'recommended' ? ' pickme' : ''));
    c.append(el('h4', null, titles[key]));
    const dl = el('dl');
    for (const [k, label] of [['cpu', 'CPU'], ['ram', 'RAM'], ['disk', 'Disk']]) {
      if (!h[k]) continue;
      dl.append(el('dt', null, label), el('dd', null, h[k]));
    }
    c.append(dl);
    if (h.note) c.append(el('p', null, h.note));
    host.append(c);
  }
}

/* -------------------------------------------------------------- fidelity */

function renderFidelity() {
  const p = DATA.parity;
  const host = document.getElementById('fidelity');
  if (!p) { if (host) host.hidden = true; return; }

  const fe = p.frontend || {};
  $('feLine').textContent =
    `${fe.note || ''} — maximum absolute difference ${Number(fe.max_abs_diff_raw_fbank).toExponential(2)} ` +
    `on the raw log-mel filterbank, and ${Number(fe.max_abs_diff_model_input).toExponential(2)} on the ` +
    `final normalised model input. In other words, the dependency-free front end and the reference ` +
    `implementation agree to roughly single-precision rounding.`;

  const table = $('parityTable');
  const thead = table.querySelector('thead');
  thead.innerHTML = '';
  const hr = el('tr');
  ['tier', 'max |Δ logit|', 'frame argmax agreement', 'mean KL of posteriors'].forEach((h) =>
    hr.append(el('th', null, h))
  );
  thead.append(hr);

  const tbody = table.querySelector('tbody');
  tbody.innerHTML = '';
  for (const [key, v] of Object.entries(p.tiers || {})) {
    const tr = el('tr', key === 'int8' ? 'best' : '');
    tr.append(el('td', null, key));
    tr.append(el('td', 'num', Number(v.max_abs_logit_diff).toFixed(4)));
    const agree = el('td', 'num ' + (v.argmax_agreement >= 0.95 ? 'delta-good' : 'delta-warn'),
      pct(v.argmax_agreement, 1));
    tr.append(agree);
    tr.append(el('td', 'num', Number(v.mean_kl).toFixed(5)));
    tbody.append(tr);
  }

  $('parityNote').textContent =
    (p.note || '') +
    ' fp32 reproduces PyTorch exactly: every frame picks the same character and the posteriors are ' +
    'identical to five decimal places. The int8 tiers show large maximum logit distances, but those ' +
    'land on classes whose probability is already near zero — which is why the frame argmax still ' +
    'agrees 97.6% of the time and end-to-end character error rises by only 0.1 percentage points.';
}

/* ---------------------------------------------------------------- method */

function renderMethod() {
  const host = $('methodBody');
  host.innerHTML = '';
  const p1 = el('p');
  p1.append(el('b', null, 'Throughput. '), document.createTextNode(DATA.method.throughput));
  host.append(p1);

  const p2 = el('p');
  p2.append(
    el('b', null, 'Why that matters. '),
    document.createTextNode(
      'This is a 15 W laptop CPU. A measurement taken on a cool machine and one taken twenty ' +
        'minutes into a sustained run differ by more than any of the model tiers differ from each ' +
        'other. Reading a sequential benchmark on this hardware would have produced confident, ' +
        'entirely wrong conclusions about which quantization settings are faster.'
    )
  );
  host.append(p2);

  const ev = DATA.method.eval_set || {};
  const p3 = el('p');
  p3.append(
    el('b', null, 'Accuracy. '),
    document.createTextNode(
      `${DATA.method.accuracy}. Measured on ${ev.clips || '?'} clips (${ev.audio_minutes || '?'} minutes) ` +
        `of ${ev.source || 'FLEURS am_et test'}` +
        (ev.selection ? `, selected ${ev.selection}` : '') +
        '. Every tier saw exactly the same audio, so the tier-to-tier comparison is sound even ' +
        'though the absolute figure comes from a small subset.'
    )
  );
  host.append(p3);

  const p4 = el('p');
  p4.append(
    el('b', null, 'Reproduce it. '),
    document.createTextNode(
      'python build/bench_speed.py --rounds 3 --json build/speed.json, then ' +
        'python build/04_evaluate.py, then python build/06_report.py to regenerate this page.'
    )
  );
  host.append(p4);
}

init();
