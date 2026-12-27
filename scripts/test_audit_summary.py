"""Exercise the aggregate-only CLI with synthetic receipts and an isolated home."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path


class DictationPostsTests(unittest.TestCase):
    def setUp(self):
        temporary_home = tempfile.TemporaryDirectory()
        self.addCleanup(temporary_home.cleanup)
        self.home = Path(temporary_home.name)
        self.log = self.home / "Library/Application Support/Pace/api-audit.jsonl"
        self.log.parent.mkdir(parents=True)
        self.end = datetime.now(timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0)

    def receipt(self, days_ago=1, **updates):
        entry = dict(subsystem="action", operation="dictate", outcome="posted",
                     at=(self.end - timedelta(days=days_ago)).isoformat(),
                     target="PRIVATE", detail="PRIVATE", turnId="PRIVATE")
        return json.dumps({**entry, **updates}) + "\n"

    def run_summary(self, *options):
        result = subprocess.run(
            [sys.executable, "-B", str(Path(__file__).with_name("audit-summary.py")),
             "--dictation-posts", *options],
            env={**os.environ, "HOME": str(self.home), "TZ": "UTC"},
            capture_output=True, text=True, check=not options,
        )
        self.assertNotIn("PRIVATE", result.stdout + result.stderr)
        return result

    def test_counts_only_retained_direct_posts_and_distinct_local_dates(self):
        self.log.with_suffix(".jsonl.1").write_text(self.receipt(30) + self.receipt(31))
        self.log.write_text(
            self.receipt() + self.receipt() + self.receipt(0) + self.receipt(outcome="error")
            + self.receipt(subsystem="timing", operation="turn_summary", outcome="completed")
            + self.receipt(subsystem="dictation", operation="whisper_final_decode", outcome="recognized")
            + self.receipt(operation="type") + self.receipt(subsystem="planner")
            + self.receipt(outcome="cancelled") + self.receipt(at="invalid") + "truncated"
        )
        summary = json.loads(self.run_summary().stdout)
        self.assertEqual(set(summary), {"local_start", "local_end_exclusive", "scope", "receipts",
                                       "posted", "errors", "dates_with_posts"})
        self.assertEqual((summary["receipts"], summary["posted"], summary["errors"]), (4, 3, 1))
        self.assertEqual(summary["dates_with_posts"], 2)

    def test_missing_is_unknown_but_errors_are_measured(self):
        self.assertIsNone(json.loads(self.run_summary().stdout)["posted"])
        self.log.write_text(self.receipt(outcome="error"))
        summary = json.loads(self.run_summary().stdout)
        self.assertEqual((summary["posted"], summary["errors"]), (0, 1))

    def test_rejects_modes_that_could_disclose_turn_details_or_change_the_window(self):
        self.log.write_text(self.receipt())
        for options in [("--turns",), ("--last", "20")]:
            result = self.run_summary(*options)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
