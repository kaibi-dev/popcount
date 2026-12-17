"""Run from the project root with python -B -m unittest discover -s tools."""
import contextlib
import io
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import parity_lab as lab


class Experiments(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def export(self, seed, first):
        folder = self.root / str(seed)
        folder.mkdir()
        meta = dict(map="test", hero="H", difficulty="Hard", mode="Clicks", patch="99", seed=seed,
                    probe=dict(first=first, last=first+2))
        models = dict(patch=99, seed=seed, bloons={}, towers={
            "A": dict(upgrades=[dict(model="B", path=2)], type="TargetModel"),
            "B": dict(upgrades=[dict(model="A", path=1)]),
            "H": dict(upgrades=[dict(model="H 2", path=0)]),
            "H 2": dict(upgrades=[]),
        })
        snapshot = dict(meta=meta, shop=[dict(model=n, tower=n, hero=n == "H", available=True)
                                         for n in ["A", "H"]],
                        placements={n: [dict(x=x, y=0, valid=True) for x in (0, 50, 100)] for n in ["A", "H"]})
        lab.save(folder/"snapshot.json", snapshot)
        lab.save(folder/"models.json", models)
        return folder

    def make_plan(self, name, source, holdout=None, sites=1):
        out = self.root/name
        with contextlib.redirect_stdout(io.StringIO()):
            lab.generate(SimpleNamespace(source=source, sites=sites, shuffle=23, holdout=holdout, out=out))
        return out

    def test_delta_retains_capture_failures_and_joins_reordered_shards(self):
        case = dict(trace="first", level="internal", catalog="old", frames="frames")
        other = dict(case, trace="second")
        original = [dict(index=0, case=case, failure="EntityMismatch"),
                    dict(index=1, inconclusive="TickLimit"),
                    dict(index=2, case=other, report={})]
        recovered = dict(case=dict(case, catalog="new"), report={})
        unbound = dict(case=other, failure="UnknownFireOwner")
        pairs = lab.replay_delta(original, [[unbound, dict(passed=0, failed=1)],
                                            [recovered, dict(passed=1, failed=0)]])
        self.assertEqual([(r["index"], r["status"]) for _, r in pairs],
                         [(0, "passed"), (1, "inconclusive"), (2, "inconclusive")])
        self.assertEqual(pairs[1][1]["inconclusive"], "TickLimit")
        self.assertEqual(lab.outcome(dict(failure="EntityMismatch", at=dict(eventTick=0, tick=1))),
                         "EntityMismatch at tick 0")

    def test_delta_rejects_changed_checks_duplicate_and_incomplete_suites(self):
        case = dict(trace="first", level="internal", frames="frames", reference="reference")
        row = dict(case=case, report={})
        total = dict(passed=1, failed=0)
        for change in (dict(level="ordered"), dict(frames="other"), dict(collect=True), dict(reference="other")):
            with self.assertRaises(ValueError):
                lab.replay_delta([row], [[dict(row, case=dict(case, **change)), total]])
        for suites in ([], [[row]], [[row, total], [row, total]], [[row, dict(passed=0, failed=1)]]):
            with self.assertRaises(ValueError):
                lab.replay_delta([row], suites)

    def test_stop_after_timeout(self):
        path = self.make_plan("dev", self.export(1, 500))
        plan = lab.load(path)
        info = dict(snapshot=plan["snapshotHash"], models=plan["modelsHash"])
        lab.save(self.root / "host.json", dict(status="ready", eventVersion=2))
        args = SimpleNamespace(plan=path, reduce=0, offset=0, limit=3, ticks=500, queue=None,
                               dry=False, session=self.root, snapshot="snapshot", pc="pc",
                               catalog="catalog", out=self.root / "run")
        with patch.object(lab, "control", return_value=SimpleNamespace(stdout=lab.json.dumps(info))), \
             patch.object(lab, "capture", side_effect=[dict(inconclusive="error: TickLimit"),
                                                       dict(inconclusive="error: HostTimeout")]), \
             contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(lab.run(args), 1)
        self.assertEqual(lab.load(args.out / "counts.json"), {"inconclusive": 2})
        self.assertEqual([r["index"] for r in lab.lines(args.out / "results.jsonl")], [0, 1])

    def test_routes_and_holdout(self):
        source = self.export(1, 500)
        paths = lab.routes(lab.load(source/"snapshot.json"), lab.load(source/"models.json"))
        self.assertEqual(paths, {"A": ("A", []), "B": ("A", [2]), "H": ("H", [])})
        dev = self.make_plan("dev", source)
        with self.assertRaisesRegex(ValueError, "fresh native seed"):
            self.make_plan("invalid", source, dev)
        held = self.make_plan("held", self.export(2, 140), dev, 2)
        def actions(path):
            return {lab.fingerprint(c["program"]["steps"]) for c in lab.load(path)["cases"]}
        self.assertTrue(actions(held))
        self.assertTrue(actions(dev).isdisjoint(actions(held)))
        self.assertNotIn("sell", {c["kind"] for c in lab.load(held)["cases"]})
        with self.assertRaisesRegex(ValueError, "reserved"):
            lab.run(SimpleNamespace(plan=held, reduce=2))

    def test_minimize_remaps_ids(self):
        steps = [dict(op="place", tower="A"), dict(op="upgrade", id=1),
                 dict(op="place", tower="B"), dict(op="upgrade", id=2)]
        reduced = lab.minimize(dict(steps=steps, startThrough=500),
                               lambda p: any(a.get("tower") == "B" for a in p["steps"]) and
                               p["steps"][-1]["op"] == "upgrade")
        self.assertEqual(reduced["steps"], [steps[2], dict(op="upgrade", id=1)])
        self.assertEqual(steps[-1]["id"], 2)

    def test_signature_and_status(self):
        row = dict(failure="EntityMismatch", at=dict(tick=0, round=500), diagnostic="bloon.layer")
        self.assertEqual(lab.status_of(row), "failed")
        self.assertNotEqual(lab.signature(row), lab.signature(dict(row, diagnostic="shot.x")))
        self.assertIsNone(lab.signature(dict(row, at=dict(tick=None, round=500))))
        for failure in ["FrameDigestMismatch", "UnknownFireOwner", "IncompleteRngEvidence"]:
            case = dict(row, failure=failure)
            self.assertEqual(lab.status_of(case), "inconclusive")
            self.assertIsNone(lab.signature(case))
        self.assertEqual(lab.status_of(dict(inconclusive="timeout")), "inconclusive")

    def test_coverage_distinguishes_start_from_upgrade(self):
        source = self.export(1, 500)
        inventory = self.root/"inventory"
        trace = self.root/"trace"
        results = self.root/"results"
        def write(path, rows):
            path.write_text("".join(lab.json.dumps(r)+"\n" for r in rows), encoding="utf8")
        write(inventory, [dict(namespace="Simulation", type="X.Target", decompilation="ok", token="abc")] +
              [dict(namespace=k, summary=dict(missing=0), build="99") for k in ("Models", "Simulation")])
        backend = "popcount-headless-v1"
        lab.save(trace, dict(meta=dict(backend=backend, patch=99, seed=1, map="test"),
                             initial=dict(towers=[dict(model="A")]), steps=[
                                 dict(action=dict(op="upgrade"), after=dict(round=500, towers=[dict(model="B")])),
                                 dict(action=dict(op="start"), after={})]))
        case = dict(trace=str(trace), frames=str(self.root/"frames"))
        metrics = dict(sampledFrames=12, bloonContinuations=45, shotContinuations=6)
        row = dict(case=case, report=dict(source=backend, decisions=2, level="internal", rounds=[metrics]))
        write(results, [row, row, dict(case=case, failure="UnknownFireOwner"),
                        dict(row, case=dict(case, frames=str(self.root/"fake")), synthetic=True),
                        dict(case=case, failure="EntityMismatch", synthetic=True)])
        plan = self.make_plan("dev", source)
        out = self.root/"out"
        with contextlib.redirect_stdout(io.StringIO()):
            lab.coverage(SimpleNamespace(source=source, plan=plan, inventory=inventory, results=[results], out=out))
        result = lab.load(out)
        self.assertEqual(result["profiles"]["A"]["nativeStarts"], [])
        self.assertEqual(len(result["profiles"]["B"]["nativeStarts"]), 1)
        self.assertTrue(result["profiles"]["B"]["nativeStarts"][0]["continuity"])
        self.assertEqual(result["behaviors"]["TargetModel"]["candidates"][0]["token"], "abc")
        self.assertEqual(result["summary"]["issues"], {"inconclusive": 1})
        self.assertEqual(result["summary"]["withInternalStart"], 1)
        self.assertEqual(result["summary"]["continuity"], dict(recordings=1, **metrics))
        write(results, [row, dict(row, case=dict(case, catalog="other"))])
        with contextlib.redirect_stdout(io.StringIO()):
            lab.coverage(SimpleNamespace(source=source, plan=plan, inventory=inventory,
                                         results=[results], out=self.root/"overlap"))
        self.assertEqual(lab.load(self.root/"overlap")["summary"]["continuity"], dict(recordings=1, **metrics))
        self.assertEqual(result["queue"]["singles"][0]["model"], "A")
        self.assertEqual(result["queue"]["singles"][0]["additionalTypes"], ["TargetModel"])
        development = lab.load(plan)
        self.assertEqual([c["models"] for c in lab.ranked_cases(development, result)], [["A"]])
        with self.assertRaisesRegex(ValueError, "development plan"):
            lab.ranked_cases(dict(development, split="holdout"), result)
        result["queue"]["singles"][0]["key"] = "wrong"
        with self.assertRaisesRegex(ValueError, "does not match"):
            lab.ranked_cases(development, result)


if __name__ == "__main__":
    unittest.main()
