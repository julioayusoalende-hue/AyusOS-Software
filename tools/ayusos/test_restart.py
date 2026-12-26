import fcntl
import io
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch, Mock
import restart as r


class Restart(unittest.TestCase):
    def test_no_fresh_or_repeated_offer(self):
        with patch('restart.migrated',return_value=False):
            self.assertEqual(r.main("migration"),0)
            self.assertEqual(r.main("migration-reboot"),5)
            self.run.assert_not_called()
        with patch('restart.migrated',return_value=True):
            self.assertEqual(r.main("migration"),0)
            self.assertEqual(r.main("migration"),0)
            self.run.assert_called_once()
            self.assertEqual(self.run.call_args.args[0],["/usr/bin/ayusos-software-tray","--after-update"])

    def test_ordinary_no_service_changes(self):
        with patch('restart.inventory',return_value={}), patch('restart.reboot_needed',return_value=False):
            self.assertFalse(r.recommendations(self.lock.parent,{}))
            self.assertEqual(r.pending(self.lock.parent),dict(services={}, reboot=False))

    def test_instance(self):
        before = ['invocation','42','/usr/bin/cupsd','cups.service',1,2,3]
        after = before[:5]+[9,10]
        for other in (before, ['different']+after[1:], after[:1]+['43']+after[2:]):
            self.assertFalse(r.affected({'cups.service':before},{'cups.service':other}))
        self.assertEqual(r.affected({'cups.service':before},{'cups.service':after}),{'cups.service':after})
        with patch('restart.inventory',return_value={'cups.service':after}):
            with self.assertRaises(ValueError):
                r.stale('cups.service',r.identity(before))
            with self.assertRaises(ValueError):
                r.stale('dbus.service',r.identity(after))

    def test_reboot_withdrawn(self):
        with patch('restart.reboot_needed',return_value=False):
            self.assertEqual(r.main('recommended'),5)
            self.run.assert_not_called()

    def setup_patch(self, *args, **kwargs):
        p = patch(*args, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)
        state = self.path/"arch-update"
        state.mkdir()
        self.lock = state/"consulta.lock"
        self.lock.touch(mode=0o600)
        self.default = self.path/"default"
        self.default.mkdir()
        env = patch.dict(os.environ, XDG_STATE_HOME=tmp.name)
        env.start()
        self.addCleanup(env.stop)
        self.setup_patch("restart.DEFAULT", self.default)
        self.setup_patch("restart.os.geteuid", return_value=1000)
        self.read = self.setup_patch("restart.read", side_effect=self.answers)
        self.run = self.setup_patch("restart.subprocess.run", return_value=Mock(returncode=0))
        self.maintenance = "inactive"
        self.alias = ""
        self.stdin = self.setup_patch("restart.sys.stdin")
        self.stdin.buffer = io.BytesIO(b"go\n")
        self.setup_patch("restart.sys.stdout")

    def answers(self, *args):
        if args[0].endswith("pacman-conf"):
            return [str(self.path)]
        name = args[-1]
        active = self.maintenance if name.startswith("ayusos") else "active"
        return ["Id="+name, "Names="+name+self.alias, "LoadState=loaded", "ActiveState="+active]

    def test_locks(self):
        with self.lock.open() as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            for action in ("probe","inspect","reboot","cups.service"):
                with self.assertRaises(BlockingIOError):
                    r.main(action)
        for db in (self.default, self.path):
            (db/"db.lck").symlink_to("missing")
            with self.assertRaises(BlockingIOError):
                r.main("reboot")
            (db/"db.lck").unlink()
        self.maintenance = "activating"
        with self.assertRaises(BlockingIOError):
            r.main("reboot")
        self.run.assert_not_called()

    def test_gui_operation(self):
        with (self.lock.parent/"operation.lock").open("w") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                r.main("reboot")
        self.run.assert_not_called()

    def test_reboot(self):
        self.assertEqual(r.main("probe"), 0)
        self.run.assert_not_called()
        self.assertEqual(r.main("reboot"), 0)
        self.assertEqual(self.run.call_args.args[0][-3:], ["Reboot","b","false"])
        self.run.return_value.returncode = 1
        self.assertEqual(r.main("reboot"), 1)

    def test_alias_and_protected(self):
        for name in ("sddm.service","systemd-logind.service","user@1000.service",
                     "plasmalogin.service","dbus-broker.service","sshd.service","reboot"):
            with self.assertRaises(ValueError):
                r.privileged(name)
        self.alias = " display-manager.service"
        with self.assertRaises(ValueError):
            r.privileged("cups.service")
        self.run.assert_not_called()

    def test_auth_race(self):
        child = self.setup_patch("restart.subprocess.Popen").return_value.__enter__.return_value
        with self.lock.open() as held:
            def during_auth(*_):
                fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return b"ready\n"
            child.stdout.readline.side_effect = during_auth
            with self.assertRaises(BlockingIOError):
                r.main("cups.service")
        child.communicate.assert_not_called()
        self.assertEqual(r.main("probe"), 0)

    def test_cancel_and_success(self):
        child = self.setup_patch("restart.subprocess.Popen").return_value.__enter__.return_value
        child.stdout.readline.return_value = b""
        child.wait.return_value = 126
        self.assertEqual(r.main("inspect"), 126)
        child.communicate.assert_not_called()
        child.stdout.readline.return_value = b"ready\n"
        child.returncode = 0
        def send(data):
            self.assertEqual(data,b"go\n")
            with self.assertRaises(BlockingIOError):
                with r.guard():
                    pass
            return b"cups.service\n", None
        child.communicate.side_effect = send
        self.assertEqual(r.main("inspect"), 0)
        self.assertEqual(r.main("probe"), 0)

    def test_final_gate(self):
        (self.path/"db.lck").touch()
        with self.assertRaises(BlockingIOError):
            r.privileged("cups.service")
        self.run.assert_not_called()
        (self.path/"db.lck").unlink()
        self.assertEqual(r.privileged("cups.service"),126)
        self.stdin.buffer.seek(0)
        self.assertEqual(r.privileged("cups.service"),0)
        self.assertEqual(self.run.call_args.args[0][-3:],["try-restart","--","cups.service"])

    def test_fail_closed(self):
        self.read.side_effect = subprocess.TimeoutExpired("systemctl",5)
        with self.assertRaises(subprocess.TimeoutExpired):
            r.main("reboot")
        self.lock.unlink()
        self.lock.symlink_to("missing")
        with self.assertRaises(OSError):
            r.main("inspect")
        self.run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
