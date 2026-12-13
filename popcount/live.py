"""Solo environment backed by the user's existing BloonsAgent installation."""

from importlib.util import module_from_spec, spec_from_file_location
import time

from .contract import MICRO, digest, validate
from .integration import tool_root


def bridge(root=None):
    spec = spec_from_file_location("bloons_agent_bridge", tool_root(root) / "bridge.py")
    module = module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.call


class Interrupted(RuntimeError):
    """Discard this trajectory. A command may already have taken effect."""


def idle(s):
    return (s["phase"] == "playing" and not s["terminal"] and not s["active"]
            and not s["paused"] and not s["popup"] and not s["menu"]
            and not s["autoStart"] and s["micro"] != "armed")


def effect(before, after, action):
    """Match the specific requested change, never just a cash or sequence delta."""
    op = action["op"]
    if op == "start":
        return after["terminal"] or (idle(after) and after["round"] == before["round"] + 1)
    old = {t["id"]: t for t in before["towers"]}
    new = {t["id"]: t for t in after["towers"]}
    if op == "place":
        return any(t["id"] not in old and t["tower"] == action["tower"]
                   and t["owner"] == before["player"]
                   and abs(t["x"] - action["x"]) < .01 and abs(t["y"] - action["y"]) < .01
                   for t in new.values())
    key = action["id"]
    if op == "sell":
        return key in old and key not in new
    if key not in old or key not in new:
        return False
    if op == "upgrade":
        path = action["path"]
        return new[key]["tiers"][path] == old[key]["tiers"][path] + 1
    if op == "target":
        return new[key]["target"] != old[key]["target"]
    return False


class Live:
    """Attach only. Never start a new match, load saves, handle popups or retry."""

    def __init__(self, call, *, patch, source, revision, allow_actions=False):
        if source not in {"base", "maplist", "custom"} or not patch.strip() or not revision.strip():
            raise ValueError("Supply a game build, source and map revision")
        self.call = call
        self.allow_actions = allow_actions
        s = call("state", compact=False)
        if not s.get("inMatch") or not s.get("match") or s["coop"] or not idle(s):
            raise Interrupted("Attach to an idle solo match with auto-start off and no pending plan")
        self.match = s["match"]
        self.recoveries = s["recoveries"]
        self.meta = dict(backend="bloons-agent", patch=patch, patchSource="operator",
                         mod=s["version"], source=source, map=s["map"], revision=revision,
                         difficulty=s["difficulty"], mode=s["mode"], hero=s["hero"],
                         customMapCode=s.get("customMapCode"))
        self.last = s
        self.pending = False

    def _read(self, op, **kwargs):
        return self.call(op, match=self.match, **kwargs)

    def _poll(self):
        s = self._read("state", compact=False)
        if (s.get("match") != self.match or s["recoveries"] != self.recoveries or s["coop"]
                or s["version"] != self.meta["mod"] or s["map"] != self.meta["map"]
                or s.get("customMapCode") != self.meta["customMapCode"]):
            raise Interrupted("Match, recovery counter or environment changed")
        return s

    def state(self):
        return self._poll()

    def shop(self):
        return self._read("shop")

    def placements(self, tower, points):
        if not 1 <= len(points) <= 256:
            raise ValueError("Supply 1 to 256 points")
        return self._read("placements", tower=tower, points=points)["points"]

    def _check_boundary(self):
        now = self._poll()
        fields = ("seq", "round", "lives", "shield", "availableCash", "towers")
        if not idle(now) or any(now[k] != self.last[k] for k in fields):
            raise Interrupted("Stale decision. Inspect state and reattach")
        return now

    def observe(self):
        """Reject a changed decision boundary across separate pipe calls."""
        s = self._check_boundary()
        layout = self._read("map", areas=True, stride=1)
        shop = self.shop()
        rounds = self._read("rounds", start=s["round"], count=3)
        self._check_boundary()
        if layout["map"] != s["map"]:
            raise Interrupted("Unexpected map")
        # Exclude UI/confirmation fields, chat metadata and session identifiers.
        keys = ("round", "tick", "frame", "lives", "shield", "availableCash",
                "towers", "abilities", "player", "startRound", "endRound", "fast")
        return dict(schema=1, meta=self.meta, geometryHash=digest(layout), geometry=layout,
                    state={k: s[k] for k in keys}, shop=shop, rounds=rounds)

    def _authorize(self):
        if not self.allow_actions:
            raise PermissionError("Read-only attachment")
        if self.pending:
            raise Interrupted("Unresolved submission. Inspect state and reattach")
        return self._check_boundary()

    def submit_plan(self, steps):
        """One-shot advanced micro submission. Hand control back to the caller."""
        if not 1 <= len(steps) <= 128 or any(s.get("op") not in MICRO for s in steps):
            raise ValueError("Expected 1 to 128 supported micro steps")
        self._authorize()
        self.pending = True
        return self.call("micro", match=self.match, steps=steps)

    def plan_status(self):
        return self._read("micro_status")

    def cancel_plan(self, plan_id):
        if not self.allow_actions:
            raise PermissionError("Read-only attachment")
        return self.call("micro_cancel", match=self.match, id=plan_id)

    def step(self, action, timeout=90):
        validate(action)
        before = self._authorize()
        args = action.copy()
        op = args.pop("op")
        self.pending = True
        deadline = time.monotonic() + timeout
        reply = self.call(op, match=self.match, **args)
        if reply.get("submitted") != op or reply.get("match") != self.match:
            raise Interrupted("Unexpected acknowledgement")
        while True:
            after = self._poll()
            if after["terminal"]:
                if op != "start" or after["phase"] not in ("victory", "defeat"):
                    raise Interrupted("Unexpected or unresolved terminal outcome")
            elif (after["phase"] != "playing" or after["popup"] or after["menu"] or after["paused"]
                  or after["autoStart"] or after["micro"] == "armed"
                  or (op != "start" and (after["active"] or after["round"] != before["round"]))):
                raise Interrupted("Round or control state changed unexpectedly")
            if effect(before, after, action):
                self.last = after
                self.pending = False
                return after
            if time.monotonic() >= deadline:
                raise Interrupted("Unconfirmed action. Inspect state before continuing")
            time.sleep(.1)
