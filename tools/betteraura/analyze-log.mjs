#!/usr/bin/env node
// BetterAura log analyzer: frame pacing, hitches, pipeline stalls and RT proxy CPU.
// Usage: node tools/betteraura/analyze-log.mjs <play.log> [more.log ...] [--min-draws=1500]
// Only reads the logs; no dependencies.

import { readFileSync } from 'node:fs';

const args = process.argv.slice(2);
const minDrawsArg = args.find((a) => a.startsWith('--min-draws='));
const minDraws = minDrawsArg ? Number(minDrawsArg.split('=')[1]) : 1500;
const files = args.filter((a) => !a.startsWith('--'));

if (files.length === 0) {
  console.error('Uso: node tools/betteraura/analyze-log.mjs <play.log> [...] [--min-draws=1500]');
  process.exit(1);
}

const num = (s) => Number(s);
const pct = (sorted, p) => {
  if (sorted.length === 0) return NaN;
  return sorted[Math.min(sorted.length - 1, Math.max(0, Math.floor(p * (sorted.length - 1))))];
};
const f1 = (v) => (Number.isFinite(v) ? v.toFixed(1) : 'n/a');
const f2 = (v) => (Number.isFinite(v) ? v.toFixed(2) : 'n/a');
const tsOf = (line) => {
  const m = /^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})/.exec(line);
  return m ? m[1] : null;
};
const seconds = (a, b) => (Date.parse(b.replace(' ', 'T')) - Date.parse(a.replace(' ', 'T'))) / 1000;

const fpsRe = /larp_gpu::host: ([\d.]+) fps, ([\d.]+) ms\/frame \(([\d.]+) ms preparing:.*?; ([\d.]+) ms on the GPU; ([\d.]+) ms copying back.*?\), (\d+) draws\/frame/;
const hooksRe = /hooks ([\d.]+) ms\/frame in (\d+) calls/;
const breakdownRe = /hooks breakdown: (.*)$/;
const phasesRe = /hooks phases: (.*)$/;
const fastRe = /hooks fast: (.*)$/;
const parsePairs = (s, unit) => {
  const out = {};
  for (const part of s.split(';')) {
    const m = new RegExp(`^\\s*([a-z_]+) ([\\d.]+)${unit}/([\\d.]+)${unit === 'ms' ? '' : 'f'}`).exec(part);
    if (m) out[m[1]] = { ms: Number(m[2]), calls: Number(m[3]) };
  }
  return out;
};
const hitchRe = /WARN larp_gpu::host: hitch: frame interval exceeded threshold (.*)$/;
const reportRe = /larp_gpu::rtproxy: ray tracing proxies \(phase 2a\): (.*)$/;
const field = (s, k) => {
  const m = new RegExp(`${k}=([-\\d.]+)`).exec(s);
  return m ? Number(m[1]) : undefined;
};

for (const file of files) {
  const lines = readFileSync(file, 'utf8').split(/\r?\n/);
  const frames = [];
  const hitches = [];
  const reports = [];
  let pressure = 0;
  let cardMax = 0, target = 0, budget = 0, poolMax = 0;
  let deferredLine = null, deferredCpuOff = false;
  let firstTs = null, lastTs = null;
  let lastFrame = null;

  for (const line of lines) {
    const ts = tsOf(line);
    if (ts) { if (!firstTs) firstTs = ts; lastTs = ts; }
    let m;
    if ((m = fpsRe.exec(line))) {
      const hm = hooksRe.exec(line);
      lastFrame = { ts, fps: num(m[1]), frame: num(m[2]), prep: num(m[3]), gpu: num(m[4]), back: num(m[5]), draws: num(m[6]),
        hooks: hm ? num(hm[1]) : undefined, hookCalls: hm ? num(hm[2]) : undefined };
      frames.push(lastFrame);
    } else if ((m = breakdownRe.exec(line))) {
      if (lastFrame) lastFrame.breakdown = parsePairs(m[1], 'ms');
    } else if ((m = phasesRe.exec(line))) {
      if (lastFrame) lastFrame.phases = parsePairs(m[1], 'ms');
    } else if ((m = fastRe.exec(line))) {
      if (lastFrame) {
        lastFrame.fast = {};
        for (const part of m[1].split(';')) {
          const fm = /^\s*([a-z_]+) ([\d.]+)\/f/.exec(part);
          if (fm) lastFrame.fast[fm[1]] = Number(fm[2]);
        }
      }
    } else if ((m = hitchRe.exec(line))) {
      const s = m[1];
      const dt = field(s, 'dt_ms');
      hitches.push({
        ts, dt,
        prep: field(s, 'prep_ms'), pre: field(s, 'pre_prep_ms'), gpu: field(s, 'gpu_wait_ms'),
        thin: field(s, 'thin_wait_ms'), frame: field(s, 'frame_wait_ms'), heap: field(s, 'heapfeed_ms'),
        pso: field(s, 'pso_wait_ms'), draws: field(s, 'draws'),
      });
    } else if ((m = reportRe.exec(line))) {
      const s = m[1];
      reports.push({
        ts, grids: field(s, 'grids'), msGrid: field(s, 'ms_a_grid'), bottoms: field(s, 'bottoms_made'),
        msBottom: field(s, 'ms_a_bottom'), stillMs: field(s, 'still_ms'), movingMs: field(s, 'moving_ms'),
        movedMs: field(s, 'moved_ms'), reused: field(s, 'still_reused'), cells: field(s, 'cells_filled'),
        shiftCells: field(s, 'still_shift_cells'), ghostCells: field(s, 'still_ghost_cells'),
      });
    } else if (line.includes('streaming pressure:')) {
      pressure++;
    } else if (line.includes('card memory summary')) {
      const cm = field(line, 'card_mb'), tm = field(line, 'target_mb'), bm = field(line, 'budget_mb'), pm = field(line, 'pool_mb');
      if (cm !== undefined) cardMax = Math.max(cardMax, cm);
      if (tm !== undefined) target = tm;
      if (bm !== undefined) budget = bm;
      if (pm !== undefined) poolMax = Math.max(poolMax, pm);
    } else if (line.includes('deferred lists: list calls are written down')) {
      deferredLine = line;
    } else if (line.includes('deferred lists: off by default on this CPU')) {
      deferredCpuOff = true;
    }
  }

  const spanSec = firstTs && lastTs ? seconds(firstTs, lastTs) : 0;
  const mins = spanSec / 60;
  console.log(`\n==================== ${file} ====================`);
  console.log(`span: ${firstTs ?? '?'} .. ${lastTs ?? '?'} (${f1(mins)} min) | fps samples=${frames.length} | hitches=${hitches.length} | rtproxy reports=${reports.length}`);
  if (deferredCpuOff) console.log('listas diferidas: OFF por defecto en esta CPU (parche BetterAura)');
  else if (deferredLine) console.log('listas diferidas: ACTIVAS (' + deferredLine.replace(/^.*?: deferred lists: /, '').slice(0, 140) + ')');
  else console.log('listas diferidas: sin linea de arranque (off o log sin cabecera)');

  if (frames.length) {
    const all = frames.map((f) => f.fps).sort((a, b) => a - b);
    const game = frames.filter((f) => f.draws >= minDraws);
    const gf = game.map((f) => f.fps).sort((a, b) => a - b);
    const mean = (arr, k) => arr.reduce((s, x) => s + x[k], 0) / (arr.length || 1);
    console.log(`fps host (todas las muestras): p50=${f1(pct(all, 0.5))} p95=${f1(pct(all, 0.95))} p99=${f1(pct(all, 0.99))} min=${f1(all[0])} mean=${f1(mean(frames, 'fps'))}`);
    console.log(`fps host (juego, draws>=${minDraws}): n=${game.length} p50=${f1(pct(gf, 0.5))} p95=${f1(pct(gf, 0.95))} p99=${f1(pct(gf, 0.99))} mean=${f1(mean(game, 'fps'))} | prep medio=${f1(mean(game, 'prep'))} ms | GPU=${f2(mean(game, 'gpu'))} ms | draws medio=${f1(mean(game, 'draws'))}`);
    const hk = frames.filter((f) => f.hooks !== undefined);
    if (hk.length) {
      const hg = game.filter((f) => f.hooks !== undefined);
      console.log(`hooks AURA (with_state): todas avg=${f1(mean(hk, 'hooks'))} ms/frame max=${f1(Math.max(...hk.map((f) => f.hooks)))} | juego avg=${hg.length ? f1(mean(hg, 'hooks')) : 'n/a'} ms/frame calls=${hg.length ? f1(mean(hg, 'hookCalls')) : 'n/a'}/frame`);
    }
    const bk = game.filter((f) => f.breakdown);
    if (bk.length) {
      const kinds = new Set(bk.flatMap((f) => Object.keys(f.breakdown)));
      const rows = [...kinds].map((k) => {
        const ms = bk.reduce((s, f) => s + (f.breakdown[k]?.ms || 0), 0) / bk.length;
        const calls = bk.reduce((s, f) => s + (f.breakdown[k]?.calls || 0), 0) / bk.length;
        return { k, ms, calls, us: calls ? ms * 1000 / calls : NaN };
      }).sort((a, b) => b.ms - a.ms);
      console.log(`hooks por tipo (juego, n=${bk.length}, media por frame; us/llamada):`);
      for (const r of rows) console.log(`  ${r.k.padEnd(13)} ${f1(r.ms).padStart(6)} ms/frame  ${f1(r.calls).padStart(8)} calls  ${f2(r.us).padStart(6)} us/call`);
    }
    const ph = game.filter((f) => f.phases);
    if (ph.length) {
      const kinds = new Set(ph.flatMap((f) => Object.keys(f.phases)));
      const rows = [...kinds].map((k) => {
        const ms = ph.reduce((s, f) => s + (f.phases[k]?.ms || 0), 0) / ph.length;
        const calls = ph.reduce((s, f) => s + (f.phases[k]?.calls || 0), 0) / ph.length;
        return { k, ms, calls };
      });
      console.log(`fases draw/bind (juego, n=${ph.length}): ` + rows.map((r) => `${r.k} ${f1(r.ms)}ms/${f1(r.calls)}`).join(' | '));
    }
    const fk = game.filter((f) => f.fast);
    if (fk.length) {
      const names = new Set(fk.flatMap((f) => Object.keys(f.fast)));
      const totals = [...names].map((k) => `${k} ${f1(fk.reduce((s, f) => s + (f.fast[k] || 0), 0) / fk.length)}/frame`);
      console.log(`fast paths (juego, n=${fk.length}): ` + totals.join(' | '));
    }
    const buckets = [[0, 10], [10, 15], [15, 19], [19, 24], [24, 28], [28, 29.5], [29.5, 30.5], [30.5, 1000]];
    console.log('distribucion fps: ' + buckets.map(([a, b]) => {
      const c = frames.filter((f) => f.fps >= a && f.fps < b).length;
      return `${a}-${b === 1000 ? '...' : b}: ${(100 * c / frames.length).toFixed(1)}%`;
    }).join(' | '));
  }

  if (hitches.length) {
    const sum = (arr, k) => arr.reduce((s, x) => s + (x[k] || 0), 0);
    const over = (k, v) => hitches.filter((h) => (h[k] || 0) >= v);
    const dtSum = sum(hitches, 'dt') / 1000;
    console.log(`hitches: dt total=${f1(dtSum)} s (${(hitches.length / Math.max(mins, 1e-9)).toFixed(1)}/min) | >=50ms ${over('dt', 50).length} | >=100ms ${over('dt', 100).length} (${f1(sum(over('dt', 100), 'dt') / 1000)} s) | >=250ms ${over('dt', 250).length} (${f1(sum(over('dt', 250), 'dt') / 1000)} s) | >=500ms ${over('dt', 500).length} (${f1(sum(over('dt', 500), 'dt') / 1000)} s) | >=1000ms ${over('dt', 1000).length}`);
    console.log(`hitch esperas: thin>=50ms ${over('thin', 50).length} (${f1(sum(over('thin', 50), 'thin') / 1000)} s) thin>=100ms ${over('thin', 100).length} | pso suma=${f1(sum(hitches, 'pso') / 1000)} s max=${f1(Math.max(...hitches.map((h) => h.pso || 0)))} ms | prep max=${f1(Math.max(...hitches.map((h) => h.prep || 0)))} ms`);
    const top = [...hitches].sort((a, b) => b.dt - a.dt).slice(0, 6);
    console.log('peores frames:');
    for (const h of top) console.log(`  ${h.ts} dt=${h.dt}ms thin=${h.thin}ms prep=${h.prep}ms pre=${h.pre}ms pso=${h.pso}ms frame=${h.frame}ms heap=${h.heap}ms draws=${h.draws}`);
  }

  if (reports.length) {
    let interval = 0;
    for (let i = 1; i < reports.length; i++) interval += Math.max(0, seconds(reports[i - 1].ts, reports[i].ts));
    const sum = (k) => reports.reduce((s, r) => s + (r[k] || 0), 0);
    const fillSec = reports.reduce((s, r) => s + (r.grids || 0) * (r.msGrid || 0), 0) / 1000;
    const bottomSec = reports.reduce((s, r) => s + (r.bottoms || 0) * (r.msBottom || 0), 0) / 1000;
    const stillSec = sum('stillMs') / 1000, movingSec = sum('movingMs') / 1000, movedSec = sum('movedMs') / 1000;
    const reused = sum('reused');
    const share = (s) => (interval > 0 ? `${f1(100 * s / interval)}%` : 'n/a');
    console.log(`rtproxy (${f2(interval)} s cubiertos por reportes, ${reports.length} reportes):`);
    console.log(`  CPU estimada: fills=${f1(fillSec)} s (${share(fillSec)} de 1 nucleo) | bottoms=${f1(bottomSec)} s (${share(bottomSec)}) | suma=${f1(fillSec + bottomSec)} s (${share(fillSec + bottomSec)})`);
    if (stillSec || movingSec || movedSec) {
      console.log(`  desglose Layers::top: still=${f1(stillSec)} s (${share(stillSec)}) moving=${f1(movingSec)} s (${share(movingSec)}) moved=${f1(movedSec)} s (${share(movedSec)})` + (reused ? ` | still reusada=${reused} (franjas ${f2(sum('shiftCells') / 1e6)}M celdas, fantasmas ${f2(sum('ghostCells') / 1e6)}M)` : ''));
    }
    const gridSamples = reports.filter((r) => r.grids);
    if (gridSamples.length) {
      console.log(`  grids por reporte: total=${sum('grids')} max=${Math.max(...gridSamples.map((r) => r.grids))} | ms_a_grid min=${f1(Math.min(...gridSamples.map((r) => r.msGrid)))} max=${f1(Math.max(...gridSamples.map((r) => r.msGrid)))}`);
    }
  }

  console.log(`streaming: eventos de presion=${pressure} | card_mb max=${cardMax} (target=${target}, budget=${budget}) | pool_mb max=${poolMax}`);
}
