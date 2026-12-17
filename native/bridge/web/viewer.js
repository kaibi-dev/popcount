import { Board } from "./board.js";

const $ = (id) => document.getElementById(id);
const board = new Board($("board"));
let data,
  cursor = 0,
  playing = false,
  tab = "steps",
  branch = null,
  pending = false;
let selected = null,
  placing = null,
  ghost = null,
  fileName = "Greedy run";
let lastTime = 0,
  elapsed = 0,
  errorTimer,
  rendered = "",
  animation;
const icon = (name) => '<svg aria-hidden="true"><use href="#' + name + '"/></svg>';
const esc = (value) =>
  String(value ?? "").replace(
    /[&<>"']/g,
    (s) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[s],
  );
const number = (n) => (Number.isFinite(n) ? String(+n.toFixed(4)) : "—");
const frame = () => data.frames[cursor];
const rows = () => data.trace.steps;
const state = (i) => (i ? rows()[i - 1].after : data.trace.initial);
const step = () => frame().step;
const atEnd = () => data.ends[step()] === cursor;
const completed = () => (atEnd() ? step() : step() - 1);
const current = () => state(completed());
const final = () => current().phase !== "playing";
const forkAt = () => {
  let i = final() ? Math.max(0, completed() - 1) : completed();
  while (i > 0 && data.frames[data.ends[i]].active) i--;
  return i;
};
const currentTowers = () => current().towers;
const price = (n) => '<span class="price">' + esc(number(n)) + " coins</span>";
function error(message) {
  $("error").textContent = message;
  $("error").hidden = false;
  clearTimeout(errorTimer);
  errorTimer = setTimeout(() => ($("error").hidden = true), 5000);
}
async function api(body) {
  const res = await fetch(
    "/api",
    body
      ? { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) }
      : {},
  );
  const result = await res.json();
  if (!res.ok) throw Error(result.error || "Cannot open run");
  return result;
}
async function task(fn) {
  if (pending) return;
  pause();
  pending = true;
  try {
    await fn();
  } catch (e) {
    error(e.message);
  } finally {
    pending = false;
  }
}
function prepare(d) {
  let i = 0;
  d.frames.forEach((f, k) => {
    while (k > d.ends[i]) i++;
    f.step = i;
  });
  return d;
}
function install(d, index) {
  data = d;
  cursor = index;
  placing = null;
  selected = null;
  ghost = null;
  rendered = "";
  $("mapChoice").replaceChildren(...d.scenarios.map((n, i) => new Option(n, i)));
  $("mapChoice").value = d.scenario;
  $("mapName").textContent = d.layout.map;
  $("patch").textContent = d.trace.meta.patch + (d.stride > 1 ? " · every " + d.stride + " ticks" : "");
  $("seek").max = d.frames.length - 1;
  $("total").textContent = " / " + d.frames.at(-1).tick;
  $("marks").innerHTML = d.ends
    .slice(1, -1)
    .map((x) => '<i style="left:' + (100 * x) / (d.frames.length - 1) + '%"></i>')
    .join("");
  board.resize(d.layout);
  update();
}
function load(d, name, preview = false) {
  branch = null;
  tab = "steps";
  fileName = name;
  prepare(d);
  let index = 0;
  if (preview) {
    // Pick a real combat frame with a shot and visible enemies, never a scripted overlay.
    let best = -1;
    d.frames.forEach((f, i) => {
      const score = Math.min(9, f.units.length) + (f.shots.length || f.projectiles.length ? 4 : 0) + (f.wave > 1 ? 1 : 0);
      if (score > best) {
        best = score;
        index = i;
      }
    });
  }
  install(d, index);
}
function draw() {
  if (data) board.draw(data, cursor, currentTowers(), selected, ghost);
}
function role(name) {
  return data.towers[name]?.hero ? "Hero" : "Tower";
}
function stats(t) {
  const attack = data.models[t.model] ?? t;
  const range = number(t.range) + " range";
  if (!attack.period) return range;
  return number(attack.damage) + " damage / " + attack.period + " ticks · " + range;
}
function jump(index) {
  pause();
  placing = null;
  ghost = null;
  selected = null;
  rendered = "";
  cursor = Math.max(0, Math.min(index, data.frames.length - 1));
  update();
}
function pause() {
  cancelAnimationFrame(animation);
  playing = false;
  elapsed = 0;
  $("play").innerHTML = icon("go");
  $("play").ariaLabel = "Play";
  if (data) update();
}
function play() {
  if (playing) {
    pause();
    return;
  }
  if (cursor === data.frames.length - 1) jump(0);
  if (!rows().length) return;
  placing = null;
  ghost = null;
  selected = null;
  playing = true;
  lastTime = performance.now();
  elapsed = 0;
  $("play").innerHTML = icon("stop");
  $("play").ariaLabel = "Pause";
  animation = requestAnimationFrame(animate);
}
function animate(now) {
  if (!playing) return;
  elapsed += Math.min(100, now - lastTime) * Number($("speed").value);
  lastTime = now;
  while (cursor < data.frames.length - 1) {
    const ticks = data.frames[cursor + 1].tick - frame().tick;
    const cost = atEnd() ? 440 : (1000 * Math.max(1, ticks)) / 60;
    if (elapsed < cost) break;
    elapsed -= cost;
    cursor++;
  }
  if (cursor === data.frames.length - 1) pause();
  update();
  if (playing) animation = requestAnimationFrame(animate);
}
function describe(a, i) {
  const t = state(Math.max(0, i - 1)).towers.find((t) => t.id === a.id);
  switch (a.op) {
    case "place":
      return "Place " + a.tower;
    case "upgrade":
      return "Upgrade " + (t?.tower || "#" + a.id);
    case "target":
      return "Cycle target";
    case "sell":
      return "Sell " + (t?.tower || "#" + a.id);
    case "start":
      return "Start wave " + state(Math.max(0, i - 1)).round;
    default:
      return a.op;
  }
}
function detail(a, i) {
  const t = state(i).towers.find((t) => t.id === a.id);
  switch (a.op) {
    case "place":
      return "(" + a.x + ", " + a.y + ")";
    case "upgrade":
      return "Path " + (a.path + 1) + " · Tier " + t.tiers[a.path];
    case "target":
      return "#" + a.id + " · " + t.target;
    case "sell":
      return "#" + a.id;
    default:
      return state(i).tick - state(i - 1).tick + " ticks";
  }
}
function steps() {
  const names = { place: "plus", upgrade: "up", start: "flag", sell: "coin", target: "target" };
  let html = '<div class="line">Decision history <span>' + step() + " / " + rows().length + "</span></div>";
  for (let i = 0; i <= rows().length; i++) {
    const a = rows()[i - 1]?.action,
      value = state(i);
    const change = i ? value.availableCash - state(i - 1).availableCash : 0;
    const kind = a?.op === "start" ? "wave" : a?.op || "idle";
    const note = i ? detail(a, i) : "Tick " + value.tick;
    const title = i ? describe(a, i) : "Initial state";
    html +=
      '<button class="step ' +
      (i === step() ? "selected" : "") +
      '" data-step="' +
      i +
      '">' +
      '<span class="token ' +
      kind +
      '">' +
      icon(names[a?.op] || "rewind") +
      "</span>" +
      "<span><strong>" +
      esc(title) +
      "</strong><small>" +
      esc(note) +
      "</small></span>" +
      '<span class="delta ' +
      (change > 0 ? "positive" : "") +
      '">' +
      (change ? (change > 0 ? "+" : "−") + Math.abs(change) : "") +
      "</span></button>";
  }
  $("panel").innerHTML = html;
  const active = $("panel").querySelector(".selected");
  if (active) {
    const y = active.offsetTop - $("panel").offsetTop;
    if (y + active.offsetHeight > $("panel").scrollTop + $("panel").clientHeight || y < $("panel").scrollTop)
      $("panel").scrollTop = Math.max(0, y - 100);
  }
}
function policy() {
  const i = step(),
    row = rows()[i - 1],
    info = row?.policy;
  let html =
    '<div class="section"><div class="line">Decision ' + i + " <span>of " + rows().length + "</span></div>";
  if (!row) html += "<h2>Initial state</h2><p>Advance one step to inspect a decision.</p>";
  else {
    html += "<h2>" + esc(describe(row.action, i)) + "</h2><p>" + esc(detail(row.action, i)) + "</p>";
    if (!info) html += "<p>This step has no recorded policy data.</p>";
    else {
      html +=
        '<div class="row"><span>Policy</span><strong>' + esc(info.name || "Unnamed") + "</strong></div>";
      for (const [key, label] of [
        ["legalCount", "Legal choices"],
        ["value", "State value"],
        ["entropy", "Entropy"],
        ["reward", "Reward"],
      ]) {
        if (Number.isFinite(info[key]))
          html += '<div class="row"><span>' + label + "</span><b>" + number(info[key]) + "</b></div>";
      }
      if (info.summary) html += "<p>" + esc(info.summary) + "</p>";
      const candidates = Array.isArray(info.candidates) ? info.candidates.slice(0, 20) : [];
      const scores = candidates.map((c) => c?.probability ?? c?.score);
      const max = Math.max(0.00001, ...scores.map((n) => (Number.isFinite(n) ? Math.abs(n) : 0)));
      if (candidates.length)
        html +=
          '<div class="line">' +
          esc(info.metric || "Candidate scores") +
          "</div><p>Click a choice to play a branch.</p>";
      candidates.forEach((c, j) => {
        const a = c?.action;
        if (!a || typeof a.op !== "string") return;
        const yes = Object.keys(row.action).every((k) => row.action[k] === a[k]);
        const name =
          a.op === "place"
            ? a.tower + " (" + a.x + ", " + a.y + ")"
            : describe(a, i) + (a.path != null ? " P" + (Number(a.path) + 1) : "");
        const n = scores[j],
          width = Number.isFinite(n) ? (100 * Math.abs(n)) / max : 0;
        html +=
          '<button class="alternative" data-choice="' +
          j +
          '"><div class="row ' +
          (yes ? "selectedText" : "") +
          '"><span>' +
          esc(name) +
          (yes ? " ✓" : "") +
          "</span><b>" +
          (Number.isFinite(c.probability) ? number(n * 100) + "%" : number(n)) +
          '</b></div><div class="barline"><i class="' +
          (yes ? "picked" : "") +
          '" style="width:' +
          width +
          '%"></i></div></button>';
      });
      html +=
        "<details><summary>Recorded data</summary><pre>" +
        esc(JSON.stringify(info, null, 2)) +
        "</pre></details>";
    }
  }
  $("panel").innerHTML = html + "</div>";
  $("panel").scrollTop = 0;
}
function manual() {
  if (!atEnd() || frame().active) {
    $("panel").innerHTML =
      '<div class="section"><h2>Wave ' +
      frame().wave +
      "</h2><p>Watch the wave or skip ahead to make the next decision.</p></div>";
    return;
  }
  if (final()) {
    $("panel").innerHTML =
      '<div class="section"><h2>' +
      (current().phase === "victory" ? "Victory" : "Defeat") +
      "</h2><p>" +
      current().lives +
      " lives remaining · " +
      frame().cash +
      " coins</p><p>Export this run or rewind to try another choice.</p></div>";
    return;
  }
  const t = currentTowers().find((t) => t.id === selected);
  let html = '<div class="line">Build <span>' + frame().cash + " coins</span></div>";
  for (const [i, [name, s]] of Object.entries(data.towers).entries()) {
    const kind = s.hero ? "prism" : "chime";
    const offer = frame().shop[name];
    html +=
      '<button class="card ' +
      (placing === name ? "chosen" : "") +
      '" data-build="' +
      i +
      '" ' +
      (!offer.available ? "disabled" : "") +
      ">" +
      '<span class="token ' +
      kind +
      '">' +
      icon(kind) +
      "</span><span><strong>" +
      esc(name) +
      "</strong><small>" +
      esc(role(name)) +
      "</small><small>" +
      esc(stats(s)) +
      "</small></span>" +
      price(offer.price) +
      "</button>";
  }
  html += '<div class="section">';
  if (placing) html += "<p>Click a marked site to place " + esc(placing) + ". Press Esc to cancel.</p>";
  else if (t) {
    html +=
      '<div class="row"><strong>' +
      esc(t.tower) +
      " #" +
      t.id +
      "</strong><b>" +
      t.damageDealt +
      " damage</b></div>";
    for (const u of t.upgrades) {
      const delta = data.towers[t.tower].upgrades?.[u.path]?.[u.tier - 1] ?? {};
      const label = Object.entries(delta)
        .filter(([k]) => k !== "cost")
        .map(([k, v]) => (v > 0 ? "+" : "") + v + " " + k)
        .join(", ");
      html +=
        '<button class="card" data-up="' +
        u.path +
        '" ' +
        (u.cost > frame().cash || u.blocked || !u.unlocked ? "disabled" : "") +
        ">" +
        esc(label || "Path " + (u.path + 1)) +
        price(u.cost) +
        "</button>";
    }
    html +=
      '<div class="row"><button id="cycle" ' + (t.targets?.length === 1 ? "disabled" : "") + '>Target · ' +
      esc(t.target) +
      '</button><button id="sell" ' + (t.canSell === false ? "disabled" : "") + '>Sell +' +
      (t.sellFor ?? Math.floor(t.worth / 2)) +
      "</button></div>";
  } else
    html +=
      "<p>" +
      (currentTowers().length
        ? "Select a tower on the map to upgrade, retarget or sell."
        : "Choose a tower, then place it on the map.") +
      "</p>";
  $("panel").innerHTML = html + "</div>";
}
function update() {
  const f = frame(),
    end = atEnd(),
    last = cursor === data.frames.length - 1;
  $("wave").textContent = f.wave + " / " + data.waves;
  $("lives").textContent = f.shield ? f.lives + " +" + f.shield : f.lives;
  $("cash").textContent = f.cash;
  $("tick").textContent = f.tick;
  $("seek").value = cursor;
  $("rail").style.setProperty("--percent", (100 * cursor) / Math.max(1, data.frames.length - 1) + "%");
  $("badge").textContent = final()
    ? current().phase === "victory"
      ? "Victory"
      : "Defeat"
    : playing
      ? "Playing"
      : branch
        ? end
          ? "Your move"
          : "Paused"
        : "Replay";
  $("badge").style.setProperty("--dot", branch ? "#ffcd60" : "#c0f676");
  $("board").style.cursor = placing ? "crosshair" : currentTowers().length ? "pointer" : "default";
  $("source").textContent = (branch ? "Local branch · " : fileName + " · ") + rows().length + " decisions";
  $("back").disabled = $("restart").disabled = $("minus").disabled = !cursor;
  $("forward").disabled = $("plusTick").disabled = last;
  $("play").disabled = !rows().length;
  $("tabs").hidden = !!branch;
  $("manualHead").hidden = !branch;
  const focus = currentTowers().find((t) => t.id === selected);
  $("notice").hidden = !placing && !final() && !focus;
  $("notice").textContent = placing
    ? "Place " + placing + " · click the map"
    : final()
      ? (current().phase === "victory" ? "Victory!" : "Defeat") + " · " + f.lives + " lives remaining"
      : focus
        ? focus.tower + " · " + role(focus.tower) + " · " + stats(focus)
        : "";
  $("stepsTab").classList.toggle("active", tab === "steps");
  $("policyTab").classList.toggle("active", tab === "policy");
  const key = [tab, !!branch, step(), end, selected, placing].join("/");
  if (key !== rendered) {
    rendered = key;
    if (branch) manual();
    else if (tab === "steps") steps();
    else policy();
    $("hint").textContent = branch
      ? !last && end && !f.active
        ? "Your next move replaces later steps on this branch."
        : ""
      : !end || final() || f.active
        ? "Take over just before wave " + state(forkAt()).round + "."
        : "Your original replay stays available.";
    $("take").innerHTML = branch
      ? final()
        ? icon("rewind") + "Retry wave"
        : !end || f.active
          ? icon("next") + "Next decision"
          : icon("go") + "Start wave " + f.wave
      : icon("branch") + "Play from here";
    $("fresh").innerHTML = branch ? icon("rewind") + "Undo decision" : icon("plus") + "New game";
    $("fresh").disabled = !!branch && !cursor;
    $("take").disabled = !!branch && end && !f.active && !final() && f.wave > data.previewEnd;
    if ($("take").disabled) $("take").textContent = "Preview exhausted";
  }
  draw();
}
function requestBranch(count, action) {
  task(async () => {
    const d = prepare(await api({ scenario: data.scenario, trace: data.trace, count, action }));
    if (!branch) branch = { data, cursor, tab };
    const wave = action?.op === "start";
    const keep = selected;
    install(d, wave ? d.ends[count] + 1 : d.frames.length - 1);
    if (wave && cursor < d.frames.length - 1) play();
    else {
      if (action?.op === "place") selected = currentTowers().at(-1).id;
      if (["upgrade", "target"].includes(action?.op)) selected = keep;
      update();
    }
  });
}
function move(action) {
  requestBranch(completed(), action);
}
function back() {
  jump(data.ends[Math.max(0, step() - 1)]);
}
function forward() {
  jump(data.ends[Math.min(rows().length, completed() + 1)]);
}
$("take").onclick = () => {
  if (!branch) requestBranch(forkAt());
  else if (!atEnd() || frame().active) forward();
  else if (final()) requestBranch(forkAt());
  else move({ op: "start" });
};
$("fresh").onclick = () => requestBranch(branch ? Math.max(0, step() - 1) : 0);
$("exit").onclick = () => {
  if (pending) return;
  pause();
  const prev = branch;
  branch = null;
  tab = prev.tab;
  install(prev.data, prev.cursor);
};
$("stepsTab").onclick = () => {
  tab = "steps";
  update();
};
$("policyTab").onclick = () => {
  tab = "policy";
  update();
};
$("panel").onclick = (e) => {
  const b = e.target.closest("button");
  if (!b || pending) return;
  if (b.hasAttribute("data-choice")) {
    const action = rows()[step() - 1].policy.candidates[+b.dataset.choice].action;
    return requestBranch(step() - 1, action);
  }
  if (b.hasAttribute("data-step")) jump(data.ends[+b.dataset.step]);
  if (b.hasAttribute("data-build")) {
    pause();
    const name = Object.keys(data.towers)[+b.dataset.build];
    placing = placing === name ? null : name;
    selected = null;
    ghost = { tower: placing, sitesOnly: true };
    update();
  }
  if (b.hasAttribute("data-up")) move({ op: "upgrade", id: selected, path: +b.dataset.up });
  if (b.id === "cycle") move({ op: "target", id: selected, previous: false });
  if (b.id === "sell") move({ op: "sell", id: selected });
};
function showCandidate(e) {
  if (tab !== "policy" || branch || playing) return;
  const b = e.target.closest("[data-choice]");
  const a = b && rows()[step() - 1]?.policy?.candidates?.[+b.dataset.choice]?.action;
  if (
    a?.op === "place" &&
    Object.hasOwn(data.towers, a.tower) &&
    Number.isFinite(a.x) &&
    Number.isFinite(a.y)
  ) {
    board.draw(data, data.ends[step() - 1], state(step() - 1).towers, null, {
      tower: a.tower,
      x: a.x,
      y: a.y,
    });
  } else draw();
}
$("panel").onpointerover = showCandidate;
$("panel").onfocusin = showCandidate;
$("panel").onpointerleave = draw;
$("panel").onfocusout = draw;
function preview(e) {
  const [x, y] = board.point(e);
  const shop = frame().shop[placing];
  const distance = ([a, b]) => Math.hypot(a - x, b - y);
  if (!shop.sites.length) return { x, y, tower: placing, valid: false };
  const site = shop.sites.reduce((a, b) => distance(a) <= distance(b) ? a : b);
  if (distance(site) > 8) return { x, y, tower: placing, valid: false };
  return { x: site[0], y: site[1], tower: placing, valid: true, price: site[2] };
}
$("board").onpointermove = (e) => {
  if (placing) {
    ghost = preview(e);
    $("notice").textContent = ghost.valid
      ? "Place " + placing + " · " + number(ghost.price) + " coins"
      : "Choose a marked site";
    draw();
  }
};
$("board").onpointerleave = () => {
  ghost = placing ? { tower: placing, sitesOnly: true } : null;
  draw();
};
$("board").onclick = (e) => {
  if (!data || pending) return;
  if (placing) {
    const { x, y, valid } = preview(e);
    if (!valid) return error("Choose an unoccupied marked site.");
    return move({ op: "place", tower: placing, x, y });
  }
  const [x, y] = board.point(e);
  const t = currentTowers().find((t) => Math.hypot(t.x - x, t.y - y) < 7);
  if (t) pause();
  selected = t && selected !== t.id ? t.id : null;
  update();
};
$("play").onclick = play;
$("back").onclick = back;
$("forward").onclick = forward;
$("restart").onclick = () => jump(0);
$("minus").onclick = () => jump(cursor - 1);
$("plusTick").onclick = () => jump(cursor + 1);
$("speed").onchange = () => ($("rate").textContent = Number($("speed").value) + "×");
$("seek").oninput = () => jump(+$("seek").value);
$("mapChoice").onchange = () =>
  task(async () => load(await api({ scenario: +$("mapChoice").value }), "Greedy run", true));
$("open").onclick = () => $("file").click();
$("file").onchange = () =>
  task(async () => {
    const file = $("file").files[0];
    if (!file) return;
    $("file").value = "";
    if (file.size > 4194304) throw Error("Run exceeds 4 MiB");
    load(await api({ trace: JSON.parse(await file.text()) }), file.name);
  });
$("export").onclick = () => {
  const url = URL.createObjectURL(
    new Blob([JSON.stringify(data.trace, null, 2)], { type: "application/json" }),
  );
  const a = document.createElement("a");
  a.href = url;
  a.download = "popcount-" + data.layout.map + "-" + (branch ? "branch" : "run") + ".json";
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 2000);
};
document.addEventListener("keydown", (e) => {
  if (!data || pending || e.ctrlKey || e.altKey || e.metaKey || e.target.matches("select,input")) return;
  const action = {
    ArrowLeft: back,
    ArrowRight: forward,
    ",": () => jump(cursor - 1),
    ".": () => jump(cursor + 1),
    " ": play,
    Escape: () => {
      placing = null;
      ghost = null;
      selected = null;
      update();
    },
  }[e.key];
  if (action) {
    e.preventDefault();
    action();
  }
});
new ResizeObserver(() => {
  if (data) {
    board.resize(data.layout);
    draw();
  }
}).observe($("board"));
task(async () => load(await api(), "Local run", true));
