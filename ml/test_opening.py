"""Native regressions for the Phase 2 opener. Set POPCOUNT_TEST_MAPS to the catalog directory."""
import os
from pathlib import Path
import unittest
from unittest.mock import patch

import numpy as np

from .env import AgentOp, PopcountLCCEnv


MAPS = Path(os.environ.get("POPCOUNT_TEST_MAPS", "runs"))


class OpeningTest(unittest.TestCase):
    def make_env(self, name="DarkCastle-CHIMPS-Sauda", **kwargs):
        path = MAPS / (name + ".pcat")
        if not path.is_file():
            self.skipTest(f"Missing {path}")
        env = PopcountLCCEnv([path], 1, 1, record_traces=True, **kwargs)
        self.addCleanup(env.close)
        return env

    def act(self, env, op, arg=0, cell=0):
        return env.step([op], [arg], [cell], np.zeros((1, 2)))

    def test_mask_is_only_for_first_decision(self):
        env = self.make_env(require_opening_placement=True)
        obs = env.observe()
        self.assertEqual(np.flatnonzero(obs["op_mask"][0]).tolist(), [AgentOp.PLACE])
        shops = np.flatnonzero(obs["shop_mask"][0])
        self.assertGreater(len(shops), 0)
        for shop in shops:
            sites = np.flatnonzero(env.query_place_masks([0], [shop])[0])
            self.assertGreater(len(sites), 0)
        obs, _, done, _ = self.act(env, AgentOp.PLACE, shop, sites[0])
        self.assertFalse(done[0])
        self.assertTrue(obs["op_mask"][0, AgentOp.START_OR_WAIT_IDLE])
        self.assertEqual(obs["tower_mask"][0].sum(), 1)

    def test_no_legal_sites_keeps_start_available(self):
        env = self.make_env(require_opening_placement=True)
        with patch.object(env, "query_place_masks", return_value=np.zeros((1, 1), dtype=bool)):
            obs = env.observe()
        self.assertTrue(obs["op_mask"][0, AgentOp.START_OR_WAIT_IDLE])
        self.assertFalse(obs["op_mask"][0, AgentOp.PLACE])

    def test_empty_loss_and_reset(self):
        for weight in (0.0, 0.1):
            env = self.make_env(opening_loss_penalty=weight)
            self.assertTrue(env.observe()["op_mask"][0, AgentOp.START_OR_WAIT_IDLE])
            self.act(env, AgentOp.START_OR_WAIT_IDLE)
            obs, reward, done, info = self.act(env, AgentOp.START_OR_WAIT_IDLE)
            self.assertTrue(done[0])
            self.assertEqual(info[0]["tower_count"], 0)
            self.assertAlmostEqual(float(reward[0]), -0.51 - weight, places=5)
            self.assertTrue(obs["op_mask"][0, AgentOp.START_OR_WAIT_IDLE])

    def test_removal_debit_counted_once(self):
        env = self.make_env("Cornfield-CHIMPS-Sauda")
        lane = env.lanes[0]
        before = lane.last_cash
        self.assertTrue(env.observe()["op_mask"][0, AgentOp.REMOVE_OR_SELL])
        self.act(env, AgentOp.REMOVE_OR_SELL)
        cost = before - lane.last_cash
        self.assertGreater(cost, 0)
        self.assertEqual(lane.total_spent, cost)
        self.act(env, AgentOp.START_OR_WAIT_IDLE)
        self.assertEqual(lane.total_spent, cost)

    def test_partial_defense_beats_zero_damage_on_a_loss(self):
        env = self.make_env(require_opening_placement=True, opening_loss_penalty=0.1)
        env.observe()
        shop = env.catalogs[0].shop_names.index("DartMonkey")
        # On Dark Castle these two Dart placements pop 0 and 3 of the 57 layers.
        for site, pops in ((91, 0), (2734, 3)):
            self.assertTrue(env.query_place_masks([0], [shop])[0, site])
            self.act(env, AgentOp.PLACE, shop, site)
            self.act(env, AgentOp.START_OR_WAIT_IDLE)
            obs, reward, done, info = self.act(env, AgentOp.START_OR_WAIT_IDLE)
            self.assertTrue(done[0])
            self.assertEqual(info[0]["final_round"], 6)
            self.assertAlmostEqual(float(reward[0]), -0.51 - 0.1 * (1 - pops / 57), places=5)
            self.assertEqual(np.flatnonzero(obs["op_mask"][0]).tolist(), [AgentOp.PLACE])
