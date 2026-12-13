import gc
from pathlib import Path
import unittest

from popcount.episodes import demo_policy, grid_actions, rollout
from popcount.local import Popcount, read, ruleset
from popcount.native import OpeningBatch, ZigPopcount, available

DATA = Path(__file__).resolve().parents[1] / "examples"


@unittest.skipUnless(available(), "build the native library with python -m popcount build")
class NativeTests(unittest.TestCase):
    def test_all_openings_on_both_maps_and_patches(self):
        for name in ("courtyard", "terrace"):
            for patch in (None, DATA / "rebalance.json"):
                rules = ruleset(DATA / "rules.json", patch)
                layout = read(DATA / f"{name}.json")
                reference = Popcount(rules, layout)
                batch = OpeningBatch(ZigPopcount(rules, layout))
                gc.collect()  # the original environment is gone, the batch owns the data
                self.assertEqual(batch.actions, grid_actions(reference, reference.state()))
                results = batch.evaluate()
                self.assertEqual(bytes(results), bytes(batch.evaluate()))
                for action, result in zip(batch.actions, results, strict=True):
                    with self.subTest(layout=name, version=rules["version"], action=action):
                        branch = reference.fork()
                        rollout(branch, demo_policy, opening=action)
                        self.assertEqual(result.score(), (branch.phase == "victory", branch.round,
                                                          branch.lives, branch.cash))
                        self.assertEqual(result.tick, branch.tick)

    def test_decisions_and_tie_breaks(self):
        rules = ruleset(DATA / "rules.json")
        rules.update(cash=300, lives=50)
        groups = [dict(at=7, lane=i, gap=0, count=5, hp=6+i, speed=1.1) for i in range(2)]
        rules["waves"] = [[], groups, groups, groups]
        layout = read(DATA / "courtyard.json")
        reference, native = Popcount(rules, layout), ZigPopcount(rules, layout)
        for action in [dict(op="start"), dict(op="place", tower="Prism", x=0, y=0),
                       dict(op="place", tower="Chime", x=14, y=0),
                       dict(op="upgrade", id=2, path=2), dict(op="target", id=1, previous=True),
                       dict(op="start"), dict(op="target", id=2, previous=False),
                       dict(op="start"), dict(op="sell", id=1), dict(op="start")]:
            self.assertEqual(reference.step(action), native.step(action))
        self.assertTrue(native.state()["terminal"])

    def test_bad_inputs_fail_before_native_entry(self):
        layout = read(DATA / "courtyard.json")
        rules = ruleset(DATA / "rules.json")
        rules["waves"][0][0]["count"] = 65537
        with self.assertRaisesRegex(ValueError, "arrivals"):
            ZigPopcount(rules, layout)
        rules["waves"][0][0]["count"] = 1
        rules["towers"]["Chime"]["upgrades"][2][0]["period"] = -10
        with self.assertRaisesRegex(ValueError, "integer"):
            ZigPopcount(rules, layout)

    def test_forks_and_illegal_actions(self):
        env = ZigPopcount(ruleset(DATA / "rules.json"), read(DATA / "terrace.json"))
        fork = env.fork()
        self.assertIs(fork.compiled, env.compiled)
        with self.assertRaises(ValueError):
            fork.step(dict(op="start", extra=True))
        fork.apply(dict(op="start"))
        with self.assertRaises(ValueError):
            fork.step(dict(op="start"))
        self.assertFalse(env.active)
        env.step(dict(op="start"))
        self.assertEqual(env.phase, "defeat")
        with self.assertRaises(ValueError):
            env.step(dict(op="start"))
