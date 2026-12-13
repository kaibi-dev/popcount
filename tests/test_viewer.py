from copy import deepcopy
from http.client import HTTPConnection
import json
from pathlib import Path
from threading import Thread
import unittest

from popcount.episodes import demo_policy, replay, replay_prefix, rollout
from popcount.local import Popcount, read, ruleset
from popcount.viewer import make_server, Viewer


EXAMPLES = Path(__file__).resolve().parents[1] / "examples"


class ViewerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pair = (ruleset(EXAMPLES / "rules.json"), read(EXAMPLES / "courtyard.json"))
        cls.viewer = Viewer([cls.pair])
        cls.demo = cls.viewer.run({})

    def test_frame_boundaries_match_verified_trace(self):
        d = self.demo
        self.assertTrue(any(f["shots"] for f in d["frames"]))
        self.assertTrue(any(f["units"] for f in d["frames"]))
        self.assertEqual(d["ends"][:2], [0, 1])  # distinct choices at tick zero
        for i, row in enumerate(d["trace"]["steps"], 1):
            frame = d["frames"][d["ends"][i]]
            after = row["after"]
            self.assertEqual((frame["tick"], frame["cash"], frame["lives"]),
                             (after["tick"], after["availableCash"], after["lives"]))
        self.assertEqual(replay(Popcount(*self.pair), d["trace"])["phase"], "victory")

    def test_case_for_every_branch_point(self):
        source = self.demo["trace"]
        copy = deepcopy(source)
        for index, step in enumerate(source["steps"]):
            result = self.viewer.run(dict(trace=source, count=index, action=step["action"]))
            self.assertEqual(result["trace"]["steps"][-1]["after"], step["after"])
            self.assertEqual(result["trace"]["steps"][-1]["policy"]["name"], "Human")
            self.assertEqual(result["frames"], self.demo["frames"][:result["ends"][-1]+1])
        self.assertEqual(source, copy)

    def test_manual_run_and_partial_resume(self):
        trace = self.viewer.run(dict(trace=self.demo["trace"], count=0))["trace"]
        decisions = [dict(op="place", tower="Chime", x=0, y=0), dict(op="upgrade", id=1, path=0),
                     dict(op="target", id=1, previous=True), dict(op="sell", id=1), dict(op="start")]
        for action in decisions:
            trace = self.viewer.run(dict(trace=trace, action=action))["trace"]
            opened = self.viewer.run(dict(trace=json.loads(json.dumps(trace))))
            self.assertEqual(opened["trace"], trace)
        self.assertEqual(replay(Popcount(*self.pair), trace)["phase"], "defeat")

    def test_bad_trace_and_invalid_action(self):
        trace = deepcopy(self.demo["trace"])
        for index in [-1, True, len(trace["steps"])+1]:
            with self.assertRaisesRegex(ValueError, "index"):
                replay_prefix(Popcount(*self.pair), trace, index)
        with self.assertRaisesRegex(ValueError, "Invalid placement"):
            self.viewer.run(dict(trace=trace, count=0, action=dict(op="place", tower="Prism", x=0, y=-30)))
        trace["steps"][0]["after"]["lives"] += 1
        with self.assertRaisesRegex(ValueError, "decision 1"):
            self.viewer.run(dict(trace=trace, count=1))
        trace["meta"]["mapHash"] = "wrong"
        with self.assertRaisesRegex(ValueError, "matching map"):
            self.viewer.run(dict(trace=trace))

    def test_policy_is_optional_and_cannot_change_results(self):
        ordinary = rollout(Popcount(*self.pair), demo_policy)
        self.assertNotIn("policy", self.viewer.run(dict(trace=ordinary))["trace"]["steps"][0])
        evidence = self.demo["trace"]["steps"][0]["policy"]
        self.assertEqual(evidence["candidates"][0]["action"], ordinary["steps"][0]["action"])
        alt = evidence["candidates"][1]["action"]
        result = self.viewer.run(dict(trace=ordinary, count=0, action=alt))
        self.assertEqual(result["trace"]["steps"][0]["after"]["towers"][0]["x"], alt["x"])

        def inspect(env, state, action):
            return dict(name="Test policy", value=state["availableCash"], entropy=0,
                        candidates=[dict(action=action, probability=1.0)])

        scored = rollout(Popcount(*self.pair), demo_policy, inspect=inspect)
        self.assertEqual(scored["steps"][0]["policy"]["value"], 50)
        self.assertEqual(self.viewer.run(dict(trace=scored))["frames"], self.demo["frames"])

    def test_loopback_server_only_serves_known_assets(self):
        with make_server(self.viewer) as server:
            thread = Thread(target=server.serve_forever, args=(.02,), daemon=True)
            thread.start()
            try:
                for path, headers, status in [
                    ("/", {}, 200), ("/board.js", {}, 200), ("/viewer.js", {}, 200),
                    ("/viewer.css", {}, 200), ("/api", {}, 200), ("/../README.md", {}, 404),
                    ("/api", {"Origin": "https://example.org"}, 403),
                    ("/api", {"Host": "example.org"}, 403),
                ]:
                    client = HTTPConnection(*server.server_address, timeout=3)
                    client.request("GET", path, headers=headers)
                    reply = client.getresponse()
                    self.assertEqual(reply.status, status)
                    reply.read()
                    client.close()
                client = HTTPConnection(*server.server_address, timeout=3)
                client.request("POST", "/api", json.dumps(dict(trace=self.demo["trace"], count=1)),
                               {"Content-Type": "application/json"})
                reply = client.getresponse()
                self.assertEqual(reply.status, 200)
                self.assertEqual(len(json.loads(reply.read())["trace"]["steps"]), 1)
                client.close()
            finally:
                server.shutdown()
                thread.join()
