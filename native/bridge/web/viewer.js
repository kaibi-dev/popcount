import { Board, CATEGORY_COLORS, containsTower } from "./board.js";
import { drawTowerPortrait } from "./sprites.js";
import { displayName, paragonName, targetLabel, upgradeName } from "./upgrades.js";

const $ = (id) => document.getElementById(id);
const board = new Board($("board"));

// ---------- Application State ----------
let mode = "live"; // "live" | "replay"
let catalog = null; // static /live/init metadata
let live = null; // latest live snapshot from /live/*
let liveRunning = false;
let liveSpeed = 1;
let stepping = false;
let lastStepAt = 0;

// Interactive selection & targeting state
let selectedTowerId = null;
let hoveredTowerId = null;
let hoveredProp = null;
let placingTower = null;
let ghost = null; // { tower, x, y, valid, price, range, reason }
let targetMode = null; // { kind: "aim"|"ability"|"power"|"item"|"pet"|"merge"|"link"|"ambush", ... }
let shopCategory = "All";
let showGrid = false;
let liveCursor = null;
let previewSeq = 0;
let lastPreviewAt = 0;
let previewTimer = null;
let paragonExtraCash = 0;

// Replay mode state
let replayData = null;
let replayCursor = 0;
let replayPlaying = false;
let replayTab = "steps";
let replayElapsed = 0;
let replayLastTs = 0;
let toastTimer = null;

// ---------- Utilities ----------
const esc = (v) =>
  String(v ?? "").replace(
    /[&<>"']/g,
    (s) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[s],
  );
const fmt = (n) => (Number.isFinite(n) ? Math.round(n).toLocaleString() : "—");

function toast(msg) {
  $("toast").textContent = msg;
  $("toast").hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => ($("toast").hidden = true), 3800);
}

async function http(method, path, body = null) {
  const opts = { method, headers: {} };
  if (body !== null) {
    opts.headers["Content-Type"] = "application/json";
    opts.body = JSON.stringify(body);
  }
  const res = await fetch(path, opts);
  const data = await res.json();
  if (!res.ok) throw new Error(data.error || `Request failed (${res.status})`);
  return data;
}

// ---------- Live Session Operations ----------
function applyCatalog(res) {
  catalog = res;
  live = res.live;
  replayData = null;
  replayPlaying = false;
  liveRunning = false;
  placingTower = null;
  ghost = null;
  targetMode = null;
  selectedTowerId = null;
  hoveredTowerId = null;
  hoveredProp = null;
  const sel = $("mapSelect");
  const list = catalog.scenarios ?? [catalog.layout.map];
  sel.replaceChildren(...list.map((name, i) => new Option(name, String(i))));
  sel.value = String(catalog.scenario ?? 0);
  sel.disabled = list.length <= 1;
  sel.parentElement.classList.toggle("multi", list.length > 1);
  $("mapName").textContent = catalog.layout.map;
  const modeStr = catalog.meta.mode === "Clicks" ? "CHIMPS" : catalog.meta.mode || "";
  $("modeMeta").textContent = `${catalog.meta.difficulty || ""} ${modeStr}`.trim();
  board.resize(catalog.layout);
  updateAllUI();
}

async function initLive() {
  try {
    const res = await http("GET", "/live/init");
    applyCatalog(res);
    requestAnimationFrame(renderLoop);
  } catch (e) {
    toast(e.message);
  }
}

$("mapSelect").onchange = async () => {
  const idx = Number($("mapSelect").value);
  try {
    const res = await http("POST", "/live/switch", { scenario: idx });
    mode = "live";
    applyCatalog(res);
  } catch (e) {
    toast(e.message);
  }
};

async function sendLiveAction(action, keepPlacing = false) {
  try {
    const snap = await http("POST", "/live/action", { action });
    live = snap;
    if (action.op === "place") {
      if (!keepPlacing) {
        placingTower = null;
        ghost = null;
      }
      const newest = live.state.towers.at(-1);
      if (newest && !keepPlacing) selectedTowerId = newest.id;
    } else if (action.op === "sell") {
      selectedTowerId = null;
    } else if (action.op === "start") {
      liveRunning = true;
    }
    if (["aim", "ability", "power", "item", "pet", "merge", "link", "ambush"].includes(action.op)) {
      targetMode = null;
    }
    updateAllUI();
  } catch (e) {
    toast(e.message);
  }
}

function schedulePreview(reqBody, onResult) {
  const run = async () => {
    const seq = ++previewSeq;
    lastPreviewAt = performance.now();
    try {
      const res = await http("POST", "/live/preview", reqBody);
      if (seq === previewSeq) onResult(res);
    } catch {
      // Ignore stale hover errors
    }
  };
  const dt = performance.now() - lastPreviewAt;
  clearTimeout(previewTimer);
  if (dt >= 36) run();
  else previewTimer = setTimeout(run, 36 - dt);
}

async function stepLive(ticks = null) {
  if (stepping || !live) return;
  stepping = true;
  try {
    const autoStart = $("autoStartChk").checked;
    const body = { ticks: ticks ?? Math.max(1, Math.round(liveSpeed * 2)), autoStart };
    if (live.followMouse && liveCursor) body.cursor = liveCursor;
    live = await http("POST", "/live/step", body);
    if (live.state.phase !== "playing" || (!live.state.active && !autoStart)) {
      liveRunning = false;
    }
    updateAllUI();
  } catch (e) {
    liveRunning = false;
    toast(e.message);
    updateAllUI();
  } finally {
    stepping = false;
  }
}

// ---------- Continuous Render & Simulation Loop ----------
function renderLoop(now) {
  if (mode === "live" && live && catalog) {
    if (liveRunning && !stepping && now - lastStepAt >= 32) {
      lastStepAt = now;
      stepLive();
    }
    const gridSites =
      showGrid && placingTower && catalog.grid?.[placingTower]
        ? catalog.grid[placingTower]
        : showGrid && catalog.grid
          ? Object.values(catalog.grid)[0]
          : null;
    board.draw({
      layout: catalog.layout,
      mapState: live.mapState,
      towers: live.state.towers,
      towerSpecs: catalog.towers,
      extras: live.extras || {},
      layers: catalog.layers || [],
      bloons: live.entities?.bloons || [],
      projectiles: live.entities?.projectiles || [],
      aircraft: live.entities?.aircraft || [],
      sentries: live.entities?.sentries || [],
      pickups: live.entities?.pickups || [],
      selected: selectedTowerId,
      hoveredTower: hoveredTowerId,
      hoveredProp,
      ghost,
      targetMode,
      showGrid,
      gridSites,
      liveCursor,
    });
  } else if (mode === "replay" && replayData) {
    if (replayPlaying) {
      const dt = Math.min(100, now - replayLastTs) * Number($("rSpeed").value);
      replayLastTs = now;
      replayElapsed += dt;
      while (replayCursor < replayData.frames.length - 1) {
        const curF = replayData.frames[replayCursor];
        const nxtF = replayData.frames[replayCursor + 1];
        const ticks = Math.max(1, nxtF.tick - curF.tick);
        const stepEnd = replayData.ends[curF.step] === replayCursor;
        const cost = stepEnd ? 360 : (1000 * ticks) / 60;
        if (replayElapsed < cost) break;
        replayElapsed -= cost;
        replayCursor++;
      }
      if (replayCursor >= replayData.frames.length - 1) replayPlaying = false;
      updateReplayUI();
    }
    drawReplayFrame();
  }
  requestAnimationFrame(renderLoop);
}

// ---------- UI Rendering (Live Play) ----------
function updateTopCounters(st, waves) {
  $("lives").textContent = st.shield ? `${fmt(st.lives)} +${fmt(st.shield)}` : fmt(st.lives);
  $("cash").textContent = "$" + fmt(st.availableCash);
  $("wave").textContent = `${st.round} / ${waves}`;
  $("tick").textContent = st.tick;
}

function updateLiveUI() {
  if (!live || !catalog) return;
  const st = live.state;
  updateTopCounters(st, catalog.waves);

  // Status badge
  const phase = st.phase;
  const badgeText =
    phase === "victory"
      ? "Victory!"
      : phase === "defeat"
        ? "Defeat"
        : st.active
          ? liveRunning
            ? `Wave ${st.round} · ${liveSpeed}×`
            : `Paused (Wave ${st.round})`
          : `Ready · Wave ${st.round}`;
  $("badgeText").textContent = badgeText;
  $("statusBadge").style.setProperty(
    "--dot",
    phase === "defeat" ? "#ff6b78" : st.active ? (liveRunning ? "#a7f35e" : "#ffd24d") : "#5ee6ff",
  );

  // Play/Start button
  const playBtn = $("livePlayBtn");
  const playLbl = $("livePlayLabel");
  if (st.phase !== "playing") {
    playLbl.textContent = st.phase === "victory" ? "Victory" : "Defeat";
    playBtn.disabled = true;
    playBtn.classList.remove("running");
  } else if (!st.active) {
    playBtn.disabled = st.round > live.previewEnd;
    playLbl.textContent = st.round > live.previewEnd ? "Preview End" : `Start Wave ${st.round}`;
    playBtn.classList.remove("running");
    playBtn.querySelector("use").setAttribute("href", "#go");
  } else if (liveRunning) {
    playBtn.disabled = false;
    playLbl.textContent = "Pause";
    playBtn.classList.add("running");
    playBtn.querySelector("use").setAttribute("href", "#stop");
  } else {
    playBtn.disabled = false;
    playLbl.textContent = "Resume";
    playBtn.classList.remove("running");
    playBtn.querySelector("use").setAttribute("href", "#go");
  }

  $("undoBtn").disabled = !live.canUndo;
  const hasBankCash = st.towers.some((t) => t.bank > 0);
  $("collectAllBtn").hidden = !hasBankCash;

  // Contextual tabs (Powers, Geraldo, Corvus)
  $("powersTab").hidden = !(st.powers && st.powers.length > 0);
  $("geraldoTab").hidden = !st.geraldo;
  $("corvusTab").hidden = !st.corvus;

  // Mode banner (placing / targeting prompt)
  if (placingTower) {
    $("modeBanner").hidden = false;
    $("modeBanner").textContent = `Placing ${displayName(placingTower)} · Click anywhere valid (Shift for multi-place, Esc to cancel)`;
  } else if (targetMode) {
    $("modeBanner").hidden = false;
    $("modeBanner").textContent = targetMode.prompt + " · Esc to cancel";
  } else {
    $("modeBanner").hidden = true;
  }

  $("board").style.cursor = placingTower || targetMode ? "crosshair" : hoveredTowerId || hoveredProp ? "pointer" : "default";

  renderShop();
  renderInspector();
  renderAbilityBar();
}

function renderShop() {
  const st = live.state;
  const body = $("shopBody");

  if (shopCategory === "Powers" && st.powers) {
    let html = "";
    for (const p of st.powers) {
      html += `<button class="list-card" data-power="${esc(p.kind)}" data-targeted="${p.targeted ? "1" : "0"}" ${p.available ? "" : "disabled"}>
        <span><strong>${esc(p.kind)}</strong><small>${p.targeted ? "Click map to place" : "Instant activation"}</small></span>
        <span class="delta">${p.remaining ?? 0} left</span>
      </button>`;
    }
    body.innerHTML = html || `<p class="mono-dim">No powers in this catalog.</p>`;
    return;
  }

  if (shopCategory === "Geraldo" && st.geraldo) {
    let html = "";
    for (const item of st.geraldo.items ?? []) {
      const ok = item.available && item.cost <= st.availableCash;
      html += `<button class="list-card" data-item="${esc(item.kind)}" ${ok ? "" : "disabled"}>
        <span><strong>${esc(item.kind)}</strong><small>${item.stock ?? 0} in stock</small></span>
        <span class="delta">$${fmt(item.cost)}</span>
      </button>`;
    }
    body.innerHTML = html || `<p class="mono-dim">Geraldo shop unavailable.</p>`;
    return;
  }

  if (shopCategory === "Corvus" && st.corvus) {
    let html = `<div class="mono-dim" style="margin-bottom:8px">Mana: <b>${fmt(st.corvus.mana)}</b></div>`;
    for (const sp of st.corvus.spells ?? []) {
      html += `<button class="list-card" data-spell="${esc(sp.name)}" ${sp.usable ? "" : "disabled"}>
        <span><strong>${esc(sp.name)}</strong><small>${sp.active ? "Active" : sp.cooldown > 0 ? `CD ${sp.cooldown.toFixed(1)}s` : "Ready"}</small></span>
        <span class="delta">${fmt(sp.cost)} mana</span>
      </button>`;
    }
    body.innerHTML = html;
    return;
  }

  // Standard 2-column BTD6 Tower Shop Grid
  const entries = Object.entries(catalog.towers);
  const stock = st.stock ?? [];
  const prices = st.prices ?? [];
  let html = '<div class="shop-grid">';
  entries.forEach(([name, spec], idx) => {
    if (shopCategory !== "All" && spec.category !== shopCategory) return;
    const price = prices[idx] ?? spec.price;
    const stEntry = stock[idx];
    const remaining = stEntry?.remaining;
    const free = stEntry?.free ?? 0;
    const available = spec.available !== false && remaining !== 0;
    const affordable = available && price <= st.availableCash + 1e-4;
    const accent = CATEGORY_COLORS[spec.category] ?? CATEGORY_COLORS.Tower;
    const badge = spec.water ? (spec.land ? '<span class="t-badge amphibious">Land/Water</span>' : '<span class="t-badge">Water</span>') : "";
    const stockTag = free > 0 ? `<span class="t-stock">FREE ×${free}</span>` : remaining != null && remaining >= 0 ? `<span class="t-stock">×${remaining}</span>` : "";
    html += `<button class="tower-card ${placingTower === name ? "selected" : ""} ${affordable ? "" : "unaffordable"}" data-shop="${esc(name)}" ${available ? "" : "disabled"}>
      <i class="t-catbar" style="background:${accent}"></i>
      ${badge}
      <canvas width="112" height="112" data-portrait="${esc(name)}"></canvas>
      ${stockTag}
      <span class="t-name">${esc(displayName(name))}</span>
      <span class="t-price">${free > 0 ? "FREE" : "$" + fmt(price)}</span>
    </button>`;
  });
  html += "</div>";
  body.innerHTML = html;
  for (const cv of body.querySelectorAll("canvas[data-portrait]")) {
    const spec = catalog.towers[cv.dataset.portrait];
    if (spec) drawTowerPortrait(cv, spec);
  }
}

function renderInspector() {
  const el = $("inspector");
  const st = live?.state;
  const t = st?.towers?.find((x) => x.id === selectedTowerId);
  if (!t) {
    el.hidden = true;
    return;
  }
  el.hidden = false;
  const ex = live.extras?.[String(t.id)] ?? {};
  const tierText = t.vengeful
    ? "VTSG"
    : t.paragon
      ? `Paragon D${t.paragon.degree}`
      : t.hero
        ? `Lv ${t.hero.level}/${t.hero.maxLevel}`
        : t.tiers.join("-");

  let html = `<div class="insp-head">
    <div class="insp-title">
      <strong>${esc(displayName(t.tower))}</strong>
      <span class="insp-tier">${esc(tierText)}</span>
    </div>
    <div class="insp-stats">
      <span>Pops <b>${fmt(t.pops ?? t.damageDealt)}</b></span>
      ${t.cashEarned > 0 ? `<span>Cash <b>$${fmt(t.cashEarned)}</b></span>` : ""}
      ${t.bank != null ? `<span>Bank <b>$${fmt(t.bank)}</b></span>` : ""}
      <span>Rng <b>${Math.round(t.range)}</b></span>
      ${t.camo ? `<span style="color:#8cf589">Camo</span>` : ""}
    </div>
    <div class="insp-actions">
      ${
        t.targets?.length > 1
          ? `<button data-act="targetPrev" title="Previous targeting">‹</button>
             <button data-act="targetNext" title="Cycle targeting (Tab)">${esc(targetLabel(t.target))}</button>`
          : t.target
            ? `<span class="mono-dim">${esc(targetLabel(t.target))}</span>`
            : ""
      }
      <button class="sell-btn" data-act="sell" ${t.canSell === false ? "disabled" : ""}>Sell +$${fmt(t.sellFor)}</button>
      <button class="close-insp" data-act="close" title="Close">✕</button>
    </div>
  </div>`;

  // Hero level-up bar OR 3-path upgrade strip
  if (t.hero) {
    const maxed = t.hero.level >= t.hero.maxLevel;
    const pct = maxed ? 100 : Math.min(100, (100 * t.hero.relativeXp) / Math.max(1, t.hero.relativeXpForNextLevel));
    const canBuy = !maxed && t.hero.costToLevelUp <= st.availableCash + 1e-4;
    html += `<div class="hero-bar">
      <div class="xp-wrap">
        <div class="mono-dim">${maxed ? "Max Level" : `XP ${fmt(t.hero.relativeXp)} / ${fmt(t.hero.relativeXpForNextLevel)}`}</div>
        <div class="xp-track"><div class="xp-fill" style="width:${pct.toFixed(1)}%"></div></div>
      </div>
      <button class="up-card ${canBuy ? "affordable" : ""}" data-act="level" ${canBuy ? "" : "disabled"} style="min-width:130px">
        <span class="up-name">${maxed ? "Max Level" : `Level ${t.hero.level + 1}`}</span>
        <span class="up-cost">${maxed ? "MAX" : "$" + fmt(t.hero.costToLevelUp)}</span>
      </button>
    </div>`;
  } else {
    html += '<div class="upgrade-grid">';
    for (let path = 0; path < 3; path++) {
      const offer = t.upgrades?.find((u) => u.path === path);
      const curTier = t.tiers[path] ?? 0;
      const maxed = curTier >= 5 || !offer;
      const blocked = offer?.blocked;
      const cost = offer?.cost ?? 0;
      const affordable = !maxed && !blocked && cost <= st.availableCash + 1e-4;
      const name = maxed
        ? upgradeName(t.tower, path, Math.max(1, curTier))
        : upgradeName(t.tower, path, offer.tier);
      let pips = '<span class="pips">';
      for (let k = 1; k <= 5; k++) pips += `<i class="${k <= curTier ? "on" : ""}"></i>`;
      pips += "</span>";
      html += `<button class="up-card ${affordable ? "affordable" : ""} ${maxed ? "maxed" : ""} ${blocked ? "blocked" : ""}" data-upgrade="${path}" ${affordable ? "" : "disabled"}>
        <span class="up-name">${esc(name)}</span>
        <div class="up-row">${pips}<span class="up-cost">${maxed ? "MAX" : blocked ? "LOCKED" : "$" + fmt(cost)}</span></div>
      </button>`;
    }
    html += "</div>";
  }

  // Contextual special controls (Aim / Patrol / Paragon / Bank / Deposit / Beast Handler / Focus / Marked / Toggle / TechBot)
  const specials = [];
  if (ex.aimPoints === 1) specials.push(`<button data-act="aim1">Set Target</button>`);
  if (ex.aimPoints === 2) specials.push(`<button data-act="aim2">Set Patrol (2 pts)</button>`);
  if (ex.canCollect) specials.push(`<button class="accent-btn" data-act="collect">Collect $${fmt(t.bank)}</button>`);
  if (t.deposit > 0) specials.push(`<button data-act="deposit" ${t.deposit > st.availableCash ? "disabled" : ""}>Deposit $${fmt(t.deposit)}</button>`);
  if (ex.canFocus) specials.push(`<button data-act="focus">${t.focused ? "Unfocus" : "Focus Stance"}</button>`);
  if (t.prioritiseMarked != null) specials.push(`<button data-act="marked">Marked: ${t.prioritiseMarked ? "ON" : "OFF"}</button>`);
  if (ex.canToggle) specials.push(`<button data-act="toggle">Toggle Mode</button>`);
  if (t.techbot) {
    specials.push(`<button data-act="link">Link Tower</button>`);
    specials.push(`<button data-act="ambush">Set Ambush</button>`);
  }
  if (ex.pets) {
    for (const pet of ex.pets) {
      if (!pet.merged) specials.push(`<button data-pet="${pet.path}">Move Beast P${pet.path + 1}</button>`);
    }
  }
  if (ex.merges) {
    for (const m of ex.merges) {
      specials.push(`<button data-merge="${m.path}">Merge P${m.path + 1}</button>`);
    }
  }
  if (t.paragonCost != null) {
    const canParagon = t.paragonCost <= st.availableCash + 1e-4;
    const maxExtra = Math.max(0, Math.floor(st.availableCash - t.paragonCost));
    if (paragonExtraCash > maxExtra) paragonExtraCash = 0;
    specials.push(
      `<button class="paragon-btn" data-act="paragon" ${canParagon ? "" : "disabled"}>${esc(paragonName(t.tower))} · $${fmt(t.paragonCost + paragonExtraCash)} (D${t.predictedDegree ?? 1})</button>`,
    );
    if (canParagon && maxExtra >= 1000) {
      specials.push(
        `<label class="mono-dim">+$<input id="paragonSlider" type="range" min="0" max="${Math.min(maxExtra, Math.round(t.paragonCost * 3.15))}" step="500" value="${paragonExtraCash}" style="width:90px;vertical-align:middle"> ${fmt(paragonExtraCash)}</label>`,
      );
    }
  }
  if (specials.length) {
    html += `<div class="special-row">${specials.join("")}</div>`;
  }
  el.innerHTML = html;
}

function renderAbilityBar() {
  const bar = $("abilityBar");
  const abs = (live?.state?.abilities ?? []).filter((a) => !a.passive);
  if (!abs.length) {
    bar.hidden = true;
    return;
  }
  bar.hidden = false;
  let html = "";
  abs.forEach((ab, i) => {
    const ready = ab.usable;
    const pct = ab.cooldown > 0 ? Math.max(0, Math.min(100, 100 * (1 - ab.remaining / ab.cooldown))) : 100;
    const sub = ab.active ? "ACTIVE" : ready ? (ab.charges > 1 ? `READY ×${ab.charges}` : "READY") : `${ab.remaining.toFixed(1)}s`;
    html += `<button class="ab-btn ${ready ? "ready" : ""} ${ab.active ? "active-ab" : ""}" data-ability="${ab.id}" ${ready ? "" : "disabled"}>
      <div class="ab-top"><span class="ab-name">${esc(ab.name)}</span>${i < 9 ? `<span class="ab-key">${i + 1}</span>` : ""}</div>
      <span class="ab-sub">${esc(sub)}</span>
      <i class="ab-prog" style="width:${ready ? 100 : pct.toFixed(1)}%"></i>
    </button>`;
  });
  bar.innerHTML = html;
}

function triggerAbility(ab) {
  if (!ab?.usable) return;
  if (ab.validTowers?.length) {
    placingTower = null;
    ghost = null;
    targetMode = {
      kind: "abilityTower",
      ability: ab,
      validTowers: ab.validTowers,
      prompt: `${ab.name}: Click a highlighted tower`,
    };
    updateAllUI();
    return;
  }
  if (ab.points === 1 || ab.points === 2) {
    placingTower = null;
    ghost = null;
    targetMode = {
      kind: "abilityPoint",
      ability: ab,
      pointsNeeded: ab.points,
      firstPoint: null,
      prompt: `${ab.name}: Click ${ab.points === 2 ? "first" : "target"} position`,
    };
    updateAllUI();
    return;
  }
  sendLiveAction({ op: "ability", id: ab.id });
}

// ---------- Replay Mode ----------
async function ensureReplayLoaded() {
  if (replayData) return;
  const d = await http("GET", "/api");
  prepareReplay(d);
  replayData = d;
  replayCursor = pickPreviewFrame(d);
}

function prepareReplay(d) {
  let step = 0;
  d.frames.forEach((f, idx) => {
    while (idx > d.ends[step]) step++;
    f.step = step;
  });
}

function pickPreviewFrame(d) {
  const [l, t, r, b] = d.layout.bounds;
  const vis = ([x, y]) => x >= l && x <= r && y >= t && y <= b;
  let best = -1;
  let idx = 0;
  d.frames.forEach((f, i) => {
    const n = f.units.filter(vis).length;
    const score = n ? Math.min(9, n) + (f.projectiles.some(vis) ? 4 : 0) + (f.wave > 1 ? 1 : 0) : 0;
    if (score > best) {
      best = score;
      idx = i;
    }
  });
  return idx;
}

function replayCompleted() {
  const f = replayData.frames[replayCursor];
  return replayData.ends[f.step] === replayCursor ? f.step : f.step - 1;
}

function replayState(stepIdx) {
  return stepIdx > 0 ? replayData.trace.steps[stepIdx - 1].after : replayData.trace.initial;
}

function drawReplayFrame() {
  const f = replayData.frames[replayCursor];
  const comp = replayCompleted();
  const st = replayState(comp);
  const bloons = f.units.map((u) => [u[0], u[1], u[2], u[5] ?? 1, u[4] ?? 0, u[6] ?? 0, 0]);
  const projectiles = f.projectiles.map((p) => [p[0], p[1], p[2] ?? -1, p[3] ?? 0, 0, 2]);
  board.draw({
    layout: replayData.layout,
    mapState: replayData.mapStates?.[comp],
    towers: st.towers,
    towerSpecs: replayData.towers,
    extras: {},
    layers: replayData.layers || [],
    bloons,
    projectiles,
    selected: selectedTowerId,
    hoveredTower: hoveredTowerId,
    showGrid,
    gridSites: showGrid && catalog?.grid ? Object.values(catalog.grid)[0] : null,
  });
}

function updateReplayUI() {
  if (!replayData) return;
  const f = replayData.frames[replayCursor];
  const comp = replayCompleted();
  const st = replayState(comp);
  updateTopCounters({ lives: f.lives, shield: f.shield, availableCash: f.cash, round: f.wave, tick: f.tick }, replayData.waves);
  $("badgeText").textContent = replayPlaying ? "Replaying" : "Replay";
  $("statusBadge").style.setProperty("--dot", "#b882ff");
  $("seek").max = Math.max(0, replayData.frames.length - 1);
  $("seek").value = replayCursor;
  $("rail").style.setProperty("--percent", `${(100 * replayCursor) / Math.max(1, replayData.frames.length - 1)}%`);
  $("rTickLabel").textContent = `${f.tick} / ${replayData.frames.at(-1).tick}`;
  $("rPlay").querySelector("use").setAttribute("href", replayPlaying ? "#stop" : "#go");
  $("marks").innerHTML = replayData.ends
    .slice(1, -1)
    .map((x) => `<i style="left:${(100 * x) / Math.max(1, replayData.frames.length - 1)}%"></i>`)
    .join("");

  const body = $("replayBody");
  if (replayTab === "steps") {
    const steps = replayData.trace.steps;
    let html = "";
    for (let i = 0; i <= steps.length; i++) {
      const a = steps[i - 1]?.action;
      const cur = replayState(i);
      const prev = i ? replayState(i - 1) : cur;
      const diff = cur.availableCash - prev.availableCash;
      const title = i === 0 ? "Initial state" : `${a.op}${a.tower ? " " + displayName(a.tower) : ""}`;
      const sub = i === 0 ? `Tick ${cur.tick}` : a.x != null ? `(${Math.round(a.x)}, ${Math.round(a.y)})` : `Round ${cur.round}`;
      html += `<button class="step-row ${i === f.step ? "active" : ""}" data-rstep="${i}">
        <span><strong>${esc(title)}</strong><small>${esc(sub)}</small></span>
        <span class="delta ${diff > 0 ? "pos" : ""}">${diff ? (diff > 0 ? "+" : "−") + fmt(Math.abs(diff)) : ""}</span>
      </button>`;
    }
    body.innerHTML = html;
  } else {
    const row = replayData.trace.steps[f.step - 1];
    body.innerHTML = row?.policy
      ? `<pre class="mono-dim" style="white-space:pre-wrap">${esc(JSON.stringify(row.policy, null, 2))}</pre>`
      : `<p class="mono-dim">No policy data on this step.</p>`;
  }
}

function updateAllUI() {
  const isLive = mode === "live";
  $("liveModeBtn").classList.toggle("active", isLive);
  $("replayModeBtn").classList.toggle("active", !isLive);
  $("liveBar").hidden = !isLive;
  $("replayBar").hidden = isLive;
  $("liveSidebar").hidden = !isLive;
  $("replaySidebar").hidden = isLive;
  if (!isLive) {
    $("inspector").hidden = true;
    $("abilityBar").hidden = true;
    $("modeBanner").hidden = true;
    updateReplayUI();
  } else {
    updateLiveUI();
  }
}

// ---------- Event Wiring ----------
$("liveModeBtn").onclick = () => {
  mode = "live";
  replayPlaying = false;
  if (catalog) board.resize(catalog.layout);
  updateAllUI();
};

$("replayModeBtn").onclick = async () => {
  liveRunning = false;
  placingTower = null;
  ghost = null;
  targetMode = null;
  try {
    await ensureReplayLoaded();
    mode = "replay";
    board.resize(replayData.layout);
    updateAllUI();
  } catch (e) {
    toast(e.message);
  }
};

$("gridToggle").onclick = () => {
  showGrid = !showGrid;
  $("gridToggle").classList.toggle("active", showGrid);
};

$("livePlayBtn").onclick = () => {
  if (!live || live.state.phase !== "playing") return;
  if (!live.state.active) {
    sendLiveAction({ op: "start" });
  } else {
    liveRunning = !liveRunning;
    updateAllUI();
  }
};

for (const btn of document.querySelectorAll(".speed-btn")) {
  btn.onclick = () => {
    liveSpeed = Number(btn.dataset.speed);
    for (const b of document.querySelectorAll(".speed-btn")) b.classList.toggle("active", b === btn);
    updateAllUI();
  };
}

$("stepTickBtn").onclick = () => {
  liveRunning = false;
  stepLive(1);
};

$("collectAllBtn").onclick = () => sendLiveAction({ op: "collect" });

$("undoBtn").onclick = async () => {
  liveRunning = false;
  try {
    live = await http("POST", "/live/undo", {});
    selectedTowerId = null;
    targetMode = null;
    updateAllUI();
  } catch (e) {
    toast(e.message);
  }
};

$("resetBtn").onclick = async () => {
  liveRunning = false;
  placingTower = null;
  ghost = null;
  selectedTowerId = null;
  targetMode = null;
  try {
    live = await http("POST", "/live/reset", {});
    updateAllUI();
  } catch (e) {
    toast(e.message);
  }
};

$("exportTrace").onclick = async () => {
  try {
    const tr = mode === "live" ? await http("GET", "/live/trace") : replayData?.trace;
    if (!tr) return;
    const url = URL.createObjectURL(new Blob([JSON.stringify(tr, null, 2)], { type: "application/json" }));
    const a = document.createElement("a");
    a.href = url;
    a.download = `popcount-${catalog.layout.map}-${mode}.json`;
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 2000);
  } catch (e) {
    toast(e.message);
  }
};

$("openTrace").onclick = () => $("fileInput").click();
$("fileInput").onchange = async () => {
  const file = $("fileInput").files[0];
  $("fileInput").value = "";
  if (!file) return;
  try {
    const parsed = JSON.parse(await file.text());
    const d = await http("POST", "/api", { trace: parsed });
    prepareReplay(d);
    replayData = d;
    replayCursor = 0;
    replayPlaying = false;
    mode = "replay";
    board.resize(replayData.layout);
    updateAllUI();
  } catch (e) {
    toast(e.message);
  }
};

// Shop category tabs & tower/power/item/spell selection
$("shopTabs").onclick = (e) => {
  const b = e.target.closest("button[data-cat]");
  if (!b) return;
  shopCategory = b.dataset.cat;
  for (const x of $("shopTabs").querySelectorAll("button")) x.classList.toggle("active", x === b);
  renderShop();
};

$("shopBody").onclick = (e) => {
  const card = e.target.closest("button");
  if (!card || card.disabled) return;
  if (card.dataset.shop) {
    const name = card.dataset.shop;
    targetMode = null;
    if (placingTower === name) {
      placingTower = null;
      ghost = null;
    } else {
      placingTower = name;
      selectedTowerId = null;
      ghost = liveCursor ? { tower: name, x: liveCursor[0], y: liveCursor[1], valid: true } : null;
    }
    updateAllUI();
    return;
  }
  if (card.dataset.power) {
    const kind = card.dataset.power;
    if (card.dataset.targeted === "1") {
      placingTower = null;
      ghost = null;
      targetMode = { kind: "power", power: kind, prompt: `Power ${kind}: Click target position` };
      updateAllUI();
    } else {
      sendLiveAction({ op: "power", power: kind });
    }
    return;
  }
  if (card.dataset.item) {
    placingTower = null;
    ghost = null;
    targetMode = { kind: "item", item: card.dataset.item, prompt: `Geraldo ${card.dataset.item}: Click map or tower` };
    updateAllUI();
    return;
  }
  if (card.dataset.spell) {
    sendLiveAction({ op: "spell", spell: card.dataset.spell });
  }
};

// Inspector interactions
$("inspector").onclick = (e) => {
  const b = e.target.closest("button");
  if (!b || b.disabled) return;
  const id = selectedTowerId;
  if (b.dataset.upgrade != null) {
    sendLiveAction({ op: "upgrade", id, path: Number(b.dataset.upgrade) });
    return;
  }
  if (b.dataset.pet != null) {
    targetMode = { kind: "pet", id, path: Number(b.dataset.pet), prompt: `Move Beast P${Number(b.dataset.pet) + 1}: Click new location` };
    updateAllUI();
    return;
  }
  if (b.dataset.merge != null) {
    const path = Number(b.dataset.merge);
    const m = live.extras?.[String(id)]?.merges?.find((x) => x.path === path);
    targetMode = { kind: "merge", id, path, validTowers: m?.targets ?? [], prompt: `Merge Beast P${path + 1}: Click target Beast Handler` };
    updateAllUI();
    return;
  }
  switch (b.dataset.act) {
    case "close":
      selectedTowerId = null;
      updateAllUI();
      break;
    case "sell":
      sendLiveAction({ op: "sell", id });
      break;
    case "targetNext":
      sendLiveAction({ op: "target", id, previous: false });
      break;
    case "targetPrev":
      sendLiveAction({ op: "target", id, previous: true });
      break;
    case "level":
      sendLiveAction({ op: "level", id });
      break;
    case "aim1":
      targetMode = { kind: "aim", id, pointsNeeded: 1, prompt: "Set Target: Click anywhere on the map" };
      updateAllUI();
      break;
    case "aim2":
      targetMode = { kind: "aim", id, pointsNeeded: 2, firstPoint: null, prompt: "Set Patrol: Click Point 1" };
      updateAllUI();
      break;
    case "collect":
      sendLiveAction({ op: "collect", id });
      break;
    case "deposit":
      sendLiveAction({ op: "deposit", id });
      break;
    case "focus":
      sendLiveAction({ op: "focus", id });
      break;
    case "marked":
      sendLiveAction({ op: "marked", id });
      break;
    case "toggle":
      sendLiveAction({ op: "toggle", id });
      break;
    case "link":
      targetMode = {
        kind: "link",
        id,
        validTowers: live.state.towers.filter((x) => x.id !== id).map((x) => x.id),
        prompt: "Tech Bot Link: Click a tower with an ability",
      };
      updateAllUI();
      break;
    case "ambush":
      targetMode = { kind: "ambush", id, prompt: "Tech Bot Ambush: Click track point" };
      updateAllUI();
      break;
    case "paragon":
      sendLiveAction({ op: "paragon", id, cashInvestment: paragonExtraCash });
      paragonExtraCash = 0;
      break;
  }
};

$("inspector").oninput = (e) => {
  if (e.target.id === "paragonSlider") {
    paragonExtraCash = Number(e.target.value) || 0;
    renderInspector();
  }
};

// Ability bar clicks
$("abilityBar").onclick = (e) => {
  const b = e.target.closest("button[data-ability]");
  if (!b || b.disabled) return;
  const ab = live.state.abilities.find((a) => a.id === Number(b.dataset.ability));
  triggerAbility(ab);
};

// Canvas pointer interactions (continuous free placement + direct obstacle/gizmo/tower clicks!)
function findPropAt(pt) {
  if (!pt || !live) return null;
  const activeMap = live.mapState ?? catalog.layout;
  for (const g of activeMap.gizmos ?? []) {
    if (!g.isDisabled && g.active !== false && Math.hypot(g.x - pt[0], g.y - pt[1]) <= 6.2) {
      return { type: "gizmo", ...g };
    }
  }
  for (const o of activeMap.obstacles ?? []) {
    if (!o.isDisabled && o.active !== false && Math.hypot(o.x - pt[0], o.y - pt[1]) <= 6.2) {
      return { type: "obstacle", ...o };
    }
  }
  return null;
}

$("board").onpointermove = (e) => {
  const pt = board.point(e);
  liveCursor = pt;
  if (mode !== "live" || !live) return;

  if (placingTower) {
    if (!pt) {
      ghost = null;
      return;
    }
    const [x, y] = pt;
    ghost = {
      ...(ghost || {}),
      tower: placingTower,
      x,
      y,
    };
    schedulePreview({ op: "place", tower: placingTower, x, y }, (res) => {
      if (placingTower && ghost) {
        ghost = { ...ghost, ...res };
      }
    });
    return;
  }

  if (targetMode) {
    targetMode.cursor = pt;
    if (pt && ["aim", "pet", "power", "abilityPoint"].includes(targetMode.kind)) {
      const [x, y] = pt;
      let req = null;
      if (targetMode.kind === "aim") {
        req = targetMode.firstPoint
          ? { op: "aim", id: targetMode.id, x: targetMode.firstPoint[0], y: targetMode.firstPoint[1], x2: x, y2: y }
          : { op: "aim", id: targetMode.id, x, y };
      } else if (targetMode.kind === "pet") {
        req = { op: "pet", id: targetMode.id, path: targetMode.path, x, y };
      } else if (targetMode.kind === "power") {
        req = { op: "power", power: targetMode.power, x, y };
      } else if (targetMode.kind === "abilityPoint") {
        req = targetMode.firstPoint
          ? { op: "ability", id: targetMode.ability.id, x: targetMode.firstPoint[0], y: targetMode.firstPoint[1], x2: x, y2: y }
          : { op: "ability", id: targetMode.ability.id, x, y };
      }
      if (req && (!targetMode.pointsNeeded || targetMode.pointsNeeded === 1 || targetMode.firstPoint)) {
        schedulePreview(req, (res) => {
          if (targetMode) targetMode.valid = res.valid;
        });
      }
    }
    return;
  }

  const towers = live.state.towers;
  const hitTower = pt ? towers.findLast((t) => containsTower(t, catalog.towers[t.tower], pt)) : null;
  hoveredTowerId = hitTower ? hitTower.id : null;
  hoveredProp = hitTower ? null : findPropAt(pt);
  $("board").style.cursor = hoveredTowerId || hoveredProp ? "pointer" : "default";
};

$("board").onpointerleave = () => {
  liveCursor = null;
  hoveredTowerId = null;
  hoveredProp = null;
  if (placingTower) ghost = null;
  if (targetMode) targetMode.cursor = null;
};

$("board").onclick = (e) => {
  const pt = board.point(e);
  if (!pt) return;
  const [x, y] = pt;

  if (mode === "replay" && replayData) {
    const st = replayState(replayCompleted());
    const hit = st.towers.findLast((t) => containsTower(t, replayData.towers[t.tower], pt));
    selectedTowerId = hit && hit.id !== selectedTowerId ? hit.id : null;
    return;
  }
  if (!live) return;

  // 1. Continuous Free Placement
  if (placingTower) {
    const rx = Math.round(x * 100) / 100;
    const ry = Math.round(y * 100) / 100;
    sendLiveAction({ op: "place", tower: placingTower, x: rx, y: ry }, e.shiftKey);
    return;
  }

  // 2. Targeted Action Mode (Aim, Patrol, Ability, Power, Item, Pet, Merge, Link, Ambush)
  if (targetMode) {
    const tm = targetMode;
    const hitTower = live.state.towers.findLast((t) => containsTower(t, catalog.towers[t.tower], pt));
    if (tm.kind === "abilityTower") {
      if (hitTower && tm.validTowers.includes(hitTower.id)) {
        sendLiveAction({ op: "ability", id: tm.ability.id, target: hitTower.id });
      } else {
        toast("Select a highlighted tower.");
      }
      return;
    }
    if (tm.kind === "merge") {
      if (hitTower && tm.validTowers.includes(hitTower.id)) {
        sendLiveAction({ op: "merge", id: tm.id, path: tm.path, target: hitTower.id });
      } else {
        toast("Select a valid target Beast Handler.");
      }
      return;
    }
    if (tm.kind === "link") {
      if (hitTower && hitTower.id !== tm.id) {
        sendLiveAction({ op: "link", id: tm.id, target: hitTower.id });
      }
      return;
    }
    const rx = Math.round(x * 100) / 100;
    const ry = Math.round(y * 100) / 100;
    if (tm.kind === "aim") {
      if (tm.pointsNeeded === 2 && !tm.firstPoint) {
        tm.firstPoint = [rx, ry];
        tm.prompt = "Set Patrol: Click Point 2";
        updateAllUI();
        return;
      }
      if (tm.pointsNeeded === 2) {
        sendLiveAction({ op: "aim", id: tm.id, points: [{ x: tm.firstPoint[0], y: tm.firstPoint[1] }, { x: rx, y: ry }] });
      } else {
        sendLiveAction({ op: "aim", id: tm.id, x: rx, y: ry });
      }
      return;
    }
    if (tm.kind === "abilityPoint") {
      if (tm.pointsNeeded === 2 && !tm.firstPoint) {
        tm.firstPoint = [rx, ry];
        tm.prompt = `${tm.ability.name}: Click second point`;
        updateAllUI();
        return;
      }
      if (tm.pointsNeeded === 2) {
        sendLiveAction({ op: "ability", id: tm.ability.id, points: [{ x: tm.firstPoint[0], y: tm.firstPoint[1] }, { x: rx, y: ry }] });
      } else {
        sendLiveAction({ op: "ability", id: tm.ability.id, x: rx, y: ry });
      }
      return;
    }
    if (tm.kind === "power") return sendLiveAction({ op: "power", power: tm.power, x: rx, y: ry });
    if (tm.kind === "item") return sendLiveAction({ op: "item", item: tm.item, x: rx, y: ry });
    if (tm.kind === "pet") return sendLiveAction({ op: "pet", id: tm.id, path: tm.path, x: rx, y: ry });
    if (tm.kind === "ambush") return sendLiveAction({ op: "ambush", id: tm.id, x: rx, y: ry });
    return;
  }

  // 3. Direct Tower Selection
  const hitTower = live.state.towers.findLast((t) => containsTower(t, catalog.towers[t.tower], pt));
  if (hitTower) {
    selectedTowerId = hitTower.id === selectedTowerId ? null : hitTower.id;
    paragonExtraCash = 0;
    updateAllUI();
    return;
  }

  // 4. Direct Obstacle Removal / Gizmo Activation
  const prop = findPropAt(pt);
  if (prop) {
    sendLiveAction({ op: prop.type === "gizmo" ? "gizmo" : "remove", id: prop.id });
    return;
  }

  // Deselect on empty ground click
  if (selectedTowerId != null) {
    selectedTowerId = null;
    updateAllUI();
  }
};

// Right-click cancels placement or targeting cleanly
$("board").oncontextmenu = (e) => {
  if (placingTower || targetMode) {
    e.preventDefault();
    placingTower = null;
    ghost = null;
    targetMode = null;
    updateAllUI();
  }
};

// Replay controls
$("rPlay").onclick = () => {
  if (!replayData) return;
  if (replayCursor >= replayData.frames.length - 1) replayCursor = 0;
  replayPlaying = !replayPlaying;
  replayLastTs = performance.now();
  replayElapsed = 0;
  updateReplayUI();
};
$("rRestart").onclick = () => {
  replayPlaying = false;
  replayCursor = 0;
  updateReplayUI();
};
$("rBack").onclick = () => {
  replayPlaying = false;
  const s = replayData.frames[replayCursor].step;
  replayCursor = replayData.ends[Math.max(0, s - 1)];
  updateReplayUI();
};
$("rForward").onclick = () => {
  replayPlaying = false;
  const s = replayCompleted();
  replayCursor = replayData.ends[Math.min(replayData.trace.steps.length, s + 1)];
  updateReplayUI();
};
$("rMinus").onclick = () => {
  replayPlaying = false;
  replayCursor = Math.max(0, replayCursor - 1);
  updateReplayUI();
};
$("rPlus").onclick = () => {
  replayPlaying = false;
  replayCursor = Math.min(replayData.frames.length - 1, replayCursor + 1);
  updateReplayUI();
};
$("seek").oninput = () => {
  replayPlaying = false;
  replayCursor = Number($("seek").value);
  updateReplayUI();
};
$("stepsTab").onclick = () => {
  replayTab = "steps";
  $("stepsTab").classList.add("active");
  $("policyTab").classList.remove("active");
  updateReplayUI();
};
$("policyTab").onclick = () => {
  replayTab = "policy";
  $("policyTab").classList.add("active");
  $("stepsTab").classList.remove("active");
  updateReplayUI();
};
$("replayBody").onclick = (e) => {
  const b = e.target.closest("button[data-rstep]");
  if (!b) return;
  replayPlaying = false;
  replayCursor = replayData.ends[Number(b.dataset.rstep)];
  updateReplayUI();
};
$("forkLiveBtn").onclick = async () => {
  if (!replayData) return;
  try {
    live = await http("POST", "/live/reset", { trace: replayData.trace, count: replayCompleted() });
    mode = "live";
    liveRunning = false;
    selectedTowerId = null;
    board.resize(catalog.layout);
    updateAllUI();
  } catch (e) {
    toast(e.message);
  }
};

// Keyboard shortcuts
document.addEventListener("keydown", (e) => {
  if (e.target.matches("input,select,textarea")) return;
  if (e.key === "Escape") {
    placingTower = null;
    ghost = null;
    targetMode = null;
    selectedTowerId = null;
    updateAllUI();
    return;
  }
  if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z" && mode === "live") {
    e.preventDefault();
    $("undoBtn").click();
    return;
  }
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  if (e.key === " ") {
    e.preventDefault();
    if (mode === "live") $("livePlayBtn").click();
    else $("rPlay").click();
    return;
  }
  if (mode === "live" && live) {
    if (e.key === ".") {
      e.preventDefault();
      $("stepTickBtn").click();
    } else if (e.key === "Tab" && selectedTowerId != null) {
      e.preventDefault();
      sendLiveAction({ op: "target", id: selectedTowerId, previous: e.shiftKey });
    } else if ((e.key === "Backspace" || e.key === "Delete") && selectedTowerId != null) {
      e.preventDefault();
      sendLiveAction({ op: "sell", id: selectedTowerId });
    } else if (e.key >= "1" && e.key <= "9") {
      const abs = (live.state.abilities ?? []).filter((a) => !a.passive);
      const ab = abs[Number(e.key) - 1];
      if (ab?.usable) triggerAbility(ab);
    }
  }
});

new ResizeObserver(() => {
  const lay = mode === "replay" && replayData ? replayData.layout : catalog?.layout;
  if (lay) board.resize(lay);
}).observe($("stage"));

initLive();
