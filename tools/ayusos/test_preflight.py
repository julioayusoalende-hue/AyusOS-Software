#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import os
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest

from preflight import (cache_check, doctor_check, news_check, parse_news, official_url, repository_plan,
                       MAX_XML, MIN_CACHE)

TITLE = "A new update"
FEED = b"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0"><channel><title>Arch Linux: Recent news updates</title>
<item><title>A new update</title><link>https://archlinux.org/news/new-update/</link>
<pubDate>Sat, 19 Dec 2026 10:00:00 +0000</pubDate><description>&lt;p&gt;Instructions&lt;/p&gt;</description></item></channel></rss>"""


class PreflightTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.path = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def test_feed_exact(self):
        info = parse_news(FEED)
        self.assertEqual(info["title"], TITLE)
        self.assertEqual(len(info["digest"]), 64)

    def test_feed_changed_body(self):
        self.assertNotEqual(parse_news(FEED)["digest"],
                            parse_news(FEED.replace(b"Instructions", b"New instructions"))["digest"])

    def test_news_unseen_requires_attention(self):
        self.assertEqual(news_check(self.path, lambda: FEED)["state"], "attention")

    def test_legacy_record_not_sufficient(self):
        (self.path / "ayus_news_reviewed").write_text(TITLE)
        result = news_check(self.path, lambda: FEED)
        self.assertEqual(result["state"], "attention")
        self.assertTrue(result["legacy_reviewed"])

    def test_exact_record_clear(self):
        (self.path / "ayus_news_reviewed_v2").write_text(parse_news(FEED)["digest"])
        self.assertEqual(news_check(self.path, lambda: FEED)["state"], "clear")
        self.assertEqual(news_check(self.path, lambda: FEED.replace(b"Instructions", b"Changed"))["state"], "attention")

    def test_read_only(self):
        before = list(self.path.iterdir())
        news_check(self.path, lambda: FEED)
        self.assertEqual(before, list(self.path.iterdir()))

    def test_bad_news_fails(self):
        for feed in (b"", b"<html>not news</html>", FEED.replace(b"<item>", b"<other>").replace(b"</item>", b"</other>"),
                     FEED.replace(b"https://archlinux.org/news/new-update/", b"https://evil.invalid/news/new-update/"),
                     FEED.replace(b"<!", b"<!", 1) + b"x" * MAX_XML, b"<!DOCTYPE x>" + FEED,
                     FEED.replace(b"Instructions", b"" ).replace(b"&lt;p&gt;&lt;/p&gt;", b"")):
            with self.subTest(feed=feed[:60]):
                self.assertEqual(news_check(self.path, lambda: feed)["state"], "failed")

    def test_feed_exception(self):
        def error():
            raise OSError("network")
        self.assertEqual(news_check(self.path, error)["state"], "failed")

    def test_symlink_and_fifo_are_not_review_approval(self):
        target = self.path / "elsewhere"
        target.write_text(parse_news(FEED)["digest"])
        file = self.path / "ayus_news_reviewed_v2"
        file.symlink_to(target)
        self.assertEqual(news_check(self.path, lambda: FEED)["state"], "attention")
        file.unlink()
        os.mkfifo(file)
        self.assertEqual(news_check(self.path, lambda: FEED)["state"], "attention")

    def test_official_link(self):
        self.assertTrue(official_url("https://archlinux.org/news/new-update/", article=True))
        for url in ("http://archlinux.org/news/x/", "https://evil@archlinux.org/news/x/",
                    "https://archlinux.org.evil/news/x/", "https://archlinux.org:8080/news/x/",
                    "https://archlinux.org/news/x/?x=y", "https://archlinux.org/news/"):
            self.assertFalse(official_url(url, article=True))

    def test_doctor_checks_only(self):
        calls = []
        def run(args):
            calls.append(args)
            return SimpleNamespace(returncode=0, stdout="OK", stderr="")
        self.assertEqual(doctor_check(run)["state"], "clear")
        self.assertEqual(calls, [["/usr/bin/python3", "-I", "/usr/lib/ayusos-control-center/doctor.py", "check"]])

    def test_doctor_error_and_timeout(self):
        self.assertEqual(doctor_check(lambda args: SimpleNamespace(returncode=5, stdout="", stderr="firma inválida"))["state"], "failed")
        def timeout(args):
            raise subprocess.TimeoutExpired(args, 1)
        self.assertEqual(doctor_check(timeout)["state"], "failed")

    def test_cache(self):
        def run(args, timeout):
            self.assertEqual(args, ["/usr/bin/pacman-conf", "CacheDir"])
            return SimpleNamespace(returncode=0, stdout="/var/cache/pacman/pkg/\n")
        self.assertEqual(cache_check(run, lambda path: SimpleNamespace(free=MIN_CACHE))["state"], "clear")
        self.assertEqual(cache_check(run, lambda path: SimpleNamespace(free=MIN_CACHE-1))["state"], "failed")

    def test_cache_failure(self):
        self.assertEqual(cache_check(lambda args, timeout: SimpleNamespace(returncode=0, stdout="relative\n"))["state"], "failed")


    def test_exact_repository_plan(self):
        plan = [1, "a"*64, "b"*64, [["sample", "1-1", "2-1", "core", "any", "c"*64]], [], 0]
        identity = hashlib.sha256(json.dumps(plan, separators=(",", ":")).encode()).hexdigest()
        report = {"protocol": 1, "state": "ready", "plan": plan, "id": identity, "needs_attention": False}
        def run(args, timeout):
            self.assertEqual(args, ["/usr/bin/ayusos-software-plan"])
            return SimpleNamespace(returncode=0, stdout=json.dumps(report))
        outcome = repository_plan(run)
        self.assertEqual(outcome["state"], "clear")
        self.assertEqual(outcome["additions"], 1)
        report["plan"][3][0][2] = "3-1"
        self.assertEqual(repository_plan(run)["state"], "failed")

    def test_unreported_questions_fail_closed(self):
        plan = [1, "a"*64, "b"*64, [], [], 4]
        identity = hashlib.sha256(json.dumps(plan, separators=(",", ":")).encode()).hexdigest()
        report = {"protocol": 1, "state": "ready", "plan": plan, "id": identity, "needs_attention": False}
        def run(args, timeout):
            return SimpleNamespace(returncode=0, stdout=json.dumps(report))
        self.assertEqual(repository_plan(run)["state"], "failed")
        report["needs_attention"] = True
        self.assertEqual(repository_plan(run)["state"], "attention")

    def test_wrong_protocol_and_failure(self):
        for result in (SimpleNamespace(returncode=5, stdout="{}"),
                       SimpleNamespace(returncode=0, stdout="[]"),
                       SimpleNamespace(returncode=0, stdout='{"protocol":99}')):
            self.assertEqual(repository_plan(lambda args, timeout: result)["state"], "failed")


if __name__ == "__main__":
    unittest.main()
