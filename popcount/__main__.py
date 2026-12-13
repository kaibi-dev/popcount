import argparse
import json
from pathlib import Path
from subprocess import CalledProcessError

from .episodes import demo_policy, explain_demo, replay, rollout, search_openings
from .local import Popcount, read, ruleset
from .native import ZigPopcount, available, build, search_native

EXAMPLES = Path(__file__).resolve().parents[1] / "examples"


def save(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("x", encoding="utf-8") as out:
        json.dump(data, out, indent=2, allow_nan=False)
        out.write("\n")


def main():
    parser = argparse.ArgumentParser(prog="python -m popcount")
    cmds = parser.add_subparsers(dest="command", required=True)
    cmds.add_parser("build", help="compile the local Zig library")
    bench = cmds.add_parser("bench", help="time native batched opening search")
    bench.add_argument("--repeats", type=int, default=201)
    bench.add_argument("--compare", action="store_true", help="also time the Python reference")
    info = cmds.add_parser("audit", help="inspect the sibling MCP and micro interface offline")
    capture = cmds.add_parser("capture", help="read an idle solo match without acting")
    for sub in (info, capture):
        sub.add_argument("--tool", type=Path, help="path to a trusted btd6-mcp checkout")
    capture.add_argument("--source", choices=["base", "maplist", "custom"], required=True)
    capture.add_argument("--revision", required=True, help="map code/revision or base build")
    capture.add_argument("--patch", required=True, help="game build, separate from mod version")
    capture.add_argument("--out", type=Path, required=True)
    demo = cmds.add_parser("demo", help="run and replay four synthetic episodes")
    demo.add_argument("--out", type=Path, help="directory for new traces")
    run = cmds.add_parser("run", help="run or replay a Popcount scenario")
    view = cmds.add_parser("view", help="inspect replays and play branches in a local browser")
    view.add_argument("trace", nargs="?", type=Path, help="optional JSON replay")
    view.add_argument("--layout", type=Path)
    view.add_argument("--rules", type=Path)
    view.add_argument("--patch", type=Path)
    view.add_argument("--port", type=int, default=0)
    view.add_argument("--no-open", action="store_true", help="print the local URL without opening a tab")
    for sub in (bench, run):
        sub.add_argument("--rules", type=Path, default=EXAMPLES / "rules.json")
        sub.add_argument("--layout", type=Path, default=EXAMPLES / "courtyard.json")
        sub.add_argument("--patch", type=Path)
    for sub in (run, demo):
        sub.add_argument("--engine", choices=["auto", "zig", "python"], default="auto")
    group = run.add_mutually_exclusive_group()
    group.add_argument("--replay", type=Path)
    group.add_argument("--search", action="store_true", help="evaluate every grid opening offline")
    run.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.command in ("run", "demo"):
        native = args.engine == "zig" or (args.engine == "auto" and available())
        engine = ZigPopcount if native else Popcount
        print("Offline engine", "Zig" if native else "Python")
    if args.command == "build":
        build()
    elif args.command == "view":
        from .viewer import serve
        serve(args, EXAMPLES)
    elif args.command == "bench":
        from .benchmark import benchmark
        print(json.dumps(benchmark(ruleset(args.rules, args.patch), read(args.layout),
                                   args.repeats, args.compare), indent=2))
    elif args.command == "audit":
        from .integration import audit
        result = audit(args.tool)
        print(json.dumps(result, indent=2))
        if result["added"] or result["missing"]:
            raise SystemExit("Micro operation drift detected")
    elif args.command == "capture":
        from .live import Live, bridge
        env = Live(bridge(args.tool), patch=args.patch, source=args.source, revision=args.revision)
        snapshot = env.observe()
        save(args.out, snapshot)
        print(args.out, snapshot["meta"])
    elif args.command == "demo":
        for layout in ("courtyard", "terrace"):
            for patch in (None, EXAMPLES / "rebalance.json"):
                env = engine(ruleset(EXAMPLES / "rules.json", patch), read(EXAMPLES / f"{layout}.json"))
                fresh = Popcount(env.rules, env.layout)
                trace = rollout(env, demo_policy, inspect=explain_demo if args.out else None)
                replay(fresh, trace)
                version = env.meta["patch"]
                if args.out:
                    save(args.out / f"{layout}-{version}.json", trace)
                print(layout, version, env.phase, f"lives={env.lives} ticks={env.tick} replay=ok")
    elif args.command == "run":
        if args.replay and args.out:
            parser.error("--replay and --out cannot be combined")
        env = engine(ruleset(args.rules, args.patch), read(args.layout))
        if args.replay:
            replay(env, read(args.replay))
            print("Replay verified")
        else:
            if args.search:
                trace, stats = search_native(env) if native else search_openings(env)
                replay(env, trace)
                print(json.dumps(stats))
            else:
                trace = rollout(env, demo_policy, inspect=explain_demo if args.out else None)
            if args.out:
                save(args.out, trace)
        print(env.meta["map"], env.meta["patch"], env.phase, f"lives={env.lives} ticks={env.tick}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, CalledProcessError) as exc:
        raise SystemExit(str(exc)) from exc
