"""Compile an original Popcount scenario once. Execute waves and opening batches in Zig."""

import ctypes as c
import math
from pathlib import Path
import subprocess
import sys

from .contract import validate
from .episodes import coverage_score, demo_policy, grid_points, rollout
from .local import Popcount, position


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "native" / "popcount.zig"
LIB = ROOT / "zig-out" / ("popcount.dll" if sys.platform == "win32" else
                          "libpopcount.dylib" if sys.platform == "darwin" else "libpopcount.so")


def build():
    LIB.parent.mkdir(exist_ok=True)
    subprocess.run(["zig", "build-lib", str(SOURCE), "-dynamic", "-O", "fast",
                    f"-femit-bin={LIB}"], cwd=ROOT, check=True)
    print(LIB)


def available():
    return LIB.is_file() and LIB.stat().st_mtime_ns >= SOURCE.stat().st_mtime_ns


# C ABI mirrors native/popcount.zig. Keep the immutable buffers alive in Compiled.
i32, u32, u64, f64, ptr = c.c_int32, c.c_uint32, c.c_uint64, c.c_double, c.POINTER


class Sample(c.Structure):
    _fields_ = [("x", f64), ("y", f64), ("left", f64)]


class Spawn(c.Structure):
    _fields_ = [("path", ptr(Sample)), ("length", u32), ("frame", u32), ("hp", i32)]


class Wave(c.Structure):
    _fields_ = [("spawns", ptr(Spawn)), ("count", u32)]


class Enemy(c.Structure):
    _fields_ = [("path", ptr(Sample)), ("start", u32), ("last", u32), ("hp", i32)]


class Tower(c.Structure):
    _fields_ = [("x", f64), ("y", f64), ("radius", f64), ("ready", u64),
                ("dealt", u64), ("damage", i32), ("period", i32), ("target", u32),
                ("next", u32 * 3)]


class Upgrade(c.Structure):
    _fields_ = [("cost", i32), ("damage", i32), ("period", i32), ("next", u32), ("radius", f64)]


class Site(c.Structure):
    _fields_ = [("tower", Tower), ("price", i32)]


class Result(c.Structure):
    _fields_ = [("tick", u64), ("cash", c.c_int64), ("lives", u32), ("round", u32)]

    def score(self):
        return self.lives > 0, self.round, self.lives, self.cash


class Scenario(c.Structure):
    _fields_ = [("waves", ptr(Wave)), ("sites", ptr(Site)), ("upgrades", ptr(Upgrade)),
                ("rounds", u32), ("site_count", u32), ("income", i32), ("cash", i32), ("lives", u32)]


def library():
    if not available():
        raise RuntimeError("Missing or stale native library. Run python -m popcount build")
    lib = c.CDLL(str(LIB))
    if lib.popcount_abi() != 2:
        raise RuntimeError("Unsupported Popcount ABI")
    lib.popcount_wave.argtypes = [ptr(Wave), ptr(Tower), u32, ptr(Enemy), ptr(Result)]
    lib.popcount_wave.restype = None
    lib.popcount_batch.argtypes = [ptr(Scenario), ptr(i32), u32, ptr(Enemy), ptr(Result)]
    lib.popcount_batch.restype = u32
    return lib


def integer(n, low=0, high=2**31-1):
    if type(n) is not int or not low <= n <= high:
        raise ValueError(f"Native rule needs integer in [{low}, {high}], got {n!r}")
    return n


def compile_towers(rules):
    upgrades = [Upgrade()]  # null link
    prototypes = {}
    for name, spec in rules["towers"].items():
        integer(spec["price"])
        paths = spec["upgrades"]
        if len(paths) != 3:
            raise ValueError("Expected three upgrade paths")
        heads = []
        for levels in paths:
            head = 0
            for u in reversed(levels):
                upgrades.append(Upgrade(integer(u["cost"]), integer(u.get("damage", 0), -2**31),
                                        integer(u.get("period", 0), -2**31), head, u.get("range", 0)))
                head = len(upgrades) - 1
            heads.append(head)
        # Check every possible cross-path combination via per-path prefix extrema.
        for key in ("period", "damage", "range"):
            low = high = spec[key]
            for levels in paths:
                sums = [0]
                for u in levels:
                    sums.append(sums[-1] + u.get(key, 0))
                low += min(sums)
                high += max(sums)
            if key == "range":
                if low < 0 or not math.isfinite(high):
                    raise ValueError("Invalid radius")
            else:
                integer(low, 1)
                integer(high, 1)
        prototypes[name] = Tower(0, 0, spec["range"], 0, 0, spec["damage"], spec["period"],
                                 0, (u32 * 3)(*heads))
    return prototypes, (Upgrade * len(upgrades))(*upgrades)


def compile_waves(env):
    paths = {}
    waves = []
    capacity = 1
    for groups in env.rules["waves"]:
        spawns = []
        for g in groups:
            if len(spawns) + g["count"] > 65536:
                raise ValueError("Maximum 65536 arrivals per wave")
            lane, speed = g["lane"], g["speed"]
            key = (lane, speed)
            if key not in paths:
                # Use the reference recurrence to preserve subpixel motion and exit ticks.
                left = length = env.lengths[lane]
                points = []
                while (p := position(env.tracks[lane], length - left)) is not None:
                    if len(points) >= 1_000_000:
                        raise ValueError("Trajectory exceeds one million ticks")
                    points.append(Sample(*p, left))
                    left -= speed
                if not points:
                    raise ValueError("Trajectory is empty")
                paths[key] = (Sample * len(points))(*points)
            path = paths[key]
            for j in range(g["count"]):
                frame = integer(g["at"] + j*g["gap"])
                spawns.append(Spawn(path, len(path), frame, integer(g["hp"], 1)))
        # Reference pops a descending stable sort from the back, reversing equal frames.
        spawns.reverse()
        spawns.sort(key=lambda s: s.frame)
        capacity = max(capacity, len(spawns))
        waves.append(Wave((Spawn * max(1, len(spawns)))(*spawns), len(spawns)))
    return (Wave * len(waves))(*waves), capacity


class Compiled:
    """Immutable scenario, shared by forks. Scratch and result buffers are per call."""

    def __init__(self, env):
        self.lib = library()
        self.prototypes, self.upgrades = compile_towers(env.rules)
        self.waves, self.capacity = compile_waves(env)
        self.income = integer(env.rules["income"])
        self.cash = integer(env.cash)
        self.lives = integer(env.lives, 1)

    def __deepcopy__(self, memo):
        return self

    def play(self, env):
        towers = list(env.towers.values())
        packed = (Tower * max(1, len(towers)))()
        for i, t in enumerate(towers):
            target = ("front", "strong", "near").index(t["target"])
            packed[i] = Tower(t["x"], t["y"], t["range"], t["ready"], t["damageDealt"],
                              t["damage"], t["period"], target)
        result = Result(env.tick, env.cash, env.lives, env.round)
        wave = self.waves[env.round-1]
        self.lib.popcount_wave(wave, packed, len(towers), (Enemy * self.capacity)(), result)
        for t, native in zip(towers, packed):
            t["ready"], t["damageDealt"] = native.ready, native.dealt
        env.tick, env.cash, env.lives = result.tick, result.cash, result.lives
        env._finish_wave()


class ZigPopcount(Popcount):
    """Same decision API. Whole waves run natively, single tick debugging stays in Python."""

    def __init__(self, rules, layout):
        super().__init__(rules, layout)
        self.compiled = Compiled(self)

    def step(self, action):
        if action["op"] != "start":
            return super().step(action)
        validate(action)
        if self.phase != "playing" or self.active:
            raise ValueError("Expected an idle, nonterminal game")
        self.compiled.play(self)
        return self.state()


class OpeningBatch:
    """Compile static placement masks and rankings once per fresh map and ruleset."""

    def __init__(self, env):
        if env.tick or env.active or env.next_id != 1:
            raise ValueError("Batch search requires a fresh scenario")
        self.data = env.compiled
        grid = grid_points()
        proposals = []
        for item in env.shop():
            for p in env.placements(item["tower"], grid):
                if p["valid"]:
                    proposals.append(dict(op="place", tower=item["tower"], x=p["x"], y=p["y"]))
        score = coverage_score(env.layout, env.shop())
        order = sorted(range(len(proposals)), key=lambda j: score(proposals[j]), reverse=True)
        indices = [0] * len(proposals)
        sites = (Site * max(1, len(order)))()
        for i, j in enumerate(order):
            indices[j] = i
            action = proposals[j]
            name = action["tower"]
            sites[i].tower = self.data.prototypes[name]
            sites[i].tower.x, sites[i].tower.y = action["x"], action["y"]
            sites[i].price = env.rules["towers"][name]["price"]
        affordable = [j for j, i in enumerate(indices) if sites[i].price <= env.cash]
        self.actions = [proposals[j] for j in affordable]
        self.indices = (i32 * (len(affordable)+1))(*(indices[j] for j in affordable), -1)
        self.actions.append(dict(op="start"))
        self.scenario = Scenario(self.data.waves, sites, self.data.upgrades, len(self.data.waves),
                                 len(order), self.data.income, self.data.cash, self.data.lives)

    def evaluate(self):
        results = (Result * len(self.actions))()
        failed = self.data.lib.popcount_batch(self.scenario, self.indices, len(results),
                                            (Enemy * self.data.capacity)(), results)
        if failed:
            raise RuntimeError(f"Native rollout failed at opening {failed} (256 decision limit)")
        return results


def search_native(env):
    batch = OpeningBatch(env)
    results = batch.evaluate()
    best = max(range(len(results)), key=lambda i: results[i].score())
    opening = batch.actions[best]
    branch = env.fork()
    trace = rollout(branch, demo_policy, opening=opening)
    result = results[best]
    if (branch.round, branch.lives, branch.cash, branch.tick) != (
            result.round, result.lives, result.cash, result.tick):
        raise RuntimeError("Native search and winner replay diverged")
    return trace, dict(tested=len(results), victories=sum(r.lives > 0 for r in results), opening=opening)
