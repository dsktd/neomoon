"""container/build-cores: half of the machine's cores unless the knob says otherwise."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "container/build-cores"


class BuildCores(unittest.TestCase):
    def cores(self, machine, *args, knob=None):
        with tempfile.TemporaryDirectory() as home:
            nproc = Path(home, "bin/nproc")
            nproc.parent.mkdir()
            nproc.write_text(f"#!/bin/sh\necho {machine}\n")
            nproc.chmod(0o755)
            if knob is not None:
                Path(home, "claude/.build").mkdir(parents=True)
                Path(home, "claude/.build/cores").write_text(knob)
            env = {**os.environ, "HOME": home, "PATH": f"{nproc.parent}:{os.environ['PATH']}"}
            subprocess.run(["sh", str(SCRIPT), *args], env=env, check=True, capture_output=True)
            return Path(home, ".config/nix/nix.conf").read_text().splitlines()[-1]

    def test_half_of_the_machine_by_default(self):
        self.assertEqual([self.cores(n) for n in (32, 16, 1)], ["cores = 16", "cores = 8", "cores = 1"])

    def test_the_knob_wins_and_a_broken_one_is_the_default(self):
        self.assertEqual(self.cores(16, knob="3\n"), "cores = 3")
        self.assertEqual(self.cores(16, "5"), "cores = 5")
        self.assertEqual(self.cores(16, knob="many\n"), "cores = 8")


if __name__ == "__main__":
    unittest.main()
