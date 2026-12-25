#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import json
import os
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest

from postflight import configuration_review, database_check, reboot_check


class PostflightTest(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.path=Path(self.temp.name)
        self.state=self.path/"state"
        self.state.mkdir()

    def tearDown(self):
        self.temp.cleanup()

    def report(self, rows):
        (self.state/"pendientes.json").write_text(json.dumps(rows))

    def test_database_clear_and_no_mutation(self):
        calls=[]
        def run(args, timeout=100):
            calls.append(args)
            return SimpleNamespace(returncode=0,stdout=str(self.path)+"\n",stderr="")
        self.assertEqual(database_check(run)["state"],"clear")
        self.assertEqual(calls,[["/usr/bin/pacman-conf","DBPath"],["/usr/bin/pacman","-Dk"]])

    def test_busy_lock_is_untouched(self):
        lock=self.path/"db.lck"
        lock.write_text("owner")
        def run(args, timeout=100):
            self.assertEqual(args,["/usr/bin/pacman-conf","DBPath"])
            return SimpleNamespace(returncode=0,stdout=str(self.path),stderr="")
        self.assertEqual(database_check(run)["state"],"busy")
        self.assertEqual(lock.read_text(),"owner")

    def test_no_silent_repair_on_error(self):
        def run(args,timeout=100):
            return SimpleNamespace(returncode=0 if args[0].endswith("pacman-conf") else 1,
                                   stdout=str(self.path),stderr="broken")
        self.assertEqual(database_check(run)["state"],"failed")

    def test_config_uses_existing_safe_reviewer(self):
        def run(args, timeout=100):
            self.assertEqual(args,["/usr/bin/python3","-I","/usr/share/arch-update/lib/review.py",str(self.state)])
            self.report([])
            return SimpleNamespace(returncode=0,stdout="",stderr="")
        self.assertEqual(configuration_review(self.state,run,now=lambda:0),{"state":"clear","count":0})

    def test_attention_only_count(self):
        def run(args,timeout=100):
            self.report(["/etc/pacman.conf.pacnew","/etc/resolv.conf.pacsave"])
            return SimpleNamespace(returncode=0,stdout="",stderr="")
        self.assertEqual(configuration_review(self.state,run,now=lambda:0),{"state":"attention","count":2})

    def test_incomplete_review_not_clear(self):
        def run(args,timeout=100):
            self.report([])
            (self.state/"revision.incompleta").symlink_to("/non-existent")
            return SimpleNamespace(returncode=0,stdout="",stderr="")
        self.assertEqual(configuration_review(self.state,run,now=lambda:0)["state"],"failed")

    def test_stale_review_not_clear(self):
        self.report([])
        def run(args,timeout=100):
            return SimpleNamespace(returncode=0,stdout="",stderr="")
        self.assertEqual(configuration_review(self.state,run,now=lambda:2**63-1)["state"],"failed")

    def test_bad_review_never_clear(self):
        def run(args,timeout=100):
            raise subprocess.TimeoutExpired(args,1)
        self.assertEqual(configuration_review(self.state,run)["state"],"failed")
        def malformed(args, timeout=100):
            self.report(["/etc/not-a-config"])
            return SimpleNamespace(returncode=0,stdout="",stderr="")
        self.assertEqual(configuration_review(self.state,malformed,now=lambda:0)["state"],"failed")

    def test_reboot_recommendation_only(self):
        kernel=self.path/"usr/lib/modules/fixture/vmlinuz"
        kernel.parent.mkdir(parents=True)
        kernel.touch()
        self.assertEqual(reboot_check(self.path,lambda:"fixture"),{"state":"clear","recommended":False})
        kernel.unlink()
        self.assertEqual(reboot_check(self.path,lambda:"fixture"),{"state":"attention","recommended":True})
        self.assertFalse(kernel.exists())

    def test_invalid_kernel_unknown(self):
        self.assertEqual(reboot_check(self.path,lambda:"../../invalid")["state"],"unknown")


if __name__=="__main__":
    unittest.main()
