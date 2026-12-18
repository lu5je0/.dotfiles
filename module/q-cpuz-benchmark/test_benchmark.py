"""离线验证参数分发及本地负载。"""

import json
import os
import pty
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

COMMAND = Path(__file__).resolve().parents[2] / "bin/common/q-cpuz-benchmark"


class BenchmarkTest(unittest.TestCase):
    def cli(self, *args, success=True):
        with tempfile.TemporaryDirectory() as directory:
            # echo 代替上游程序，检查原样透传和烤机模式注入的参数。
            env = dict(os.environ, CPUZ_BENCH_BIN=shutil.which("echo"), CPUZ_BENCH_CACHE_DIR=directory)
            proc = subprocess.run([COMMAND, *args], env=env, text=True, capture_output=True, timeout=15)
        self.assertEqual(proc.returncode == 0, success, proc.stderr)
        return proc.stdout

    def test_cpuz(self):
        args = ["--no-official", "--mode", "19.01-sse", "--json"]
        self.assertEqual(self.cli(*args).split(), args)
        self.assertEqual(self.cli("--stress", *args).split(),
                         [*args, "--multi-only", "--duration", "600000"])
        self.assertEqual(self.cli("--cpuz", "--duration=0.2", "--stress", *args).split(),
                         ["--duration", "200", *args, "--multi-only"])

    def test_duration_seconds(self):
        for value, expected in [("5", "5000"), ("1.001", "1001"), (".05", "50")]:
            with self.subTest(value=value):
                self.assertEqual(self.cli("--duration", value, "--no-official").split(),
                                 ["--duration", expected, "--no-official"])
        for value in ("0", "-1", "0.0001", "nan", "inf", "5s"):
            self.cli("--duration", value, "--no-official", success=False)
        help_text = self.cli("--help")
        self.assertIn("--duration SEC", help_text)
        self.assertNotIn("--interval", help_text)
        self.cli("--interval", "100", "--no-official", success=False)
        self.cli("--fpu", "--interval=100", success=False)

    def test_local(self):
        for flag, unit in [("--raytrace", "MSamples/s"), ("--fpu", "GFLOPS")]:
            args = ["--threads", "1", "--duration", "0.05", "--json"]
            result = json.loads(self.cli(flag, *args))
            self.assertEqual(result["unit"], unit)
            for key in ("single", "multi"):
                self.assertGreater(result[key]["score"], 0)
            stress = json.loads(self.cli("--stress", flag, *args))
            self.assertTrue(stress["stress"])
            self.assertNotIn("single", stress)
            self.assertEqual(stress["multi"]["threads"], 1)

    def test_invalid(self):
        for args in (["--fpu", "--cpuz"], ["--stress", "--single-only"],
                     ["--raytrace", "--mode", "17.01"], ["--stress", "--duration", "0"],
                     ["--fpu", "--threads"], ["--fpu", "--invalid"]):
            with self.subTest(args=args):
                self.cli(*args, success=False)

    def test_report(self):
        args = ["--duration", "0.06", "--threads", "1"]
        output = self.cli("--raytrace", *args)
        self.assertNotIn("\033", output)
        self.assertIn("=== RayTrace Benchmark (MSamples/s) ===", output)
        self.assertIn("CPU (Single Thread) :", output)
        self.assertIn("CPU (Multi Thread)  :", output)
        self.assertIn("Multi / Single      :", output)
        quiet = self.cli("--fpu", "--stress", "-q", *args)
        self.assertRegex(quiet, r"^CPU \(Multi Thread\)  : +[\d.]+ GFLOPS$")

    def live_output(self, *args, env=None):
        master, slave = pty.openpty()
        try:
            subprocess.run(
                [COMMAND, *args, "--threads", "1", "--duration", "0.25"],
                stdout=slave, timeout=10, check=True, env=env,
            )
            return os.read(master, 4096).decode()
        finally:
            os.close(slave)
            os.close(master)

    def test_live_panel(self):
        output = self.live_output("--fpu")
        self.assertIn("CPU      : ", output)
        self.assertIn("Source   : ", output)
        self.assertIn("Settings : 1 threads, 250 ms/pass, live score", output)
        self.assertNotIn("0.1s/", output)
        self.assertIn("\033[2A", output)
        for label in ("Single Thread", "Multi  Thread"):
            self.assertIn(f"{label} [========================] 100%  score", output)

    def test_stress_panel(self):
        for algorithm in ("--fpu", "--raytrace"):
            with self.subTest(algorithm=algorithm):
                output = self.live_output("--stress", algorithm)
                self.assertNotIn("Single Thread", output)
                self.assertNotIn("\033[2A", output)
                self.assertIn("\033[1A\r\033[2K  Multi  Thread [", output)

    def test_legacy_cpuz_stress_panel(self):
        with tempfile.TemporaryDirectory() as directory:
            stub = Path(directory) / "cpuz.py"
            stub.write_text(
                'import sys\nassert sys.stdout.isatty()\n'
                'assert sys.argv[-2:] == ["--interval", "200"]\n'
                r'frame = "\r\033[2K  Single Thread [ ]\n\r\033[2K  Multi  Thread [=]"' "\n"
                r'print(frame + "\n\033[2A" + frame)' "\n"
            )
            env = dict(os.environ, CPUZ_BENCH_BIN=sys.executable, CPUZ_BENCH_CACHE_DIR=directory)
            output = self.live_output(str(stub), "--no-official", "--stress", env=env)
        self.assertEqual(output, "\r\033[2K  Multi  Thread [=]\r\n\033[1A\r\033[2K  Multi  Thread [=]\r\n")


if __name__ == "__main__":
    unittest.main()
