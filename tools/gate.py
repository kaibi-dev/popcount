"""Build, check architecture budgets, and replay pinned parity suites.

By default, use the dev backend for checks and Zig's cached ReleaseFast CLI
for replays. Use --dev to avoid a cold LLVM build, or --fast to skip suites.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time
from collections import defaultdict

ROOT = pathlib.Path(__file__).resolve().parent.parent
EXE = ".exe" if os.name == "nt" else ""
PC_DEV = ROOT / "zig-out" / f"popcount-dev{EXE}"
PC_REL = ROOT / "zig-out" / f"popcount{EXE}"

# Architecture budgets — tighten these at every refactor milestone; NEVER loosen!
BUDGETS = {
    "world_scc": 13,
    "attack_fields": 69,
    "world_fields": 94,
}

SUITES = {
    "alltimers": {
        "manifest": "runs/behavior-27219645-umrol/phase2/alltimers.json",
        "min_pass": 30,
        "total": 30,
    },
    "late": {
        "manifest": "runs/behavior-27219645-umrol/phase2/late/boundaries.json",
        "min_pass": 72,
        "total": 72,
    },
    "strict": {
        "manifest": "runs/behavior-27219645-umrol/phase2/verify105/ownership/strict117.json",
        "min_pass": 54,
        "total": 54,
    },
    "parity_v2": {
        "manifest": "runs/parity-v2/suite-v2.json",
        "min_pass": 12,
        "total": 12,
    },
    "parity_v3": {
        "manifest": "runs/parity-v3/suite-v3.json",
        "min_pass": 15,
        "total": 15,
    },
    "parity_v4_heroes": {
        "manifest": "runs/parity-v4/suite-v4-heroes.json",
        "min_pass": 7,
        "total": 7,
    },
    "parity_v4_hard": {
        "manifest": "runs/parity-v4/suite-v4-hard.json",
        "min_pass": 8,
        "total": 8,
    },
    "parity_v6": {
        "manifest": "runs/parity-v6/suite-v6.json",
        "min_pass": 14,
        "total": 14,
    },
    "parity_v7": {
        "manifest": "runs/parity-v7/suite-v7.json",
        "min_pass": 16,
        "total": 16,
    },
    "parity_v8": {
        "manifest": "runs/parity-v8/suite-v8.json",
        "min_pass": 8,
        "total": 8,
    },
    "parity_v9a": {
        "manifest": "runs/parity-v9/suite-v9a.json",
        "min_pass": 19,
        "total": 19,
    },
    "parity_v9b": {
        "manifest": "runs/parity-v9/suite-v9b.json",
        "min_pass": 8,
        "total": 8,
    },
    "parity_v10": {
        "manifest": "runs/parity-v10/suite-v10-all.json",
        "min_pass": 26,
        "total": 26,
    },
    "parity_v11": {
        "manifest": "runs/parity-v11/suite-v11.json",
        "min_pass": 18,
        "total": 18,
    },
}

LONG_SUITES = {
    "strict_legacy116": {
        "manifest": "runs/behavior-27219645-umrol/phase2/verify105/ownership/score79/strict.json",
        "min_pass": 47,
        "total": 54,
    },
    "age104": {
        "manifest": "runs/behavior-27219645-umrol/phase2/age104/suite.json",
        "min_pass": 30,
        "total": 30,
    },
    "extratimers": {
        "manifest": "runs/behavior-27219645-umrol/phase2/age104/extratimers.json",
        "min_pass": 2,
        "total": 2,
    },
    "extendedtimers": {
        "manifest": "runs/behavior-27219645-umrol/phase2/age104/extendedtimers.json",
        "min_pass": 4,
        "total": 4,
    },
    "late_frames": {
        "manifest": "runs/behavior-27219645-umrol/phase2/late/frames.json",
        "min_pass": 27,
        "total": 27,
    },
}


def run_cmd(cmd: list[str], *, cwd: pathlib.Path = ROOT) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=cwd, text=True, capture_output=True)


def measure_architecture() -> dict[str, int]:
    native = ROOT / "native"
    files = sorted(native.rglob("*.zig"))
    adj: dict[str, set[str]] = defaultdict(set)
    for f in files:
        rel = f.relative_to(ROOT).as_posix()
        text = f.read_text(encoding="utf-8", errors="ignore")
        for m in re.finditer(r'@import\("([^"]+\.zig)"\)', text):
            target = (f.parent / m.group(1)).resolve().relative_to(ROOT).as_posix()
            adj[rel].add(target)

    index_counter = [0]
    stack: list[str] = []
    lowlink: dict[str, int] = {}
    index: dict[str, int] = {}
    on_stack: set[str] = set()
    world_scc = 1

    def strongconnect(v: str) -> None:
        nonlocal world_scc
        index[v] = lowlink[v] = index_counter[0]
        index_counter[0] += 1
        stack.append(v)
        on_stack.add(v)
        for w in adj[v]:
            if w not in index:
                strongconnect(w)
                lowlink[v] = min(lowlink[v], lowlink[w])
            elif w in on_stack:
                lowlink[v] = min(lowlink[v], index[w])
        if lowlink[v] == index[v]:
            scc = []
            while True:
                w = stack.pop()
                on_stack.remove(w)
                scc.append(w)
                if w == v:
                    break
            if "native/sim/world.zig" in scc:
                world_scc = len(scc)

    for f in files:
        rel = f.relative_to(ROOT).as_posix()
        if rel not in index:
            strongconnect(rel)

    def count_fields(rel_path: str, decl: str) -> int:
        lines = (ROOT / rel_path).read_text(encoding="utf-8").splitlines()
        start = next(i for i, l in enumerate(lines) if decl in l)
        n = 0
        for l in lines[start + 1 :]:
            s = l.strip()
            if s.startswith("pub fn ") or s.startswith("fn ") or s == "};":
                break
            if s and not s.startswith("//") and ":" in s:
                n += 1
        return n

    return {
        "zig_files": len(files),
        "world_scc": world_scc,
        "attack_fields": count_fields("native/catalog/model.zig", "pub const Attack = struct"),
        "world_fields": count_fields("native/sim/world.zig", "pub const World = struct"),
    }


def check_build(release: bool, recordings_root: pathlib.Path = ROOT) -> tuple[bool, str]:
    cmd = [
        "zig",
        "build",
        "cli",
        "lib",
        "tools",
        "test",
        "check",
        "check-tools",
        f"-Drecording={recordings_root / 'runs/calibration/logs-medium'}",
    ]
    if not release:
        cmd.append("-Ddev")
    res = run_cmd(cmd)
    if res.returncode != 0:
        return False, (res.stderr or res.stdout).strip()
    return True, "ok"


def check_cross() -> tuple[bool, list[str]]:
    targets = ("x86_64-linux-gnu", "aarch64-linux-gnu", "aarch64-macos")
    with tempfile.TemporaryDirectory(prefix="popcount-cross-") as tmp:
        def build(target: str) -> str:
            res = run_cmd([
                "zig", "build", "cli", "lib", "-Ddev", f"-Dtarget={target}",
                "--prefix", str(pathlib.Path(tmp) / target),
            ])
            if res.returncode:
                return f"{target}: {(res.stderr or res.stdout).strip()[:400]}"
            return ""

        with concurrent.futures.ThreadPoolExecutor(max_workers=len(targets)) as pool:
            errors = list(filter(None, pool.map(build, targets)))
    return not errors, errors


def run_suites(
    pc: pathlib.Path, selected: dict, jobs: int, recordings_root: pathlib.Path, no_cache: bool,
) -> bool:
    # Leave manifest parsing (including duplicate/unknown field rejection) to Zig.
    # Paths inside each manifest remain relative to recordings_root.
    manifests = [str(recordings_root / cfg["manifest"]) for cfg in selected.values()]
    cache = os.getenv("POPCOUNT_EVIDENCE_CACHE") or ROOT / ".zig-cache" / "evidence"
    batch = {
        "manifests": manifests,
        "timings": True,
        "cache_dir": None if no_cache else str(pathlib.Path(cache).resolve()),
    }
    # A boundary trace can be tiny but take longer than a gigabyte of
    # frames. For repeated warm runs use measured job costs in manifest
    # order. Stale or unavailable hints never change the cases checked.
    schedule = None
    if not no_cache:
        try:
            key = hashlib.sha256()
            for manifest in manifests:
                key.update(os.fsencode(manifest))
                with open(manifest, "rb") as source:
                    key.update(source.read(4 * 1024 * 1024))
            schedule = pathlib.Path(cache) / f"schedule-{key.hexdigest()}.json"
            with schedule.open("r", encoding="utf-8") as source:
                costs = json.loads(source.read(64 * 1024))
            if (isinstance(costs, list) and len(costs) == sum(c["total"] for c in selected.values())
                    and all(type(n) is int and 0 < n < 2**64 for n in costs)):
                batch["durations_ns"] = costs
        except (OSError, ValueError, RecursionError):
            pass
    with tempfile.TemporaryDirectory(prefix="popcount-suite-") as tmp:
        path = pathlib.Path(tmp) / "batch.json"
        path.write_text(json.dumps(batch), encoding="utf-8")
        start = time.perf_counter()
        res = run_cmd([str(pc), "compare-suite", str(path), "--jobs", str(jobs)], cwd=recordings_root)
        elapsed = time.perf_counter() - start
    try:
        rows = [json.loads(line) for line in res.stdout.splitlines() if line.strip()]
        summary = rows.pop()
        sizes = summary["sizes"]
        passed, failed = summary["passed"], summary["failed"]
        if (
            len(sizes) != len(selected)
            or any(type(n) is not int or n <= 0 for n in sizes)
            or sum(sizes) != len(rows)
            or any(("report" in r) == ("failure" in r) for r in rows)
            or passed != sum("report" in r for r in rows)
            or passed + failed != len(rows)
            or bool(res.returncode) != bool(failed)
        ):
            raise ValueError("Inconsistent comparison summary")
    except (IndexError, KeyError, TypeError, ValueError) as exc:
        print(f"[replay] FAIL {exc}: {(res.stderr or res.stdout).strip()[:400]}", flush=True)
        return False

    if schedule is not None:
        costs = [int(n) for n in re.findall(r"^case_span_ns \d+ (\d+)$", res.stderr, re.MULTILINE)]
        if len(costs) == len(rows):
            try:
                with tempfile.TemporaryDirectory(dir=schedule.parent) as tmp:
                    pending = pathlib.Path(tmp) / "schedule.json"
                    pending.write_text(json.dumps(costs), encoding="utf-8")
                    os.replace(pending, schedule)
            except OSError:
                pass

    # Each span covers its first worker start through its last completion.
    # Suites overlap, so elapsed wall time is measured separately above.
    spans = {
        int(i): int(ns) / 1e9
        for i, ns in re.findall(r"^suite_span_ns (\d+) (\d+)$", res.stderr, re.MULTILINE)
    }
    # Results remain in manifest order, even though workers run longer cases first.
    offset = 0
    ok = True
    for index, ((name, cfg), size) in enumerate(zip(selected.items(), sizes)):
        span = f" span={spans[index]:.3f}s" if index in spans else ""
        group = rows[offset:offset + size]
        offset += size
        count = sum("report" in r for r in group)
        accepted = count >= cfg["min_pass"] and size == cfg["total"]
        print(
            f"[suite:{name}] {'PASS' if accepted else 'FAIL'} {count}/{size} "
            f"(min {cfg['min_pass']}, expected {cfg['total']} cases){span}", flush=True,
        )
        if not accepted:
            ok = False
            for row in group:
                if "failure" in row:
                    print(f"  {row['case']['trace']}: {row['failure']} {row.get('at', '')}", flush=True)
    print(f"[replay] {passed}/{len(rows)} in {elapsed:.3f}s", flush=True)
    return ok


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--fast", action="store_true", help="Build + unit tests + architecture budgets only (no replay)")
    p.add_argument("--no-cache", action="store_true", help="Read and SHA-256 the raw JSONL without reading or writing evidence caches")
    p.add_argument("--full", action="store_true", help="Also run long age104/round-61/round-100/late-frame suites")
    p.add_argument("--cross", action="store_true", help="Verify Linux & macOS cross-compilation")
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--release", action="store_true", help="Use LLVM ReleaseFast for checks and replays")
    mode.add_argument("--dev", action="store_true", help="Use the development backend for checks and replays")
    p.add_argument("--jobs", type=int, default=min(12, os.cpu_count() or 4), help="Native workers across all suites")
    p.add_argument("--recordings-root", type=pathlib.Path, default=ROOT, help="Directory containing runs/")
    p.add_argument("--suite", choices=list(SUITES) + list(LONG_SUITES), help="Run a single named replay suite")
    args = p.parse_args()
    if args.jobs < 1:
        p.error("--jobs must be positive")
    recordings_root = args.recordings_root.resolve()

    failed = False

    started = time.perf_counter()
    arch = measure_architecture()
    arch_violations = [
        f"{k}={arch[k]} > budget {v}" for k, v in BUDGETS.items() if arch[k] > v
    ]
    print(
        f"[arch] files={arch['zig_files']} world_scc={arch['world_scc']}/{BUDGETS['world_scc']} "
        f"attack_fields={arch['attack_fields']}/{BUDGETS['attack_fields']} "
        f"world_fields={arch['world_fields']}/{BUDGETS['world_fields']}",
        flush=True,
    )
    if arch_violations:
        print("  FAIL:", "; ".join(arch_violations), flush=True)
        failed = True

    build_start = time.perf_counter()
    ok, msg = check_build(args.release, recordings_root)
    print(f"[build+unit] {'PASS' if ok else 'FAIL'} in {time.perf_counter() - build_start:.3f}s", flush=True)
    if not ok:
        print(msg, flush=True)
        return 1

    if args.cross:
        ok, errs = check_cross()
        print(f"[cross] {'PASS' if ok else 'FAIL'}", flush=True)
        for e in errs:
            print(" ", e, flush=True)
        if not ok:
            failed = True

    if not args.fast:
        if not args.dev and not args.release:
            # Let Zig validate the dependency graph, including build flags.
            res = run_cmd(["zig", "build", "cli", "-Doptimize=fast"])
            if res.returncode:
                print((res.stderr or res.stdout).strip(), flush=True)
                return 1
        pc = PC_DEV if args.dev else PC_REL
        selected = {}
        if args.suite:
            pool = {**SUITES, **LONG_SUITES}
            selected[args.suite] = pool[args.suite]
        else:
            selected.update(SUITES)
            if args.full:
                selected.update(LONG_SUITES)
        no_cache = args.no_cache or os.getenv("POPCOUNT_NO_CACHE") == "1"
        if not run_suites(pc, selected, args.jobs, recordings_root, no_cache):
            failed = True

    print(f"[total] {time.perf_counter() - started:.3f}s", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
