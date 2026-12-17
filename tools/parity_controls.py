"""Adversarial checks for a passing internal replay and an early live projectile."""
import argparse
import hashlib
from contextlib import ExitStack
from itertools import combinations
from pathlib import Path
import json

from parity_lab import control, load, save


def history_controls(case, out, add):
    """Separate history checks from ID values, factory order, and file binding."""
    kinds = ("bloons", "shots")
    previous = {kind: {} for kind in kinds}
    swapped = {}
    variants = ("renumbered", *kinds)
    paths = {key: out / (key + ".jsonl") for key in variants}
    hashes = {key: hashlib.sha256() for key in variants}

    def encode(event):
        return json.dumps(event, separators=(",", ":")).encode() + b"\n"

    with ExitStack() as stack:
        streams = {key: stack.enter_context(path.open("xb")) for key, path in paths.items()}
        src = stack.enter_context(Path(case["frames"]).open("rb"))
        for line in src:
            event = json.loads(line)
            if event["kind"] == "start":
                for seen in previous.values():
                    seen.clear()
            if event["kind"] == "frame":
                for kind in kinds:
                    event[kind].reverse()
                    for actor in event[kind]:
                        actor["id"] ^= 0x40000000
            normal = encode(event)
            for key in variants:
                encoded = normal
                if key in kinds and key not in swapped and event["kind"] == "frame":
                    if key == "bloons":
                        live = [b for b in event[key] if b["hp"] > 0 and (b["x"] or b["y"])]
                    else:
                        live = [q for q in event[key] if q["tower"] != 0xffffffff]
                    seen = previous[key]
                    current = {q["id"]: (q["x"], q["y"]) for q in live}
                    known = [q for q in live if q["id"] in seen]
                    for first, other in combinations(known, 2):
                        a, b = first["id"], other["id"]
                        if current[a] != current[b] and seen[a] != seen[b]:
                            first["id"], other["id"] = b, a
                            swapped[key] = (event["round"], event["tick"])
                            encoded = encode(event)
                            first["id"], other["id"] = a, b
                            break
                    previous[key] = current
                streams[key].write(encoded)
                hashes[key].update(encoded)
    targets = {}
    for key, path in paths.items():
        report = load(case["reference"])
        report["frames"].update(path=str(path), sha256=hashes[key].hexdigest())
        report["syntheticControl"] = key
        ref = path.with_suffix(".report")
        save(ref, report)
        files = dict(frames=str(path), reference=str(ref))
        if key == "renumbered":
            add(case, key, None, **files)
            continue
        if key not in swapped:
            raise ValueError(f"Need two live {key} with distinct positions on consecutive frames")
        add(case, key+"Multiset", None, level="ordered", continuity=False, **files)
        add(case, key+"History", "EntityMismatch", level="ordered", continuity=True, **files)
        add(case, key+"Internal", "EntityMismatch", **files)
        targets[key+"History"] = targets[key+"Internal"] = swapped[key]
    return targets


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--control", type=Path, required=True, help="Passing single-case suite with multiple bloons and a fire")
    parser.add_argument("--projectile", type=Path, required=True, help="Suite with a live shot before any failure")
    parser.add_argument("--ordered", type=Path, help="Suite with a passing case containing distinct simultaneous fires")
    parser.add_argument("--history", action="store_true", help="Reorder and renumber actors, then swap bloon and projectile IDs in separate trials")
    parser.add_argument("--sentries", type=Path, help="Internal suite starting with an early sentry deployment and fire")
    parser.add_argument("--pc", type=Path, default=Path("zig-out/popcount-dev.exe"))
    args = parser.parse_args()
    base, = load(args.control)
    shot, = load(args.projectile)
    if any(c["level"] != "internal" for c in (base, shot)):
        raise ValueError("Internal recordings required")
    args.out.mkdir(parents=True)
    cases = [base]
    expected = {"unaltered": None}

    def add(case, tag, failure, **updates):
        cases.append(dict(case, **updates))
        expected[tag] = failure

    targets = history_controls(base, args.out, add) if args.history else {}

    for tag, failure, change in [
        ("hash", "ReferenceBinding", lambda r: r.update(resultHash="0"*64)),
        ("missing", "IncompleteRngEvidence", lambda r: r["profile"]["rng"].pop()),
        ("boundary", "RngBoundaryMismatch", lambda r: r["profile"]["rng"][0].update(synced=r["profile"]["rng"][0]["synced"] ^ 1)),
        ("digest", "FrameDigestMismatch", lambda r: r["frames"].update(sha256="0"*64)),
    ]:
        report = load(base["reference"])
        change(report)
        path = args.out/(tag + ".report")
        save(path, report)
        add(base, tag, failure, reference=str(path))

    # The mutated prefix must fail at the changed field. Truncation at the
    # following line and the invalidated hash are never accepted as substitutes.
    def mutate(tag, failure, predicate, change, case=base):
        path = args.out/(tag + ".jsonl")
        with Path(case["frames"]).open("rb") as raw, path.open("xb") as out:
            for line in raw:
                event = json.loads(line)
                if predicate(event):
                    targets[tag] = (event["round"], event["tick"])
                    change(event)
                    out.write(json.dumps(event).encode()+b"\n")
                    if fire(event):
                        copy_tick(raw, out)
                    break
                out.write(line)
            else:
                raise ValueError(f"Recording lacks an event for {tag}")
        add(case, tag, failure, frames=str(path))

    def frame(e):
        return e["kind"] == "frame"

    def fire(e):
        return e["kind"] == "fire"

    def copy_tick(raw, out):
        # Weapon events are compared when the following tick completes.
        for raw_line in raw:
            out.write(raw_line)
            if not fire(json.loads(raw_line)):
                return
        raise ValueError("Incomplete firing tick")

    def swap_fires(case):
        path = args.out/"order.jsonl"
        with Path(case["frames"]).open("rb") as raw, path.open("xb") as out:
            pending = None
            for line in raw:
                event = json.loads(line)
                if pending:
                    if fire(event) and any(json.loads(pending)[k] != event[k] for k in
                                           ("name", "RateFrames", "animationOffsetFrames", "lastEmission", "animationStartedAt")):
                        out.write(line)
                        out.write(pending)
                        copy_tick(raw, out)
                        add(case, "order", "OrderedFireMismatch", frames=str(path))
                        return
                    out.write(pending)
                pending = line if fire(event) else None
                if not pending:
                    out.write(line)
        raise ValueError("First ordered case needs distinct simultaneous fires")

    if args.ordered:
        swap_fires(load(args.ordered)[0])

    previous = set()

    def continuing(e):
        if not frame(e):
            return False
        live = [b for b in e["bloons"] if b["hp"] > 0]
        if live and live[0]["id"] in previous and live[0] is e["bloons"][0]:
            return True
        previous.clear()
        previous.update(b["id"] for b in live)
        return False

    mutate("tick", "RngTickMismatch", frame, lambda e: e.update(syncedNext=e["syncedNext"] ^ 1))
    mutate("noRng", "IncompleteRngEvidence", frame, lambda e: e.pop("syncedNext"))
    mutate("noClock", "PartialFireClockEvidence", fire, lambda e: e.pop("lastEmission"))
    mutate("weapon", "OrderedFireMismatch", fire, lambda e: e.update(name="OtherWeapon"))
    mutate("owner", "UnknownFireOwner", fire, lambda e: e.update(tower=9999999))
    mutate("projectile", "EntityMismatch", lambda e: e.get("shots") and e["shots"][0]["tower"] != 0xffffffff,
           lambda e: e["shots"][0].update(name="OtherProjectile"), shot)
    mutate("duplicate", "DuplicateEntityId", lambda e: len(e.get("bloons", [])) >= 2,
           lambda e: e["bloons"][1].update(id=e["bloons"][0]["id"]))
    mutate("continuity", "EntityMismatch", continuing, lambda e: e["bloons"][0].update(id=9999999))
    mutate("noId", "MissingEntityId", lambda e: e.get("bloons"), lambda e: e["bloons"][0].pop("id"))
    if args.sentries:
        sentry = load(args.sentries)[0]
        if sentry["level"] != "internal":
            raise ValueError("Sentry controls require internal replay")
        with Path(sentry["frames"]).open("rb") as raw:
            birth = next(e for e in map(json.loads, raw) if frame(e) and e.get("children"))
        child = birth["children"][0]
        if not child["model"].startswith("Sentry"):
            raise ValueError("Expected a sentry as the first child")

        def deployed(e):
            return frame(e) and e.get("children") and e["children"][0]["id"] == child["id"]

        mutate("sentryParent", "UnknownSentryParent", deployed,
               lambda e: e["children"][0].update(parent=9999999), sentry)
        mutate("sentryDuplicate", "DuplicateEntityId", deployed,
               lambda e: e["children"].append(e["children"][0]), sentry)
        mutate("sentryDamage", "SentryStatsMismatch", deployed,
               lambda e: e["children"][0].update(damageDealt=child["damageDealt"] + 1), sentry)
        mutate("sentryMissing", "SentryCountMismatch", deployed,
               lambda e: e["children"].pop(0), sentry)
        mutate("sentryIdentity", "SentryBirthMismatch", lambda e: deployed(e) and e["tick"] > birth["tick"],
               lambda e: e["children"][0].update(id=9999999), sentry)
        mutate("sentryFire", "UnknownSentryParent", lambda e: fire(e) and e["tower"] == child["id"],
               lambda e: e.update(parent=9999999), sentry)

    suite = args.out/"suite.json"
    save(suite, cases)
    save(args.out/"expected.json", expected)
    run = control(args.pc, "compare-suite", suite)
    (args.out/"stdout.txt").write_text(run.stdout, encoding="utf8")
    (args.out/"errors.txt").write_text(run.stderr, encoding="utf8")
    rows = [json.loads(line) for line in run.stdout.splitlines()]
    with (args.out/"results.jsonl").open("x", encoding="utf8") as log:
        for row in rows:
            print(json.dumps(dict(row, synthetic=True)), file=log)
    passed = sum(err is None for err in expected.values())
    if not run.returncode or len(rows) != len(cases)+1 or rows[-1] != dict(passed=passed, failed=len(cases)-passed):
        raise RuntimeError(run.stderr or "Unexpected control counts")
    for case, row, (tag, failure) in zip(cases, rows[:-1], expected.items(), strict=True):
        if row["case"] != case or row.get("failure") != failure or ("report" in row) != (failure is None):
            raise RuntimeError(f"{tag} expected {failure}, got {row}")
        if tag == "renumbered" and row["report"] != rows[0]["report"]:
            raise RuntimeError("Renumbering changed comparison metrics")
        if tag in targets and (row["at"]["round"], row["at"].get("eventTick", row["at"]["tick"])) != targets[tag]:
            raise RuntimeError(f"{tag} expected failure at {targets[tag]}, got {row['at']}")
        print(tag, failure or "passed")


if __name__ == "__main__":
    main()
