"""A deterministic, original defense sandbox for exercising the agent interface."""

from copy import deepcopy
import json
from math import dist, isfinite
from pathlib import Path

from .contract import digest, validate


def read(path):
    return json.loads(Path(path).read_text(encoding="utf-8-sig"))


def ruleset(path, patch=None):
    rules = read(path)
    if patch:
        delta = read(patch)
        if delta.pop("from") != rules["version"] or delta["version"] == rules["version"]:
            raise ValueError("Patch needs its declared parent and a distinct version")

        def merge(base, changes):
            for key, value in changes.items():
                if key not in base:
                    raise ValueError(f"Unknown patch key {key}")
                if isinstance(value, dict):
                    merge(base[key], value)
                else:
                    base[key] = value
        merge(rules, delta)
    return rules


def segments(points):
    for a, b in zip(points, points[1:]):
        length = dist(a, b)
        if length:
            yield a, ((b[0]-a[0])/length, (b[1]-a[1])/length), length


def position(track, distance):
    for (x, y), (dx, dy), length in track:
        if distance < length:
            return x + dx*distance, y + dy*distance
        distance -= length
    return None


def clearance(point, segment):
    (x, y), (dx, dy), length = segment
    t = (point[0]-x)*dx + (point[1]-y)*dy
    t = min(length, max(0, t))
    return dist(point, (x + t*dx, y + t*dy))


class Popcount:
    """Integer tick clock. New arrivals, instantaneous hits, movement, exits."""

    def __init__(self, rules, layout):
        self.rules, self.layout = deepcopy((rules, layout))
        self.meta = dict(backend="popcount-v1", patch=rules["version"], rulesHash=digest(rules),
                         source="synthetic", map=layout["map"], revision=layout["revision"],
                         mapHash=digest(layout))
        self.tracks = [list(segments(p["points"])) for p in layout["paths"]]
        self.lengths = [sum(s[2] for s in track) for track in self.tracks]
        if not self.tracks or not all(self.lengths) or not rules["waves"]:
            raise ValueError("Expected nonempty paths and waves")
        for wave in rules["waves"]:
            for group in wave:
                if (type(group["lane"]) != int or group["lane"] not in range(len(self.tracks))
                        or any(type(group[k]) != int or group[k] < 0 for k in ("at", "gap", "count"))
                        or group["hp"] <= 0 or group["speed"] <= 0 or not isfinite(group["speed"])):
                    raise ValueError("Invalid spawn group")
        self.cash, self.lives = rules["cash"], rules["lives"]
        self.towers = {}
        self.next_id = self.round = 1
        self.tick = self.frame = 0
        self.phase = "playing"
        self.active = False
        self.spawns, self.enemies = [], []

    def fork(self):
        return deepcopy(self)

    def state(self):
        towers = []
        for tower in self.towers.values():
            offers = []
            paths = self.rules["towers"][tower["tower"]]["upgrades"]
            for path, tier in enumerate(tower["tiers"]):
                if tier < len(paths[path]):
                    offers.append(dict(path=path, tier=tier+1, cost=paths[path][tier]["cost"],
                                       blocked=False, unlocked=True))
            towers.append(dict(tower, tiers=tower["tiers"].copy(), upgrades=offers))
        return dict(map=self.layout["map"], round=self.round, endRound=len(self.rules["waves"]),
                    phase=self.phase, terminal=self.phase != "playing", active=self.active,
                    tick=self.tick, frame=self.frame, lives=self.lives, shield=0,
                    availableCash=self.cash, towers=towers)

    def shop(self):
        return [dict(tower=name, price=spec["price"], range=spec["range"], free=0,
                     available=True, remaining=None) for name, spec in self.rules["towers"].items()]

    def placements(self, tower, points):
        if tower not in self.rules["towers"]:
            raise ValueError("Unknown tower")
        left, top, right, bottom = self.layout["bounds"]

        def legal(x, y):
            return (left+5 <= x <= right-5 and top+5 <= y <= bottom-5
                    and all(dist((x, y), (t["x"], t["y"])) >= 10 for t in self.towers.values())
                    and all(clearance((x, y), s) >= 8 for track in self.tracks for s in track))
        return [dict(p, valid=legal(p["x"], p["y"])) for p in points]

    def apply(self, action):
        """Apply one idle decision. Use advance() to run or inspect a started wave."""
        validate(action)
        if self.phase != "playing" or self.active:
            raise ValueError("Expected an idle, nonterminal game")
        op = action["op"]
        if op == "start":
            for g in self.rules["waves"][self.round-1]:
                self.spawns.extend((g["at"] + i*g["gap"], g) for i in range(g["count"]))
            self.spawns.sort(key=lambda s: -s[0])
            self.active = True
            return
        if op == "place":
            name = action["tower"]
            point = dict(x=action["x"], y=action["y"])
            if not self.placements(name, [point])[0]["valid"]:
                raise ValueError("Invalid placement")
            spec = self.rules["towers"][name]
            if spec["price"] > self.cash:
                raise ValueError("Insufficient cash")
            self.cash -= spec["price"]
            self.towers[self.next_id] = dict(
                id=self.next_id, tower=name, **point, tiers=[0, 0, 0], target="front",
                worth=spec["price"], range=spec["range"], damage=spec["damage"],
                period=spec["period"], ready=0, damageDealt=0)
            self.next_id += 1
            return
        tower = self.towers.get(action["id"])
        if tower is None:
            raise ValueError("Unknown tower")
        if op == "sell":
            self.cash += tower["worth"] // 2
            del self.towers[tower["id"]]
        elif op == "target":
            modes = ["front", "strong", "near"]
            index = modes.index(tower["target"]) + (-1 if action["previous"] else 1)
            tower["target"] = modes[index % len(modes)]
        elif op == "upgrade":
            path = action["path"]
            tiers = self.rules["towers"][tower["tower"]]["upgrades"][path]
            level = tower["tiers"][path]
            if level >= len(tiers) or tiers[level]["cost"] > self.cash:
                raise ValueError("Unavailable upgrade")
            upgrade = tiers[level]
            self.cash -= upgrade["cost"]
            tower["worth"] += upgrade["cost"]
            tower["tiers"][path] += 1
            for stat in ("range", "damage", "period"):
                tower[stat] += upgrade.get(stat, 0)

    def _fire(self, tower):
        if tower["ready"] > self.tick:
            return
        best = None
        for enemy in self.enemies:
            if enemy["hp"] <= 0:
                continue
            distance = dist(enemy["pos"], (tower["x"], tower["y"]))
            if distance > tower["range"]:
                continue
            score = {"front": enemy["left"], "strong": -enemy["hp"], "near": distance}[tower["target"]]
            if best is None or score < best_score:
                best, best_score = enemy, score
        if best is not None:
            hit = min(best["hp"], tower["damage"])
            tower["damageDealt"] += hit
            tower["ready"] = self.tick + tower["period"]
            best["hp"] -= hit
            if best["hp"] == 0:
                self.cash += 1
            return best

    def advance(self):
        if not self.active:
            raise ValueError("No wave running")
        while self.spawns and self.spawns[-1][0] == self.frame:
            _, group = self.spawns.pop()
            lane = group["lane"]
            self.enemies.append(dict(lane=lane, hp=group["hp"], speed=group["speed"],
                                     pos=position(self.tracks[lane], 0), left=self.lengths[lane]))
        for tower in self.towers.values():
            self._fire(tower)
        survivors = []
        for enemy in self.enemies:
            if enemy["hp"] <= 0:
                continue
            enemy["left"] -= enemy["speed"]
            lane = enemy["lane"]
            enemy["pos"] = position(self.tracks[lane], self.lengths[lane] - enemy["left"])
            if enemy["pos"] is None:
                self.lives = max(0, self.lives - 1)
            else:
                survivors.append(enemy)
        self.enemies = survivors
        self.tick += 1
        self.frame += 1
        if self.lives and (self.enemies or self.spawns):
            return
        self._finish_wave()

    def _finish_wave(self):
        self.active = False
        self.frame = 0
        if not self.lives:
            self.phase = "defeat"
        else:
            self.cash += self.rules["income"]
            if self.round == len(self.rules["waves"]):
                self.phase = "victory"
            else:
                self.round += 1

    def step(self, action):
        self.apply(action)
        while self.active:
            self.advance()
        return self.state()
