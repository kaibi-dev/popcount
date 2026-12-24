import {
  CATEGORY_COLORS,
  containsTower,
  drawAircraft,
  drawBloon,
  drawFootprint,
  drawPickup,
  drawProjectile,
  drawSentry,
  drawTower,
} from "./sprites.js";

const TAU = Math.PI * 2;
const LANE_FALLBACK = ["#ee4d4d", "#3d8cff", "#f5be3d", "#b574f2"];

function disk(c, x, y, r, fill, stroke = null, width = 1) {
  c.beginPath();
  c.arc(x, y, r, 0, TAU);
  if (fill) {
    c.fillStyle = fill;
    c.fill();
  }
  if (stroke) {
    c.strokeStyle = stroke;
    c.lineWidth = width;
    c.stroke();
  }
}

function polyline(c, pts, width, stroke) {
  if (!pts.length) return;
  c.beginPath();
  for (let i = 0; i < pts.length; i++) {
    if (i === 0) c.moveTo(pts[i][0], pts[i][1]);
    else c.lineTo(pts[i][0], pts[i][1]);
  }
  c.lineWidth = width;
  c.strokeStyle = stroke;
  c.lineJoin = "round";
  c.lineCap = "round";
  c.stroke();
}

function areaPath(area) {
  const p = new Path2D();
  for (const ring of [area.points, ...(area.holes ?? [])]) {
    if (!ring?.length) continue;
    p.moveTo(ring[0][0], ring[0][1]);
    for (let i = 1; i < ring.length; i++) p.lineTo(ring[i][0], ring[i][1]);
    p.closePath();
  }
  return p;
}

function visibleSegment([x, y], [x1, y1], bounds) {
  const dx = x1 - x;
  const dy = y1 - y;
  const length = Math.hypot(dx, dy);
  if (!length) return null;
  let lo = 0;
  let hi = 1;
  for (const [p, d, min, max] of [
    [x, dx, bounds[0] + 2.5, bounds[2] - 2.5],
    [y, dy, bounds[1] + 2.5, bounds[3] - 2.5],
  ]) {
    if (!d) {
      if (p < min || p > max) return null;
      continue;
    }
    const a = (min - p) / d;
    const b = (max - p) / d;
    lo = Math.max(lo, Math.min(a, b));
    hi = Math.min(hi, Math.max(a, b));
  }
  if (hi > lo) {
    return {
      x: x + dx * lo,
      y: y + dy * lo,
      angle: Math.atan2(dy, dx),
      length: (hi - lo) * length,
    };
  }
  return null;
}

const SURFACE_STYLE = {
  land: { top: "#72ac4e", bottom: "#56903f", rim: "#467834" },
  water: { top: "#27a6cf", bottom: "#136ca6", rim: "#d2c398" },
  shallowWater: { top: "#5ce0d8", bottom: "#229db3", rim: "#d8dec4" },
  waterMermonkey: { top: "#42cfc8", bottom: "#168aa3", rim: "#cbe6da" },
  ice: { top: "#e3f9ff", bottom: "#9ad7f2", rim: "#72b4d6" },
  track: { top: "#e5c590", bottom: "#cfa26a", rim: "#916941" },
  unplaceable: { top: "#5c6675", bottom: "#3b4352", rim: "#252b36" },
  removable: { top: "#b87f47", bottom: "#804e2a", rim: "#4f2f18" },
  blocker: { top: "#6f7a8c", bottom: "#464e5e", rim: "#262b38" },
};

function drawArea(c, area, bounds) {
  const kind = area.isBlocker ? "blocker" : area.height >= 250 ? "unplaceable" : area.type;
  const path = areaPath(area);
  const [l, t, r, b] = bounds;

  if (area.placementOnly && kind === "unplaceable") {
    c.save();
    c.fillStyle = "#0b18294c";
    c.fill(path, "evenodd");
    c.setLineDash([3, 3]);
    c.strokeStyle = "#9ec0e044";
    c.lineWidth = 0.7;
    c.stroke(path);
    c.restore();
    return;
  }

  const st = SURFACE_STYLE[kind] ?? SURFACE_STYLE.unplaceable;
  const isWater = kind === "water" || kind === "shallowWater" || kind === "waterMermonkey";
  const isRaised = kind === "blocker" || kind === "removable";

  c.save();
  c.lineJoin = "round";

  // Directional drop shadow for raised walls/obstacles or soft recessed border for water/track
  if (isRaised) {
    c.save();
    c.translate(1.5, 2.8);
    c.fillStyle = "#0b131d88";
    c.fill(path, "evenodd");
    c.restore();
  } else if (kind === "track") {
    c.save();
    c.strokeStyle = "#3f5e2c66";
    c.lineWidth = 3.2;
    c.stroke(path);
    c.restore();
  }

  // Main surface gradient
  const grad = c.createLinearGradient(l, t, l + (r - l) * 0.35, b);
  grad.addColorStop(0, st.top);
  grad.addColorStop(1, st.bottom);
  c.fillStyle = grad;
  c.fill(path, "evenodd");

  // Clipped interior texture & bevel lighting
  c.save();
  c.clip(path, "evenodd");

  if (kind === "land") {
    // Soft dappled meadow patches (subtle & organic, zero harsh noise)
    let minX = r, minY = b, maxX = l, maxY = t;
    for (const [x, y] of area.points) {
      minX = Math.min(minX, x);
      minY = Math.min(minY, y);
      maxX = Math.max(maxX, x);
      maxY = Math.max(maxY, y);
    }
    const step = 36;
    for (let gy = Math.floor(Math.max(t, minY) / step); gy <= Math.ceil(Math.min(b, maxY) / step); gy++) {
      for (let gx = Math.floor(Math.max(l, minX) / step); gx <= Math.ceil(Math.min(r, maxX) / step); gx++) {
        const h = Math.imul(gx, 374761393) ^ Math.imul(gy, 668265263);
        const px = gx * step + ((h & 15) - 7);
        const py = gy * step + (((h >> 5) & 15) - 7);
        const rad = 18 + ((h >>> 10) & 15);
        const puff = c.createRadialGradient(px, py, 0, px, py, rad);
        puff.addColorStop(0, h & 32 ? "#9ce06c1a" : "#274d1b16");
        puff.addColorStop(1, "#00000000");
        c.fillStyle = puff;
        c.beginPath();
        c.arc(px, py, rad, 0, TAU);
        c.fill();
      }
    }
    // Soft vignette around playable edges for depth
    const vig = c.createRadialGradient(0, 0, 75, 0, 0, 195);
    vig.addColorStop(0, "#ffffff00");
    vig.addColorStop(1, "#162e1424");
    c.fillStyle = vig;
    c.fillRect(l, t, r - l, b - t);
  } else if (isWater) {
    // Inner shoreline shadow + shallow coastal turquoise glow
    c.strokeStyle = "#08355955";
    c.lineWidth = 6.5;
    c.stroke(path);
    c.strokeStyle = "#76f2f548";
    c.lineWidth = 3.2;
    c.stroke(path);
    // Subtle static specular streaks (animated ripples drawn live on top!)
    let minX = r, minY = b, maxX = l, maxY = t;
    for (const [x, y] of area.points) {
      minX = Math.min(minX, x);
      minY = Math.min(minY, y);
      maxX = Math.max(maxX, x);
      maxY = Math.max(maxY, y);
    }
    const step = 16;
    for (let gy = Math.floor(Math.max(t, minY) / step); gy <= Math.ceil(Math.min(b, maxY) / step); gy++) {
      for (let gx = Math.floor(Math.max(l, minX) / step); gx <= Math.ceil(Math.min(r, maxX) / step); gx++) {
        const h = Math.imul(gx, 73856093) ^ Math.imul(gy, 19349663);
        const px = gx * step + (h & 7);
        const py = gy * step + ((h >> 4) & 7);
        polyline(c, [[px - 4.2, py], [px - 1.2, py - 0.7], [px + 1.8, py], [px + 4.4, py - 0.6]], 0.6, "#d9fdff44");
      }
    }
  } else if (kind === "track") {
    // Recessed sandy edge highlight
    c.strokeStyle = "#8a5f38aa";
    c.lineWidth = 3.2;
    c.stroke(path);
    c.strokeStyle = "#f7dfb566";
    c.lineWidth = 1.1;
    c.stroke(path);
  } else if (kind === "ice") {
    c.strokeStyle = "#ffffff88";
    c.lineWidth = 2.4;
    c.stroke(path);
  } else if (isRaised) {
    // Sunlit top-left bevel & shaded bottom-right rim
    c.save();
    c.translate(0.9, 1.1);
    c.strokeStyle = "#ffffff4a";
    c.lineWidth = 1.6;
    c.stroke(path);
    c.restore();
    if (kind === "removable") {
      c.setLineDash([3.5, 2.5]);
      c.strokeStyle = "#ffdf7b99";
      c.lineWidth = 0.9;
      c.stroke(path);
      c.setLineDash([]);
    }
  } else if (kind === "unplaceable") {
    c.strokeStyle = "#161b2655";
    c.lineWidth = 2.6;
    c.stroke(path);
  }
  c.restore();

  // Outer crisp rim
  if (isWater) {
    c.strokeStyle = st.rim;
    c.lineWidth = 1.8;
    c.stroke(path);
    c.strokeStyle = "#2d4c2455";
    c.lineWidth = 0.6;
    c.stroke(path);
  } else if (kind !== "land") {
    c.strokeStyle = st.rim;
    c.lineWidth = isRaised ? 1.5 : 1.0;
    c.stroke(path);
  }
  c.restore();
}

function drawPathMarkers(c, path, bounds) {
  const segs = [];
  for (let i = 1; i < path.points.length; i++) {
    const seg = visibleSegment(path.points[i - 1], path.points[i], bounds);
    if (seg) segs.push(seg);
  }
  if (!segs.length) return;
  let next = 18;
  for (const seg of segs) {
    c.save();
    c.translate(seg.x, seg.y);
    c.rotate(seg.angle);
    for (; next < seg.length - 6; next += 30) {
      polyline(
        c,
        [
          [next - 1.4, -1.6],
          [next + 0.8, 0],
          [next - 1.4, 1.6],
        ],
        0.8,
        "#fff6de88",
      );
    }
    next -= seg.length;
    if (seg === segs[0]) {
      for (const ox of [0.8, 3.6]) {
        const chevron = [
          [ox - 1.3, -2.5],
          [ox + 1.2, 0],
          [ox - 1.3, 2.5],
        ];
        polyline(c, chevron, 2.2, "#193a2b");
        polyline(c, chevron, 1.15, "#8fff6a");
      }
    }
    if (seg === segs.at(-1)) {
      for (let a = 0; a < 2; a++) {
        for (let b = 0; b < 4; b++) {
          c.fillStyle = (a + b) % 2 ? "#fff6e3" : "#2f2433";
          c.fillRect(seg.length - 1.7 * (a + 1), (b - 2) * 1.7, 1.72, 1.72);
        }
      }
    }
    c.restore();
  }
}

function drawSyntheticGround(c, layout) {
  const [l, t, r, b] = layout.bounds;
  const g = c.createLinearGradient(l, t, r, b);
  g.addColorStop(0, "#72ac4e");
  g.addColorStop(1, "#558e3d");
  c.fillStyle = g;
  c.fillRect(l, t, r - l, b - t);
  for (const path of layout.paths) {
    polyline(c, path.points, 13.5, "#3f5e2c66");
    polyline(c, path.points, 11.4, "#916941");
    polyline(c, path.points, 9.4, "#dfb882");
    drawPathMarkers(c, path, layout.bounds);
  }
}

function drawMapProp(c, item, isGizmo, hovered) {
  if (item.isDisabled || item.active === false) return;
  c.save();
  c.translate(item.x, item.y);
  if (hovered) {
    disk(c, 0, 0, 7.2, "#ffdf6e28", "#ffdf6e", 0.9);
  }
  if (isGizmo) {
    const active = item.canUse !== false;
    disk(c, 0.6, 1.2, 4.8, "#0b131d66");
    disk(c, 0, 0, 4.6, active ? "#1b8aa6" : "#596470", "#132938", 0.8);
    disk(c, 0, 0, 3.1, active ? "#3ad0ed" : "#788492", null);
    polyline(c, [[-1.7, 0], [1.7, 0]], 0.9, "#fff");
    polyline(c, [[0, -1.7], [0, 1.7]], 0.9, "#fff");
  } else {
    disk(c, 0.8, 1.4, 5.2, "#0b131d66");
    disk(c, 0, 0, 4.8, "#995c32", "#472916", 0.8);
    disk(c, 0, -0.4, 3.5, "#d89a52", "#f5cb84", 0.45);
    polyline(c, [[-2.0, -2.0], [2.0, 2.0]], 0.8, "#5c3419");
    polyline(c, [[2.0, -2.0], [-2.0, 2.0]], 0.8, "#5c3419");
  }
  const price = item.price ?? item.cost;
  if (price > 0) {
    c.font = "700 3.4px system-ui, -apple-system, sans-serif";
    c.textAlign = "center";
    c.textBaseline = "middle";
    const text = "$" + Math.round(price);
    const w = c.measureText(text).width + 2.8;
    c.beginPath();
    c.roundRect(-w / 2, 4.2, w, 4.4, 1.2);
    c.fillStyle = "#141926eb";
    c.fill();
    c.strokeStyle = "#ffdf6e88";
    c.lineWidth = 0.4;
    c.stroke();
    c.fillStyle = "#ffdf6e";
    c.fillText(text, 0, 6.5);
  }
  c.restore();
}

function drawReticle(c, x, y, color = "#ffdf6e", label = null) {
  c.save();
  c.translate(x, y);
  disk(c, 0, 0, 5.4, color + "1a", color, 0.75);
  polyline(c, [[-7.2, 0], [-3.2, 0]], 0.75, color);
  polyline(c, [[3.2, 0], [7.2, 0]], 0.75, color);
  polyline(c, [[0, -7.2], [0, -3.2]], 0.75, color);
  polyline(c, [[0, 3.2], [0, 7.2]], 0.75, color);
  disk(c, 0, 0, 1.1, color);
  if (label) {
    c.font = "700 3.4px system-ui";
    c.textAlign = "center";
    c.fillStyle = color;
    c.fillText(label, 0, -7.8);
  }
  c.restore();
}

export class Board {
  constructor(canvas) {
    this.canvas = canvas;
    this.bg = document.createElement("canvas");
    this.towerAngles = new Map();
    this.prevBloons = new Map();
    this.pops = [];
    this.lastTime = performance.now();
  }

  resize(layout) {
    const { canvas, bg } = this;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const cw = (canvas.width = bg.width = Math.max(1, Math.round(canvas.clientWidth * dpr)));
    const ch = (canvas.height = bg.height = Math.max(1, Math.round(canvas.clientHeight * dpr)));
    const [l, t, r, b] = layout.bounds;
    const bw = r - l;
    const bh = b - t;
    const scale = (this.scale = Math.min(cw / bw, ch / bh));
    if (!scale) return;
    const ox = (cw - bw * scale) / 2 - l * scale;
    const oy = (ch - bh * scale) / 2 - t * scale;
    this.transform = [scale, 0, 0, scale, ox, oy];
    this.bounds = layout.bounds;
    this.point = (e) => {
      const box = canvas.getBoundingClientRect();
      const x = (((e.clientX - box.left) * cw) / box.width - ox) / scale;
      const y = (((e.clientY - box.top) * ch) / box.height - oy) / scale;
      return x >= l && x <= r && y >= t && y <= b ? [x, y] : null;
    };
    this.clip = new Path2D();
    this.clip.rect(l, t, bw, bh);
    this.terrainKey = null;
    this.pathSamples = [];
    for (const p of layout.paths ?? []) {
      for (const pt of p.points ?? []) {
        if (pt[0] >= l && pt[0] <= r && pt[1] >= t && pt[1] <= b) this.pathSamples.push(pt);
      }
    }
  }

  nearestPathAngle(x, y) {
    if (!this.pathSamples?.length) return 0;
    let bestD = Infinity;
    let best = null;
    for (const pt of this.pathSamples) {
      const d = (pt[0] - x) ** 2 + (pt[1] - y) ** 2;
      if (d < bestD) {
        bestD = d;
        best = pt;
      }
    }
    return best ? Math.atan2(best[1] - y, best[0] - x) : 0;
  }

  renderBackdrop(layout, mapState) {
    const key = mapState?.patches ? JSON.stringify(mapState.patches) : "base";
    if (this.terrainKey === key) return;
    this.terrainKey = key;
    const c = this.bg.getContext("2d");
    // Clean dark-slate surround behind the framed map arena
    c.fillStyle = "#10141f";
    c.fillRect(0, 0, this.bg.width, this.bg.height);

    c.save();
    c.setTransform(...this.transform);
    const [l, t, r, b] = layout.bounds;
    // Soft outer frame shadow & border around playable arena
    c.save();
    c.fillStyle = "#1a2233";
    c.fillRect(l - 2.2, t - 2.2, r - l + 4.4, b - t + 4.4);
    c.restore();

    c.clip(this.clip);
    let activeLayout = layout;
    if (mapState?.patches) {
      const areas = layout.areas.slice();
      for (const patch of mapState.patches) areas[patch.index] = { ...areas[patch.index], ...patch };
      activeLayout = { ...layout, areas, blockers: mapState.blockers ?? layout.blockers };
    }
    if (!activeLayout.areas?.length) {
      drawSyntheticGround(c, activeLayout);
    } else {
      const areas = activeLayout.areas
        .filter((a) => !a.isDisabled)
        .sort((a, b) => (a.height ?? 0) - (b.height ?? 0));
      for (const area of areas) drawArea(c, area, layout.bounds);
      for (const path of activeLayout.paths ?? []) {
        if (!path.isHidden && path.isActive !== false) drawPathMarkers(c, path, layout.bounds);
      }
      for (const blk of activeLayout.blockers ?? []) {
        if (blk.isDisabled || !(blk.radius > 0)) continue;
        disk(c, blk.x + 1.2, blk.y + 2.2, blk.radius, "#0b131d77");
        disk(c, blk.x, blk.y, blk.radius, "#545d6e", "#252b38", 0.85);
        disk(c, blk.x - blk.radius * 0.12, blk.y - blk.radius * 0.16, blk.radius * 0.76, "#8692a6", "#c9d6e8", 0.45);
      }
    }
    c.restore();
  }

  updatePopFx(bloons, now) {
    // Emit subtle pop sparks when bloons disappear or drop layer inside arena
    const [l, t, r, b] = this.bounds ?? [-150, -116, 150, 116];
    const currCount = bloons.length;
    if (this.lastBloonCount != null && currCount < this.lastBloonCount && this.lastBloonSample) {
      const diff = Math.min(4, this.lastBloonCount - currCount);
      for (let i = 0; i < diff && i < this.lastBloonSample.length; i++) {
        const [bx, by] = this.lastBloonSample[i];
        if (bx >= l && bx <= r && by >= t && by <= b) {
          this.pops.push({ x: bx, y: by, born: now });
        }
      }
      if (this.pops.length > 24) this.pops.splice(0, this.pops.length - 24);
    }
    this.lastBloonCount = currCount;
    this.lastBloonSample = bloons.slice(0, 8);
  }

  draw(scene) {
    if (!this.scale) return;
    const now = performance.now();
    const time = now / 1000;
    const c = this.canvas.getContext("2d");
    const {
      layout,
      mapState,
      towers = [],
      towerSpecs = {},
      extras = {},
      layers = [],
      bloons = [],
      projectiles = [],
      aircraft = [],
      sentries = [],
      pickups = [],
      selected = null,
      hoveredTower = null,
      hoveredProp = null,
      ghost = null,
      targetMode = null,
      showGrid = false,
      gridSites = null,
      liveCursor = null,
    } = scene;

    this.renderBackdrop(layout, mapState);
    c.drawImage(this.bg, 0, 0);

    c.save();
    c.setTransform(...this.transform);
    c.clip(this.clip);
    c.lineJoin = c.lineCap = "round";

    // Optional 237-point RL Grid overlay (only when user toggles Grid ON!)
    if (showGrid && gridSites?.length) {
      for (const [gx, gy] of gridSites) {
        disk(c, gx, gy, 1.05, "#e6ffb544", "#ffffff66", 0.3);
      }
    }

    // Obstacles & Gizmos
    const activeMap = mapState ?? layout;
    for (const item of activeMap.obstacles ?? []) {
      drawMapProp(c, item, false, hoveredProp?.type === "obstacle" && hoveredProp.id === item.id);
    }
    for (const item of activeMap.gizmos ?? []) {
      drawMapProp(c, item, true, hoveredProp?.type === "gizmo" && hoveredProp.id === item.id);
    }

    // Update tower facing angles from live projectiles, explicit aim, or FollowMouse cursor
    const ownerMap = new Map();
    for (const t of towers) ownerMap.set(t.id, t);
    for (const p of projectiles) {
      const ownerId = p[2];
      const angleDeg = p[3];
      if (ownerMap.has(ownerId)) {
        this.towerAngles.set(ownerId, (angleDeg * Math.PI) / 180);
      }
    }
    for (const t of towers) {
      const ex = extras[String(t.id)];
      if (ex?.aim) {
        this.towerAngles.set(t.id, Math.atan2(ex.aim[1] - t.y, ex.aim[0] - t.x));
      } else if ((t.target === "FollowTouch" || t.target === "Normal") && liveCursor) {
        this.towerAngles.set(t.id, Math.atan2(liveCursor[1] - t.y, liveCursor[0] - t.x));
      } else if (!this.towerAngles.has(t.id)) {
        this.towerAngles.set(t.id, this.nearestPathAngle(t.x, t.y));
      }
    }

    // Selected tower range + aim / patrol / totem overlays
    const selectedTower = towers.find((t) => t.id === selected);
    if (selectedTower && !ghost) {
      const radius = selectedTower.range;
      if (radius > 0 && radius < 400) {
        c.save();
        disk(c, selectedTower.x, selectedTower.y, radius, "#26408524", "#ffffffcc", 0.65);
        c.restore();
      }
      const ex = extras[String(selectedTower.id)];
      if (ex?.aim) {
        c.save();
        c.setLineDash([2.2, 2.0]);
        polyline(c, [[selectedTower.x, selectedTower.y], ex.aim], 0.6, "#ffdf6e99");
        c.restore();
        drawReticle(c, ex.aim[0], ex.aim[1], "#ffdf6e");
      }
      if (ex?.waypoints?.length) {
        c.save();
        c.setLineDash([2.4, 2.0]);
        if (ex.waypoints.length === 2) {
          polyline(c, ex.waypoints, 0.8, "#6ee8ffbb");
          drawReticle(c, ex.waypoints[0][0], ex.waypoints[0][1], "#6ee8ff", "A");
          drawReticle(c, ex.waypoints[1][0], ex.waypoints[1][1], "#6ee8ff", "B");
        } else {
          polyline(c, [[selectedTower.x, selectedTower.y], ex.waypoints[0]], 0.65, "#6ee8ff99");
          drawReticle(c, ex.waypoints[0][0], ex.waypoints[0][1], "#6ee8ff");
        }
        c.restore();
      }
      if (ex?.totem) {
        disk(c, ex.totem[0], ex.totem[1], 14, "#74f5e81f", "#74f5e8aa", 0.65);
      }
    }

    // Live pickups (bananas, crates, bloon traps)
    for (const [px, py, pkind] of pickups) {
      drawPickup(c, px, py, pkind);
    }

    // Live Engineer Sentries
    for (const [, sx, sy, sang, choice] of sentries) {
      drawSentry(c, sx, sy, sang, choice);
    }

    // Placed Towers
    const validTargetSet = targetMode?.validTowers ? new Set(targetMode.validTowers) : null;
    for (const t of towers) {
      const spec = towerSpecs[t.tower];
      let highlight = null;
      if (validTargetSet) {
        highlight = validTargetSet.has(t.id) ? "#5cffb0" : null;
      }
      drawTower(c, t, spec, {
        selected: t.id === selected,
        hovered: t.id === hoveredTower,
        angle: this.towerAngles.get(t.id) ?? 0,
        time,
        highlight,
        showFootprint: !!ghost,
      });
      // Beast Handler pets
      const ex = extras[String(t.id)];
      if (ex?.pets) {
        for (const pet of ex.pets) {
          if (!pet.deployed || pet.merged) continue;
          const colors = ["#32a8e8", "#5ec248", "#d98236"];
          const col = colors[pet.path] ?? "#6be0c6";
          disk(c, pet.x, pet.y, 4.6, col + "cc", "#1b1d2b", 0.7);
          disk(c, pet.x, pet.y, 2.2, "#fff", null);
        }
      }
    }

    // Ground & Air Bloons (regular first, MOABs/Bosses on top!)
    for (const u of bloons) {
      const layer = layers[u[4]] ?? {};
      if (layer.moab || layer.bad || layer.boss) continue;
      drawBloon(c, u[0], u[1], u[2], u[3], layer, LANE_FALLBACK[0], u[5] ?? 0, u[6] ?? 0, time);
    }

    // Projectiles
    for (const p of projectiles) {
      const owner = ownerMap.get(p[2]);
      drawProjectile(c, p[0], p[1], p[3] ?? 0, p[4] ?? 0, p[5] ?? 2, owner, owner ? towerSpecs[owner.tower] : null);
    }

    // MOAB-class Blimps & Bosses (airborne above standard bloons & ground towers)
    for (const u of bloons) {
      const layer = layers[u[4]] ?? {};
      if (!(layer.moab || layer.bad || layer.boss)) continue;
      drawBloon(c, u[0], u[1], u[2], u[3], layer, LANE_FALLBACK[0], u[5] ?? 0, u[6] ?? 0, time);
    }

    // Live Flying Aircraft (Ace, Heli, Etienne Drones, Carrier Fighters, Jet)
    for (const [, ax, ay, aang, akind, parked] of aircraft) {
      drawAircraft(c, ax, ay, aang, akind, !!parked, time);
    }

    // Subtle pop bursts
    this.updatePopFx(bloons, now);
    this.pops = this.pops.filter((p) => now - p.born < 180);
    for (const pop of this.pops) {
      const frac = (now - pop.born) / 180;
      c.save();
      c.globalAlpha = 1 - frac;
      c.translate(pop.x, pop.y);
      const r1 = 2 + frac * 5;
      const r2 = 4.5 + frac * 6;
      for (let i = 0; i < 6; i++) {
        const a = (i * TAU) / 6;
        polyline(
          c,
          [
            [Math.cos(a) * r1, Math.sin(a) * r1],
            [Math.cos(a) * r2, Math.sin(a) * r2],
          ],
          0.75,
          "#fff7c2",
        );
      }
      c.restore();
    }

    // Targeted action reticle (Aim / Patrol / Pet / Power / Item / Ability point pick)
    if (targetMode && targetMode.cursor) {
      const [cx, cy] = targetMode.cursor;
      const col = targetMode.valid === false ? "#ff4c65" : "#6effa8";
      if (targetMode.firstPoint) {
        c.save();
        c.setLineDash([2.2, 2.0]);
        polyline(c, [targetMode.firstPoint, [cx, cy]], 0.85, "#6ee8ff");
        c.restore();
        drawReticle(c, targetMode.firstPoint[0], targetMode.firstPoint[1], "#6ee8ff", "1");
      }
      drawReticle(c, cx, cy, col, targetMode.firstPoint ? "2" : null);
    }

    // Continuous live placement ghost (zero grid snapping!)
    if (ghost && Number.isFinite(ghost.x) && Number.isFinite(ghost.y)) {
      const spec = towerSpecs[ghost.tower];
      const valid = ghost.valid !== false;
      const range = ghost.range ?? spec?.range ?? 0;
      if (range > 0 && range < 400) {
        c.save();
        disk(
          c,
          ghost.x,
          ghost.y,
          range,
          valid ? "#ffffff24" : "#e8384d2c",
          valid ? "#ffffffdd" : "#ff4c65dd",
          0.75,
        );
        c.restore();
      }
      drawFootprint(
        c,
        ghost.x,
        ghost.y,
        spec,
        valid ? "#42ff8a3a" : "#ff36524a",
        valid ? "#6effa6" : "#ff455e",
        1.0,
      );
      c.save();
      c.globalAlpha = valid ? 0.86 : 0.55;
      drawTower(c, { tower: ghost.tower, x: ghost.x, y: ghost.y, tiers: [0, 0, 0] }, spec, {
        angle: this.nearestPathAngle(ghost.x, ghost.y),
        time,
      });
      c.restore();

      // Floating price / reason pill above ghost
      const label = valid
        ? "$" + Math.round(ghost.price ?? spec?.price ?? 0)
        : ghost.reason || "Invalid placement";
      c.save();
      c.font = "700 3.6px system-ui, -apple-system, sans-serif";
      c.textAlign = "center";
      c.textBaseline = "middle";
      const tw = c.measureText(label).width + 4.0;
      const py = ghost.y - (spec?.shape?.radius || 7) - 5.2;
      c.beginPath();
      c.roundRect(ghost.x - tw / 2, py - 2.6, tw, 5.2, 1.5);
      c.fillStyle = valid ? "#11241ae8" : "#30121be8";
      c.fill();
      c.strokeStyle = valid ? "#6effa6" : "#ff5268";
      c.lineWidth = 0.45;
      c.stroke();
      c.fillStyle = valid ? "#9affbd" : "#ff9aa7";
      c.fillText(label, ghost.x, py + 0.1);
      c.restore();
    }

    c.restore();
  }
}

export { containsTower, CATEGORY_COLORS };
