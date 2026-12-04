import unittest
from usage_monitor import parse_usage, parse_api

SAMPLE = """You are currently using your subscription to power your Claude Code usage

Current session: 30% used · resets Dec 4 at 10:30am (Asia/Jakarta)
Current week (all models): 19% used · resets Dec 10 at 3pm (Asia/Jakarta)
Current week (Fable): 0% used · resets Dec 10 at 3pm (Asia/Jakarta)

Last 24h · 2777 requests · 14 sessions
  80%  Start fresh when you switch tasks · run /clear
"""

class ParseTest(unittest.TestCase):
    def test_tiga_limit(self):
        r = parse_usage(SAMPLE)
        self.assertEqual([x["name"] for x in r],
                         ["Current session", "Current week (all models)", "Current week (Fable)"])
        self.assertEqual((r[0]["used"], r[0]["left"]), (30, 70))
        self.assertEqual(r[1]["resets"], "Dec 10 at 15:00 (Asia/Jakarta)")
        self.assertEqual(r[0]["resets"], "Dec 4 at 10:30 (Asia/Jakarta)")
        self.assertEqual(r[2]["left"], 100)

    def test_baris_saran_tidak_ikut(self):
        self.assertEqual(len(parse_usage(SAMPLE)), 3)

    def test_output_aneh_kosong(self):
        self.assertEqual(parse_usage("Not logged in"), [])

    def test_tanpa_reset(self):
        self.assertEqual(parse_usage("Current session: 5% used")[0]["resets"], "")

class ApiTest(unittest.TestCase):
    DATA = {"limits": [
        {"kind": "session", "percent": 33, "resets_at": "2026-12-04T03:29:59.9+00:00"},
        {"kind": "weekly_all", "percent": 20, "resets_at": "2026-12-10T07:59:59.9+00:00"},
        {"kind": "weekly_scoped", "percent": 0, "resets_at": "2026-12-10T08:00:00+00:00",
         "scope": {"model": {"display_name": "Fable"}}},
        {"kind": "lain", "percent": 5}]}

    def test_peta_ke_kartu(self):
        r = parse_api(self.DATA)
        self.assertEqual([x["name"] for x in r], ["Current session", "Current week (all models)",
                                                    "Current week (Fable)"])
        self.assertEqual((r[0]["used"], r[0]["left"]), (33, 67))
        self.assertIn("Dec 4", r[0]["resets"])
        self.assertRegex(r[1]["resets"], r"Dec 10 at \d{2}:\d{2} \(")
        self.assertNotRegex(r[1]["resets"], r"(?i)[ap]m")

    def test_kosong(self):
        self.assertEqual(parse_api({}), [])

from usage_monitor import to_24h, next_delay, INTERVAL, MAX_BACKOFF

class DelayTest(unittest.TestCase):
    def test_normal(self):
        self.assertEqual(next_delay("api", 0), INTERVAL)

    def test_backoff_eksponensial_dan_batas(self):
        self.assertEqual([next_delay("rate", n) for n in (1, 2, 3, 4)], [120, 240, 480, 900])
        self.assertEqual(next_delay("rate", 50), MAX_BACKOFF)

    def test_retry_after_dihormati(self):
        self.assertEqual(next_delay("rate", 1, 600), 600)

    def test_cli_lebih_jarang(self):
        self.assertGreater(next_delay("cli", 0), INTERVAL)

class H24(unittest.TestCase):
    def test_konversi(self):
        for a, b in [("12am","00:00"),("12pm","12:00"),("3pm","15:00"),("10:30am","10:30"),("11:05pm","23:05")]:
            self.assertEqual(to_24h(a), b)

if __name__ == "__main__":
    unittest.main()
