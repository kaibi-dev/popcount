// The board projects simulation coordinates. Only the Python engine advances play.
const tau = Math.PI * 2;
const palette = ["#ff7757", "#7487ff", "#fcbb37", "#aa78ea"];
function disk(c, x, y, r, color, outline, width = 1) {
  c.beginPath();
  c.arc(x, y, r, 0, tau);
  c.fillStyle = color;
  c.fill();
  if (outline) {
    c.strokeStyle = outline;
    c.lineWidth = width;
    c.stroke();
  }
}
function line(c, points, width, color) {
  c.beginPath();
  points.forEach(([x, y], i) => (i ? c.lineTo(x, y) : c.moveTo(x, y)));
  c.lineWidth = width;
  c.strokeStyle = color;
  c.lineJoin = "round";
  c.lineCap = "round";
  c.stroke();
}
function shape(c, points, color, outline, width = 1) {
  c.beginPath();
  points.forEach(([x, y]) => c.lineTo(x, y));
  c.closePath();
  c.fillStyle = color;
  c.fill();
  if (outline) {
    c.strokeStyle = outline;
    c.lineWidth = width;
    c.lineJoin = "round";
    c.stroke();
  }
}
function tree(c, x, y, r, light) {
  c.save();
  c.translate(x, y);
  c.scale(r, r);
  disk(c, 0.11, 0.34, 1.08, "#335e3836");
  disk(c, 0, 0.06, 1, "#326a49", "#376641", 0.1);
  const leaves = light ? ["#629e41", "#80ba49", "#add455"] : ["#338053", "#4b9b52", "#71bc58"];
  for (let i = 0; i < 7; i++) {
    const a = (i * tau) / 7;
    disk(c, 0.56 * Math.cos(a), 0.54 * Math.sin(a) - 0.12, 0.49, leaves[0]);
  }
  disk(c, 0, -0.29, 0.82, leaves[1]);
  disk(c, -0.24, -0.53, 0.57, leaves[2]);
  disk(c, 0.25, -0.73, 0.32, leaves[2]);
  disk(c, -0.48, -0.69, 0.12, "#ecff9866");
  c.restore();
}
function ground(c, w, h, layout, xy, u) {
  let seed = 7951;
  const rand = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296;
  const grass = c.createLinearGradient(0, 0, 0, h);
  grass.addColorStop(0, "#96c963");
  grass.addColorStop(1, "#79b860");
  c.fillStyle = grass;
  c.fillRect(0, 0, w, h);
  const size = 11 * u;
  for (let i = 0; i < w / size; i++)
    for (let j = 0; j < h / size; j++) {
      c.fillStyle = (i + j) % 2 ? "#ecffb716" : "#e5ffa406";
      c.fillRect(i * size, j * size, size, size);
    }
  // Tufts, clover, pebbles and wildflowers.
  for (let i = 0; i < 590; i++) {
    const x = rand() * w,
      y = rand() * h,
      t = rand();
    if (t < 0.65)
      line(
        c,
        [
          [x - u, y - u * 0.65],
          [x, y],
          [x + u * 0.8, y - u],
        ],
        u * 0.44,
        "#4478374a",
      );
    else if (t < 0.94) disk(c, x, y, rand() * 0.75 * u, "#e0f48880");
    else {
      for (let j = 0; j < 5; j++)
        disk(
          c,
          x + u * Math.cos((j * tau) / 5),
          y + u * Math.sin((j * tau) / 5),
          u * 0.63,
          i % 2 ? "#fff4cd" : "#ffde76",
        );
      disk(c, x, y, u * 0.64, "#e69b35");
    }
  }
  for (const [fx, fy] of [
    [0.06, 0.05],
    [0.96, 0.92],
    [0.02, 0.89],
    [0.97, 0.06],
    [0.5, -0.08],
    [0.47, 1.11],
  ]) {
    for (let i = 0; i < 16; i++) {
      const x = w * fx + (rand() - 0.5) * w * 0.24,
        y = h * fy + (rand() - 0.5) * h * 0.23;
      tree(c, x, y, (2 + rand() * 5.6) * u, rand() > 0.56);
    }
  }
  for (let i = 0; i < 22; i++) {
    const x = rand() * w,
      y = rand() * h;
    if (x > w * 0.24 && x < w * 0.76 && y > 0.19 * h && y < 0.8 * h) continue;
    for (let j = 0; j < 3; j++) {
      const r = u * (1 + rand() * 1.2),
        a = x + rand() * u * 6,
        b = y + rand() * u * 3;
      disk(c, a, b, r, "#799077", "#658668", u * 0.35);
      disk(c, a, b - r * 0.35, r * 0.84, "#b6c4a1");
    }
  }
  const roads = layout.paths.map((p) => p.points.map(xy));
  for (const [width, color, dy] of [
    [12, "#50763688", 0.65],
    [11, "#b87d49", 0],
    [10.2, "#f8d89a", 0],
    [8.7, "#eab775", 0.28],
    [8.2, "#f1c787", 0.05],
  ]) {
    for (const road of roads)
      line(
        c,
        road.map(([x, y]) => [x, y + u * dy]),
        width * u,
        color,
      );
  }
  for (const [i, road] of roads.entries()) {
    for (let j = 1; j < road.length; j++) {
      const [x, y] = road[j - 1],
        dx = road[j][0] - x,
        dy = road[j][1] - y,
        len = Math.hypot(dx, dy);
      c.save();
      c.translate(x, y);
      c.rotate(Math.atan2(dy, dx));
      for (let k = 0; k < (len / u) * 0.5; k++)
        disk(c, rand() * len, (rand() - 0.5) * u * 7, u * (0.13 + rand() * 0.36), "#ba824c50");
      for (let k = 8 * u; k < len - 5 * u; k += 18 * u) {
        line(
          c,
          [
            [k - u, -1.5 * u],
            [k + 0.6 * u, 0],
            [k - u, 1.5 * u],
          ],
          u * 0.74,
          "#fff3cebf",
        );
      }
      if (j === 1) {
        for (let k = 0; k < 2; k++)
          line(
            c,
            [
              [u * (1.4 + k * 2), -2 * u],
              [u * (3.2 + k * 2), 0],
              [u * (1.4 + k * 2), 2 * u],
            ],
            u * 1.05,
            palette[i % 4],
          );
      }
      if (j === road.length - 1) {
        for (let a = 0; a < 2; a++)
          for (let b = 0; b < 5; b++) {
            c.fillStyle = (a + b) % 2 ? "#fff5db" : "#75533f";
            c.fillRect(len - (a + 1) * 1.65 * u, (b - 2.5) * 1.65 * u, 1.66 * u, 1.66 * u);
          }
      }
      c.restore();
    }
  }
}
function turret(c, x, y, t, u, selected) {
  c.save();
  c.translate(x, y);
  c.scale(u, u);
  disk(c, 0.25, 1.4, 6.6, "#30492565");
  disk(c, 0, 0.7, 6.2, "#8f8566", "#4a5045", 0.75);
  disk(c, 0, 0, 6, "#ffedba", "#575440", 0.6);
  const prism = !!t.hero;
  disk(c, 0, 0, 4.9, prism ? "#61579c" : "#1f7478", "#fff6db", 0.48);
  if (selected) {
    c.beginPath();
    c.arc(0, 0, 7.4, 0, tau);
    c.strokeStyle = "#fbfff2";
    c.lineWidth = 0.75;
    c.stroke();
  }
  if (prism) {
    shape(
      c,
      [
        [0, -7.1],
        [4.33, -0.4],
        [0, 4.4],
        [-4.33, -0.4],
      ],
      "#9759db",
      "#482a80",
      0.85,
    );
    shape(
      c,
      [
        [0, -6.9],
        [-4.2, -0.4],
        [-1.3, -0.35],
      ],
      "#fceaff",
    );
    shape(
      c,
      [
        [0, -6.9],
        [4.2, -0.4],
        [1.3, -0.35],
      ],
      "#c699ff",
    );
    shape(
      c,
      [
        [0, -6.9],
        [1.5, -0.4],
        [0, 4.1],
        [-1.5, -0.4],
      ],
      "#e6b4ff",
    );
    shape(
      c,
      [
        [0, 4.1],
        [4.25, -0.4],
        [1.45, -0.4],
      ],
      "#763bcc",
    );
    line(
      c,
      [
        [-4.1, -0.4],
        [4.1, -0.4],
      ],
      0.42,
      "#fff4ff",
    );
  } else {
    disk(c, 0, -4.7, 1.35, "#f2ad36", "#67441c", 0.55);
    disk(c, 0, 2.2, 1.55, "#ffda5d", "#67441c", 0.55);
    c.beginPath();
    c.moveTo(-4, 1.9);
    c.bezierCurveTo(-2.1, 0.4, -4, -4.3, 0, -4.3);
    c.bezierCurveTo(4, -4.3, 2.1, 0.4, 4, 1.9);
    c.closePath();
    c.fillStyle = "#ffbd3f";
    c.fill();
    c.strokeStyle = "#70421b";
    c.lineWidth = 0.75;
    c.stroke();
    line(
      c,
      [
        [-1.8, -0.6],
        [-1.45, -2.3],
        [-0.75, -2.9],
      ],
      0.77,
      "#fff7b1",
    );
    line(
      c,
      [
        [-3.1, 1.37],
        [3.1, 1.37],
      ],
      0.66,
      "#ffe97c",
    );
  }
  const levels = t.tiers?.reduce((a, b) => a + b, 0) || 0;
  for (let n = 0; n < levels; n++)
    disk(c, (n - (levels - 1) / 2) * 2.1, 5.2, 0.94, "#fff075", "#51381d", 0.43);
  c.restore();
}
function unit(c, x, y, hp, lane, u) {
  const r = 3.9 * u;
  disk(c, x + 0.18 * u, y + u, r, "#47452050");
  disk(c, x, y, r, palette[lane % 4], "#452f49", u * 0.54);
  c.beginPath();
  c.arc(x, y, r * 0.79, 0.31, 2.6);
  c.lineWidth = 0.85 * u;
  c.strokeStyle = "#4c264c44";
  c.stroke();
  disk(c, x - 1.55 * u, y - 2.1 * u, 0.86 * u, "#fff9");
  for (const sign of [-1, 1]) disk(c, x + sign * 1.2 * u, y + 0.15 * u, 0.57 * u, "#392140");
  if (hp < 5)
    line(
      c,
      [
        [x - 2 * u, y - 5 * u],
        [x + 2 * u, y - 5 * u],
      ],
      u * 0.82,
      "#473344",
    );
  if (hp < 5)
    line(
      c,
      [
        [x - 2 * u, y - 5 * u],
        [x - 2 * u + hp * u, y - 5 * u],
      ],
      u * 0.54,
      "#ffcd62",
    );
}

export class Board {
  constructor(canvas) {
    this.canvas = canvas;
    this.bg = document.createElement("canvas");
  }
  resize(layout) {
    const { canvas, bg } = this;
    const dpr = Math.min(2, devicePixelRatio);
    canvas.width = bg.width = Math.round(canvas.clientWidth * dpr);
    canvas.height = bg.height = Math.round(canvas.clientHeight * dpr);
    const [l, t, r, b] = layout.bounds;
    const sx = canvas.width / (r - l),
      sy = canvas.height / (b - t);
    this.world = ([x, y]) => [(x - l) * sx, (y - t) * sy];
    this.u = Math.min(sx, sy * 1.07);
    this.sx = sx;
    this.sy = sy;
    this.point = (e) => {
      const box = canvas.getBoundingClientRect();
      return [
        Math.round(l + ((e.clientX - box.left) / box.width) * (r - l)),
        Math.round(t + ((e.clientY - box.top) / box.height) * (b - t)),
      ];
    };
    if (this.u > 0) ground(bg.getContext("2d"), canvas.width, canvas.height, layout, this.world, this.u);
  }
  draw(data, idx, towers, selected, ghost) {
    const { canvas, bg, world, u } = this,
      c = canvas.getContext("2d");
    if (!u) return;
    c.drawImage(bg, 0, 0);
    if (ghost) {
      const offer = data.frames[idx].shop?.[ghost.tower];
      for (const site of offer?.sites ?? [])
        disk(c, ...world(site), u * 2.2, "#335e38aa", "#fcffcf", u * 0.65);
      if (ghost.sitesOnly) ghost = null;
    }
    const focus = ghost || towers.find((t) => t.id === selected);
    if (focus) {
      const [x, y] = world([focus.x, focus.y]),
        valid = focus.valid !== false;
      const radius = focus.range ?? data.towers[focus.tower].range;
      c.save();
      c.beginPath();
      c.ellipse(x, y, this.sx * radius, this.sy * radius, 0, 0, tau);
      c.fillStyle = valid ? "#5a57e628" : "#bd344334";
      c.fill();
      c.strokeStyle = valid ? "#fffc" : "#ff455e";
      c.setLineDash([u * 2, u * 1.45]);
      c.lineWidth = 0.45 * u;
      c.stroke();
      c.restore();
    }
    for (const t of towers) turret(c, ...world([t.x, t.y]), t, u, t.id === selected);
    for (const [x, y, hp, lane] of data.frames[idx].units) unit(c, ...world([x, y]), hp, lane, u);
    for (const pos of data.frames[idx].projectiles)
      disk(c, ...world(pos), u * 1.5, "#fffce8", "#713ba9", u * 0.65);
    for (let j = 0; j < 6 && j <= idx; j++) {
      const frame = data.frames[idx - j];
      if (frame.step !== data.frames[idx].step) break;
      for (const [id, x, y, kill] of frame.shots) {
        const t = towers.find((t) => t.id === id);
        if (!t) continue;
        const a = world([t.x, t.y]),
          b = world([x, y]);
        c.save();
        c.globalAlpha = 1 - j / 6;
        line(c, [a, b], u * 1.32, "#ae6fff");
        line(c, [a, b], u * 0.65, "#fffce8");
        if (kill)
          for (let k = 0; k < 8; k++) {
            const p = (r) => [b[0] + r * u * Math.cos((k * tau) / 8), b[1] + r * u * Math.sin((k * tau) / 8)];
            line(c, [p(1 + j), p(3 + j)], u * 0.85, "#fffccb");
          }
        c.restore();
      }
    }
    if (ghost) {
      c.save();
      c.globalAlpha = 0.76;
      turret(c, ...world([ghost.x, ghost.y]), ghost, u, true);
      c.restore();
    }
  }
}
