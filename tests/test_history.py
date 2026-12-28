import unittest
from datetime import date, timedelta
from unittest.mock import patch
from scripts.history import update, validate


class HistoryTests(unittest.TestCase):
    def test_window_and_retry(self):
        first = date(2026, 12, 28)
        data = update("", first, "a"*40, ("ok", "ok"))
        self.assertEqual(len(data.splitlines()), 1)
        for n in range(1, 31):
            day = first + timedelta(days=n)
            data = update(data, day, "a"*40, ("same", "skip"))
        data = update(data, day, "b"*40, ("failed", "ok"))
        self.assertEqual(len(data.splitlines()), 30)
        self.assertEqual(data.splitlines()[-1].split()[0], "2026-12-29")
        self.assertEqual(data.splitlines()[0].split(), [
            "2027-01-27", "b"*40, "failed", "2026-12-28", "ok", "2027-01-27"])

    def test_invalid(self):
        for content in [b"bad", b"SRS"]:
            with patch("scripts.history.git", return_value=content):
                with self.assertRaises(ValueError):
                    validate("HEAD")
