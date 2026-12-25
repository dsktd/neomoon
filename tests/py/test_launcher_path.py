"""The launcher tree the services resolve (the tools checkout, else the mount $NEOMOON_LAUNCHER),
in Python and in the services' run scripts."""

import isolate  # noqa: F401, I001
import loadbin
import os
import tempfile
import unittest
import unittest.mock
from pathlib import Path

SERVICES = Path(__file__).resolve().parents[2] / "container/services"


def load(name, rel):
    mod = loadbin.load(name, SERVICES / rel)
    return mod


class LauncherPathTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.checkout = self.home / "claude/_tools/neomoon"

    def resolve(self, name, rel):
        """launcher() of the module at REL under HOME, without then with a checkout."""
        env = {"HOME": str(self.home), "NEOMOON_LAUNCHER": "/mnt/l"}
        with unittest.mock.patch.dict(os.environ, env):
            for k in ("NEOMOON_REPO",):
                os.environ.pop(k, None)
            with unittest.mock.patch("sys.argv", ["x"]):  # status reads its port from argv
                mod = load(name, rel)
            fresh = str(mod.launcher())
            self.checkout.mkdir(parents=True)
            return fresh, str(mod.launcher())

    def test_python_services(self):
        for name, rel in [("errwatch_watch", "errwatch/watch.py"), ("agentstats_collect", "agentstats/collect.py"),
                          ("scheduler_serve", "scheduler/serve.py"), ("status_serve", "status/serve.py")]:
            with self.subTest(rel):
                self.assertEqual(self.resolve(name, rel), ("/mnt/l", str(self.checkout)))
                self.checkout.rmdir()

    def test_scheduler_usage_script(self):
        with unittest.mock.patch.dict(os.environ, {"HOME": str(self.home), "NEOMOON_LAUNCHER": "/mnt/l"}):
            os.environ.pop("CLAUDE_USAGE", None)
            self.assertEqual(load("scheduler_serve", "scheduler/serve.py").usage_script(), "/mnt/l/bin/claude-usage")


if __name__ == "__main__":
    unittest.main()
