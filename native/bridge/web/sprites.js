// BTD6-modeled top-down procedural vector renderer (zero external assets).
// Models use grounded silhouettes, true BTD6 proportions, facing angles,
// upgrade visual evolution, airborne shadows, bloon status overlays, and hit FX.

const TAU = Math.PI * 2;
const INK = "#1b1d2b";
const SNOW = "#f5fbff";
const GOLD = "#ffc947";
const STEEL = "#b8c7d9";

export const CATEGORY_COLORS = {
  Primary: "#3d9bff",
  Military: "#6ec452",
  Magic: "#b270ff",
  Support: "#ff9b3d",
  Hero: "#ffd74a",
  Tower: "#52d0d8",
};

const pathCache = new Map();
function path2d(d) {
  let p = pathCache.get(d);
  if (!p) {
    p = new Path2D(d);
    pathCache.set(d, p);
  }
  return p;
}

function paint(c, d, fill, stroke = INK, width = 0.7) {
  const p = typeof d === "string" ? path2d(d) : d;
  if (fill) {
    c.fillStyle = fill;
    c.fill(p);
  }
  if (stroke && width > 0) {
    c.strokeStyle = stroke;
    c.lineWidth = width;
    c.lineJoin = "round";
    c.lineCap = "round";
    c.stroke(p);
  }
}

function circle(c, x, y, r, fill, stroke = INK, width = 0.7) {
  c.beginPath();
  c.arc(x, y, r, 0, TAU);
  if (fill) {
    c.fillStyle = fill;
    c.fill();
  }
  if (stroke && width > 0) {
    c.strokeStyle = stroke;
    c.lineWidth = width;
    c.stroke();
  }
}

function ellipse(c, x, y, rx, ry, fill, stroke = INK, width = 0.7, rot = 0) {
  c.beginPath();
  c.ellipse(x, y, rx, ry, rot, 0, TAU);
  if (fill) {
    c.fillStyle = fill;
    c.fill();
  }
  if (stroke && width > 0) {
    c.strokeStyle = stroke;
    c.lineWidth = width;
    c.stroke();
  }
}

function roundedRect(c, x, y, w, h, r, fill, stroke = INK, width = 0.7) {
  c.beginPath();
  c.roundRect(x, y, w, h, r);
  if (fill) {
    c.fillStyle = fill;
    c.fill();
  }
  if (stroke && width > 0) {
    c.strokeStyle = stroke;
    c.lineWidth = width;
    c.stroke();
  }
}

export function footprintSize(spec) {
  const { radius, width, height } = spec?.shape ?? {};
  const r = radius || spec?.radius || 6;
  return width > 0 && height > 0 ? [width / 2, height / 2, true] : [r, r, false];
}

export function containsTower(t, spec, [x, y]) {
  const [w, h, rect] = footprintSize(spec);
  const pad = 1.4;
  return rect
    ? Math.abs(x - t.x) <= w + pad && Math.abs(y - t.y) <= h + pad
    : Math.hypot(x - t.x, y - t.y) <= w + pad;
}

export function drawFootprint(c, x, y, spec, fill, stroke, width = 0.8) {
  const [w, h, rect] = footprintSize(spec);
  if (rect) roundedRect(c, x - w, y - h, w * 2, h * 2, 2.2, fill, stroke, width);
  else circle(c, x, y, w, fill, stroke, width);
}

// ---------- Top-Down BTD6 Monkey & Tower Models ----------
// Drawn in normalized [-10..10] design space pointing RIGHT (+x = facing direction).

function monkeyBase(c, fur, face, outfit, ear = "#e6a76c", tail = true) {
  if (tail) {
    c.beginPath();
    c.moveTo(-5, 2.5);
    c.bezierCurveTo(-9.5, 4.5, -10.5, -1.5, -7.8, -3.6);
    c.strokeStyle = INK;
    c.lineWidth = 2.1;
    c.lineCap = "round";
    c.stroke();
    c.strokeStyle = fur;
    c.lineWidth = 1.25;
    c.stroke();
  }
  // Shoulders / torso
  ellipse(c, -0.8, 0, 5.6, 7.1, outfit || fur, INK, 0.85);
  // Ears
  circle(c, -0.5, -6.2, 2.2, fur, INK, 0.65);
  circle(c, -0.5, -6.2, 1.1, ear, null, 0);
  circle(c, -0.5, 6.2, 2.2, fur, INK, 0.65);
  circle(c, -0.5, 6.2, 1.1, ear, null, 0);
  // Head
  ellipse(c, 0.2, 0, 5.6, 5.4, fur, INK, 0.85);
  // Snout / face mask (pointing right)
  ellipse(c, 3.2, 0, 3.1, 3.7, face || "#f7c78a", INK, 0.45);
  // Eyes
  circle(c, 3.4, -1.8, 0.85, INK, null, 0);
  circle(c, 3.4, 1.8, 0.85, INK, null, 0);
  circle(c, 3.7, -2.0, 0.3, "#fff", null, 0);
  circle(c, 3.7, 1.6, 0.3, "#fff", null, 0);
}

function drawTowerModel(c, t, spec, time) {
  const key = (t.tower || "").toLowerCase().replace(/[^a-z]/g, "");
  const [t0, t1, t2] = t.tiers ?? [0, 0, 0];
  const maxTier = Math.max(t0, t1, t2);
  const model = (t.model || "").toLowerCase();

  // Sun Temple / True Sun God / VTSG
  if (t.vengeful || /temple|sungod/.test(model) || (key === "supermonkey" && t0 >= 4)) {
    const v = !!t.vengeful;
    const base1 = v ? "#231122" : "#d89524";
    const base2 = v ? "#3e172f" : "#f5bf38";
    const glow = v ? "#ff2a4b" : "#fff29c";
    roundedRect(c, -9.2, -9.2, 18.4, 18.4, 1.4, base1, INK, 0.85);
    roundedRect(c, -6.8, -6.8, 13.6, 13.6, 1.2, base2, INK, 0.7);
    roundedRect(c, -4.4, -4.4, 8.8, 8.8, 1.0, v ? "#5a142c" : "#ffe169", INK, 0.6);
    // Sun rays
    c.save();
    c.rotate(time * 0.4);
    for (let i = 0; i < 8; i++) {
      paint(c, "M0 -4.8 L1.1 -8.5 L-1.1 -8.5 Z", glow, INK, 0.35);
      c.rotate(TAU / 8);
    }
    c.restore();
    circle(c, 0, 0, 3.2, v ? "#1c0916" : "#fff9d2", glow, 0.9);
    circle(c, 1.0, -1.0, 0.65, glow, null, 0);
    circle(c, 1.0, 1.0, 0.65, glow, null, 0);
    return;
  }

  switch (key) {
    case "dartmonkey": {
      const outfit = t2 >= 3 ? "#39523c" : t0 >= 3 ? "#8b5a34" : t1 >= 4 ? "#2c5de0" : "#9c5c34";
      monkeyBase(c, "#9c5c34", "#f8c98c", outfit);
      if (t2 >= 3) {
        // Crossbow hood + crossbow
        paint(c, "M-5 -5.4 Q-1 -6.2 3 -3.5 L1 0 L3 3.5 Q-1 6.2 -5 5.4 Q-7 0 -5 -5.4 Z", "#354e38", INK, 0.65);
        paint(c, "M2 -0.8 H10.5 V0.8 H2 Z", "#6b4728", INK, 0.5);
        paint(c, "M6 -6.2 Q9.5 0 6 6.2", null, "#e2c87b", 1.3);
        paint(c, "M3 0 H11", null, STEEL, 1.0);
      } else if (t0 >= 3) {
        // Spike-o-pult / Juggernaut spiked ball launcher
        roundedRect(c, 2, -3.5, 6.8, 7, 1.5, "#6b4a2e", INK, 0.65);
        circle(c, 7.6, 0, 2.7, t0 >= 4 ? "#434c59" : "#7e8a99", INK, 0.6);
      } else {
        // Classic dart held forward
        if (t1 >= 2) paint(c, "M-3.5 -5.2 Q1 -4 3.5 -5.2", null, "#e53e3e", 1.5);
        paint(c, "M3.2 2.4 L10.2 0 L3.2 -1.2 L4.4 0.5 Z", STEEL, INK, 0.55);
        paint(c, "M3.0 2.0 L5.2 0.8 L3.2 -0.8", "#e84a3c", INK, 0.45);
      }
      return;
    }

    case "boomerangmonkey": {
      const suit = t0 >= 4 ? "#d93c3c" : t1 >= 3 ? "#4b80d1" : t2 >= 3 ? "#6b4428" : "#d94338";
      monkeyBase(c, "#a85c34", "#f8c98c", suit);
      // Iconic red headband / bionic visor
      paint(c, "M-3.6 -5.2 Q1.2 -4.2 4.2 -3.6 L3.2 -5.4 Q0 -6.4 -4.5 -4.4 Z", suit, INK, 0.5);
      // Curved boomerang / glaive
      if (t0 >= 3) {
        c.save();
        c.translate(7, 2.5);
        c.rotate(time * 6);
        for (let i = 0; i < 3; i++) {
          paint(c, "M0 0 L4.2 -1.3 L2.6 1.8 Z", SNOW, INK, 0.5);
          c.rotate(TAU / 3);
        }
        circle(c, 0, 0, 1.3, "#e03e3e", INK, 0.45);
        c.restore();
      } else {
        paint(c, "M2.5 3.2 Q9.5 4.8 9.2 -2.8 Q7.4 -1.4 6.6 1.6 Q4.8 2.4 2.5 3.2 Z", GOLD, INK, 0.65);
      }
      return;
    }

    case "bombshooter": {
      // Wooden wheeled carriage
      roundedRect(c, -6.5, -7.2, 8.5, 2.6, 0.9, "#8e552c", INK, 0.7);
      roundedRect(c, -6.5, 4.6, 8.5, 2.6, 0.9, "#8e552c", INK, 0.7);
      roundedRect(c, -4.8, -5.0, 7.6, 10.0, 1.5, "#744422", INK, 0.65);
      // Cannon body & barrel
      const body = t1 >= 3 ? "#2b6eb8" : t0 >= 4 ? "#353946" : "#3a3f4d";
      circle(c, -2.0, 0, 5.4, body, INK, 0.85);
      paint(c, "M-1.5 -4.6 L8.6 -3.5 L8.6 3.5 L-1.5 4.6 Z", body, INK, 0.85);
      if (t1 >= 3) {
        // MOAB Mauler shark trim
        paint(c, "M1.5 -3.6 L7.8 -2.8 L7.8 2.8 L1.5 3.6 Z", "#e4ecf5", INK, 0.45);
        paint(c, "M4.5 -2.2 L7.2 0 L4.5 2.2 Z", "#e43b3b", null, 0);
      } else if (t2 >= 3) {
        paint(c, "M0.5 -4.0 H3.0 V4.0 H0.5 Z", "#d64538", INK, 0.45);
      }
      ellipse(c, 8.6, 0, 1.5, 3.5, "#151722", STEEL, 0.75);
      // Highlight along barrel
      paint(c, "M-1.5 -2.2 L6.5 -1.8", null, "#ffffff55", 1.1);
      return;
    }

    case "tackshooter": {
      const body = t0 >= 4 ? "#d94f26" : t1 >= 3 ? "#627385" : t2 >= 4 ? "#2f3340" : "#eb6494";
      const cap = t0 >= 4 ? "#ffcb47" : t2 >= 4 ? "#c93b5b" : "#ffa8c5";
      // 8 radial metallic tack ports
      for (let i = 0; i < 8; i++) {
        c.save();
        c.rotate((i * TAU) / 8);
        roundedRect(c, 4.8, -1.25, 4.2, 2.5, 0.5, STEEL, INK, 0.6);
        c.restore();
      }
      // Octagonal turret body
      circle(c, 0, 0, 6.6, body, INK, 0.85);
      circle(c, 0, 0, 3.6, cap, INK, 0.7);
      circle(c, 0, 0, 1.3, t0 >= 4 ? "#fff3a6" : INK, null, 0);
      return;
    }

    case "icemonkey": {
      // Subtle frost aura ring
      circle(c, 0, 0, 8.8, "#8be8ff28", "#b9f4ff80", 0.6);
      monkeyBase(c, "#d6f7ff", "#eefcff", t0 >= 4 ? "#7acbf5" : "#a8e6ff", "#8cd8f5", false);
      // Frost crown spikes
      paint(c, "M-4 -4.5 L-6 -7.2 L-2 -5.5 L0 -8.2 L2 -5.5 L6 -7.2 L4 -4.5", "#76dcff", INK, 0.55);
      return;
    }

    case "gluegunner": {
      const glue = t0 >= 3 ? "#67eb3b" : t2 >= 3 ? "#f067b4" : "#f7cf39";
      // Backpack tank
      roundedRect(c, -8.4, -4.4, 4.4, 8.8, 1.8, glue, INK, 0.75);
      monkeyBase(c, "#9e5c34", "#f8c98c", "#d9a729");
      // Yellow hazmat helmet + teal visor
      ellipse(c, 0.2, 0, 5.8, 5.6, "#f3c536", INK, 0.75);
      ellipse(c, 3.6, 0, 2.2, 3.6, "#4de0e8", INK, 0.6);
      // Glue nozzle
      roundedRect(c, 4.2, 1.2, 5.5, 2.5, 0.8, "#6f7d8c", INK, 0.6);
      circle(c, 9.8, 2.4, 1.4, glue, INK, 0.5);
      return;
    }

    case "desperado": {
      monkeyBase(c, "#8e4e2a", "#f5c284", "#6b3822");
      // Wide-brim western hat
      ellipse(c, 0, 0, 7.6, 8.2, "#a5602d", INK, 0.8);
      ellipse(c, 0, 0, 4.2, 4.6, "#7b431c", INK, 0.65);
      paint(c, "M-3.5 0 Q0 -1.5 3.5 0", null, "#d9382e", 1.2);
      // Twin revolver barrels
      roundedRect(c, 5.2, -3.5, 5.2, 1.6, 0.4, STEEL, INK, 0.55);
      roundedRect(c, 5.2, 1.9, 5.2, 1.6, 0.4, STEEL, INK, 0.55);
      return;
    }

    case "snipermonkey": {
      monkeyBase(c, "#596b38", "#f4c588", "#4d6032");
      // Boonie bush hat
      ellipse(c, -0.2, 0, 6.4, 6.6, "#657d3e", INK, 0.8);
      ellipse(c, -0.2, 0, 3.8, 4.0, "#4c612d", INK, 0.55);
      // Long sniper rifle + scope
      roundedRect(c, 2.0, 1.2, 11.2, 1.7, 0.4, "#2f3834", INK, 0.65);
      roundedRect(c, 3.8, 0.2, 4.2, 1.1, 0.3, STEEL, INK, 0.45);
      return;
    }

    case "monkeysub": {
      // Water ripple wake
      ellipse(c, 0, 0, 9.6, 6.6, null, "#c8f8ff55", 0.7);
      // Submarine hull pointing right
      const hull = t0 >= 4 ? "#448a5b" : t2 >= 4 ? "#3a4552" : "#7fa044";
      ellipse(c, 0, 0, 8.6, 4.9, hull, INK, 0.85);
      // Tail fins
      paint(c, "M-8.8 -3.6 L-6.2 -1.2 L-6.2 1.2 L-8.8 3.6 Z", "#495866", INK, 0.65);
      // Conning tower & hatch
      roundedRect(c, -2.5, -2.8, 6.0, 5.6, 2.2, "#4d6b56", INK, 0.7);
      circle(c, 1.0, 0, 1.6, t0 >= 3 ? "#6bff78" : GOLD, INK, 0.55);
      // Forward highlight
      paint(c, "M2.5 -2.2 Q5.8 -1.4 7.0 0", null, "#ffffff66", 0.9);
      return;
    }

    case "monkeybuccaneer": {
      ellipse(c, 0, 0, 9.8, 6.2, null, "#c8f8ff4a", 0.7);
      if (t0 >= 4) {
        // Aircraft carrier flight deck
        paint(c, "M-8.5 -5.4 L6.5 -4.6 L9.6 0 L6.5 4.6 L-8.5 5.4 Z", "#5e6a78", INK, 0.85);
        paint(c, "M-6.5 0 H7.2", null, "#f2d35e", 1.1);
        roundedRect(c, -3.2, -5.0, 4.4, 2.3, 0.5, "#3a434e", INK, 0.55);
      } else {
        // Wooden pirate ship hull
        paint(c, "M-8.2 -4.4 Q2 -6.0 9.4 0 Q2 6.0 -8.2 4.4 Q-9.4 0 -8.2 -4.4 Z", "#9a5a2c", INK, 0.85);
        paint(c, "M-6.5 -3.0 Q1.5 -4.2 6.8 0 Q1.5 4.2 -6.5 3.0 Z", "#c68548", INK, 0.45);
        // Side cannons
        roundedRect(c, -1.2, -6.2, 2.2, 2.2, 0.4, "#313642", INK, 0.55);
        roundedRect(c, -1.2, 4.0, 2.2, 2.2, 0.4, "#313642", INK, 0.55);
        // Mast / white sail
        paint(c, "M-0.4 -5.8 Q3.8 0 -0.4 5.8 Q1.2 0 -0.4 -5.8 Z", SNOW, INK, 0.6);
        circle(c, 0, 0, 1.8, "#5a321b", INK, 0.55);
      }
      return;
    }

    case "monkeyace": {
      // Ground runway pad (actual plane flies via live aircraft!)
      roundedRect(c, -9.2, -8.8, 18.4, 17.6, 1.4, "#575e6a", INK, 0.85);
      roundedRect(c, -8.0, -7.2, 16.0, 14.4, 0.8, "#454c56", "#8c96a5", 0.45);
      // Runway centerline dashes
      for (const x of [-5.5, -1.8, 1.9, 5.5]) {
        roundedRect(c, x - 1.1, -0.6, 2.2, 1.2, 0.2, "#f3d259", null, 0);
      }
      // Small parked plane silhouette when idle
      paint(c, "M-4 0 L1 -6.2 L3 -6.2 L0.5 0 L3 6.2 L1 6.2 Z", "#e2dfd0", INK, 0.55);
      paint(c, "M-5.5 0 H5.8", null, "#e2dfd0", 2.0);
      circle(c, 2.0, 0, 1.1, "#3798c9", INK, 0.45);
      return;
    }

    case "helipilot": {
      // Ground H-helipad (actual heli flies via live aircraft!)
      roundedRect(c, -9.0, -9.0, 18.0, 18.0, 1.6, "#545d68", INK, 0.85);
      circle(c, 0, 0, 7.2, "#464f5a", "#f2cb4c", 1.1);
      // Bold yellow H
      paint(c, "M-3.4 -4.2 V4.2 M3.4 -4.2 V4.2 M-3.4 0 H3.4", null, "#f2cb4c", 1.8);
      return;
    }

    case "mortarmonkey": {
      // Sandbagged ring
      for (let i = 0; i < 10; i++) {
        const a = (i * TAU) / 10;
        ellipse(c, Math.cos(a) * 7.2, Math.sin(a) * 7.2, 2.6, 1.8, "#c9aa73", INK, 0.55, a + Math.PI / 2);
      }
      circle(c, 0, 0, 5.8, "#6a7554", INK, 0.65);
      // Mortar base + angled olive barrel
      const tube = t0 >= 4 ? "#424a52" : t2 >= 4 ? "#5a3c35" : "#5e7a3d";
      circle(c, -1.2, 0, 4.3, tube, INK, 0.8);
      paint(c, "M-1.5 -3.6 L7.6 -2.8 L7.6 2.8 L-1.5 3.6 Z", tube, INK, 0.8);
      ellipse(c, 7.6, 0, 1.6, 2.8, "#161822", STEEL, 0.65);
      return;
    }

    case "dartlinggunner": {
      monkeyBase(c, "#4d6d3b", "#f4c588", "#3d5e37");
      // Heavy multi-barrel gatling gun pointing right
      const gun = t0 >= 3 ? "#8b45d9" : t1 >= 3 ? "#4c5c6b" : "#5e7282";
      roundedRect(c, 2.0, -3.4, 9.4, 6.8, 1.4, gun, INK, 0.75);
      paint(c, "M3.0 -1.6 H11.2 M3.0 0 H11.2 M3.0 1.6 H11.2", null, "#212936", 0.75);
      roundedRect(c, 8.2, -3.6, 1.6, 7.2, 0.4, GOLD, INK, 0.45);
      return;
    }

    case "wizardmonkey": {
      const robe = t1 >= 3 ? "#b53c2e" : t2 >= 3 ? "#394857" : "#6c3fb8";
      const trim = t1 >= 3 ? "#ffae3d" : t2 >= 3 ? "#5ff7a4" : "#6ef2ff";
      monkeyBase(c, "#9a5a32", "#f7c78a", robe);
      // Pointed starry wizard hat
      circle(c, -0.2, 0, 6.0, robe, INK, 0.8);
      paint(c, "M-4.8 -2.8 L-7.2 0 L-4.8 2.8 L2.4 3.4 L2.4 -3.4 Z", "#522d91", INK, 0.65);
      circle(c, -1.5, -1.4, 0.7, GOLD, null, 0);
      circle(c, -3.2, 1.0, 0.55, GOLD, null, 0);
      // Glowing magic staff
      paint(c, "M2.0 3.6 L9.6 2.8", null, "#8f592c", 1.4);
      circle(c, 9.8, 2.8, 2.0, trim, INK, 0.55);
      return;
    }

    case "supermonkey": {
      const cape = t2 >= 3 ? "#1e1f2d" : t1 >= 3 ? "#627385" : "#e3363e";
      const suit = t2 >= 3 ? "#2b2e42" : t1 >= 3 ? "#8a99ab" : "#2566e8";
      // Flowing cape trailing behind (-x)
      paint(c, "M-1.5 -5.8 L-9.8 -4.4 L-8.6 0 L-9.8 4.4 L-1.5 5.8 Z", cape, INK, 0.75);
      monkeyBase(c, suit, "#f7c78a", suit, "#f0b476", false);
      // Chest emblem / eyes glow
      if (t0 >= 3) {
        circle(c, 0, 0, 6.0, "#ffd84d", INK, 0.8);
        circle(c, 3.2, -1.7, 1.0, "#fff8c7", null, 0);
        circle(c, 3.2, 1.7, 1.0, "#fff8c7", null, 0);
      } else {
        paint(c, "M1.5 -2.2 L4.2 0 L1.5 2.2 Z", GOLD, INK, 0.45);
      }
      return;
    }

    case "ninjamonkey": {
      const cowl = t2 >= 4 ? "#2c3140" : t1 >= 4 ? "#4a5368" : "#c73139";
      monkeyBase(c, cowl, "#f7c78a", cowl, cowl, false);
      // Ninja hood wrap + headband tails
      paint(c, "M-5 -1.4 L-9.5 -3.6 M-5 1.4 L-9.5 3.6", null, cowl, 1.6);
      ellipse(c, 2.8, 0, 2.2, 3.4, "#f7c78a", INK, 0.45);
      circle(c, 3.2, -1.5, 0.75, INK, null, 0);
      circle(c, 3.2, 1.5, 0.75, INK, null, 0);
      // Held shuriken
      c.save();
      c.translate(7.4, 2.6);
      for (let i = 0; i < 4; i++) {
        paint(c, "M0 0 L2.8 -0.8 L1.2 1.2 Z", STEEL, INK, 0.45);
        c.rotate(TAU / 4);
      }
      c.restore();
      return;
    }

    case "alchemist": {
      const robe = t0 >= 3 ? "#8b343c" : t1 >= 3 ? "#5a3d8c" : "#a13d42";
      monkeyBase(c, "#9e5c34", "#f8c98c", robe);
      // Brass goggles
      circle(c, 3.2, -2.0, 1.7, "#64f0ff", "#d8a43b", 0.75);
      circle(c, 3.2, 2.0, 1.7, "#64f0ff", "#d8a43b", 0.75);
      // Bubbling flask
      circle(c, 7.6, 2.6, 2.5, t0 >= 3 ? "#ffca47" : "#ec4bb4", INK, 0.65);
      circle(c, 7.0, 1.8, 0.7, "#ffffffcc", null, 0);
      return;
    }

    case "druid": {
      const cloak = t0 >= 3 ? "#4b8ad6" : t2 >= 3 ? "#7b2d45" : "#4e8f42";
      monkeyBase(c, "#e6dac4", "#f7d4a5", cloak);
      // Leafy wreath
      for (let i = 0; i < 6; i++) {
        const a = (i * TAU) / 6;
        ellipse(c, Math.cos(a) * 5.2, Math.sin(a) * 5.2, 2.0, 1.1, t0 >= 3 ? "#7de8ff" : "#7ad44c", INK, 0.45, a);
      }
      // Staff
      paint(c, "M2.5 3.8 L9.4 2.2", null, "#734625", 1.3);
      return;
    }

    case "mermonkey": {
      circle(c, 0, 0, 8.6, "#4de8dc28", "#7cf7ec66", 0.6);
      monkeyBase(c, "#2d88ad", "#9ce8f5", "#226d91", "#69f0df", true);
      // Golden trident
      paint(c, "M2.2 2.8 H10.2 M7.2 0.2 L10.2 0.2 L10.2 5.4 L7.2 5.4", null, GOLD, 1.2);
      return;
    }

    case "bananafarm": {
      // Wooden fenced farm plot
      roundedRect(c, -9.2, -9.2, 18.4, 18.4, 1.6, "#7b4e2b", INK, 0.85);
      roundedRect(c, -7.8, -7.8, 15.6, 15.6, 1.0, "#6d8c3a", "#a67542", 0.65);
      if (t1 >= 3) {
        // Monkey Bank roof
        roundedRect(c, -6.5, -6.0, 13.0, 12.0, 1.4, "#2d6e52", INK, 0.75);
        roundedRect(c, -4.5, -4.0, 9.0, 8.0, 0.8, "#d9b44a", INK, 0.6);
        paint(c, "M-1.5 -2.2 H1.8 M-1.5 2.2 H1.8 M0 -3.2 V3.2", null, "#1f4736", 1.1);
      } else {
        // Lush banana palm tree + golden bananas
        for (let i = 0; i < 6; i++) {
          c.save();
          c.rotate((i * TAU) / 6 + 0.3);
          paint(c, "M0 0 Q3 -5 7.5 -2 Q4 3 0 0 Z", i % 2 ? "#59b53b" : "#77cf4a", INK, 0.55);
          c.restore();
        }
        circle(c, 0, 0, 2.8, "#8c572b", INK, 0.6);
        paint(c, "M-3.5 1.8 Q0 5.5 4.2 1.2 Q3.5 6.8 -3.5 4.2 Z", GOLD, INK, 0.55);
      }
      return;
    }

    case "spikefactory": {
      roundedRect(c, -7.2, -7.2, 14.4, 14.4, 2.2, "#4f5866", INK, 0.85);
      roundedRect(c, -5.2, -5.2, 10.4, 10.4, 1.4, "#717c8c", INK, 0.65);
      // Hazard stripes
      paint(c, "M-6.4 -6.4 L-3.6 -6.4 L-6.4 -3.6 Z M6.4 6.4 L3.6 6.4 L6.4 3.6 Z", GOLD, null, 0);
      // Dispenser core
      circle(c, 0, 0, 3.2, "#232834", GOLD, 0.85);
      for (let i = 0; i < 4; i++) {
        c.save();
        c.rotate((i * TAU) / 4);
        paint(c, "M0 -1.2 L1.2 -4.2 L-1.2 -4.2 Z", STEEL, INK, 0.45);
        c.restore();
      }
      return;
    }

    case "monkeyvillage": {
      if (t1 >= 3) {
        // MIB sleek compound
        roundedRect(c, -7.8, -7.8, 15.6, 15.6, 2.4, "#3b4352", INK, 0.85);
        circle(c, 0, 0, 4.6, "#5c687c", "#74e8ff", 0.85);
      } else {
        // Iconic thatched village hut roof
        circle(c, 0, 0, 8.2, "#d89038", INK, 0.85);
        for (let i = 0; i < 8; i++) {
          const a = (i * TAU) / 8;
          paint(c, `M0 0 L${(Math.cos(a) * 8).toFixed(1)} ${(Math.sin(a) * 8).toFixed(1)}`, null, "#9a5d1c", 0.75);
        }
        circle(c, 0, 0, 3.2, "#f5c55a", INK, 0.7);
      }
      if (t1 >= 2) {
        // Radar dish
        circle(c, 4.2, -4.2, 2.6, SNOW, INK, 0.6);
        circle(c, 4.2, -4.2, 0.8, "#e33b3b", null, 0);
      } else {
        paint(c, "M0 0 L0 -8.2 L5.8 -6.0 L0 -3.8 Z", "#e64538", INK, 0.5);
      }
      return;
    }

    case "engineermonkey": {
      monkeyBase(c, "#9e5c34", "#f8c98c", "#54687d");
      // Yellow hard hat
      ellipse(c, 0.2, 0, 5.9, 5.7, "#f7c731", INK, 0.8);
      paint(c, "M-2.2 -5.2 V5.2", null, "#d99d1c", 1.2);
      // Nailgun
      roundedRect(c, 4.2, 1.0, 5.6, 2.6, 0.7, "#6c7a89", INK, 0.6);
      return;
    }

    case "beasthandler": {
      monkeyBase(c, "#855240", "#f4c288", "#5a6b54");
      // Tribal headdress & glowing beast staff
      paint(c, "M-3 -5.5 L-1 -8 L1 -5.8 L3 -7.5 L4 -4.5", "#6be0c6", INK, 0.55);
      paint(c, "M2.4 3.5 L9.8 2.2", null, "#8a5a32", 1.5);
      circle(c, 9.8, 2.2, 1.7, "#6be0c6", INK, 0.5);
      return;
    }

    case "bloonscrapper": {
      roundedRect(c, -7.8, -7.2, 15.6, 14.4, 2.2, "#cc7a2b", INK, 0.85);
      circle(c, -2.5, 0, 3.4, STEEL, INK, 0.7);
      circle(c, 3.5, 0, 3.4, STEEL, INK, 0.7);
      circle(c, -2.5, 0, 1.2, INK, null, 0);
      circle(c, 3.5, 0, 1.2, INK, null, 0);
      return;
    }

    case "skywarden": {
      monkeyBase(c, "#435394", "#f4c588", "#35437c");
      paint(c, "M-2 -5.5 L-8 -8.2 L-6 -2.2 M-2 5.5 L-8 8.2 L-6 2.2", "#9cf2ff", INK, 0.65);
      paint(c, "M3.5 -1.4 L10.2 0 L3.5 1.4 Z", GOLD, INK, 0.55);
      return;
    }

    // Heroes
    case "quincy": {
      monkeyBase(c, "#8c5234", "#f7c78a", "#3d3b4d");
      paint(c, "M-3 -4.6 Q1 -5.8 4.4 -3.2 L3.4 0 L4.4 3.2 Q1 5.8 -3 4.6 Z", "#3d3b4d", INK, 0.55);
      paint(c, "M5.2 -6.8 Q10.6 0 5.2 6.8", null, "#42c5f5", 1.45);
      paint(c, "M2.5 0 H10.8", null, "#ff9d3b", 1.0);
      return;
    }
    case "gwendolin": {
      monkeyBase(c, "#a35234", "#f8c98c", "#d93e24");
      paint(c, "M-4.5 -4.5 Q0 -8.5 5 -4.0 L3 0 L5 4.0 Q0 8.5 -4.5 4.5 Z", "#ff6629", INK, 0.65);
      roundedRect(c, 4.0, 1.0, 6.2, 2.6, 0.8, "#586370", INK, 0.6);
      circle(c, 10.2, 2.3, 1.5, "#ffae36", null, 0);
      return;
    }
    case "strikerjones": {
      monkeyBase(c, "#6b472d", "#f5c284", "#4f6132");
      ellipse(c, 0, 0, 5.8, 5.8, "#5e7538", INK, 0.75);
      roundedRect(c, 1.5, 1.2, 9.6, 3.0, 1.0, "#4c5c30", INK, 0.7);
      return;
    }
    case "obyngreenfoot":
    case "obyn": {
      monkeyBase(c, "#365c78", "#9ae0e8", "#2d4c66");
      paint(c, "M-3 -5 L-6 -8.5 M-1 -5.2 L-2 -8.8 M-3 5 L-6 8.5 M-1 5.2 L-2 8.8", null, "#8a5a32", 1.3);
      circle(c, 8.6, 2.2, 2.0, "#64f0c8", INK, 0.5);
      return;
    }
    case "captainchurchill":
    case "churchill": {
      // Tank treads + hull + turret!
      roundedRect(c, -8.8, -8.0, 17.6, 3.4, 1.0, "#2f363c", INK, 0.75);
      roundedRect(c, -8.8, 4.6, 17.6, 3.4, 1.0, "#2f363c", INK, 0.75);
      roundedRect(c, -7.4, -5.2, 14.8, 10.4, 1.6, "#586e39", INK, 0.85);
      circle(c, -0.5, 0, 4.6, "#6f8a46", INK, 0.75);
      roundedRect(c, 1.8, -1.6, 9.2, 3.2, 0.6, "#46582c", INK, 0.7);
      return;
    }
    case "benjamin": {
      monkeyBase(c, "#855234", "#f8c98c", "#2d3b54");
      roundedRect(c, 3.2, -4.6, 5.4, 9.2, 1.0, "#232a3b", "#64faad", 0.75);
      return;
    }
    case "adora": {
      const dark = !!t.vengeful || /dark|vengeful/.test(model);
      monkeyBase(c, dark ? "#2a162e" : "#f7ebd0", "#fce3ba", dark ? "#4a1730" : "#f2c144");
      paint(c, "M-4 -5.5 L-1 -8.5 L1 -5.5 L4 -8.2 L3 -4.5", dark ? "#ff3b5c" : GOLD, INK, 0.55);
      circle(c, 8.2, 0, 2.2, dark ? "#ff3b5c" : "#fff4a3", dark ? "#ff7894" : GOLD, 0.7);
      return;
    }
    case "admiralbrickell":
    case "brickell": {
      paint(c, "M-8.8 -5.0 L5.8 -4.4 L9.6 0 L5.8 4.4 L-8.8 5.0 Z", "#496178", INK, 0.85);
      circle(c, -1.2, 0, 3.8, SNOW, INK, 0.65);
      roundedRect(c, 2.2, -1.4, 5.4, 2.8, 0.6, "#2c3a47", INK, 0.6);
      return;
    }
    case "etienne": {
      monkeyBase(c, "#8e5434", "#f8c98c", "#2b5cb8");
      ellipse(c, -0.5, 0, 5.8, 5.2, "#1f345c", INK, 0.7);
      roundedRect(c, 4.0, -3.2, 4.2, 6.4, 1.0, "#424b5c", "#74e8ff", 0.6);
      return;
    }
    case "sauda": {
      monkeyBase(c, "#7d4a34", "#f8c98c", "#47345e");
      paint(c, "M3.2 -2.4 L10.8 -5.8 M3.2 2.4 L10.8 5.8", null, "#d9f7ff", 1.45);
      return;
    }
    case "psi": {
      circle(c, 0, 0, 7.6, "#a466ff28", "#c89eff66", 0.6);
      monkeyBase(c, "#8c57c9", "#ecd5ff", "#e88435", "#b282e8", false);
      return;
    }
    case "geraldo": {
      roundedRect(c, -8.5, -5.2, 4.6, 10.4, 1.4, "#9c5c2e", INK, 0.7);
      monkeyBase(c, "#8a4d32", "#f8c98c", "#588c8a");
      return;
    }
    case "corvus": {
      monkeyBase(c, "#2f3d52", "#c8d9eb", "#1f2838");
      circle(c, 8.0, 2.5, 2.2, "#4dfbb3", INK, 0.55);
      return;
    }
    case "silas": {
      circle(c, 0, 0, 8.4, "#88dcff24", "#b8eeff66", 0.6);
      monkeyBase(c, "#4d61a6", "#e0f5ff", "#344682");
      return;
    }
    default: {
      if (/phoenix|bird|eagle|hawk|pouakai/.test(key)) {
        paint(c, "M-6 0 L-2 -8.5 L2 -3 L8.5 0 L2 3 L-2 8.5 Z", "#ff772e", INK, 0.75);
      } else if (/sentry|turret|drone/.test(key)) {
        circle(c, 0, 0, 5.2, "#566375", INK, 0.75);
        roundedRect(c, 1.5, -1.6, 6.8, 3.2, 0.6, STEEL, INK, 0.6);
      } else if (/balloflight|totem/.test(key)) {
        circle(c, 0, 0, 5.5, "#fff49c", GOLD, 1.0);
      } else {
        monkeyBase(c, "#9a5c34", "#f8c98c", CATEGORY_COLORS[spec?.category] || "#4c94b8");
      }
    }
  }
}

export function drawTower(c, t, spec, opts = {}) {
  const { selected = false, hovered = false, angle = 0, time = 0, highlight = null, showFootprint = false } = opts;
  const [w, h, rect] = footprintSize(spec);
  const accent = CATEGORY_COLORS[spec?.category] ?? CATEGORY_COLORS.Tower;
  const fifth = t.tiers?.includes(5);
  const special = t.vengeful ? "#ff3b5c" : t.paragon ? "#6cf2ff" : fifth ? GOLD : null;

  // Grounded contact shadow
  c.save();
  c.translate(0.9, 1.6);
  drawFootprint(c, t.x, t.y, spec, "#0a161248", null, 0);
  c.restore();

  // Optional footprint or selection/ability highlight ring
  if (highlight) {
    drawFootprint(c, t.x, t.y, spec, highlight + "28", highlight, 1.3);
  } else if (selected || hovered || showFootprint) {
    drawFootprint(
      c,
      t.x,
      t.y,
      spec,
      selected ? accent + "24" : "#ffffff12",
      selected ? "#ffffff" : accent + "bb",
      selected ? 1.15 : 0.7,
    );
  }

  // Subtle special aura for T5 / Paragon / VTSG
  if (special) {
    c.save();
    c.globalAlpha = 0.35;
    drawFootprint(c, t.x, t.y, spec, null, special, 1.4);
    c.restore();
  }

  // Draw the top-down BTD6 model
  const visualScale = rect ? Math.min(w, h) / 9.2 : (w * 1.08) / 9.2;
  const rotates = !rect && !/tackshooter|spikefactory|monkeyvillage|bananafarm|bloonscrapper/.test((t.tower || "").toLowerCase());
  c.save();
  c.translate(t.x, t.y);
  if (rect) {
    c.scale(w / 9.4, h / 9.4);
  } else {
    if (rotates) c.rotate(angle);
    c.scale(visualScale, visualScale);
  }
  drawTowerModel(c, t, spec, time);
  c.restore();

  // Stunned indicator
  if (t.stunned) {
    c.save();
    c.translate(t.x, t.y - h - 2.2);
    circle(c, 0, 0, 2.2, "#ffd94a", INK, 0.5);
    c.restore();
  }

  // Subtle camo pip (top-right)
  if (t.camo && (selected || hovered)) {
    c.save();
    c.translate(t.x + w * 0.72, t.y - h * 0.72);
    circle(c, 0, 0, 2.3, "#14261f", "#8cf589", 0.55);
    ellipse(c, 0, 0, 1.4, 0.85, "#c5ffc0", null, 0);
    circle(c, 0, 0, 0.5, INK, null, 0);
    c.restore();
  }

  // Compact upgrade / hero level / paragon pill below tower
  const label = t.vengeful
    ? "VTSG"
    : t.paragon
      ? "P" + t.paragon.degree
      : t.hero?.level
        ? "L" + t.hero.level
        : t.tiers?.some(Boolean)
          ? t.tiers.join("-")
          : "";
  if (label) {
    c.save();
    c.font = "700 3.3px system-ui, -apple-system, sans-serif";
    c.textAlign = "center";
    c.textBaseline = "middle";
    const tw = c.measureText(label).width + 2.4;
    const py = t.y + h + 1.5;
    roundedRect(c, t.x - tw / 2, py - 2.0, tw, 4.0, 1.2, "#121724dd", special || "#ffffff33", 0.35);
    c.fillStyle = special || (t.hero ? GOLD : SNOW);
    c.fillText(label, t.x, py + 0.1);
    c.restore();
  }
}

export function drawTowerPortrait(canvas, spec) {
  const c = canvas.getContext("2d");
  c.clearRect(0, 0, canvas.width, canvas.height);
  const accent = CATEGORY_COLORS[spec?.category] ?? CATEGORY_COLORS.Tower;
  const cx = canvas.width / 2;
  const cy = canvas.height / 2;
  const r = canvas.width * 0.44;
  // Subtle category backdrop glow
  const g = c.createRadialGradient(cx, cy - r * 0.2, 2, cx, cy, r);
  g.addColorStop(0, accent + "3a");
  g.addColorStop(1, "#10162200");
  c.fillStyle = g;
  c.beginPath();
  c.arc(cx, cy, r, 0, TAU);
  c.fill();
  c.save();
  c.translate(cx, cy);
  const scale = canvas.width / 24;
  c.scale(scale, scale);
  c.rotate(-0.35);
  drawTowerModel(c, { tower: spec.tower, tiers: [0, 0, 0] }, spec, 0);
  c.restore();
}

// ---------- Live Aircraft, Sentries & Pickups ----------

export function drawAircraft(c, x, y, angleDeg, kind, parked, time) {
  const rad = (angleDeg * Math.PI) / 180;
  // Ground shadow offset for flying altitude
  if (!parked) {
    c.save();
    c.translate(x + 2.5, y + 6.5);
    c.rotate(rad);
    c.scale(0.85, 0.85);
    ellipse(c, 0, 0, 7.5, 4.5, "#09141044", null, 0);
    c.restore();
  }
  c.save();
  c.translate(x, y);
  c.rotate(rad);
  if (kind === 1) {
    // Heli Pilot
    paint(c, "M-10 -0.9 L-2 -1.2 L-2 1.2 L-10 0.9 Z", "#4d6138", INK, 0.6);
    paint(c, "M-10 -3.2 L-8.6 -3.2 L-8.6 3.2 L-10 3.2 Z", "#6e8452", INK, 0.5);
    ellipse(c, 1.5, 0, 6.2, 4.0, "#5c7840", INK, 0.8);
    ellipse(c, 4.5, 0, 2.8, 2.7, "#7be4ff", INK, 0.55);
    // Spinning 4-blade rotor
    c.save();
    c.rotate(time * 24);
    for (let i = 0; i < 4; i++) {
      roundedRect(c, -0.7, -9.8, 1.4, 9.8, 0.4, "#272e3a99", null, 0);
      c.rotate(TAU / 4);
    }
    circle(c, 0, 0, 1.3, GOLD, INK, 0.5);
    c.restore();
  } else if (kind === 2) {
    // Etienne Drone
    paint(c, "M-4.2 -4.2 L4.2 4.2 M-4.2 4.2 L4.2 -4.2", null, STEEL, 1.2);
    for (const [rx, ry] of [[-4.2, -4.2], [4.2, -4.2], [-4.2, 4.2], [4.2, 4.2]]) {
      circle(c, rx, ry, 2.1, "#4ca4e855", "#9ae8ff", 0.5);
    }
    circle(c, 0, 0, 2.2, "#305896", INK, 0.6);
  } else if (kind === 3 || kind === 4) {
    // Fighter / Jet
    paint(c, "M8.5 0 L2 -7.2 L-2 -7.2 L0.5 -2 L-7.5 -1.6 L-9.2 -4.2 L-9.2 4.2 L-7.5 1.6 L0.5 2 L-2 7.2 L2 7.2 Z", "#6a7b8c", INK, 0.7);
    ellipse(c, 2.5, 0, 2.5, 1.2, "#6ee8ff", INK, 0.45);
  } else if (kind === 5) {
    // Beast / Hover unit
    paint(c, "M8 0 L1 -7.5 L-2 -2.2 L-8 0 L-2 2.2 L1 7.5 Z", "#b56c3d", INK, 0.75);
    circle(c, 3.8, 0, 1.6, "#ffda6e", INK, 0.45);
  } else {
    // Monkey Ace biplane
    paint(c, "M9.0 0 L2.5 -1.8 L-8.5 -1.3 L-9.5 -4.4 L-7.5 -4.4 L-6.2 -1.2 L-6.2 1.2 L-7.5 4.4 L-9.5 4.4 L-8.5 1.3 L2.5 1.8 Z", "#ede9d5", INK, 0.7);
    roundedRect(c, -1.2, -9.2, 4.6, 18.4, 1.6, "#ede9d5", INK, 0.75);
    ellipse(c, -0.4, 0, 2.2, 1.3, "#2d8bc0", INK, 0.5);
    // Spinning prop blur
    paint(c, "M9.5 -3.4 V3.4", null, "#ffffffaa", 1.1);
  }
  c.restore();
}

export function drawSentry(c, x, y, angleDeg, choice) {
  const tints = ["#52c99e", "#4da8ff", "#ff7742", "#c86eff"];
  const tint = tints[choice % tints.length];
  c.save();
  c.translate(x, y);
  circle(c, 0.6, 1.0, 3.8, "#0a161240", null, 0);
  c.rotate((angleDeg * Math.PI) / 180);
  circle(c, 0, 0, 3.5, "#596373", INK, 0.65);
  circle(c, 0, 0, 2.0, tint, INK, 0.45);
  roundedRect(c, 1.2, -1.0, 4.2, 2.0, 0.4, STEEL, INK, 0.5);
  c.restore();
}

export function drawPickup(c, x, y, kind) {
  c.save();
  c.translate(x, y);
  if (kind === 2) {
    // Bloon Trap
    roundedRect(c, -4.5, -3.5, 9.0, 7.0, 1.2, "#46515e", GOLD, 0.8);
    paint(c, "M-3 -1.5 L3 1.5 M3 -1.5 L-3 1.5", null, GOLD, 0.9);
  } else if (kind === 1) {
    // Supply crate
    roundedRect(c, -3.6, -3.6, 7.2, 7.2, 1.0, "#4ca657", INK, 0.65);
    paint(c, "M-1.8 0 H1.8 M0 -1.8 V1.8", null, "#fff8d6", 1.1);
  } else {
    // Golden banana bunch
    circle(c, 0, 0.8, 3.2, "#ffdf4d33", null, 0);
    paint(c, "M-3.2 -1.2 Q0.5 3.6 3.6 -1.6 Q3.4 4.2 -3.2 2.2 Z", GOLD, INK, 0.55);
  }
  c.restore();
}

// ---------- Proportioned BTD6 Bloons, Blimps & Status Overlays ----------

const BLOON_HUES = {
  red: "#ee3239",
  blue: "#2986f5",
  green: "#49c947",
  yellow: "#f7d426",
  pink: "#f763b8",
  black: "#30303e",
  white: "#f5f7fc",
  purple: "#9b3de8",
  zebra: "#f7f6ee",
  lead: "#8996a6",
  rainbow: "#f03c3c",
  ceramic: "#c97f42",
};

const BLIMP_PALETTES = {
  moab: ["#2382e3", "#eef7ff", "#175aa6"],
  bfb: ["#d92638", "#fff0d6", "#8c1522"],
  zomg: ["#222933", "#8ef244", "#3d5928"],
  ddt: ["#232232", "#788ba1", "#e83c58"],
  bad: ["#8e35c4", "#f278f0", "#551c78"],
};

const BOSS_PALETTES = {
  bloonarius: ["#4e8a32", "#d8ff61"],
  lych: ["#252a4a", "#6bfcf0"],
  vortex: ["#1b75ba", "#9efaff"],
  dreadbloon: ["#735c4d", "#ffcf7a"],
  phayze: ["#421861", "#ff4f8b"],
  blastapopoulos: ["#ab2a24", "#ffc84f"],
  diamondback: ["#2f6b56", "#a8ff8c"],
};

const BALLOON_PATH = path2d("M0 -10 C9.2 -10 9.6 3.5 0 10 C-9.6 3.5 -9.2 -10 0 -10 Z");
const HEART_PATH = path2d("M0 -4.8 C-4.8 -13.2 -14.8 -4.4 0 10 C14.8 -4.4 4.8 -13.2 0 -4.8 Z");
const BLIMP_HULL = path2d("M-12.5 0 C-12.5 -8.5 7.5 -9.2 12.6 -3.2 Q15.2 0 12.6 3.2 C7.5 9.2 -12.5 8.5 -12.5 0 Z");
const DDT_HULL = path2d("M-13 -4.2 L-2.5 -7.2 L10.2 -4.0 L15.2 0 L10.2 4.0 L-2.5 7.2 L-13 4.2 L-10.2 0 Z");

function drawStatusEffects(c, flags, scaleR, time) {
  if (!flags) return;
  if (flags & 1) {
    // Frozen ice shell
    circle(c, 0, 0, scaleR * 1.12, "#8eeeff66", "#d8fbff", 0.9);
  }
  if (flags & 2) {
    // Glued sticky splats
    circle(c, -scaleR * 0.35, -scaleR * 0.25, scaleR * 0.32, "#e8d838cc", null, 0);
    circle(c, scaleR * 0.32, scaleR * 0.22, scaleR * 0.26, "#b4e838cc", null, 0);
  }
  if (flags & 4) {
    // Burning / DoT flame ring
    const flick = 1 + 0.12 * Math.sin(time * 22);
    circle(c, 0, 0, scaleR * 1.05 * flick, null, "#ff7828cc", 1.1);
  }
  if (flags & 8) {
    // Stunned orbiting stars
    for (let i = 0; i < 3; i++) {
      const a = time * 6 + (i * TAU) / 3;
      circle(c, Math.cos(a) * scaleR * 0.9, -scaleR * 0.9 + Math.sin(a) * 1.6, 1.4, GOLD, INK, 0.35);
    }
  }
  if (flags & 32) {
    // Trance spiral ring
    circle(c, 0, 0, scaleR * 1.18, null, "#d97affcc", 0.95);
  }
}

export function drawBloon(c, x, y, hp, maxHp, layer = {}, fallback, angleDeg = 0, flags = 0, time = 0) {
  const key = (layer.base || layer.name || "").toLowerCase();
  const baseRadius = layer.radius || 7;
  const ratio = Math.min(1, Math.max(0, hp / (maxHp || layer.hp || 1)));

  if (layer.moab || layer.bad || layer.boss) {
    const scale = (baseRadius * 0.72) / 10;
    const rad = (angleDeg * Math.PI) / 180;
    const isBoss = !!layer.boss;
    const [base, trim, dark] = isBoss
      ? [...(BOSS_PALETTES[Object.keys(BOSS_PALETTES).find((n) => key.includes(n))] ?? ["#8e3143", GOLD]), "#2b1218"]
      : (BLIMP_PALETTES[key] ?? (layer.bad ? BLIMP_PALETTES.bad : BLIMP_PALETTES.moab));
    const hull = key === "ddt" ? DDT_HULL : BLIMP_HULL;

    // Ground shadow offset beneath flying blimp
    c.save();
    c.translate(x + 2.4, y + 6.0);
    c.scale(scale, scale);
    c.rotate(rad);
    paint(c, hull, "#09141046", null, 0);
    c.restore();

    c.save();
    c.translate(x, y);
    c.scale(scale, scale);
    c.rotate(rad);
    // Tail fins
    paint(c, "M-6.5 -4.2 L-14.6 -10.5 L-13.2 -2.4 L-8.5 0 L-13.2 2.4 L-14.6 10.5 L-6.5 4.2 Z", trim, INK, 0.75);
    if (key === "bad" || isBoss) {
      paint(c, "M-6 -3.8 L-4.5 -11.5 L4.5 -6 V6 L-4.5 11.5 L-6 3.8 Z", dark, INK, 0.65);
    }
    paint(c, hull, base, INK, 0.9);
    c.save();
    c.clip(hull);
    // Decorative hull bands
    paint(c, "M-7.5 -9.5 L-5.0 -9.5 Q-8.2 0 -5.0 9.5 H-7.5 Q-10.8 0 -7.5 -9.5 Z M5.5 -9.5 H8.0 Q11.2 0 8.0 9.5 H5.5 Q8.8 0 5.5 -9.5 Z", trim, null, 0);
    // Bottom cylindrical shading + top specular
    paint(c, "M-15 1 Q2 8 16 1 V11 H-15 Z", "#0d0e2444", null, 0);
    paint(c, "M-8 -4.4 Q1 -7.6 8.8 -4.2", null, "#ffffff66", 1.15);
    if (layer.camo) {
      paint(c, "M-13 -5 L-3 -8 L0 -3 L-6 -1 Z M3 -6 L11 -3 L7 1 L2 -1 Z M-8 3 L-2 1 L2 5 L-5 7 Z", "#16352994", null, 0);
      paint(c, "M-10 0 L-4 -2 L-2 1 L-7 3 Z M4 2 L10 3 L7 6 L3 5 Z", "#e2ee9980", null, 0);
    }
    if (layer.fortified) {
      paint(c, "M-8.5 -9.5 H-5.6 V9.5 H-8.5 Z M5.6 -9.5 H8.5 V9.5 H5.6 Z", "#b8743c", "#4d2b1c", 0.65);
    }
    // Damage cracks on blimp hull
    if (ratio < 0.75) paint(c, "M-3 -4 L0 -1 L-2 2 L1 5", null, "#181924cc", 0.9);
    if (ratio < 0.4) paint(c, "M4 -5 L2 -1 L5 1 L3 6", null, "#181924cc", 1.0);
    c.restore();

    // Emblem
    if (key === "bfb") paint(c, "M-3 -3 L3 3 M-3 3 L3 -3", null, trim, 1.8);
    else if (key === "zomg" || isBoss) {
      circle(c, 0, 0, 3.2, trim, INK, 0.55);
      circle(c, -1.1, -0.4, 0.75, INK, null, 0);
      circle(c, 1.1, -0.4, 0.75, INK, null, 0);
    } else if (key === "ddt") {
      paint(c, "M-3.5 -2.6 L5.5 0 L-3.5 2.6 L-0.5 0 Z", "#f03d58", null, 0);
    } else if (key === "bad") {
      paint(c, "M-4.5 2 L-2.5 -2.5 L0 1 L2.5 -2.5 L4.5 2 Z", trim, INK, 0.5);
    }
    c.restore();

    // Status overlays
    if (flags) {
      c.save();
      c.translate(x, y);
      drawStatusEffects(c, flags, baseRadius * 0.65, time);
      c.restore();
    }

    // Crisp HP bar above blimp
    const bw = Math.max(14, baseRadius * 0.95);
    const bh = isBoss ? 3.2 : 2.1;
    const by = y - baseRadius * 0.68 - 3.5;
    roundedRect(c, x - bw / 2, by, bw, bh, 0.8, "#101420dd", "#ffffff33", 0.35);
    c.fillStyle = isBoss ? GOLD : ratio > 0.4 ? "#7ef05c" : ratio > 0.2 ? "#ffbe3d" : "#ff4d4d";
    c.fillRect(x - bw / 2 + 0.4, by + 0.35, Math.max(0.5, (bw - 0.8) * ratio), bh - 0.7);
    return;
  }

  // Standard bloon — properly proportioned (~9.5u across for Red/Blue so it sits cleanly inside the track!)
  const visualR = Math.min(6.4, Math.max(4.1, baseRadius * 0.58));
  const scale = visualR / 10;
  const fill = BLOON_HUES[key] ?? (layer.lead ? BLOON_HUES.lead : fallback);
  const body = layer.regrow ? HEART_PATH : BALLOON_PATH;

  // Soft contact shadow
  ellipse(c, x + 0.8, y + visualR * 0.82, visualR * 0.72, visualR * 0.35, "#09141038", null, 0);

  c.save();
  c.translate(x, y);
  c.scale(scale, scale);

  // Knot at bottom
  paint(c, "M0 8.5 L-2.1 11.4 H2.1 Z", fill, INK, 0.7);
  paint(c, body, fill, key === "purple" ? "#56f5ff" : INK, key === "purple" ? 1.8 : 0.9);
  c.save();
  c.clip(body);
  if (key === "zebra") {
    paint(c, "M-10 -7.5 L5 -4.5 L-10 -3.5 Z M10 -3.5 L-6 -0.5 L10 0.5 Z M-10 0.5 L5 3.5 L-10 4.5 Z M10 4.5 L-3 7.5 L10 8.5 Z", INK, null, 0);
  } else if (key === "rainbow") {
    ["#ff8a2b", "#ffe53b", "#45cf52", "#26c9ee", "#415ce8", "#b34ce8"].forEach((col, i) => {
      c.fillStyle = col;
      c.fillRect(-11, -7.2 + i * 2.8, 22, 3.1);
    });
  } else if (key === "lead") {
    paint(c, "M-10 -3.5 H10 M-10 3.5 H10 M0 -3.5 V3.5", null, "#424e61", 0.85);
    paint(c, "M-10 -2.5 H10 M-10 4.5 H10", null, "#d4e0ec", 0.65);
  } else if (key === "ceramic") {
    paint(c, "M-10 -4.8 Q0 -2.8 10 -4.8 M-10 4.2 Q0 6.2 10 4.2", null, "#7d4323", 1.0);
    if (ratio < 0.99) paint(c, "M-3.5 -9.5 L0 -4.5 L-2 -1.5 L2 1.5 L-1 6.5 M-2 -1.5 L-6.5 0.5", null, "#3e2219", 1.15);
    if (ratio < 0.55) paint(c, "M8 -6 L3.5 -3.5 L5 -0.5 L1.5 2 L5.5 8", null, "#3e2219", 1.25);
  }
  if (layer.camo) {
    paint(c, "M-11 -6 L-2 -9 L0 -4 L-6 -2 Z M2 -7 L10 -4 L6 0 L1 -2 Z M-9 2 L-3 0 L1 5 L-7 7 Z M3 2 L10 3 L7 8 L1 6 Z", "#163529a0", null, 0);
    paint(c, "M-9 -1 L-3 -3 L-1 0 L-6 2 Z M4 0 L9 1 L6 4 L3 3 Z", "#e2ee9990", null, 0);
  }
  if (layer.fortified) {
    paint(c, "M-11 -2 Q0 0 11 -2 V2 Q0 4 -11 2 Z", "#c2783c", "#542f22", 0.85);
    paint(c, "M-9.5 -0.8 Q0 1.0 9.5 -0.8", null, "#ffdfa3", 0.8);
  }
  // Glossy spherical shading + highlight
  paint(c, "M-11 0 Q0 11 10 -2 V11 H-11 Z", "#21122e36", null, 0);
  ellipse(c, -3.5, -4.6, 1.8, 2.5, "#ffffffb0", null, 0, -0.35);
  c.restore();
  c.restore();

  if (flags) {
    c.save();
    c.translate(x, y);
    drawStatusEffects(c, flags, visualR, time);
    c.restore();
  }
}

// ---------- Typed Projectiles ----------

export function drawProjectile(c, x, y, angleDeg, kind, radius, ownerTower, ownerSpec) {
  const rad = (angleDeg * Math.PI) / 180;
  c.save();
  c.translate(x, y);
  c.rotate(rad);

  // Fall back to owner-based kind if catalog attack had generic name
  let k = kind;
  if (k === 0 && ownerTower) {
    const n = ownerTower.tower || "";
    if (/Bomb|Mortar|Churchill|Striker/i.test(n)) k = 1;
    else if (/Boomerang/i.test(n)) k = 2;
    else if (/Ninja/i.test(n)) k = 3;
    else if (/Glue/i.test(n)) k = 4;
    else if (/Ice|Silas/i.test(n)) k = 5;
    else if (/Super|Adora/i.test(n)) k = 6;
    else if (/Wizard|Ezili|Psi|Corvus|Skywarden/i.test(n) || ownerSpec?.category === "Magic") k = 7;
    else if (/Spike|Tack/i.test(n)) k = 8;
    else if (/Gwendolin/i.test(n)) k = 9;
    else if (/Alchemist/i.test(n)) k = 10;
    else if (/Druid|Obyn/i.test(n)) k = 11;
    else if (/Sniper|Desperado/i.test(n)) k = 12;
  }

  switch (k) {
    case 1: // Bomb / Missile
      circle(c, 0, 0, 2.3, "#2a2d3b", INK, 0.55);
      circle(c, 0.7, -0.7, 0.65, "#ffffff99", null, 0);
      paint(c, "M-2.2 0 L-3.6 -0.8", null, "#ffae36", 0.9);
      break;
    case 2: // Boomerang / Glaive
      paint(c, "M-2.5 -3.0 Q3.2 0 -2.5 3.0 Q0 0 -2.5 -3.0 Z", GOLD, INK, 0.5);
      break;
    case 3: // Shuriken / Blade
      for (let i = 0; i < 4; i++) {
        paint(c, "M0 0 L2.6 -0.8 L1.0 1.0 Z", SNOW, INK, 0.4);
        c.rotate(TAU / 4);
      }
      break;
    case 4: // Glue glob
      ellipse(c, 0, 0, 2.2, 1.7, "#f0d43a", "#786214", 0.5);
      break;
    case 5: // Ice shard
      paint(c, "M-3.2 0 L0 -1.5 L3.5 0 L0 1.5 Z", "#d8fbff", "#1caad9", 0.55);
      break;
    case 6: // Laser / Plasma / Sun bolt
      roundedRect(c, -4.2, -1.0, 8.4, 2.0, 1.0, "#ffea6b", "#ff7726", 0.5);
      break;
    case 7: // Magic bolt
      paint(c, "M-4.6 0 L1.0 -1.7 L2.2 0 L1.0 1.7 Z", "#9a5cff", null, 0);
      circle(c, 0.4, 0, 1.45, SNOW, "#b782ff", 0.55);
      break;
    case 8: // Road spikes / Tacks
      if (radius > 4) {
        for (const [sx, sy] of [[-1.6, -1.2], [1.6, -1.0], [0, 1.4]]) {
          paint(c, `M${sx} ${sy - 1.8} L${sx + 1.4} ${sy + 1.2} L${sx - 1.4} ${sy + 1.2} Z`, STEEL, INK, 0.45);
        }
      } else {
        paint(c, "M-2.2 -0.7 L2.4 0 L-2.2 0.7 Z", STEEL, INK, 0.45);
      }
      break;
    case 9: // Flame
      paint(c, "M-3.8 0 Q0 -2.6 3.6 0 Q0 2.6 -3.8 0 Z", "#ff6a26", "#ffd94a", 0.55);
      break;
    case 10: // Acid / Potion
      circle(c, 0, 0, 2.0, "#c84ef0", "#65f778", 0.6);
      break;
    case 11: // Thorn / Vine
      paint(c, "M-2.8 -1.0 L3.0 0 L-2.8 1.0 L-1.6 0 Z", "#63bf40", "#224a1c", 0.5);
      break;
    case 12: // Bullet / Shell
      roundedRect(c, -2.8, -0.7, 5.6, 1.4, 0.5, "#ffe48a", "#9c6218", 0.4);
      break;
    default: // Classic Dart
      paint(c, "M-3.4 -0.9 L0.2 -0.55 L0.2 -1.3 L3.6 0 L0.2 1.3 L0.2 0.55 L-3.4 0.9 L-2.2 0 Z", STEEL, INK, 0.45);
      paint(c, "M-3.4 -0.8 L-1.4 0 L-3.4 0.8", null, "#ee4d3d", 0.65);
  }
  c.restore();
}
