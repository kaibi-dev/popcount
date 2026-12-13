import unittest
from unittest.mock import patch

from popcount.live import Interrupted, Live, effect


def state(**changes):
    s = dict(inMatch=True, match="A", version="1.4.1", phase="playing", active=False,
             terminal=False, paused=False, popup=False, menu="", autoStart=False, micro=None,
             recoveries=0, coop=False, map="Laboratory", mode="test", difficulty="demo",
             hero=None, seq=4, tick=12, frame=0, round=2, lives=5, shield=0, availableCash=50,
             towers=[], abilities=[], player=1, startRound=1, endRound=3, fast=False)
    return s | changes


class Pipe:
    def __init__(self, *states):
        self.calls = []
        self.states = iter(states)

    def __call__(self, op, **args):
        self.calls.append((op, args))
        if op == "state":
            return next(self.states)
        if op == "map":
            return dict(map="Laboratory", paths=[])
        if op in ("shop", "rounds"):
            return []
        if op == "micro":
            return dict(status="armed", id="plan")
        return dict(submitted=op, match=args["match"])


def attach(pipe, actions=True):
    return Live(pipe, patch="example-build", revision="v1", source="custom", allow_actions=actions)


class LiveTests(unittest.TestCase):
    def test_capture_preserves_custom_identity_and_rejects_changes(self):
        first = state(map="SharedEditorName", customMapCode="EXAMPLE")
        pipe = Pipe(first, first, first | dict(customMapCode="CHANGED"))
        env = attach(pipe, False)
        self.assertEqual(env.meta["customMapCode"], "EXAMPLE")
        self.assertEqual(env.state(), first)
        with self.assertRaises(Interrupted):
            env.state()

    def test_capture_read_only_and_scoped(self):
        pipe = Pipe(state(), state(), state())
        env = attach(pipe, False)
        snapshot = env.observe()
        self.assertEqual(snapshot["meta"]["patch"], "example-build")
        self.assertEqual(snapshot["meta"]["mod"], "1.4.1")
        self.assertNotIn("match", snapshot["state"])
        with self.assertRaises(PermissionError):
            env.step(dict(op="start"))
        with self.assertRaises(PermissionError):
            env.submit_plan([dict(op="start")])
        self.assertEqual([op for op, _ in pipe.calls], ["state", "state", "map", "shop", "rounds", "state"])
        self.assertTrue(all(a["match"] == "A" for _, a in pipe.calls[1:]))

    def test_attach_and_stale_boundaries(self):
        for invalid in [dict(coop=True), dict(popup=True), dict(paused=True), dict(active=True),
                        dict(autoStart=True), dict(terminal=True), dict(micro="armed")]:
            with self.assertRaises(Interrupted):
                attach(Pipe(state(**invalid)))
        for changed in [dict(seq=5), dict(recoveries=1), dict(match="B"), dict(availableCash=20)]:
            with self.assertRaises(Interrupted):
                attach(Pipe(state(), state(), state(**changed))).observe()

    @patch("popcount.live.time.sleep")
    def test_round_submitted_once_even_on_delayed_start(self, sleep):
        pipe = Pipe(state(), state(), state(), state(active=True), state(round=3))
        self.assertEqual(attach(pipe).step(dict(op="start"))["round"], 3)
        self.assertEqual([a for op, a in pipe.calls if op == "start"], [dict(match="A")])
        self.assertEqual(sleep.call_count, 2)

    def test_terminal_and_unresolved(self):
        pipe = Pipe(state(), state(), state(phase="defeat", terminal=True, popup=True, lives=0))
        self.assertEqual(attach(pipe).step(dict(op="start"))["lives"], 0)
        pipe = Pipe(state(), state(), state(availableCash=10))
        env = attach(pipe)
        action = dict(op="place", tower="Chime", x=0, y=0)
        with self.assertRaisesRegex(Interrupted, "Unconfirmed"):
            env.step(action, timeout=0)
        with self.assertRaisesRegex(Interrupted, "Unresolved"):
            env.step(action)
        self.assertEqual(sum(op == "place" for op, _ in pipe.calls), 1)

    def test_specific_effects(self):
        t = dict(id=33, owner=1, tower="Chime", x=1, y=2, tiers=[0, 0, 0], target="front")
        before = state(towers=[t])
        self.assertTrue(effect(state(), before, dict(op="place", tower="Chime", x=1, y=2)))
        self.assertFalse(effect(state(), before, dict(op="place", tower="Chime", x=1, y=3)))
        self.assertTrue(effect(before, state(), dict(op="sell", id=33)))
        after = state(towers=[t | dict(tiers=[1, 0, 0], target="near")])
        self.assertTrue(effect(before, after, dict(op="target", id=33, previous=True)))
        self.assertTrue(effect(before, after, dict(op="upgrade", path=0, id=33)))
        self.assertFalse(effect(before, after, dict(op="upgrade", path=1, id=33)))

    def test_plan_is_explicit_handoff(self):
        pipe = Pipe(state(), state())
        env = attach(pipe)
        with self.assertRaises(ValueError):
            env.submit_plan([dict(op="home")])
        steps = [dict(op="start"), dict(op="ability", id=4, round=2, frame=40)]
        self.assertEqual(env.submit_plan(steps)["status"], "armed")
        self.assertEqual(pipe.calls[-1], ("micro", dict(match="A", steps=steps)))
        with self.assertRaises(Interrupted):
            env.step(dict(op="start"))
