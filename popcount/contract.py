"""The intersection of our decision API and the BloonsAgent pipe protocol."""

from hashlib import sha256
import json
from math import isfinite


DECISIONS = {
    "start": set(), "place": {"tower", "x", "y"}, "upgrade": {"id", "path"},
    "target": {"id", "previous"}, "sell": {"id"},
}
MICRO = set(DECISIONS) | {
    "ability", "aim", "cursor", "level", "collect", "remove", "gizmo", "spell", "item"
}


def digest(value):
    encoded = json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return sha256(encoded.encode()).hexdigest()


def validate(action):
    """Reject ambiguous actions before touching either backend."""
    op = action["op"]
    if op not in DECISIONS or set(action) != DECISIONS[op] | {"op"}:
        raise ValueError(f"Invalid decision or arguments for {op}")
    if "id" in action and (type(action["id"]) != int or not 0 <= action["id"] < 2**32):
        raise ValueError("Invalid tower ID")
    if op == "place":
        if not isinstance(action["tower"], str) or not action["tower"].strip():
            raise ValueError("Missing shop ID")
        for axis, bound in [("x", 220), ("y", 160)]:
            n = action[axis]
            if type(n) not in (int, float) or not isfinite(n) or abs(n) > bound:
                raise ValueError(f"Invalid {axis}")
    if op == "upgrade" and (type(action["path"]) != int or action["path"] not in range(3)):
        raise ValueError("Expected upgrade path 0, 1 or 2")
    if op == "target" and type(action["previous"]) != bool:
        raise ValueError("Expected boolean previous")
