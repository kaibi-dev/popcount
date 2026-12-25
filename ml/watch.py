"""Live web dashboard + 60 FPS BTD6 replay viewer for Popcount Least-Cash RL training.

Usage:
    python3 -m ml.watch --run-dir runs/ml/stage1-r40 --maps-dir /Users/rishi/code/popcount/runs \
        --remote rishi@sola:~/popcount/runs/ml/stage1-r40 --port 8787
"""
from __future__ import annotations

import argparse
import json
import subprocess
import threading
import time
import urllib.parse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Optional

import numpy as np

from .popcount_ffi import Catalog, Env, Op, PC_GRID_H, PC_GRID_W, PC_HOLD, PcAction

HTML_PAGE = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>Popcount LCC · Live Training & Replay</title>
<style>
  :root {
    --bg: #0b0f17; --panel: #131a26; --panel2: #192233; --border: #253147;
    --text: #e6edf7; --muted: #8b9bb4; --accent: #38bdf8; --green: #34d399;
    --gold: #fbbf24; --red: #f87171; --purple: #a78bfa;
  }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Inter", "Segoe UI", sans-serif;
         background: var(--bg); color: var(--text); height: 100vh; display: flex; flex-direction: column; overflow: hidden; }
  header { display: flex; align-items: center; justify-content: space-between; padding: 10px 18px;
           background: var(--panel); border-bottom: 1px solid var(--border); gap: 16px; }
  header h1 { margin: 0; font-size: 16px; font-weight: 700; letter-spacing: 0.2px; display: flex; align-items: center; gap: 10px; }
  .pill { font-size: 11px; padding: 3px 8px; border-radius: 999px; background: rgba(52,211,153,0.14); color: var(--green); border: 1px solid rgba(52,211,153,0.35); }
  .stats-bar { display: flex; gap: 18px; font-size: 12px; color: var(--muted); flex-wrap: wrap; }
  .stats-bar b { color: var(--text); font-variant-numeric: tabular-nums; }
  main { flex: 1; display: grid; grid-template-columns: 320px 1fr 310px; min-height: 0; }
  aside, section { display: flex; flex-direction: column; min-height: 0; border-right: 1px solid var(--border); }
  aside:last-child { border-right: none; }
  .pane-head { padding: 10px 14px; font-size: 12px; font-weight: 600; text-transform: uppercase; letter-spacing: 0.6px;
               color: var(--muted); background: var(--panel); border-bottom: 1px solid var(--border);
               display: flex; align-items: center; justify-content: space-between; }
  .scroll { flex: 1; overflow-y: auto; padding: 10px; display: flex; flex-direction: column; gap: 8px; }
  .card { background: var(--panel); border: 1px solid var(--border); border-radius: 8px; padding: 10px 12px; }
  .lcc-row { display: flex; justify-content: space-between; align-items: center; padding: 6px 0; border-bottom: 1px solid rgba(255,255,255,0.05); font-size: 13px; }
  .lcc-row:last-child { border-bottom: none; }
  .lcc-val { font-weight: 700; color: var(--gold); font-variant-numeric: tabular-nums; }
  .budget-val { font-size: 11px; color: var(--muted); }
  .trace-btn { width: 100%; text-align: left; background: var(--panel2); border: 1px solid var(--border); color: var(--text);
               border-radius: 7px; padding: 8px 10px; cursor: pointer; display: flex; flex-direction: column; gap: 3px; transition: border-color .15s; }
  .trace-btn:hover, .trace-btn.active { border-color: var(--accent); background: #1d2a40; }
  .trace-top { display: flex; justify-content: space-between; font-size: 12px; font-weight: 600; }
  .trace-sub { font-size: 11px; color: var(--muted); display: flex; justify-content: space-between; }
  .win-tag { color: var(--green); }
  .prog-tag { color: var(--accent); }
  .center-wrap { flex: 1; display: flex; flex-direction: column; min-height: 0; background: #070a10; }
  .canvas-box { flex: 1; position: relative; display: flex; align-items: center; justify-content: center; padding: 10px; min-height: 0; }
  canvas { max-width: 100%; max-height: 100%; border-radius: 8px; border: 1px solid var(--border); background: #0d131f; box-shadow: 0 8px 32px rgba(0,0,0,0.5); }
  .hud-overlay { position: absolute; top: 18px; left: 18px; display: flex; gap: 8px; pointer-events: none; flex-wrap: wrap; }
  .hud-chip { background: rgba(11,15,23,0.86); border: 1px solid var(--border); backdrop-filter: blur(6px);
              border-radius: 7px; padding: 5px 10px; font-size: 12px; font-variant-numeric: tabular-nums; }
  .hud-chip b { color: var(--gold); }
  .controls { display: flex; align-items: center; gap: 10px; padding: 10px 14px; background: var(--panel); border-top: 1px solid var(--border); }
  button.ctrl { background: var(--panel2); border: 1px solid var(--border); color: var(--text); border-radius: 6px;
                padding: 6px 11px; font-size: 12px; cursor: pointer; font-weight: 600; }
  button.ctrl:hover { border-color: var(--accent); }
  button.ctrl.primary { background: rgba(56,189,248,0.18); border-color: var(--accent); color: var(--accent); }
  input[type=range] { flex: 1; accent-color: var(--accent); }
  .charts { padding: 10px; display: grid; grid-template-columns: 1fr 1fr; gap: 10px; background: var(--panel); border-top: 1px solid var(--border); }
  .chart-card { background: var(--bg); border: 1px solid var(--border); border-radius: 7px; padding: 8px 10px; }
  .chart-title { font-size: 11px; color: var(--muted); display: flex; justify-content: space-between; margin-bottom: 4px; }
  .chart-title b { color: var(--text); }
  svg.spark { width: 100%; height: 64px; display: block; }
  .ev-item { font-size: 11px; padding: 5px 8px; border-radius: 5px; background: var(--panel2); border-left: 3px solid var(--accent);
             font-variant-numeric: tabular-nums; display: flex; justify-content: space-between; gap: 6px; }
  .ev-item.micro { border-left-color: var(--purple); }
  .ev-item.spend { border-left-color: var(--gold); }
  .ev-item.active { outline: 1px solid var(--accent); background: #22324d; }
</style>
</head>
<body>
<header>
  <h1>Popcount LCC · Live Agent Monitor <span id="status-pill" class="pill">LIVE</span></h1>
  <div class="stats-bar">
    <span>Update <b id="s-upd">-</b></span>
    <span>Steps <b id="s-steps">-</b></span>
    <span>SPS <b id="s-sps">-</b></span>
    <span>Win Rate <b id="s-win">-</b></span>
    <span>Avg Round <b id="s-rnd">-</b></span>
    <span>Avg Win $ <b id="s-spend">-</b></span>
    <span>Micro/Ep <b id="s-micro">-</b></span>
  </div>
</header>
<main>
  <aside>
    <div class="pane-head"><span>Least-Cash Records</span><span id="s-target">R40</span></div>
    <div style="padding:10px; border-bottom:1px solid var(--border);">
      <div id="lcc-box" class="card"><div style="color:var(--muted);font-size:12px;">Waiting for metrics...</div></div>
    </div>
    <div class="pane-head">
      <span>Saved Traces</span>
      <label style="font-size:11px;text-transform:none;cursor:pointer;display:flex;align-items:center;gap:4px;">
        <input id="auto-latest" type="checkbox" checked /> Auto-load newest
      </label>
    </div>
    <div id="trace-list" class="scroll"></div>
  </aside>

  <section class="center-wrap">
    <div class="canvas-box">
      <canvas id="board" width="900" height="696"></canvas>
      <div class="hud-overlay">
        <div class="hud-chip">Map <b id="h-map">-</b></div>
        <div class="hud-chip">Round <b id="h-round">-</b></div>
        <div class="hud-chip">Cash <b id="h-cash">-</b></div>
        <div class="hud-chip">Spent <b id="h-spent">-</b></div>
        <div class="hud-chip">Lives <b id="h-lives">-</b></div>
        <div class="hud-chip">Towers <b id="h-towers">-</b></div>
        <div class="hud-chip">Bloons <b id="h-bloons">-</b></div>
      </div>
    </div>
    <div class="controls">
      <button id="btn-play" class="ctrl primary">Pause</button>
      <button id="btn-speed" class="ctrl">2×</button>
      <input id="scrubber" type="range" min="0" max="0" value="0" />
      <span id="frame-label" style="font-size:12px;color:var(--muted);min-width:96px;text-align:right;font-variant-numeric:tabular-nums;">0 / 0</span>
    </div>
    <div class="charts">
      <div class="chart-card">
        <div class="chart-title"><span>Avg Round Survived</span><b id="c-rnd">-</b></div>
        <svg id="svg-rnd" class="spark" viewBox="0 0 300 64" preserveAspectRatio="none"></svg>
      </div>
      <div class="chart-card">
        <div class="chart-title"><span>Win Rate % &amp; Avg Win Cash</span><b id="c-win">-</b></div>
        <svg id="svg-win" class="spark" viewBox="0 0 300 64" preserveAspectRatio="none"></svg>
      </div>
    </div>
  </section>

  <aside>
    <div class="pane-head"><span>AI Decision Feed</span><span id="ev-count">0 ops</span></div>
    <div id="ev-list" class="scroll"></div>
  </aside>
</main>

<script>
const canvas = document.getElementById('board');
const ctx = canvas.getContext('2d');
const W = 900, H = 696;
const toX = x => ((x + 150) / 300) * W;
const toY = y => ((y + 116) / 232) * H;
const toR = r => (r / 300) * W;

let replay = null;
let bgImage = null;
let playing = true;
let speed = 2;
let frameFloat = 0;
let loadedTraceName = null;
let knownNewest = null;

function renderSpark(svgId, vals, color, minV=null, maxV=null) {
  const svg = document.getElementById(svgId);
  if (!vals.length) { svg.innerHTML = ''; return; }
  const lo = minV !== null ? minV : Math.min(...vals);
  const hi = maxV !== null ? maxV : Math.max(...vals);
  const span = Math.max(1e-6, hi - lo);
  const pts = vals.map((v, i) => {
    const x = vals.length === 1 ? 150 : (i / (vals.length - 1)) * 300;
    const y = 60 - ((v - lo) / span) * 54;
    return `${x.toFixed(1)},${y.toFixed(1)}`;
  }).join(' ');
  svg.innerHTML = `<polyline fill="none" stroke="${color}" stroke-width="2" points="${pts}" />`;
}

function buildBackground(staticRaster) {
  const off = document.createElement('canvas');
  off.width = 75; off.height = 58;
  const octx = off.getContext('2d');
  const img = octx.createImageData(75, 58);
  const d = img.data;
  const N = 75 * 58;
  for (let i = 0; i < N; i++) {
    const land = staticRaster[0 * N + i];
    const water = staticRaster[1 * N + i];
    const shallow = staticRaster[2 * N + i];
    const track = staticRaster[3 * N + i];
    const unplace = staticRaster[4 * N + i];
    const los = staticRaster[5 * N + i];
    const prog = staticRaster[7 * N + i];
    let r = 20, g = 28, b = 38;
    if (land > 0.5) { r = 34; g = 66; b = 46; }
    if (water > 0.5) { r = 22; g = 64; b = 104; }
    if (shallow > 0.5) { r = 36; g = 88; b = 122; }
    if (unplace > 0.5) { r = 26; g = 32; b = 44; }
    if (los > 0.5) { r = 68; g = 58; b = 56; }
    if (track > 0.5) {
      r = Math.round(92 + prog * 48);
      g = Math.round(78 + (1 - prog) * 26);
      b = Math.round(62);
    }
    const p = i * 4;
    d[p] = r; d[p+1] = g; d[p+2] = b; d[p+3] = 255;
  }
  octx.putImageData(img, 0, 0);
  bgImage = off;
}

function drawFrame(idx) {
  ctx.clearRect(0, 0, W, H);
  if (!replay || !replay.frames.length) {
    ctx.fillStyle = '#8b9bb4';
    ctx.font = '15px sans-serif';
    ctx.textAlign = 'center';
    ctx.fillText('Waiting for first recorded run (auto-loads as soon as a trace arrives)...', W/2, H/2);
    return;
  }
  const f = replay.frames[idx];
  if (bgImage) {
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(bgImage, 0, 0, W, H);
    ctx.imageSmoothingEnabled = true;
  }
  // Draw tower range halos first
  for (const t of f.towers) {
    ctx.beginPath();
    ctx.arc(toX(t.x), toY(t.y), toR(t.range), 0, Math.PI * 2);
    ctx.fillStyle = t.camo ? 'rgba(56,189,248,0.06)' : 'rgba(255,255,255,0.04)';
    ctx.fill();
    ctx.strokeStyle = t.camo ? 'rgba(56,189,248,0.22)' : 'rgba(255,255,255,0.14)';
    ctx.lineWidth = 1;
    ctx.stroke();
  }
  // Draw bloons
  for (const b of f.bloons) {
    const bx = toX(b.x), by = toY(b.y);
    const rad = b.moab ? 11 : 5;
    ctx.beginPath();
    ctx.arc(bx, by, rad, 0, Math.PI * 2);
    ctx.fillStyle = b.moab ? '#38bdf8' : b.lead ? '#94a3b8' : b.camo ? '#a78bfa' : '#f87171';
    ctx.fill();
    if (b.camo) {
      ctx.strokeStyle = '#e9d5ff'; ctx.lineWidth = 1.5; ctx.stroke();
    }
  }
  // Draw towers
  for (const t of f.towers) {
    const tx = toX(t.x), ty = toY(t.y);
    ctx.beginPath();
    ctx.arc(tx, ty, 10, 0, Math.PI * 2);
    ctx.fillStyle = t.hero ? '#fbbf24' : '#34d399';
    ctx.fill();
    ctx.strokeStyle = '#0b0f17'; ctx.lineWidth = 2; ctx.stroke();
    ctx.fillStyle = '#e6edf7';
    ctx.font = 'bold 10px sans-serif';
    ctx.textAlign = 'center';
    const label = t.hero ? `${t.name} L${t.top}` : `${t.name} ${t.top}-${t.mid}-${t.bot}`;
    ctx.fillText(label, tx, ty - 14);
  }
  // HUD
  document.getElementById('h-map').textContent = replay.map;
  document.getElementById('h-round').textContent = `R${f.round}`;
  document.getElementById('h-cash').textContent = `$${Math.round(f.cash).toLocaleString()}`;
  document.getElementById('h-spent').textContent = `$${Math.round(replay.total_spent).toLocaleString()}`;
  document.getElementById('h-lives').textContent = Math.round(f.lives);
  document.getElementById('h-towers').textContent = f.towers.length;
  document.getElementById('h-bloons').textContent = f.bloons.length;
  document.getElementById('scrubber').value = idx;
  document.getElementById('frame-label').textContent = `${idx + 1} / ${replay.frames.length}`;
}

async function loadTrace(name) {
  loadedTraceName = name;
  const res = await fetch(`/api/replay?file=${encodeURIComponent(name)}`);
  if (!res.ok) return;
  replay = await res.json();
  buildBackground(replay.static_raster);
  frameFloat = 0;
  const scrub = document.getElementById('scrubber');
  scrub.max = Math.max(0, replay.frames.length - 1);
  scrub.value = 0;
  // Render decision feed
  const evList = document.getElementById('ev-list');
  document.getElementById('ev-count').textContent = `${replay.decisions.length} ops`;
  evList.innerHTML = replay.decisions.map(d => {
    const cls = (d.op === 'target' || d.op === 'ability' || d.op === 'aim') ? 'micro' :
                (d.op === 'place' || d.op === 'upgrade' || d.op === 'level') ? 'spend' : '';
    let desc = d.op.toUpperCase();
    if (d.op === 'place') desc = `Place ${d.tower} (${Math.round(d.x)}, ${Math.round(d.y)})`;
    else if (d.op === 'upgrade') desc = `Upgrade #${d.id} path ${d.path}`;
    else if (d.op === 'target') desc = `Target #${d.id} ${d.previous ? 'prev' : 'next'}`;
    else if (d.op === 'ability') desc = `Ability #${d.id}[${d.path ?? 0}]`;
    else if (d.op === 'aim' || d.op === 'cursor') desc = `Aim #${d.id} (${Math.round(d.x)}, ${Math.round(d.y)})`;
    return `<div class="ev-item ${cls}"><span>${desc}</span><span style="color:var(--muted)">R${d.round}</span></div>`;
  }).join('');
  drawFrame(0);
}

async function pollStatus() {
  try {
    const res = await fetch('/api/status');
    const data = await res.json();
    const m = data.metrics || [];
    if (m.length) {
      const last = m[m.length - 1];
      document.getElementById('s-upd').textContent = `${last.update}/${last.total_updates}`;
      document.getElementById('s-steps').textContent = last.steps.toLocaleString();
      document.getElementById('s-sps').textContent = `${Math.round(last.sps)}`;
      document.getElementById('s-win').textContent = `${(last.win_rate * 100).toFixed(1)}%`;
      document.getElementById('s-rnd').textContent = `R${last.avg_round.toFixed(1)}`;
      document.getElementById('s-spend').textContent = last.avg_win_spend > 0 ? `$${Math.round(last.avg_win_spend).toLocaleString()}` : '-';
      document.getElementById('s-micro').textContent = last.avg_micro.toFixed(1);
      document.getElementById('s-target').textContent = `R${last.target_round}`;
      document.getElementById('c-rnd').textContent = `R${last.avg_round.toFixed(1)}`;
      document.getElementById('c-win').textContent = `${(last.win_rate * 100).toFixed(1)}%`;

      renderSpark('svg-rnd', m.map(r => r.avg_round), '#38bdf8', 5, last.target_round + 1);
      renderSpark('svg-win', m.map(r => r.win_rate * 100), '#34d399', 0, 100);

      const maps = Object.keys(last.budgets || {}).sort();
      document.getElementById('lcc-box').innerHTML = maps.map(k => {
        const best = last.best_lcc && last.best_lcc[k] !== undefined ? `$${Math.round(last.best_lcc[k]).toLocaleString()}` : null;
        const maxR = last.best_round && last.best_round[k] !== undefined ? `R${last.best_round[k]}` : 'R6';
        const right = best ? `<span class="lcc-val">${best}</span>` : `<span style="color:var(--accent);font-weight:700;">Best ${maxR}</span>`;
        const bud = `$${Math.round(last.budgets[k]).toLocaleString()}`;
        return `<div class="lcc-row"><div><div>${k}</div><div class="budget-val">Budget: ${bud} · Max ${maxR}</div></div><div>${right}</div></div>`;
      }).join('') || '<div style="color:var(--muted);font-size:12px;">No maps yet</div>';
    }
    const traces = data.traces || [];
    const list = document.getElementById('trace-list');
    list.innerHTML = traces.map(t => `
      <button class="trace-btn ${t.file === loadedTraceName ? 'active' : ''}" onclick="loadTrace('${t.file.replace(/'/g, "\\'")}')">
        <div class="trace-top">
          <span>${t.map}</span>
          <span class="${t.victory ? 'win-tag' : 'prog-tag'}">${t.victory ? 'WIN' : 'R' + t.final_round} · $${Math.round(t.total_spent).toLocaleString()}</span>
        </div>
        <div class="trace-sub"><span>${t.decisions} ops</span><span>${t.file}</span></div>
      </button>
    `).join('');
    if (traces.length && document.getElementById('auto-latest').checked) {
      const newest = traces[0].file;
      if (newest !== knownNewest) {
        knownNewest = newest;
        loadTrace(newest);
      }
    }
  } catch (e) {
    console.error(e);
  }
}

document.getElementById('btn-play').onclick = () => {
  playing = !playing;
  document.getElementById('btn-play').textContent = playing ? 'Pause' : 'Play';
};
document.getElementById('btn-speed').onclick = () => {
  const speeds = [1, 2, 4, 8];
  speed = speeds[(speeds.indexOf(speed) + 1) % speeds.length];
  document.getElementById('btn-speed').textContent = `${speed}×`;
};
document.getElementById('scrubber').oninput = e => {
  frameFloat = Number(e.target.value);
  drawFrame(Math.floor(frameFloat));
};

function loop() {
  if (playing && replay && replay.frames.length) {
    frameFloat = (frameFloat + 0.35 * speed) % replay.frames.length;
    drawFrame(Math.floor(frameFloat));
  }
  requestAnimationFrame(loop);
}

pollStatus();
setInterval(pollStatus, 2500);
requestAnimationFrame(loop);
</script>
</body>
</html>
"""


class WatchState:
    def __init__(self, run_dir: Path, maps_dir: Path, remote: Optional[str] = None, sync_interval: float = 3.0):
        self.run_dir = run_dir
        self.maps_dir = maps_dir
        self.remote = remote
        self.sync_interval = sync_interval
        self.run_dir.mkdir(parents=True, exist_ok=True)
        (self.run_dir / "best_traces").mkdir(parents=True, exist_ok=True)
        self._catalog_cache: dict[str, Catalog] = {}
        self._replay_cache: dict[str, dict[str, Any]] = {}
        self._lock = threading.Lock()
        self._stop = False
        if remote:
            t = threading.Thread(target=self._sync_loop, daemon=True)
            t.start()

    def _sync_loop(self) -> None:
        while not self._stop:
            try:
                subprocess.run(
                    [
                        "rsync", "-az", "--include=metrics.jsonl", "--include=latest.json",
                        "--include=best_traces/***", "--exclude=*",
                        f"{self.remote.rstrip('/')}/", f"{self.run_dir}/",
                    ],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15,
                )
            except Exception:
                pass
            time.sleep(self.sync_interval)

    def get_catalog(self, name: str) -> Catalog:
        with self._lock:
            if name not in self._catalog_cache:
                path = self.maps_dir / name
                if not path.is_file():
                    raise FileNotFoundError(f"Catalog not found: {path}")
                self._catalog_cache[name] = Catalog(path)
            return self._catalog_cache[name]

    def status(self) -> dict[str, Any]:
        metrics: list[dict[str, Any]] = []
        mpath = self.run_dir / "metrics.jsonl"
        if mpath.is_file():
            for line in mpath.read_text(encoding="utf-8", errors="ignore").splitlines():
                line = line.strip()
                if not line:
                    continue
                try:
                    metrics.append(json.loads(line))
                except json.JSONDecodeError:
                    pass
        traces: list[dict[str, Any]] = []
        tdir = self.run_dir / "best_traces"
        if tdir.is_dir():
            files = sorted(tdir.glob("*.json"), key=lambda p: p.stat().st_mtime, reverse=True)
            for fp in files[:40]:
                try:
                    data = json.loads(fp.read_text(encoding="utf-8"))
                    traces.append({
                        "file": fp.name,
                        "map": data.get("map", fp.stem),
                        "victory": bool(data.get("victory", False)),
                        "final_round": int(data.get("final_round", 0)),
                        "total_spent": float(data.get("total_spent", 0.0)),
                        "decisions": len(data.get("decisions", [])),
                    })
                except Exception:
                    pass
        return {"metrics": metrics[-400:], "traces": traces}

    def replay_trace(self, filename: str) -> dict[str, Any]:
        safe_name = Path(filename).name
        if safe_name in self._replay_cache:
            return self._replay_cache[safe_name]
        tpath = self.run_dir / "best_traces" / safe_name
        if not tpath.is_file():
            raise FileNotFoundError(safe_name)
        data = json.loads(tpath.read_text(encoding="utf-8"))
        cat_name = data.get("catalog")
        if not cat_name:
            raise ValueError("Trace missing catalog name")
        cat = self.get_catalog(cat_name)
        env = Env.create(cat, seed=int(data.get("seed", 1)))
        frames: list[dict[str, Any]] = []
        decisions = data.get("decisions", [])

        def snap() -> None:
            v = env.tactical()
            g = v.core.global_
            towers = []
            for ti in range(int(v.core.tower_count)):
                t = v.core.towers[ti]
                s_idx = int(round(t.shop))
                tname = cat.shop_names[s_idx] if 0 <= s_idx < len(cat.shop_names) else f"T{s_idx}"
                towers.append({
                    "name": tname,
                    "x": round(float(t.x), 2),
                    "y": round(float(t.y), 2),
                    "range": round(float(t.range), 1),
                    "camo": bool(t.camo > 0.5),
                    "hero": bool(t.hero_level >= 0),
                    "top": int(round(t.top)),
                    "mid": int(round(t.middle)),
                    "bot": int(round(t.bottom)),
                })
            bloons = []
            step_b = max(1, int(v.bloon_count) // 180)
            for bi in range(0, int(v.bloon_count), step_b):
                b = v.bloons[bi]
                bloons.append({
                    "x": round(float(b.x), 1),
                    "y": round(float(b.y), 1),
                    "moab": bool(b.moab > 0.5),
                    "camo": bool(b.camo > 0.5),
                    "lead": bool(b.lead > 0.5),
                })
            frames.append({
                "round": int(round(g.round)),
                "tick": int(round(g.tick)),
                "cash": round(float(g.cash), 1),
                "lives": round(float(g.lives), 1),
                "towers": towers,
                "bloons": bloons,
            })

        try:
            snap()
            max_tick = max((int(d.get("tick", 0)) for d in decisions), default=0)
            stride = max(24, max_tick // 550)
            for d in decisions:
                op_id = int(d.get("op_id", Op[d["op"].upper()]))
                v = env.tactical()
                if op_id == int(Op.START) and v.core.global_.active > 0.5:
                    while v.core.global_.active > 0.5 and int(round(v.core.global_.phase)) == 0:
                        env.step(stride, until_idle=True)
                        v = env.tactical()
                        if len(frames) < 1400:
                            snap()
                cur_tick = int(round(v.core.global_.tick))
                target_tick = int(d.get("tick", cur_tick))
                while target_tick > cur_tick:
                    chunk = min(stride, target_tick - cur_tick)
                    env.step(chunk, until_idle=(op_id == int(Op.START)))
                    v = env.tactical()
                    next_tick = int(round(v.core.global_.tick))
                    if len(frames) < 1400:
                        snap()
                    if next_tick <= cur_tick:
                        break
                    cur_tick = next_tick
                act = PcAction(
                    op=op_id,
                    shop=int(d.get("shop", PC_HOLD)),
                    id=int(d.get("id", -1)),
                    path=int(d.get("path", PC_HOLD)),
                    previous=int(d.get("previous", 0)),
                    x=float(d.get("x", 0.0)),
                    y=float(d.get("y", 0.0)),
                    target=int(d.get("target", -1)),
                    x2=float(d.get("x2", 0.0)),
                    y2=float(d.get("y2", 0.0)),
                    points=int(d.get("points", 0)),
                )
                try:
                    env.apply_action(act)
                except Exception:
                    pass
                if len(frames) < 1400:
                    snap()
            # Finish remaining active round frames (e.g. R100 BAD pop)
            for _ in range(160):
                v = env.tactical()
                if v.core.global_.active < 0.5 or int(round(v.core.global_.phase)) != 0:
                    break
                env.step(stride, until_idle=True)
                if len(frames) < 1400:
                    snap()
        finally:
            env.close()

        result = {
            "map": data.get("map", cat.map_name),
            "total_spent": float(data.get("total_spent", 0.0)),
            "final_round": int(data.get("final_round", 0)),
            "victory": bool(data.get("victory", False)),
            "static_raster": cat.static_raster.reshape(-1).round(3).tolist(),
            "decisions": decisions,
            "frames": frames,
        }
        self._replay_cache[safe_name] = result
        return result


def make_handler(state: WatchState):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            return

        def _send(self, code: int, ctype: str, body: bytes) -> None:
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/":
                self._send(HTTPStatus.OK, "text/html; charset=utf-8", HTML_PAGE.encode("utf-8"))
            elif parsed.path == "/api/status":
                self._send(HTTPStatus.OK, "application/json", json.dumps(state.status()).encode("utf-8"))
            elif parsed.path == "/api/replay":
                qs = urllib.parse.parse_qs(parsed.query)
                fname = qs.get("file", [""])[0]
                try:
                    body = json.dumps(state.replay_trace(fname)).encode("utf-8")
                    self._send(HTTPStatus.OK, "application/json", body)
                except Exception as e:
                    self._send(HTTPStatus.BAD_REQUEST, "application/json", json.dumps({"error": str(e)}).encode("utf-8"))
            else:
                self._send(HTTPStatus.NOT_FOUND, "text/plain", b"not found")

    return Handler


def main() -> None:
    p = argparse.ArgumentParser(description="Live training dashboard + BTD6 replay viewer for Popcount LCC")
    p.add_argument("--run-dir", required=True, help="Local directory containing (or synced with) metrics.jsonl & best_traces/")
    p.add_argument("--maps-dir", default="runs", help="Directory containing .pcat catalogs")
    p.add_argument("--remote", default="", help="Optional rsync source (e.g. rishi@sola:~/popcount/runs/ml/stage1-r40)")
    p.add_argument("--port", type=int, default=8787)
    p.add_argument("--host", default="127.0.0.1")
    args = p.parse_args()

    state = WatchState(Path(args.run_dir), Path(args.maps_dir), remote=args.remote or None)
    server = ThreadingHTTPServer((args.host, args.port), make_handler(state))
    print(f"[watch] Popcount LCC live dashboard running at http://{args.host}:{args.port}", flush=True)
    if args.remote:
        print(f"[watch] Auto-syncing from {args.remote} -> {args.run_dir}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
