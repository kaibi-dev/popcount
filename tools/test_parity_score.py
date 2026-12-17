import contextlib
import io
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import parity_lab as lab
import parity_score as score


class Score(unittest.TestCase):
    def setUp(self):
        self.cases = {str(i): dict(kind="single", models=["A"]) for i in range(2)}
        self.cases["2"] = dict(kind="empty", models=[])
        self.passed = dict(report=dict(rounds=[dict(weaponFires=1)]))

    def test_untried_inconclusive_and_differences_remain_in_scope(self):
        for row in (None, dict(inconclusive="limit"), dict(failure="RngTickMismatch")):
            results = {"0": self.passed, "2": self.passed}
            if row:
                results["1"] = row
            s = score.summarize(self.cases, results)
            self.assertFalse(s["benchmarkConfirmed"])
            self.assertEqual(s["plannedAgreement"]["denominator"], 3)
            self.assertEqual(s["allSingleSitesPassed"]["numerator"], 0)
            self.assertEqual(s["attemptCoverage"]["numerator"], len(results))
            self.assertEqual(s["conclusiveAgreement"]["denominator"],
                             3 if row and "failure" in row else 2)

    def test_all_pass_confirms_only_benchmark(self):
        full = score.summarize(self.cases, dict.fromkeys(self.cases, self.passed))
        self.assertTrue(full["benchmarkConfirmed"])
        self.assertEqual(full["plannedAgreement"]["percent"], 100)
        self.assertIsNone(full["fullEnginePercent"])
        self.assertLess(score.fraction(999999, 1000000)["percent"], 100)
        self.assertIsNone(score.fraction(0, 0)["percent"])

    def test_rejects_wrong_scope_and_duplicate_attempts(self):
        plan = dict(split="development", cases=list(self.cases), skipped=[])
        with patch.object(score, "SCOPE", lab.fingerprint(plan)):
            with self.assertRaisesRegex(ValueError, "scope"):
                score.check_plan(dict(plan, cases=["0"]), {})
        row = dict(key="0", split="development", inconclusive="no recording")
        for bad in (row, dict(row, synthetic=True), dict(row, key="9"), dict(row, split="holdout")):
            with self.assertRaises(ValueError):
                score.inputs(plan, self.cases, [row, bad], "catalog")

    def test_internal_evidence_is_mandatory(self):
        ref = dict(decisions=1, tick=3, phase="victory", frames=dict(sampledFrames=2, weaponFires=1))
        r = dict(round=500, ticks=3, sampledFrames=2, rngTicks=3, bloonStates=1,
                 bloonHeights=1, shotStates=1, shotHeights=1, projectileNames=1,
                 weaponFires=1, orderedFires=1, fireOwners=1, weaponClocks=1)
        good = dict(source=score.BACKEND, level="internal", continuity=True, decisions=1,
                    rngBoundaries=2, phase="victory", tickDeltas=[0, 0], rounds=[r])
        score.check_pass(good, ref, 500)
        for change in (dict(level="standard"), dict(continuity=False), dict(tickDeltas=[0, 1]),
                       dict(rounds=[]), dict(rounds=[dict(r, rngTicks=2)]),
                       dict(rounds=[dict(r, fireOwners=0)]), dict(rounds=[dict(r, shotHeights=0)])):
            with self.assertRaises(ValueError):
                score.check_pass(dict(good, **change), ref, 500)

    def test_replay_ignores_old_pass_and_checks_frame_digest(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            pc = root / "pc"
            pc.write_bytes(b"executable")
            catalog = root / "catalog"
            catalog.write_bytes(b"catalog")
            args = SimpleNamespace(pc=pc, catalog=catalog, out=root/"run", plan=root/"plan",
                                   attempts=[root/"attempts"])
            meta = dict(map="M", mode="C", probe=dict(first=500), hero="H",
                        patch="1", difficulty="Hard", seed=7)
            item = dict(models=[], kind="empty", program=dict(steps=[]))
            item["key"] = lab.case_key(meta, item["program"])
            plan = dict(split="development", skipped=[], cases=[item], meta=meta)
            lab.save(args.plan, dict(plan, modelsHash="m", snapshotHash="s"))
            case = {k: str(root/k) for k in ("trace", "reference", "frames")}
            lab.save(case["trace"], dict(meta=dict(meta, backend=score.BACKEND),
                                         initial=dict(towers=[], round=500),
                                         steps=[dict(action=dict(op="start"), after=dict(tick=10))]))
            Path(case["frames"]).write_bytes(b"original")
            lab.save(case["reference"], dict(repeatVerified=True, profile=dict(rng=[1]),
                     repeatProfile=dict(rng=[1]), decisions=1, tick=10,
                     frames=dict(rounds=1, sha256=score.file_hash(case["frames"]))))
            row = dict(case=case, key=item["key"], split="development", report={"level": "internal"})
            args.attempts[0].write_text(json.dumps(row), encoding="utf8")

            def control(exe, command, path):
                if command == "inspect":
                    return SimpleNamespace(returncode=0, stdout='{"models":"m","snapshot":"s"}')
                self.assertEqual(command, "compare-suite")
                fresh, = lab.load(path)
                self.assertEqual(fresh["level"], "internal")
                failure = dict(case=fresh, failure="EntityMismatch")
                return SimpleNamespace(returncode=1, stderr="difference",
                                       stdout=json.dumps(failure)+'\n{"passed":0,"failed":1}')

            with patch.object(score, "SCOPE", lab.fingerprint(plan)), patch.object(lab, "control", control):
                with contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(score.score(args), 1)
                summary = lab.load(args.out/"score.json")["summary"]
                self.assertEqual(summary["outcomes"], {"failed": 1})
                self.assertFalse(summary["benchmarkConfirmed"])
                Path(case["frames"]).write_bytes(b"changed")
                args.out = root/"altered"
                with self.assertRaisesRegex(ValueError, "digest"):
                    score.score(args)

    def test_native_ids_and_repeat_must_match_the_actual_program(self):
        meta = dict(patch="1", map="M", mode="C", difficulty="H", hero="P", seed=7,
                    probe=dict(first=500))
        place = dict(op="place", tower="D", x=1, y=2)
        upgrade = dict(op="upgrade", id=1, path=0)
        item = dict(models=["D-100"], program=dict(steps=[place, upgrade]))
        trace = dict(meta=dict(meta, backend=score.BACKEND), initial=dict(round=500, towers=[]),
                     steps=[dict(action=place, after=dict(towers=[dict(id=29, model="D")])),
                            dict(action=dict(upgrade, id=29), after=dict(towers=[dict(id=29, model="D-100")])),
                            dict(action=dict(op="start"), after=dict(tick=15))])
        ref = dict(repeatVerified=True, profile=dict(rng=[1]), repeatProfile=dict(rng=[1]),
                   decisions=3, frames=dict(rounds=1), tick=15)
        score.check_trace(meta, item, trace, ref)
        with self.assertRaises(ValueError):
            score.check_trace(meta, item, trace, dict(ref, repeatVerified=False))
        trace["steps"][1]["action"]["id"] = 30
        with self.assertRaises(ValueError):
            score.check_trace(meta, item, trace, ref)
