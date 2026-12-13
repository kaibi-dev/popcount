"""Small shared policy interface. Only the offline backend is driven by the CLI."""

from math import dist

from .contract import digest
from .local import Popcount


def candidates(env, state, points):
    """Propose purchases from offers and backend-validated points. Always allow waiting."""
    if state["terminal"] or state["active"]:
        return []
    actions = []
    cash = state["availableCash"]
    for tower in state["towers"]:
        if "player" in state and tower["owner"] != state["player"]:
            continue
        for u in tower["upgrades"]:
            if u["unlocked"] and not u["blocked"] and u["cost"] <= cash:
                actions.append(dict(op="upgrade", id=tower["id"], path=u["path"]))
    for item in env.shop():
        if not item["available"] or (item["price"] > cash and not item["free"]):
            continue
        for point in env.placements(item["tower"], points):
            if point["valid"]:
                actions.append(dict(op="place", tower=item["tower"], x=point["x"], y=point["y"]))
    return actions + [{"op": "start"}]


def coverage_score(layout, shop):
    """Static scoring function shared by the dynamic and precompiled policies."""
    samples = []
    for path in layout["paths"]:
        for a, b in zip(path["points"], path["points"][1:]):
            count = max(1, round(dist(a, b) / 4))
            samples.extend((a[0]+(b[0]-a[0])*i/count, a[1]+(b[1]-a[1])*i/count)
                           for i in range(count))
    specs = {s["tower"]: s for s in shop}

    def score(action):
        if action["op"] == "start":
            return -1
        spec = specs[action["tower"]]
        here = (action["x"], action["y"])
        hits = sum(dist(here, p) <= spec["range"] for p in samples)
        return hits / max(1, spec["price"])

    return score


def baseline(layout, shop, choices):
    """Prefer an upgrade, otherwise maximize nearby track samples per unit cost."""
    if choices[0]["op"] != "place":
        return choices[0]
    return max(choices, key=coverage_score(layout, shop))


def summary(s):
    fields = ("round", "phase", "tick", "availableCash", "lives", "shield", "towers")
    return {k: s[k] for k in fields}


def rollout(env, policy, limit=256, *, opening=None, inspect=None):
    """policy(env, current_state) -> one action. Caller chooses the backend explicitly."""
    state = env.state()
    trace = dict(schema=1, meta=env.meta, initial=summary(state), steps=[])
    for i in range(limit):
        action = opening if i == 0 and opening is not None else policy(env, state)
        row = dict(action=action)
        if inspect is not None:
            row["policy"] = inspect(env, state, action)
        state = env.step(action)
        trace["steps"].append(dict(row, after=summary(state)))
        if state["terminal"]:
            return trace
    raise RuntimeError("Decision limit reached")


def grid_points():
    return [dict(x=x, y=y) for x in range(-84, 85, 12) for y in range(-60, 61, 12)]


def grid_actions(env, state):
    return candidates(env, state, grid_points())


def demo_policy(env, state):
    return baseline(env.layout, env.shop(), grid_actions(env, state))


def explain_demo(env, state, action):
    """Record actual greedy policy evidence, without inferring scores for imported runs."""
    choices = grid_actions(env, state)
    info = dict(name="Greedy baseline", legalCount=len(choices))
    if action["op"] == "place":
        score = coverage_score(env.layout, env.shop())
        top = sorted(choices[:-1], key=score, reverse=True)[:6]
        info.update(summary="Most nearby track samples per coin.", metric="Coverage per coin",
                    candidates=[dict(action=a, score=round(score(a), 4)) for a in top])
    elif action["op"] == "upgrade":
        info.update(summary="First affordable upgrade in tower and path order.")
    else:
        info.update(summary="No affordable build or upgrade on the search grid.")
    return info


def search_openings(env):
    """Evaluate each initial candidate with the same continuation policy."""
    if not isinstance(env, Popcount):
        raise TypeError("Branching only runs offline")
    actions = grid_actions(env, env.state())
    best = None
    wins = 0
    for opening in actions:
        branch = env.fork()
        trace = rollout(branch, demo_policy, opening=opening)
        won = branch.phase == "victory"
        wins += won
        score = (won, branch.round, branch.lives, branch.cash)
        if best is None or score > best:
            best, winner = score, trace
    if best is None:
        raise ValueError("Expected a decision boundary")
    return winner, dict(tested=len(actions), victories=wins, opening=winner["steps"][0]["action"])


def matches_metadata(env, recorded):
    if recorded == env.meta:
        return True
    # Reconstruct the old identifiers and hash without modifying saved episodes.
    if env.meta["backend"] != "popcount-v1" or recorded.get("backend") != "garden-v1":
        return False
    previous = {"popcount-1": "garden-1", "popcount-2": "garden-2"}
    version = previous.get(env.meta["patch"], env.meta["patch"])
    old_hash = digest(dict(env.rules, version=version))
    return recorded == dict(env.meta, backend="garden-v1", patch=version, rulesHash=old_hash)


def replay_prefix(env, trace, count):
    """Verify and restore the first count decisions. Zero denotes the initial state."""
    if not isinstance(env, Popcount):
        raise TypeError("Replay only runs offline")
    if trace["schema"] != 1 or not matches_metadata(env, trace["meta"]):
        raise ValueError("Different schema, rules, engine or map")
    if digest(summary(env.state())) != digest(trace["initial"]):
        raise ValueError("Initial state mismatch")
    if type(count) is not int or not 0 <= count <= len(trace["steps"]):
        raise ValueError("Invalid decision index")
    for i, row in enumerate(trace["steps"][:count], start=1):
        actual = summary(env.step(row["action"]))
        if digest(actual) != digest(row["after"]):
            raise ValueError(f"State diverged at decision {i}")
    return env.state()


def replay(env, trace):
    """Check every recorded boundary against a fresh Popcount instance."""
    replay_prefix(env, trace, len(trace["steps"]))
    if not env.state()["terminal"]:
        raise ValueError("Incomplete episode")
    return env.state()
