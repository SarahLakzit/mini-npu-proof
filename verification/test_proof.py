"""Checks the recorded SymbiYosys proof results.

These tests do NOT rerun the proofs (that is `make prove`). They verify
that the recorded proof runs finished with the expected PASS status, that
the proof logs contain no assertion failures, and that the RTL still
parses in Yosys formal mode.
"""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESULTS = ROOT / "results"

EXPECTED = {
    "rx_core": "PASS",
    "tx_core": "PASS",
    "loopback": "PASS",
    "loopback_full": "PASS",
}


class TestProofResults(unittest.TestCase):
    def test_status_files_exist(self):
        for name in EXPECTED:
            status = RESULTS / name / "status"
            self.assertTrue(status.is_file(),
                            f"missing proof status: {status} (run `make prove`)")

    def test_all_proofs_passed(self):
        for name, expected in EXPECTED.items():
            with self.subTest(proof=name):
                status = (RESULTS / name / "status").read_text().strip()
                self.assertEqual(status.split()[0], expected,
                                 f"{name} proof status is {status!r}")

    def test_logs_report_done_pass(self):
        for name in EXPECTED:
            with self.subTest(proof=name):
                log = (RESULTS / name / "logfile.txt").read_text()
                self.assertIn("DONE (PASS", log)
                self.assertNotIn("DONE (FAIL", log)
                self.assertNotIn("DONE (UNKNOWN", log)

    def test_rtl_parses_in_formal_mode(self):
        for module in ("reliable_link_rx", "reliable_link_tx"):
            with self.subTest(module=module):
                result = subprocess.run(
                    ["yosys", "-q", "-p",
                     f"read_verilog -formal -sv rtl/{module}.sv; "
                     f"prep -top {module}"],
                    cwd=ROOT, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_loopback_harness_parses(self):
        result = subprocess.run(
            ["yosys", "-q", "-p",
             "read_verilog -formal -sv rtl/reliable_link_tx.sv "
             "rtl/reliable_link_rx.sv formal/loopback_top.sv; "
             "prep -top loopback_top"],
            cwd=ROOT, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
