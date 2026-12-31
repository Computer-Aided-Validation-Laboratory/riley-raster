# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Contract checks for benchmark discovery, routing and failure reporting."""
import contextlib
import io
import json
import pathlib
import re
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from bench_common import repo_root
from benchmark_catalog import (
    BENCHMARKS, CYLINDER_TESS_BENCHMARKS, EXPERIMENTS, PAPER_SIMD_CPU_TARGETS, PAPER_SIMD_VARIANTS,
    SPECKLE_BENCHMARK, binary_name, build_command,
)
from benchmark_harness import main
from compile_benchmarks import main as compile_main


ROOT = repo_root()
NATIVE_BENCHMARKS = (*BENCHMARKS, SPECKLE_BENCHMARK, *CYLINDER_TESS_BENCHMARKS)


class BenchmarkHarnessTests(unittest.TestCase):
    def test_catalogue_matches_native_targets(self):
        targets = set(re.findall(r'\.step_name = "bench-([^"]+)"', (ROOT / "build.zig").read_text()))
        self.assertEqual({name.replace("_", "-") for name in NATIVE_BENCHMARKS}, targets)
        self.assertTrue((ROOT / "scripts" / "bench_speckle.py").is_file())
        for name in BENCHMARKS:
            self.assertTrue((ROOT / "scripts" / f"bench_{name}.py").is_file())
            self.assertIn(f"install-bench-{name.replace('_', '-')}", build_command(name))

    def test_default_compiler_covers_all_runners(self):
        with (
            patch.object(sys, "argv", ["compile_benchmarks.py", "--dry-run"]),
            patch("compile_benchmarks.subprocess.run") as run,
            contextlib.redirect_stdout(io.StringIO()) as output,
        ):
            self.assertEqual(compile_main(), 0)
        run.assert_not_called()
        commands = [shlex.split(line) for line in output.getvalue().splitlines()]
        standard = [command for command in commands if command[0] == "zig"]
        simd_targets = [
            target for command in standard if "-Dsimd=on" in command
            for target in command if target.startswith("install-bench-")
        ]
        self.assertCountEqual(simd_targets, [
            f"install-bench-{name.replace('_', '-')}" for name in NATIVE_BENCHMARKS
        ])
        scalar = [command for command in standard if "-Dsimd=off" in command]
        self.assertEqual([command[2] for command in scalar], ["install-bench-sphere2000"])
        speckle = next(command for command in standard if "install-bench-speckle-evaluators" in command)
        self.assertIn("-Denable-all-evaluators=true", speckle)
        self.assertIn("-Dstrip=true", speckle)
        cpu_builds = [command for command in commands if command[0] != "zig"]
        by_name = {command[0]: command for command in cpu_builds}
        self.assertEqual(len(cpu_builds), len(PAPER_SIMD_VARIANTS) * len(PAPER_SIMD_CPU_TARGETS))
        for variant, (simd, lanes) in PAPER_SIMD_VARIANTS.items():
            for tag, cpu in PAPER_SIMD_CPU_TARGETS.items():
                command = by_name[f"paper_bench6_simd_{variant}_{tag}:"]
                self.assertIn(f"-Dcpu={cpu}", command)
                self.assertIn(f"-Dsimd={simd}", command)
                self.assertIn("install-bench-sphere2000", command)
                if lanes is not None:
                    self.assertIn(f"-Dsimd-vector-width={lanes}", command)

    def test_experiment_values_match_native_options(self):
        hull_options = (ROOT / "src/dev_support/benchargs.zig").read_text()
        distort_modes = (ROOT / "src/bench_dist_psf.zig").read_text().split("pub const DistortCase = enum", 1)[1].split("};", 1)[0]
        for experiments in EXPERIMENTS.values():
            for cases in experiments.values():
                for case in cases:
                    for flag, value in zip(case[::2], case[1::2], strict=True):
                        if flag == "--hull-mode":
                            self.assertIn(f'"{value}"', hull_options)
                        if flag == "--distort":
                            self.assertRegex(distort_modes, rf"\b{value}\b")

    def test_binary_names(self):
        self.assertEqual(binary_name("geom"), "bench_geom_f64_simd")
        self.assertEqual(binary_name("geom", lanes=8), "bench_geom_f64_simd")
        self.assertEqual(binary_name("geom", lanes=4), "bench_geom_f64_simd_v4")
        self.assertEqual(binary_name("geom", simd="off"), "bench_geom_f64_scalar")
        self.assertEqual(binary_name("geom", "f32", lanes=16), "bench_geom_f32_simd")

    def test_scalar_width_compiler_and_harness_agree(self):
        for lanes, suffix in ((None, ""), (8, ""), (4, "_v4")):
            options = ["--simd", "off", "--dry-run"]
            if lanes is not None:
                options += ["--lanes", str(lanes)]
            with (
                self.subTest(lanes=lanes),
                patch.object(sys, "argv", ["compile_benchmarks.py", "geom", *options]),
                contextlib.redirect_stdout(io.StringIO()) as compiler,
            ):
                self.assertEqual(compile_main(), 0)
            with contextlib.redirect_stdout(io.StringIO()) as harness:
                self.assertEqual(main("geom", options), 0)
            run, = harness.getvalue().splitlines()
            build = compiler.getvalue().strip()
            if lanes is None:
                self.assertNotIn("-Dsimd-vector-width", build)
            else:
                self.assertIn(f"-Dsimd-vector-width={lanes}", build)
            extension = ".exe" if sys.platform == "win32" else ""
            self.assertEqual(
                pathlib.Path(shlex.split(run)[0]).name,
                f"bench_geom_f64_scalar{suffix}{extension}",
            )

    def test_every_smoke_profile_is_a_side_effect_free_dry_run(self):
        with patch("benchmark_harness.subprocess.run") as run:
            for name in BENCHMARKS:
                with self.subTest(name=name), contextlib.redirect_stdout(io.StringIO()) as output:
                    self.assertEqual(main(name, ["--profile", "smoke", "--dry-run"]), 0)
                    self.assertIn(binary_name(name), output.getvalue())
                    self.assertIn("--runs 1", output.getvalue())
            run.assert_not_called()

    def test_all_experiment_matrices_expand(self):
        for name, experiments in EXPERIMENTS.items():
            for experiment, cases in experiments.items():
                with self.subTest(name=name), contextlib.redirect_stdout(io.StringIO()) as output:
                    main(name, ["--experiment", experiment, "--profile", "smoke", "--dry-run"])
                    self.assertEqual(len(output.getvalue().splitlines()), len(cases))

    def test_extra_arguments_and_preserved_binary(self):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            main("geom", ["--binary", "out/baseline/geom", "--dry-run", "--", "--runs", "2"])
        self.assertIn(str(ROOT / "out/baseline/geom"), output.getvalue())
        self.assertTrue(output.getvalue().strip().endswith("--runs 2"))

    def test_generic_cli_parses_options_after_benchmark(self):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            main(argv=["geom", "--profile", "smoke", "--dry-run"])
        self.assertIn("--runs 1", output.getvalue())

    def test_failed_binary_preserves_logs_and_propagates_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch("benchmark_harness.subprocess.run", side_effect=subprocess.CalledProcessError(1, ["fake"])), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(subprocess.CalledProcessError):
                    main("geom", ["--profile", "smoke", "--out-root", directory])
            outputs = list(pathlib.Path(directory).glob("geom/*"))
            self.assertEqual(len(outputs), 1)
            metadata = json.loads((outputs[0] / "metadata.json").read_text())
            self.assertEqual(metadata["precision"], "f64")
            self.assertTrue((outputs[0] / "stderr.txt").is_file())

    def test_geom_geomsweep_experiment(self):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            main("geom", ["--experiment", "geomsweep", "--dry-run"])
        lines = output.getvalue().splitlines()
        self.assertEqual(len(lines), 4)
        for line, size in zip(lines, ("1e2", "1e3", "1e4", "1e5")):
            self.assertIn(f"--data-suffix geom_{size}", line)
            self.assertIn("--shader-subset paper", line)

    def test_study_receives_runs_and_native_options(self):
        with patch("benchmark_harness.subprocess.run") as run, contextlib.redirect_stdout(io.StringIO()):
            main("multiroot_raster", ["--study", "--runs", "1", "--", "--quick"])
        self.assertEqual(run.call_args.args[0][-3:], ["--runs", "1", "--quick"])


if __name__ == "__main__":
    unittest.main()
