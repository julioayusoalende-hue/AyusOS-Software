#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import fcntl
import os
from pathlib import Path
import tempfile
import unittest

from gui_status import status, MAX_AGE, MAX_BYTES


class StatusTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.path = Path(self.temp.name)
        self.now = 1800000000
        self.set_files()

    def tearDown(self):
        self.temp.cleanup()

    def write(self, name, data):
        (self.path / name).write_text(data)

    def set_files(self):
        self.write("consulta.lock", "")
        self.write("tray_icon", "ayusospending\n")
        self.write("last_updates_check_time", str(self.now) + "\n2026-12-25 10:00:00\n")
        self.write("last_updates_check_packages", "pacman 1 -> 2\n")
        self.write("last_updates_check_aur", "example-aur 1 -> 2\n")
        self.write("last_updates_check_flatpak", "Application Name 2.0\n")
        self.write("last_updates_check", "pacman 1 -> 2\nexample-aur 1 -> 2\nApplication Name 2.0\n")

    def get(self):
        return status(self.path, self.now)

    def assert_unconfirmed(self):
        state = self.get()
        self.assertEqual(state["state"], "unconfirmed")
        self.assertIsNone(state["count"])

    def test_review_states(self):
        self.assertEqual(self.get()["review"]["state"],"missing")
        for data,expected in [('[]','clear'),('["/etc/test.pacnew"]','attention'),('["../test.pacnew"]','failed')]:
            self.write("pendientes.json",data)
            os.utime(self.path/"pendientes.json",(self.now,self.now))
            self.assertEqual(self.get()["review"]["state"],expected)
        os.utime(self.path/"pendientes.json",(1,1))
        self.assertEqual(self.get()["review"]["state"],"stale")
        self.write('revision.incompleta','')
        self.assertEqual(self.get()["review"]["state"],"failed")

    def test_three_sources(self):
        state = self.get()
        self.assertEqual(state["state"], "ready")
        self.assertEqual(state["count"], 3)
        self.assertEqual(state["groups"]["flatpak"], ["Application Name 2.0"])

    def test_confirmed_empty(self):
        self.write("tray_icon", "cachy-update-blue\n")
        for name in ("", "_packages", "_aur", "_flatpak"):
            self.write("last_updates_check" + name, "\n")
        self.assertEqual(self.get()["state"], "ready")
        self.assertEqual(self.get()["count"], 0)

    def test_inconsistent_icon(self):
        self.write("tray_icon", "cachy-update-blue\n")
        self.assert_unconfirmed()

    def test_warning(self):
        self.write("tray_icon", "dialog-warning\n")
        self.assert_unconfirmed()

    def test_missing(self):
        (self.path / "last_updates_check_flatpak").unlink()
        self.assert_unconfirmed()

    def test_partial(self):
        self.write("last_updates_check_aur", "")
        self.assert_unconfirmed()

    def test_stale(self):
        self.write("last_updates_check_time", str(self.now - MAX_AGE - 1))
        self.assertEqual(self.get()["state"], "stale")
        self.assertIsNone(self.get()["count"])

    def test_future(self):
        self.write("last_updates_check_time", str(self.now + 180))
        self.assert_unconfirmed()

    def test_locked(self):
        with (self.path / "consulta.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.assertEqual(self.get()["state"], "busy")
            self.assertIsNone(self.get()["count"])
        self.assertEqual(self.get()["state"], "ready")

    def test_symlink(self):
        (self.path / "last_updates_check_aur").unlink()
        (self.path / "last_updates_check_aur").symlink_to("/etc/passwd")
        self.assert_unconfirmed()

    def test_large(self):
        self.write("last_updates_check_aur", "x" * (MAX_BYTES + 1))
        self.assert_unconfirmed()

    def test_fifo(self):
        (self.path / "last_updates_check_aur").unlink()
        os.mkfifo(self.path / "last_updates_check_aur")
        self.assert_unconfirmed()

    def test_controls(self):
        self.write("last_updates_check_aur", "bad\x1b[31m\n")
        self.assert_unconfirmed()

    def test_no_state(self):
        self.assertEqual(status(self.path / "missing", self.now)["state"], "unconfirmed")


if __name__ == "__main__":
    unittest.main()
