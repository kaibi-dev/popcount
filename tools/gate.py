"""Single authoritative build, architecture, and parity regression gate for Popcount.

Replaces ad-hoc group* directory sprawl with one fast, parallel, deterministic gate:
1. Static architecture guardrails (World SCC size, Attack/World struct field caps)
2. Zig build + format + fixture checks (`zig build cli lib tools check check-tools -Ddev`)
3. Zig unit tests (`zig build check-tools -Ddev`, or `zig build test` once extracted)
4. Optional cross-platform compilation (`--cross`: x86_64-linux-gnu, aarch64-macos)
5. Pinned parity regression suites executed in parallel chunks across CPU cores
"""
from __future__ import annotations

import argparse
import concurrent.futures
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
PC_DEV = ROOT / "zig-out" / "popcount-dev.exe"
PC_REL = ROOT / "zig-out" / "popcount.exe"

# Architecture budgets — tighten these at every refactor milestone; NEVER loosen!
BUDGETS = {
    "world_scc": 13,
    "attack_fields": 70,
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


def run_cmd(cmd: list[str], *, check: bool = False) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True, check=check)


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


def check_build(release: bool) -> tuple[bool, str]:
    cmd = [
        "zig",
        "build",
        "cli",
        "lib",
        "tools",
        "test",
        "check",
        "check-tools",
        "-Drecording=runs/calibration/logs-medium",
    ]
    if not release:
        cmd.append("-Ddev")
    res = run_cmd(cmd)
    if res.returncode != 0:
        return False, (res.stderr or res.stdout).strip()
    return True, "ok"


def check_cross() -> tuple[bool, list[str]]:
    errors = []
    for target in ("x86_64-linux-gnu", "aarch64-linux-gnu", "aarch64-macos"):
        res = run_cmd(["zig", "build", "cli", "lib", "-Ddev", f"-Dtarget={target}"])
        if res.returncode != 0:
            errors.append(f"{target}: {(res.stderr or res.stdout).strip()[:400]}")
    return len(errors) == 0, errors


def _run_chunk(pc: pathlib.Path, chunk_path: pathlib.Path) -> tuple[int, int, str]:
    res = run_cmd([str(pc), "compare-suite", str(chunk_path)])
    rows = [json.loads(line) for line in res.stdout.splitlines() if line.strip()]
    if not rows or "passed" not in rows[-1]:
        return 0, 0, (res.stderr or res.stdout).strip()[:400]
    summary = rows[-1]
    return int(summary["passed"]), int(summary["failed"]), ""


def run_suite_parallel(pc: pathlib.Path, name: str, cfg: dict, jobs: int) -> dict:
    manifest = ROOT / cfg["manifest"]
    if not manifest.exists():
        return {"name": name, "ok": False, "error": f"Missing manifest {manifest}"}
    cases = json.loads(manifest.read_text(encoding="utf-8-sig"))
    t0 = time.perf_counter()
    workers = max(1, min(jobs, len(cases)))
    # Round-robin shard so heavy cases spread across workers
    shards: list[list[dict]] = [[] for _ in range(workers)]
    for i, item in enumerate(cases):
        shards[i % workers].append(item)

    passed = 0
    failed = 0
    err = ""
    with tempfile.TemporaryDirectory(prefix=f"popcount-gate-{name}-") as tmp:
        tmp_dir = pathlib.Path(tmp)
        chunk_paths = []
        for idx, shard in enumerate(shards):
            cp = tmp_dir / f"shard-{idx}.json"
            cp.write_text(json.dumps(shard), encoding="utf-8")
            chunk_paths.append(cp)
        with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
            futs = [pool.submit(_run_chunk, pc, cp) for cp in chunk_paths]
            for fut in concurrent.futures.as_completed(futs):
                p, f, e = fut.result()
                passed += p
                failed += f
                if e and not err:
                    err = e

    dt = time.perf_counter() - t0
    if err:
        return {"name": name, "ok": False, "seconds": round(dt, 2), "error": err}
    ok = passed >= cfg["min_pass"] and (passed + failed) == cfg["total"]
    return {
        "name": name,
        "ok": ok,
        "passed": passed,
        "failed": failed,
        "min_pass": cfg["min_pass"],
        "total": cfg["total"],
        "seconds": round(dt, 2),
    }


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--fast", action="store_true", help="Build + unit tests + architecture budgets only (no replay)")
    p.add_argument("--full", action="store_true", help="Also run long age104/round-61/round-100/late-frame suites")
    p.add_argument("--cross", action="store_true", help="Verify Linux & macOS cross-compilation")
    p.add_argument("--release", action="store_true", help="Build & replay with LLVM ReleaseFast binary")
    p.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4), help="Parallel compare-suite shards")
    p.add_argument("--suite", choices=list(SUITES) + list(LONG_SUITES), help="Run a single named replay suite")
    args = p.parse_args()

    failed = False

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

    ok, msg = check_build(args.release)
    print(f"[build+unit] {'PASS' if ok else 'FAIL'}", flush=True)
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
        pc = PC_REL if args.release else PC_DEV
        selected = {}
        if args.suite:
            pool = {**SUITES, **LONG_SUITES}
            selected[args.suite] = pool[args.suite]
        else:
            selected.update(SUITES)
            if args.full:
                selected.update(LONG_SUITES)
        for name, cfg in selected.items():
            r = run_suite_parallel(pc, name, cfg, args.jobs)
            status = "PASS" if r["ok"] else "FAIL"
            if "passed" in r:
                print(
                    f"[suite:{name}] {status} {r['passed']}/{r['total']} "
                    f"(min {r['min_pass']}) in {r['seconds']}s",
                    flush=True,
                )
            else:
                print(f"[suite:{name}] FAIL {r.get('error', '')}", flush=True)
            if not r["ok"]:
                failed = True

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
