"""Regression tests for the A0 reference, probe inventory and transition logic."""

import unittest
from types import SimpleNamespace

import numpy as np

from a0_geometry import Trajectory, baseline, classify
from common import camera
from verif_a0 import measure, probes, transition_search, verify_controls


class A0Tests(unittest.TestCase):
    def test_controls(self):
        verify_controls()

    def test_closed_probe_set(self):
        triangle = probes("tri6", 101)
        square = probes("quad9", 101)
        self.assertGreater(len(triangle), 5151)
        self.assertGreater(len(square), 10201)
        self.assertEqual(len(triangle), len(np.unique(triangle.round(15), axis=0)))
        for target in ((1, 0), (0, 1), (0, 0), (.5, .5), (1/3, 1/3)):
            self.assertTrue(np.any(np.max(abs(triangle-target), axis=1) < 1e-14))

    def test_projection_classification(self):
        for element in ("tri6", "quad8", "quad9"):
            self.assertEqual(classify(element, baseline(element, 128), np.array((1.,)))[0], "admissible")
        path = Trajectory("A0.6", "quad8", "M4", 32, "alpha", (),
                          ((0, (0, -1, 0)), (2, (0, -1, 0))))
        self.assertEqual(classify("quad8", path.nodes(.015), np.array((1.,)))[0], "admissible")
        self.assertEqual(classify("quad8", path.nodes(.016), np.array((-1., 1.)))[0], "noninjective")

    def test_nonfinite_probe_accounting(self):
        class Native:
            def native(self, operation, cameras, **request):
                self.asserted_count = len(request["targets"])
                return np.array(((np.nan, np.nan, 10, 5, 0, 0, 0),
                                 (0, 0, 1, 0, 1, 0, 0)))
        native = Native()
        path = Trajectory("A0.1", "quad8", "compression", 1, "stretch", (1,))
        params = SimpleNamespace(parent_tol=1e-8, pixel_tol=1e-6, all_failures=False)
        row, _, failures = measure(native, camera(), path, 1, np.full((2, 2), .5), params)
        self.assertEqual(native.asserted_count, row["attempted"])
        self.assertEqual(row["pass"], 1)
        self.assertEqual(row["nonfinite"], 1)
        self.assertEqual(row["iteration_cap"], 0)
        self.assertEqual(failures[0]["raw_exit"], "iteration_cap")
        self.assertEqual(row["reprojection_px_n"], 1)

    def test_pass_fail_pass(self):
        def evaluate(value, stage):
            status = "fail" if .25 <= value < .75 else "pass"
            return dict(status=status, geometry="admissible", evaluation_id=value)
        _, changes = transition_search((0., .5, 1.), evaluate, 1e-6, 40)
        self.assertEqual([(row["left_state"], row["right_state"]) for row in changes],
                         [("pass", "fail"), ("fail", "pass")])
        self.assertTrue(all(row["width"] <= 1e-6 for row in changes))

    def test_censored_and_baseline_failure(self):
        for status in ("pass", "fail"):
            def evaluate(value, stage):
                return dict(status=status, geometry="admissible", evaluation_id=value)
            coarse, changes = transition_search((0., 1.), evaluate, 1e-6, 40)
            self.assertFalse(changes)
            self.assertEqual(coarse[0][1]["status"], status)

    def test_unresolved_bracket(self):
        def evaluate(value, stage):
            status = "pass" if value == 0 else "fail" if value == 1 else "exploratory"
            geometry = "unresolved" if status == "exploratory" else "admissible"
            return dict(status=status, geometry=geometry, evaluation_id=value)
        _, changes = transition_search((0., 1.), evaluate, 1e-6, 40)
        self.assertEqual(changes[0]["stop"], "unresolved_interval")
        self.assertEqual(changes[0]["width"], 1)


if __name__ == "__main__":
    unittest.main()
