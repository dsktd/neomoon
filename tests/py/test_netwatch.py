"""Tests of container/services/netwatch/watch.py: the faults of 2026-12-25 and what must stay quiet."""

import isolate  # noqa: F401, I001
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

WATCH = Path(__file__).resolve().parents[2] / "container/services/netwatch/watch.py"
spec = importlib.util.spec_from_file_location("netwatch", WATCH)
netwatch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(netwatch)

WIFI = {"device": "wlp1s0", "wifi": True, "gateway": "10.0.2.1"}


def seen(name=0.01, api=True, router=True, back=6, net=WIFI):
    return {"net": net, "name": name, "api": api, "router": router, "sent": 6, "back": back}


class Verdict(unittest.TestCase):
    def says(self, *looks):
        return netwatch.verdict(list(looks))

    def test_all_well(self):
        self.assertEqual(self.says(seen()), (None, ""))
        self.assertEqual(self.says(seen(net={}, router=None)), (None, ""))  # the host's part is missing

    def test_the_machine_is_not_connected(self):
        gone = {"device": None, "wifi": False, "gateway": None}
        self.assertEqual(self.says(seen(None, False, None, 0, gone))[1], "No network: the machine is not connected")

    def test_a_dead_name_server_makes_every_lookup_slow(self):
        self.assertEqual(self.says(seen(5.03)), ("slow-dns", "DNS is slow: 5 s per lookup"))

    def test_packets_are_lost_over_several_looks(self):
        self.assertEqual(self.says(seen(back=3), seen(back=5), seen(back=4)), ("loss", "Wi-Fi is dropping packets: 6 of 18 lost"))
        self.assertEqual(self.says(seen(), seen(), seen(back=5))[0], None)

    def test_a_network_that_blocks_outside_name_servers_is_fine(self):
        self.assertEqual(self.says(seen(back=0), seen(back=0)), (None, ""))

    def test_names_fail(self):
        self.assertEqual(self.says(seen(None, False))[0], "dns")
        self.assertEqual(self.says(seen(None, False, True, 0))[0], "internet")
        self.assertEqual(self.says(seen(None, False, False, 0)), ("network", "No network: nothing answers, the router neither"))
        self.assertEqual(self.says(seen(None, False, None, 0, {})), ("network", "No network: nothing answers"))

    def test_only_the_api_is_down(self):
        self.assertEqual(self.says(seen(api=False))[0], "api")
        self.assertEqual(self.says(seen(api=None))[0], None)  # not asked in this look


class Steps(unittest.TestCase):
    def run_looks(self, watch, looks, at=1000):
        return [watch.step(x, at + 10 * i) for i, x in enumerate(looks)]

    def test_two_bad_looks_break_and_three_good_ones_mend(self):
        w = netwatch.Watch()
        self.assertEqual(self.run_looks(w, [seen(5.0), seen(), seen(5.0)]), [None] * 3)
        self.assertEqual(self.run_looks(w, [seen(5.0)], 1030), ["broke"])
        self.assertEqual((w.state["ok"], w.state["kind"], w.state["since"]), (False, "slow-dns", 1030))
        self.assertEqual(self.run_looks(w, [seen(), seen(), seen()], 1040), [None, None, "mended"])
        self.assertEqual((w.state["ok"], w.state["text"]), (True, ""))

    def test_an_outage_is_over_with_the_first_answer_of_the_api(self):
        """2026-12-25, 11:35: a start before the Wi-Fi was up; the line stood on for half a minute (#82)."""
        gone = seen(None, False, None, 0, {"device": None, "wifi": False, "gateway": None})
        w = netwatch.Watch()
        self.assertEqual(self.run_looks(w, [gone, gone, gone, seen()]), [None, "broke", None, "mended"])
        self.assertTrue(w.state["ok"])
        # a network that is only bad is not good after one good look
        w = netwatch.Watch()
        self.assertEqual(self.run_looks(w, [seen(5.0), seen(5.0), seen()]), [None, "broke", None])

    def test_the_line_follows_the_fault_and_keeps_its_start(self):
        w = netwatch.Watch()
        self.run_looks(w, [seen(5.0), seen(5.0), seen(None, False)])
        self.assertEqual((w.state["kind"], w.state["since"]), ("dns", 1010))

    def test_the_line_does_not_change_with_every_count(self):
        w = netwatch.Watch()
        self.run_looks(w, [seen(5.0), seen(5.0)])
        before = dict(w.state)
        self.run_looks(w, [seen(7.0)], 1020)
        self.assertEqual(w.state, before)

    def test_a_restart_of_the_service_goes_on_where_it_was(self):
        old = {"ok": False, "kind": "dns", "text": "DNS", "since": 5}
        w = netwatch.Watch(old)
        self.assertEqual(self.run_looks(w, [seen(None, False)]), [None])
        self.assertEqual(w.state["since"], 5)
        self.assertEqual(self.run_looks(w, [seen()] * 3), ["mended", None, None])

    def test_sleep_forgets_what_was_seen_before(self):
        w = netwatch.Watch()
        self.run_looks(w, [seen(None, False)])
        w.woke()
        self.assertEqual(self.run_looks(w, [seen(None, False)]), [None])


class Telling(unittest.TestCase):
    def test_a_network_that_comes_and_goes_is_told_once(self):
        told, asked = [], []
        bad = {"text": "DNS is slow"}
        with mock.patch.object(netwatch, "notify", lambda *a: told.append(a)), mock.patch.object(netwatch, "ask_host", asked.append):
            t = netwatch.Teller()
            for change, at in (("broke", 0), ("mended", 120), ("broke", 150), ("mended", 200), ("broke", 700)):
                t.tell(change, bad, at)
        self.assertEqual([a[0] for a in told], ["Network trouble", "The network is back", "Network trouble"])
        self.assertEqual(told[1][1], "It was gone or bad for 2 min.")
        self.assertEqual(asked, [0, 700])


class Files(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "host/requests").mkdir(parents=True)
        patch = mock.patch.object(netwatch, "SERVICES", self.root)
        patch.start()
        self.addCleanup(patch.stop)

    def test_the_request_to_the_host_is_one_it_takes(self):
        netwatch.ask_host(1000.5)
        (file,) = (self.root / "host/requests").iterdir()
        row = json.loads(file.read_text())
        self.assertEqual((row["id"], row["kind"], row["from"], row["ts"]), (file.stem, "netlog", "manager", 1000))
        self.assertRegex(file.stem, r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")

    def test_an_old_word_of_the_host_is_not_used(self):
        status = self.root / "host/status.json"
        self.assertEqual(netwatch.host_net(1000), {})
        status.write_text(json.dumps({"ts": 950, "net": WIFI}))
        self.assertEqual(netwatch.host_net(1000), WIFI)
        self.assertEqual(netwatch.host_net(1100), {})


if __name__ == "__main__":
    unittest.main()
