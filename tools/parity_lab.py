"""Offline experiment orchestration. All game rules and comparisons stay in Zig."""
import argparse
from collections import Counter, defaultdict, deque
import hashlib
import itertools
import json
from pathlib import Path
import random
import subprocess
import sys


def load(path):
    return json.loads(Path(path).read_text(encoding="utf-8-sig"))


def save(path, obj):
    with Path(path).open("x", encoding="utf8") as out:
        json.dump(obj, out, indent=2, allow_nan=False)
        out.write("\n")


def lines(path):
    with Path(path).open(encoding="utf-8-sig") as stream:
        for line in stream:
            yield json.loads(line)


def fingerprint(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def routes(snapshot, models):
    """Breadth-first discovery uses exported edges, including their path order."""
    paths = {}
    heroes = {q["tower"] for q in snapshot["shop"] if q.get("hero")}
    pending = deque((q["model"], q["tower"], []) for q in snapshot["shop"] if q["available"])
    while pending:
        name, base, path = pending.popleft()
        if name in paths:
            continue
        model = models["towers"][name]
        paths[name] = (base, path)
        if base in heroes:
            # XP levels are model edges, not normal tower upgrade actions.
            continue
        for edge in model["upgrades"]:
            pending.append((edge["model"], base, path + [edge["path"]]))
    return paths


def behavior_graph(node, path=""):
    if isinstance(node, list):
        for i, item in enumerate(node):
            yield from behavior_graph(item, f"{path}/{i}")
    elif isinstance(node, dict):
        for field, value in node.items():
            if field != "upgrades":
                yield from behavior_graph(value, f"{path}/{field}")
    elif isinstance(node, str) and node.endswith("Model") and node.isidentifier():
        yield path, node


def prioritize(profiles, plan):
    """Greedy coverage of behavior names absent from passing internal starts."""
    def kinds(profile):
        return {name for _, name in profile["references"]}

    remaining = set()
    covered = set()
    for profile in profiles.values():
        remaining.update(kinds(profile))
        if any(start["level"] == "internal" for start in profile["nativeStarts"]):
            covered.update(kinds(profile))
    remaining -= covered
    candidates = []
    for index, case in enumerate(plan["cases"]):
        if case["kind"] == "single":
            model, = case["models"]
            candidates.append((index, model, kinds(profiles[model])))
    queue = []
    while remaining and candidates:
        index, model, refs = max(candidates, key=lambda c: len(c[2] & remaining))
        if not (refs & remaining):
            break
        queue.append(dict(offset=index, key=plan["cases"][index]["key"], model=model,
                          additionalTypes=sorted(refs & remaining)))
        remaining -= refs
    return dict(plan=fingerprint(plan), singles=queue, unreachableBySingles=sorted(remaining))


def coverage(args):
    models, snapshot = read_export(args.source)
    paths = routes(snapshot, models)
    methods = defaultdict(list)
    namespaces = set()
    for row in lines(args.inventory):
        ns = row["namespace"]
        if "summary" in row:
            if row["build"] != str(models["patch"]) or row["summary"]["missing"]:
                raise ValueError("Incomplete inventory or unrelated build")
            namespaces.add(ns)
        elif ns in ("Simulation", "Models") and row["decompilation"] != "abstract":
            methods[row["type"].split(".")[-1]].append(row)
            if "." in row["type"]:
                methods[row["type"].replace(".", "_")].append(row)
    if not {"Simulation", "Models"} <= namespaces:
        raise ValueError("Missing namespace summaries")
    cases = defaultdict(list)
    recordings = {}
    issues = []
    seen = set()
    for report in args.results:
        for row in lines(report):
            if row.get("synthetic"):
                continue
            if "case" not in row:
                if "inconclusive" in row:
                    issues.append(dict(status="inconclusive", key=row.get("key"), reason=row["inconclusive"]))
                continue
            case = row["case"]
            if status_of(row) != "passed":
                issues.append(dict(status=status_of(row), case=case, reason=row.get("failure"), at=row.get("at")))
                continue
            if row["report"]["source"] != "popcount-headless-v1":
                continue
            key = fingerprint(case)
            if key in seen:
                continue
            seen.add(key)
            trace = load(case["trace"])
            if (str(trace["meta"]["patch"]) != str(models["patch"]) or
                    trace["meta"]["backend"] != row["report"]["source"] or
                    len(trace["steps"]) != row["report"]["decisions"]):
                raise ValueError("Unrelated trace")
            result = row["report"]
            continuity = result.get("continuity", result.get("level") == "internal")
            if continuity and case.get("frames") and result.get("rounds"):
                # A single recording may pass multiple levels or catalog builds.
                path = Path(case["frames"]).resolve()
                counts = {key: sum(r[key] for r in result["rounds"])
                          for key in ("sampledFrames", "bloonContinuations", "shotContinuations")}
                if recordings.setdefault(path, counts) != counts:
                    raise ValueError(f"Inconsistent continuity results for {path}")
            # Count actual starts only. A transient upgrade on the way to a
            # tier five did not exercise that intermediate tower in combat.
            state = trace["initial"]
            for step in trace["steps"]:
                if step["action"]["op"] == "start":
                    for name in sorted({t["model"] for t in state["towers"]}):
                        cases[name].append(dict(trace=case["trace"], round=state["round"],
                                                seed=trace["meta"]["seed"], map=trace["meta"]["map"],
                                                level=row["report"].get("level", "standard"),
                                                continuity=continuity,
                                                frames=bool(case.get("frames")),
                                                rngBoundaries=row["report"].get("rngBoundaries", 0)))
                state = step["after"]
    profiles, used = {}, defaultdict(set)
    for name, model in models["towers"].items():
        refs = list(behavior_graph(model))
        for _, kind in refs:
            used[kind].add(name)
        traits = model.get("traits", {})
        profiles[name] = dict(route=paths.get(name), upgrades=model["upgrades"], references=refs,
                              traits=sorted(traits), abilities=[v["name"] for v in traits.get("abilities", [])],
                              nativeStarts=cases.get(name, []))
    behaviors = {}
    for kind, names in sorted(used.items()):
        # The exporter qualifies colliding short names with underscores.
        runtime = kind.removesuffix("Model").replace("Assets_Scripts_Models_", "Assets_Scripts_Simulation_", 1)
        candidates = methods[kind] + methods[runtime]
        behaviors[kind] = dict(profiles=sorted(names), candidates=[
            {k: row.get(k) for k in ("namespace", "type", "method", "token", "rva", "listing", "pseudocode", "decompilation", "review")}
            for row in candidates])
    summary = dict(profiles=len(profiles), reachable=len(paths), exportedBehaviorTypes=len(used),
                   withNativeStarts=sum(bool(p["nativeStarts"]) for p in profiles.values()),
                   withReview=sum(any(c["review"] for c in b["candidates"]) for b in behaviors.values()),
                   withInternalStart=sum(any(c["level"] == "internal" for c in p["nativeStarts"]) for p in profiles.values()),
                   withoutClassMatch=sum(not b["candidates"] for b in behaviors.values()))
    summary["issues"] = Counter(i["status"] for i in issues)
    totals = Counter(recordings=len(recordings))
    for counts in recordings.values():
        totals.update(counts)
    summary["continuity"] = totals
    queue = None
    if args.plan:
        plan = load(args.plan)
        if (plan["split"] != "development" or plan["snapshotHash"] != fingerprint(snapshot) or
                plan["modelsHash"] != fingerprint(models)):
            raise ValueError("Expected a development plan for this export")
        queue = prioritize(profiles, plan)
        summary["suggestedSingles"] = len(queue["singles"])
    save(args.out, dict(summary=summary, build=models["patch"], profiles=profiles,
                        behaviors=behaviors, issues=issues, queue=queue,
                        bloons={k: list(behavior_graph(v)) for k, v in models["bloons"].items()}))
    print(json.dumps(summary))


def read_export(folder):
    models, snapshot = load(folder / "models.json"), load(folder / "snapshot.json")
    if (str(models["patch"]) != str(snapshot["meta"]["patch"]) or
            models["seed"] != snapshot["meta"]["seed"]):
        raise ValueError("Unrelated model export")
    return models, snapshot


def case_key(meta, program):
    return fingerprint([meta[k] for k in ("map", "difficulty", "mode", "hero", "seed", "probe")] + [program])


def generate(args):
    models, snapshot = read_export(args.source)
    meta = snapshot["meta"]
    probe = meta["probe"]
    paths = routes(snapshot, models)
    families = defaultdict(list)
    for name, (base, _) in paths.items():
        families[base].append(name)
    rng = random.Random(args.shuffle)
    sites = {}
    for base in families:
        pts = [(p["x"], p["y"]) for p in snapshot["placements"][base] if p["valid"]]
        rng.shuffle(pts)
        sites[base] = sorted(pts, key=lambda pos: pos[0]**2 + pos[1]**2)
    plans = []
    skipped = []
    def add(kind, names, variant=0):
        steps, placed = [], []
        for index, name in enumerate(names, 1):
            base, path = paths[name]
            points = sites[base]
            # Keep sites apart. Native placement and upgrade checks are authoritative.
            candidates = [p for p in points if all((p[0]-x)**2+(p[1]-y)**2 >= 36**2 for x, y in placed)]
            if not candidates:
                skipped.append(dict(reason="no separated placement", models=names))
                return
            x, y = candidates[variant % len(candidates)]
            placed.append((x, y))
            steps.append(dict(op="place", tower=base, x=x, y=y))
            for tier, branch in enumerate(path):
                order = dict(op="upgrade", id=index, path=branch)
                if kind == "staggered":
                    order["round"] = min(probe["last"], probe["first"] + tier + 1)
                steps.append(order)
        if kind == "sell":
            steps.append(dict(op="sell", id=1, round=probe["last"]))
        program = dict(steps=steps, startThrough=probe["last"], untilIdle=True)
        key = case_key(meta, program)
        plans.append(dict(key=key, kind=kind, models=names, program=program))

    add("empty", [])
    if args.sites < 1:
        raise ValueError("Choose one or more sites")
    for name in sorted(paths):
        for i in range(args.sites):
            add("single", [name], i)
    for a, b in itertools.combinations(sorted(families), 2):
        add("pair", [rng.choice(families[a]), rng.choice(families[b])])
    if probe["first"] < probe["last"]:
        for family, choices in sorted(families.items()):
            name = max(choices, key=lambda k: len(paths[k][1]))
            if paths[name][1]:
                add("staggered", [name])
            if meta["mode"] != "Clicks":
                add("sell", [choices[0]])
    unique = {p["key"]: p for p in plans}
    plans = list(unique.values())
    rng.shuffle(plans)
    if args.holdout:
        prior = load(args.holdout)
        if meta["seed"] == prior["meta"]["seed"]:
            raise ValueError("Holdout needs a fresh native seed")
        seen = {fingerprint(c["program"]["steps"]) for c in prior["cases"]}
        plans = [c for c in plans if fingerprint(c["program"]["steps"]) not in seen]
    if not plans:
        raise ValueError("No distinct cases")
    save(args.out, dict(schema=1, meta=meta, snapshotHash=fingerprint(snapshot), modelsHash=fingerprint(models),
                        split="holdout" if args.holdout else "development",
                        excludedPlan=fingerprint(prior) if args.holdout else None,
                        shuffle=args.shuffle, skipped=skipped, cases=plans))
    print(json.dumps(Counter(p["kind"] for p in plans)))


def omit(steps, removed):
    """Drop dependent actions and remap placement ordinals after deleting towers."""
    ids, result = {}, []
    for i, step in enumerate(steps):
        if step["op"] == "place":
            ids[len(ids)+1] = None if i in removed else 1 + sum(v is not None for v in ids.values())
        if i in removed:
            continue
        row = step.copy()
        if "id" in row:
            row["id"] = ids[row["id"]]
            if row["id"] is None:
                continue
        result.append(row)
    return result


def minimize(program, reproduces):
    """Reduce the tail of the run, then delta-debug actions. Never edit evidence."""
    result = program.copy()
    steps = program["steps"]
    partitions = 2
    while steps:
        size = (len(steps) + partitions - 1) // partitions
        for start in range(0, len(steps), size):
            attempt = omit(steps, range(start, start + size))
            if reproduces(dict(result, steps=attempt)):
                steps = attempt
                partitions = max(2, partitions - 1)
                break
        else:
            if partitions >= len(steps):
                break
            partitions = min(len(steps), 2 * partitions)
    return dict(result, steps=steps)


def control(exe, *args):
    return subprocess.run([exe, *args], capture_output=True, text=True, encoding="utf8", errors="replace")


def compare(pc, folder, case):
    suite = folder / "suite.json"
    save(suite, [case])
    outcome = control(pc, "compare-suite", suite)
    (folder / "errors.txt").write_text(outcome.stderr, encoding="utf8")
    rows = [json.loads(line) for line in outcome.stdout.splitlines()]
    summary = dict(passed=0, failed=1) if outcome.returncode else dict(passed=1, failed=0)
    if (len(rows) != 2 or rows[0].get("case") != case or
            ("failure" in rows[0]) != bool(outcome.returncode) or
            ("report" in rows[0]) == bool(outcome.returncode) or rows[1] != summary):
        raise RuntimeError(outcome.stderr or "Incomplete comparison")
    return rows[0]


MISMATCHES = {
    "EntityMismatch", "EntityCountMismatch", "OrderedFireMismatch", "FireCountMismatch",
    "RngTickMismatch", "RngBoundaryMismatch", "EconomyMismatch", "BoundaryMismatch",
    "EndMismatch", "TickMismatch", "FrameMismatch", "TowerModelMismatch",
    "TargetModeMismatch", "PositionMismatch", "MissingTower",
    "SentryMismatch", "SentryCountMismatch", "SentryStatsMismatch", "SentryBirthMismatch",
    "SentryParentMismatch", "CollectedEntityMismatch",
}


def status_of(row):
    if "report" in row and "failure" not in row and "inconclusive" not in row:
        return "passed"
    return "failed" if row.get("failure") in MISMATCHES else "inconclusive"


def signature(row):
    # Keep reductions tied to one failing transition. Binding errors, time
    # limits and missing evidence are never treated as candidate reproductions.
    at = row.get("at", {})
    if (row.get("failure") not in MISMATCHES or at.get("tick") is None or
            at.get("round") is None or not row.get("diagnostic")):
        return None
    return row["failure"], at["round"], at["tick"], row.get("diagnostic")


def capture(args, meta, folder, program):
    folder.mkdir()
    save(folder / "program.json", program)
    save(folder / "probe.json", meta["probe"])
    case = dict(catalog=str(args.catalog), trace=str(folder/"native.trace"), reference=str(folder/"native.report"),
                frames=str(folder/"native.jsonl"), level="internal")
    native = control(args.tools, "headless", "--session", args.session, "--snapshot", args.snapshot,
                     "--profile", "--verify", "--seed", str(meta["seed"]), "--probe", folder/"probe.json",
                     "--program", folder/"program.json", "--out", case["trace"], "--frames", case["frames"],
                     "--page", "256", "--record-limit", str(args.ticks))
    if native.returncode:
        (folder / "native-error.txt").write_text(native.stderr, encoding="utf8")
        return dict(inconclusive=native.stderr.splitlines()[-1] if native.stderr else "Host error")
    report = json.loads(native.stdout)
    if not report.get("repeatVerified"):
        raise RuntimeError("Missing independent repeat")
    save(case["reference"], report)
    row = compare(args.pc, folder, case)
    if row.get("failure"):
        # Preserve the first failing field when reducing a case.
        first = (folder / "errors.txt").read_text(encoding="utf8").splitlines()
        row["diagnostic"] = first[0] if first else None
    save(folder / "result.json", row)
    return row


def ranked_cases(plan, coverage_report):
    queue = coverage_report.get("queue")
    if plan["split"] != "development" or not queue or queue["plan"] != fingerprint(plan):
        raise ValueError("Expected coverage for this development plan")
    selected = []
    seen = set()
    for item in queue["singles"]:
        offset = item["offset"]
        if not 0 <= offset < len(plan["cases"]) or offset in seen:
            raise ValueError("Invalid or repeated queue offset")
        seen.add(offset)
        case = plan["cases"][offset]
        if (case["kind"] != "single" or case["key"] != item["key"] or
                case["models"] != [item["model"]]):
            raise ValueError("Queue does not match plan")
        selected.append(case)
    return selected


def run(args):
    plan = load(args.plan)
    if plan.get("schema") != 1 or plan["split"] not in ("holdout", "development"):
        raise ValueError("Unsupported plan")
    meta = plan["meta"]
    if args.reduce and plan["split"] == "holdout":
        raise ValueError("Do not tune against reserved holdouts")
    if args.offset < 0 or args.limit < 1 or args.reduce < 0 or args.ticks < 1:
        raise ValueError("Expected a positive limit and nonnegative offset and reduction budget")
    candidates = ranked_cases(plan, load(args.queue)) if args.queue else plan["cases"]
    cases = candidates[args.offset:args.offset+args.limit]
    if not cases:
        raise ValueError("Empty selection")
    for item in cases:
        if item["key"] != case_key(meta, item["program"]):
            raise ValueError("Plan program does not match its key")
    info = json.loads(control(args.pc, "inspect", args.catalog).stdout)
    if info["snapshot"] != plan["snapshotHash"] or info["models"] != plan["modelsHash"]:
        raise ValueError("Catalog does not match exported scenario graph")
    if not args.dry:
        if not args.session or not args.snapshot:
            raise ValueError("Capture requires session and snapshot")
        host = load(args.session / "host.json")
        if host["status"] != "ready" or host.get("eventVersion") != 2:
            raise ValueError("Expected ready offline observer with eventVersion 2")
    args.out.mkdir(parents=True)
    save(args.out / "selection.json", dict(plan=fingerprint(plan), split=plan["split"], keys=[c["key"] for c in cases]))
    counts = Counter()
    suite = []
    disconnected = {"error: HostTimeout", "error: PrivateHostNotReady"}
    with (args.out / "results.jsonl").open("x", encoding="utf8") as log:
        for i, item in enumerate(cases, args.offset):
            program = item["program"]
            folder = args.out / f"{i:05d}"
            if args.dry:
                folder.mkdir()
                save(folder / "program.json", program)
                trial = control(args.pc, "tactical", args.catalog, folder / "program.json")
                row = dict(synthetic=True, exit=trial.returncode, reason=trial.stderr.strip())
                status = "syntheticError" if trial.returncode else "synthetic"
            else:
                row = capture(args, meta, folder, program)
                stopped = row.get("inconclusive") in disconnected
                status = status_of(row)
                if "case" in row:
                    suite.append(row["case"])
                sig = signature(row)
                if sig and args.reduce:
                    tried = {}

                    def reproduces(candidate):
                        nonlocal stopped
                        if stopped:
                            return False
                        key = fingerprint(candidate)
                        if key in tried:
                            return tried[key]
                        if len(tried) >= args.reduce:
                            return False
                        trial = capture(args, meta, folder / f"trial-{len(tried) + 1}", candidate)
                        stopped = trial.get("inconclusive") in disconnected
                        tried[key] = signature(trial) == sig
                        return tried[key]

                    shorter = dict(program, startThrough=sig[1],
                                   steps=[a for a in program["steps"] if a.get("round", 0) <= sig[1]])
                    if shorter != program and reproduces(shorter):
                        program = shorter
                    save(folder / "reduced.json", minimize(program, reproduces))
                    row["attempts"] = len(tried)
            counts[status] += 1
            log.write(json.dumps(dict(index=i, key=item["key"], split=plan["split"], status=status, **row))+"\n")
            log.flush()
            print(i, item["models"], status, row.get("failure", row.get("inconclusive", "")), flush=True)
            if not args.dry and stopped:
                # A timed out command may still be running. Do not submit
                # another request or report unattempted cases as evidence.
                print("Observer unavailable. Check host state before resuming.", file=sys.stderr)
                break
    save(args.out / "suite.json", suite)
    save(args.out / "counts.json", counts)
    print(json.dumps(counts))
    return int(bool(counts["failed"] or counts["inconclusive"] or counts["syntheticError"]))


def comparison_key(case):
    # The catalog is the only input allowed to change between replays.
    return fingerprint({k: str(Path(v).resolve()) if k in ("trace", "frames", "reference") else v
                        for k, v in case.items() if k != "catalog"})


def replay_delta(baseline, suites):
    """Join strict compare-suite outputs by evidence, never by row number."""
    current = {}
    for suite in suites:
        if not suite:
            raise ValueError("Empty suite output")
        *rows, summary = suite
        passed = 0
        for row in rows:
            case = row.get("case")
            if not case or case.get("collect") or ("report" in row) == ("failure" in row):
                raise ValueError("Expected a strict comparison result")
            key = comparison_key(case)
            if key in current:
                raise ValueError("Duplicate comparison")
            current[key] = row
            passed += status_of(row) == "passed"
        if summary != dict(passed=passed, failed=len(rows)-passed):
            raise ValueError("Missing or inconsistent suite totals")
    pairs = []
    for old in baseline:
        if old.get("synthetic"):
            continue
        if "case" not in old:
            if "inconclusive" not in old:
                raise ValueError("Expected a native recording or capture failure")
            row = dict(inconclusive=old["inconclusive"])
        else:
            row = current.pop(comparison_key(old["case"]), None)
            if row is None:
                raise ValueError(f"Missing or changed comparison for {old['case']['trace']}")
        meta = {k: old[k] for k in ("index", "key", "model", "split") if k in old}
        pairs.append((old, dict(row, **meta, status=status_of(row))))
    if current or not any("case" in r for _, r in pairs):
        raise ValueError("Unmatched or missing comparisons")
    return pairs


def outcome(row):
    if status_of(row) == "passed":
        rounds = row["report"].get("rounds", [])
        return "Passed" if not rounds else f"Passed ({sum(r['ticks'] for r in rounds)} ticks)"
    reason = row.get("failure", row.get("inconclusive"))
    at = row.get("at", {})
    tick = at.get("eventTick")
    if tick is None:
        tick = at.get("tick")
    return reason if tick is None else f"{reason} at tick {tick}"


def delta(args):
    pairs = replay_delta(lines(args.baseline), [list(lines(p)) for p in args.results])
    counts = Counter(row["status"] for _, row in pairs)
    gained = sum(status_of(old) != "passed" and row["status"] == "passed" for old, row in pairs)
    lost = sum(status_of(old) == "passed" and row["status"] != "passed" for old, row in pairs)
    summary = (f"{counts['passed']} passed, {counts['failed']} differed, "
               f"{counts['inconclusive']} inconclusive. {gained} new passes and {lost} lost passes.")
    args.out.mkdir(parents=True)
    with (args.out/"results.jsonl").open("x", encoding="utf8") as log, \
         (args.out/"results.md").open("x", encoding="utf8") as report:
        report.write(f"# Strict replay comparison\n\n{summary}\n\n")
        report.write("Ticks mark the first difference. Tick zero is setup. Capture failures remain inconclusive.\n\n")
        report.write("| Index | Model or trace | Before | After | Status |\n|---:|---|---|---|---|\n")
        for old, row in pairs:
            log.write(json.dumps(row, allow_nan=False)+"\n")
            label = row.get("model") or row.get("case", {}).get("trace") or row.get("key", "")
            fields = [str(row.get("index", "")), label, outcome(old), outcome(row), row["status"]]
            report.write("| " + " | ".join(s.replace("|", "\\|").replace("\n", " ") for s in fields) + " |\n")
    print(summary)
    return int(bool(counts["failed"] or counts["inconclusive"]))


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(required=True)
    diff = commands.add_parser("delta", help="Compare strict replays to a native experiment log")
    diff.set_defaults(func=delta)
    diff.add_argument("out", type=Path)
    diff.add_argument("--baseline", type=Path, required=True)
    diff.add_argument("--results", type=Path, nargs="+", required=True)
    for name, function in (("generate", generate), ("coverage", coverage), ("run", run)):
        p = commands.add_parser(name)
        p.set_defaults(func=function)
        p.add_argument("out", type=Path)
        if name != "run":
            p.add_argument("--source", type=Path, required=True)
        if name == "generate":
            p.add_argument("--shuffle", type=int, default=42)
            p.add_argument("--sites", type=int, default=2)
            p.add_argument("--holdout", type=Path, help="Development plan to exclude")
        elif name == "coverage":
            p.add_argument("--inventory", type=Path, required=True)
            p.add_argument("--plan", type=Path, help="Rank single-tower cases from a development plan")
            p.add_argument("--results", type=Path, nargs="*", default=[])
        else:
            p.add_argument("--plan", type=Path, required=True)
            p.add_argument("--queue", type=Path, help="Run singles from this coverage report in priority order. Offset and limit apply to the queue.")
            p.add_argument("--catalog", type=Path, required=True)
            p.add_argument("--pc", type=Path, default=Path("zig-out/popcount-dev.exe"))
            p.add_argument("--tools", type=Path, default=Path("zig-out/popcount-tools-dev.exe"))
            p.add_argument("--session", type=Path)
            p.add_argument("--snapshot", type=Path)
            p.add_argument("--dry", action="store_true", help="Zig-only preflight")
            p.add_argument("--ticks", type=int, default=100000)
            p.add_argument("--limit", type=int, default=1)
            p.add_argument("--offset", type=int, default=0)
            p.add_argument("--reduce", type=int, default=0, help="Extra native attempts per failure")
    args = cli.parse_args()
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
