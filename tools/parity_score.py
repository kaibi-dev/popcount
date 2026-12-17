"""Measure strict agreement on the fixed build 27219645 Cubism round-500 plan."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import sys

import parity_lab as lab


# Pin the experiment independently of the implementation's exported model data.
# Changing the scenarios requires a new benchmark, not a smaller denominator.
SCOPE = "03a633869e81569960e875a1a4f3ff6de00090de0b9c255bcff5151a08df8965"
BACKEND = "popcount-headless-v1"


def file_hash(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def check_plan(plan, catalog):
    scope = {k: v for k, v in plan.items() if k not in ("modelsHash", "snapshotHash")}
    if lab.fingerprint(scope) != SCOPE:
        raise ValueError("Changed benchmark scope")
    if catalog["models"] != plan["modelsHash"] or catalog["snapshot"] != plan["snapshotHash"]:
        raise ValueError("Catalog does not match plan")
    cases = {c["key"]: c for c in plan["cases"]}
    if not cases or len(cases) != len(plan["cases"]) or plan["skipped"]:
        raise ValueError("Empty, duplicate or skipped scenarios")
    for key, item in cases.items():
        if lab.case_key(plan["meta"], item["program"]) != key:
            raise ValueError("Invalid scenario key")
    return cases


def check_trace(meta, item, trace, ref):
    """Bind the actual actions, including native tower IDs, to one planned program."""
    tm = trace["meta"]
    if (tm["backend"] != BACKEND or tm.get("doubleCash") or
            any(tm[k] != meta[k] for k in ("patch", "map", "mode", "difficulty", "hero", "seed", "probe"))):
        raise ValueError("Wrong capture environment")
    if (ref.get("repeatVerified") is not True or not ref.get("repeatProfile") or
            ref["profile"]["rng"] != ref["repeatProfile"]["rng"] or
            ref["decisions"] != len(trace["steps"]) or ref["frames"]["rounds"] != 1):
        raise ValueError("Missing or inconsistent independent repeat")
    steps = trace["steps"]
    orders = item["program"]["steps"]
    state = trace["initial"]
    if (state["towers"] or state["round"] != meta["probe"]["first"] or
            len(steps) != len(orders) + 1 or steps[-1]["action"] != {"op": "start"}):
        raise ValueError("Incomplete or unrelated scenario")
    placed = {}
    for action, step in zip(orders, steps):
        expected = dict(action)
        if "id" in action:
            expected["id"] = placed[action["id"]]
        if step["action"] != expected:
            raise ValueError("Wrong capture actions")
        state = step["after"]
        if action["op"] == "place":
            new_ids = {t["id"] for t in state["towers"]} - set(placed.values())
            if len(new_ids) != 1:
                raise ValueError("Ambiguous native placement")
            placed[len(placed) + 1] = new_ids.pop()
    if (sorted(t["model"] for t in state["towers"]) != sorted(item["models"]) or
            steps[-1]["after"]["tick"] != ref["tick"]):
        raise ValueError("Wrong start models or end tick")


def inputs(plan, cases, attempts, catalog):
    seen = set()
    bindings = {}
    baseline = []
    for row in attempts:
        key = row["key"]
        if (key in seen or key not in cases or row.get("synthetic") or
                row["split"] != plan["split"]):
            raise ValueError(f"Duplicate, synthetic or unrelated attempt {key}")
        seen.add(key)
        if "case" not in row:
            if not row.get("inconclusive"):
                raise ValueError("Missing recording")
            baseline.append(dict(key=key, inconclusive=row["inconclusive"]))
            continue
        # Never trust a prior pass, comparison level or catalog.
        case = {k: row["case"][k] for k in ("trace", "frames", "reference")}
        case.update(level="internal", catalog=str(catalog))
        ref = lab.load(case["reference"])
        check_trace(plan["meta"], cases[key], lab.load(case["trace"]), ref)
        if file_hash(case["frames"]) != ref["frames"]["sha256"]:
            raise ValueError("Frame digest mismatch")
        bindings[key] = ref
        baseline.append(dict(key=key, case=case))
    return baseline, bindings


def check_pass(report, ref, first):
    n = ref["decisions"]
    if (report["level"] != "internal" or report["source"] != BACKEND or
            report["continuity"] is not True or report["decisions"] != n or
            report["phase"] != ref["phase"] or report["rngBoundaries"] != n + 1 or
            report["tickDeltas"] != [0] * (n + 1) or len(report["rounds"]) != 1):
        raise ValueError("Incomplete internal comparison")
    r = report["rounds"][0]
    if (r["round"] != first or r["ticks"] <= 0 or r["ticks"] != ref["tick"] or
            r["sampledFrames"] != ref["frames"]["sampledFrames"] or
            r["sampledFrames"] != r["ticks"] - 1 or r["rngTicks"] != r["ticks"] or
            r["bloonStates"] != r["bloonHeights"] or
            not r["shotStates"] == r["shotHeights"] == r["projectileNames"] or
            not r["weaponFires"] == r["orderedFires"] == r["fireOwners"] ==
            r["weaponClocks"] == ref["frames"]["weaponFires"]):
        raise ValueError("Incomplete tick or actor evidence")


def fraction(n, d):
    # Truncate for display so an incomplete scope can never round up to 100%.
    return dict(numerator=n, denominator=d, percent=(n * 10000 // d) / 100 if d else None)


def summarize(cases, results):
    counts = Counter()
    kinds = defaultdict(Counter)
    singles = defaultdict(list)
    silent = []
    for key, item in cases.items():
        row = results.get(key)
        status = lab.status_of(row) if row else "untested"
        counts[status] += 1
        kinds[item["kind"]][status] += 1
        if item["kind"] == "single":
            singles[item["models"][0]].append(status)
            if status == "passed" and not row["report"]["rounds"][0]["weaponFires"]:
                silent.append(key)
    n = counts["passed"]
    complete = sum(all(s == "passed" for s in states) for states in singles.values())
    return dict(plannedAgreement=fraction(n, len(cases)), attemptedAgreement=fraction(n, len(results)),
                conclusiveAgreement=fraction(n, n + counts["failed"]),
                attemptCoverage=fraction(len(results), len(cases)),
                allSingleSitesPassed=fraction(complete, len(singles)),
                outcomes=counts, byKind=kinds, zeroFireSingles=silent,
                benchmarkConfirmed=bool(cases) and n == len(cases), fullEnginePercent=None)


def score(args):
    plan = lab.load(args.plan)
    hashes = dict(executable=file_hash(args.pc), catalog=file_hash(args.catalog))
    info = lab.control(args.pc, "inspect", args.catalog)
    if info.returncode:
        raise ValueError(info.stderr)
    cases = check_plan(plan, json.loads(info.stdout))
    attempts = (row for path in args.attempts for row in lab.lines(path))
    baseline, refs = inputs(plan, cases, attempts, args.catalog)
    args.out.mkdir(parents=True)
    suite = [row["case"] for row in baseline if "case" in row]
    results = {}
    if suite:
        manifest = args.out / "strict.json"
        lab.save(manifest, suite)
        run = lab.control(args.pc, "compare-suite", manifest)
        (args.out / "errors.txt").write_text(run.stderr, encoding="utf8")
        data = [json.loads(line) for line in run.stdout.splitlines()]
        pairs = lab.replay_delta(baseline, [data])
        if bool(run.returncode) != bool(data[-1]["failed"]):
            raise ValueError("Comparator exit disagrees with totals")
        for old, row in pairs:
            if "case" in old and old["case"] != row["case"]:
                raise ValueError("Comparator changed its inputs")
            if lab.status_of(row) == "passed":
                check_pass(row["report"], refs[row["key"]], plan["meta"]["probe"]["first"])
            results[row["key"]] = row
    else:
        results = {row["key"]: row for row in baseline}
    if hashes != dict(executable=file_hash(args.pc), catalog=file_hash(args.catalog)):
        raise ValueError("Build changed during replay")
    summary = summarize(cases, results)
    with (args.out / "results.jsonl").open("x", encoding="utf8") as log:
        for key, row in results.items():
            print(json.dumps(dict(row, split=plan["split"], models=cases[key]["models"])), file=log)
    lab.save(args.out / "score.json", dict(summary=summary, scope=SCOPE, build=plan["meta"]["patch"],
                                           plan=lab.fingerprint(plan), hashes=hashes))
    print(json.dumps(summary, indent=2))
    return 0 if summary["benchmarkConfirmed"] else 1


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("out", type=Path)
    cli.add_argument("--plan", required=True, type=Path)
    cli.add_argument("--catalog", required=True, type=Path)
    cli.add_argument("--pc", type=Path, default=Path("zig-out/popcount-dev.exe"))
    cli.add_argument("--attempts", required=True, type=Path, nargs="+")
    try:
        return score(cli.parse_args())
    except (ValueError, KeyError, OSError, TypeError, IndexError) as exc:
        print(f"Invalid benchmark evidence: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
