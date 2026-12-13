import unittest
from pathlib import Path

from popcount.episodes import candidates, demo_policy, replay, rollout, search_openings
from popcount.local import Popcount, read, ruleset

DATA = Path(__file__).resolve().parents[1] / "examples"


def game(layout="courtyard", patch=None):
    return Popcount(ruleset(DATA / "rules.json", patch), read(DATA / f"{layout}.json"))


class LocalTests(unittest.TestCase):
    def test_pre_rename_trace_still_requires_original_rules_and_map(self):
        old = game()
        old.rules["version"] = "garden-1"
        original = Popcount(old.rules, old.layout)
        original.meta["backend"] = "garden-v1"
        trace = rollout(original, demo_policy)
        self.assertEqual(replay(game(), trace), original.state())
        with self.assertRaisesRegex(ValueError, "Different"):
            replay(game("terrace"), trace)
        trace["meta"]["rulesHash"] = "changed"
        with self.assertRaisesRegex(ValueError, "Different"):
            replay(game(), trace)

    def test_search_finds_winning_opening_from_same_state(self):
        env = game("terrace")
        before = env.state()
        trace, stats = search_openings(env)
        self.assertEqual(env.state(), before)
        self.assertEqual(stats["tested"], 191)
        self.assertEqual(stats["victories"], 19)
        self.assertEqual(replay(env, trace)["lives"], 4)

    def test_matrix(self):
        for layout, expected in (("courtyard", [3, 5]), ("terrace", [0, 5])):
            for patch, lives in zip((None, DATA / "rebalance.json"), expected):
                with self.subTest(layout=layout, patch=patch):
                    env = game(layout, patch)
                    trace = rollout(env, demo_policy)
                    self.assertEqual(env.lives, lives)
                    self.assertEqual(env.phase, "victory" if lives else "defeat")
                    self.assertEqual(replay(game(layout, patch), trace), env.state())
                    with self.assertRaises(ValueError):
                        env.step(dict(op="start"))

    def test_replay_rejects_content_drift_and_first_bad_decision(self):
        trace = rollout(game(), demo_policy)
        with self.assertRaisesRegex(ValueError, "Different"):
            replay(game(patch=DATA / "rebalance.json"), trace)
        changed = read(DATA / "rules.json")
        changed["cash"] += 1
        with self.assertRaisesRegex(ValueError, "Different"):
            replay(Popcount(changed, read(DATA / "courtyard.json")), trace)
        trace["steps"][1]["after"]["lives"] += 1
        with self.assertRaisesRegex(ValueError, "decision 2"):
            replay(game(), trace)

    def test_midwave_branch_and_stable_observation(self):
        env = game()
        obs = env.step(dict(op="place", tower="Chime", x=0, y=0))
        obs["towers"][0]["tiers"][1] = 4
        self.assertEqual(env.towers[1]["tiers"], [0, 0, 0])
        env.apply(dict(op="start"))
        for _ in range(30):
            env.advance()
        fork = env.fork()
        env.advance()
        self.assertNotEqual(env.enemies, fork.enemies)
        self.assertEqual(fork.frame, 30)
        with self.assertRaises(ValueError):
            fork.step(dict(op="sell", id=1))
        for branch in (env, fork):
            while branch.active:
                branch.advance()
        self.assertEqual(env.state(), fork.state())
        self.assertEqual(env.frame, 0)

    def test_candidates_and_invalid_action_atomicity(self):
        env = game()
        points = [dict(x=0, y=-30), dict(x=0, y=0)]
        options = candidates(env, env.state(), points)
        self.assertEqual([a["op"] for a in options], ["place", "place", "start"])
        self.assertEqual(options[0]["y"], 0)
        env.step(options[0])
        before = env.state()
        for action in [options[0], dict(op="place", tower="Chime", x=50, y=0),
                       dict(op="upgrade", path=2, id=1), dict(op="upgrade", path=True, id=1),
                       dict(op="sell", id=7), dict(op="start", match="x"),
                       dict(op="place", tower="Chime", x=float("nan"), y=0)]:
            with self.assertRaises(ValueError):
                env.step(action)
            self.assertEqual(env.state(), before)
        env.step(dict(op="target", id=1, previous=True))
        self.assertEqual(env.towers[1]["target"], "near")
        env.step(dict(op="upgrade", id=1, path=0))
        self.assertEqual(env.cash, 0)
        env.step(dict(op="sell", id=1))
        self.assertEqual(env.cash, 25)
