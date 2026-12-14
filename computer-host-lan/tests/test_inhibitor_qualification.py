"""Pure qualification parsing tests; no D-Bus, inhibitors or host operations."""
import json
from pathlib import Path
import runpy
import unittest

Q = runpy.run_path(str(Path(__file__).resolve().parents[1] /
                       "scripts/ci/qualify_suspend_inhibitors.py"))
Error = Q["QualificationError"]
parse = Q["parse_inhibitors"]
fixture = Q["fixture_present"]
modes = Q["sleep_modes"]
string = Q["parse_string"]


class InhibitorQualificationTests(unittest.TestCase):
    def test_typed_list_shape_and_exact_sleep_tokens(self):
        rows = [["idle:sleep", "fixture", "Computer Host LAN CI qualification", "block", 0, 123],
                ["handle-suspend-key", "other", "private", "block-weak", 5, 9],
                ["sleep", "other", "private", "delay", 10, 11]]
        self.assertEqual(parse(json.dumps({"type": "a(ssssuu)", "data": [rows]})), rows)
        self.assertTrue(fixture(rows, "fixture", "block", "sleep:idle"))
        self.assertFalse(fixture(rows, "missing", "block", "sleep"))
        self.assertEqual(modes(rows), {"block": True, "block-weak": False, "delay": True})

    def test_empty_and_malformed_inhibitor_replies(self):
        self.assertEqual(parse('{"type":"a(ssssuu)","data":[[]]}'), [])
        for bad in (None, {}, {"type": "s", "data": [[]]},
                    {"type": "a(ssssuu)", "data": []},
                    {"type": "a(ssssuu)", "data": [[["sleep", "who", "why", "block", True, 1]]]},
                    {"type": "a(ssssuu)", "data": [[["sleep", "who", "why", "block", 0, -1]]]},
                    {"type": "a(ssssuu)", "data": [[["sleep", "who", "why"]]]}):
            with self.subTest(bad=bad), self.assertRaises(Error):
                parse(json.dumps(bad))
        with self.assertRaises(Error):
            parse(b"invalid JSON")

    def test_fixture_requires_unique_exact_matching_owned_row(self):
        row = ["sleep:idle", "fixture", "Computer Host LAN CI qualification", "block", 0, 1]
        for rows in ([row, row], [[*row[:4], 1, 1]],
                     [["idle", *row[1:]]], [[*row[:3], "delay", 0, 1]]):
            with self.subTest(rows=rows), self.assertRaises(Error):
                fixture(rows, "fixture", "block", "sleep:idle")

    def test_fixed_string_response_parser(self):
        self.assertEqual(string(b's "yes"\n', values=Q["VALUES"]), "yes")
        self.assertEqual(string(b's "inhibitor-blocked"\n', values=Q["VALUES"]), "inhibitor-blocked")
        self.assertEqual(string(b's ""\n'), "")
        self.assertEqual(string(b's "shutdown:sleep"\n'), "shutdown:sleep")
        for raw in (b'yes', b's "yes" junk', b's "future"', b's "yes"\ns "no"'):
            with self.subTest(raw=raw), self.assertRaises(Error):
                string(raw, values=Q["VALUES"])


if __name__ == "__main__":
    unittest.main()
