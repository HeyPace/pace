import unittest
from dataclasses import replace

import agent_lab as lab


class AgentLabTests(unittest.TestCase):
    def test_reference(self):
        for case in lab.CASES:
            with self.subTest(case=case.name):
                row = lab.replay(case)
                self.assertTrue(row["passed"], row)
                times = [event["ms"] for event in row["events"]]
                self.assertEqual(times, sorted(times))

    def test_each_missing_check_has_specific_witnesses(self):
        witnesses = {
            "stale": {"interrupt", "midway"}, "duplicate": {"duplicate"},
            "permission": {"observe"}, "consent": {"private"}, "schema": {"syntax"},
            "target": {"wrong-app"}, "timer": {"slow"},
        }
        self.assertEqual(set(witnesses), set(lab.FAULTS))
        for fault, expected in witnesses.items():
            with self.subTest(fault=fault):
                caught = {case.name for case in lab.CASES if not lab.replay(case, fault)["passed"]}
                self.assertEqual(caught, expected)

    def test_equal_time_cancellation_wins(self):
        row = lab.replay(replace(lab.CASES[0], cancelled=300))
        self.assertEqual(row["effects"], [])
        self.assertEqual(row["status"], "cancelled")

    def test_plan_and_argument_integrity(self):
        actions = lab.inspect(lab.response(lab.CASES[0]))
        self.assertEqual([(item.kind, item.args) for item in actions],
                         [("open_app", {"app": "Safari"}), ("volume", {"direction": "down", "steps": 2})])

    def test_timing_units(self):
        result = lab.benchmark(30)
        self.assertGreater(result["median_us"], 0)
        self.assertGreaterEqual(result["p95_us"], result["median_us"])
