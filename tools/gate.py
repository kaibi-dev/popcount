"""Build, check architecture budgets, and replay pinned parity suites.

By default, use the dev backend for checks and Zig's cached ReleaseFast CLI
for replays. Use --dev to avoid a cold LLVM build, or --fast to skip suites.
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


def run_suite_parallel(
    pc: pathlib.Path, name: str, cfg: dict, jobs: int, recordings_root: pathlib.Path = ROOT,
) -> dict:
    manifest = recordings_root / cfg["manifest"]
    if not manifest.is_file():
        return {"name": name, "ok": False, "error": f"Missing manifest {manifest}"}
    t0 = time.perf_counter()
    res = run_cmd([str(pc), "compare-suite", str(manifest), "--jobs", str(jobs)], cwd=recordings_root)
    dt = time.perf_counter() - t0
    try:
        rows = [json.loads(line) for line in res.stdout.splitlines() if line.strip()]
        summary = rows.pop()
        passed, failed = summary["passed"], summary["failed"]
        # Legacy suites have known failures. Require a complete report even
        # when the CLI exits with ComparisonFailed for those cases.
        if (
            passed != sum("report" in row for row in rows)
            or failed != sum("failure" in row for row in rows)
            or passed + failed != len(rows)
            or bool(res.returncode) != bool(failed)
        ):
            raise ValueError("Inconsistent comparison summary")
    except (IndexError, KeyError, TypeError, ValueError) as exc:
        error = (res.stderr or res.stdout).strip()[:400]
        return {"name": name, "ok": False, "error": f"{exc}: {error}"}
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
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--release", action="store_true", help="Use LLVM ReleaseFast for checks and replays")
    mode.add_argument("--dev", action="store_true", help="Use the development backend for checks and replays")
    p.add_argument("--jobs", type=int, default=min(12, os.cpu_count() or 4), help="Native workers per suite")
    p.add_argument("--recordings-root", type=pathlib.Path, default=ROOT, help="Directory containing runs/")
    p.add_argument("--suite", choices=list(SUITES) + list(LONG_SUITES), help="Run a single named replay suite")
    args = p.parse_args()
    if args.jobs < 1:
        p.error("--jobs must be positive")
    recordings_root = args.recordings_root.resolve()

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

    ok, msg = check_build(args.release, recordings_root)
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
        for name, cfg in selected.items():
            r = run_suite_parallel(pc, name, cfg, args.jobs, recordings_root)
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
