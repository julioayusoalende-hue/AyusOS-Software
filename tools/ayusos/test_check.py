import json
from pathlib import Path
import tempfile
import unittest
import subprocess
from check import collect, publish, preferences, RepositoryIndexDownloadError
from gui_status import status


def reply(rc, out="", err=""):
    return subprocess.CompletedProcess([],rc,out,err)


class Checker(unittest.TestCase):
    def setUp(self):
        temp=tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.state=Path(temp.name)/"state"
        self.config=Path(temp.name)/"settings"
        self.flat=reply(0,json.dumps(dict(protocol=1,state="ready",scopes=[
            dict(scope=n,plan=[1,n,"id",[]]) for n in ("user","system:default")])))
        self.ok=[reply(0,"linux 1 -> 2\n"),reply(1),self.flat]

    def check(self,replies):
        it=iter(replies)
        publish(self.state,self.config,lambda options:collect(options,lambda *a,**kw:next(it),lambda _:True))
        return status(self.state)

    def test_errors_preserve_cache(self):
        for source,rc in ((0,1),(0,124),(1,1),(1,124),(2,1),(2,124)):
            self.assertEqual(self.check(self.ok)["count"],1)
            calls=self.ok.copy()
            calls[source]=reply(rc,"","failed")
            with self.assertRaises(ValueError):
                self.check(calls)
            self.assertEqual(status(self.state)["state"],"unconfirmed")
            self.assertEqual((self.state/"last_updates_check").read_text(),"linux 1 -> 2\n")
            self.assertEqual(self.check([reply(2),reply(1),self.flat])["count"],0)

    def test_only_actual_index_error_is_typed(self):
        self.check(self.ok)
        err="error: failed retrieving file 'cachyos-v3.db' from cdn77.cachyos.org : The requested URL returned error: 404"
        with self.assertRaises(RepositoryIndexDownloadError):
            self.check([reply(1,"",err)])
        self.assertEqual(status(self.state)["state"],"unconfirmed")
        self.assertEqual(status(self.state)["failure"],"repository-index-download")
        import fcntl
        with (self.state/"consulta.lock").open() as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            self.assertEqual(status(self.state)["state"],"busy")
            self.assertNotIn("failure",status(self.state))
        import os,time
        self.assertNotIn("failure",status(self.state,now=time.time()+5*3600))
        # A previous-version checker atomically replaces the icon without
        # knowing about the new marker. Its generic error must invalidate it.
        old=self.state/"icon.old"
        old.write_text("dialog-warning\n");os.replace(old,self.state/"tray_icon")
        self.assertNotIn("failure",status(self.state))
        for stderr in ("invalid or corrupted database (PGP signature)","failed retrieving file 'package.pkg.tar.zst' from host", "unrelated"):
            with self.assertRaises(ValueError) as exc:
                self.check([reply(1,"",stderr)])
            self.assertNotIsInstance(exc.exception,RepositoryIndexDownloadError)
            self.assertNotIn("failure",status(self.state))
        self.assertEqual(self.check(self.ok)["count"],1)
        self.assertNotIn("failure",status(self.state))

    def test_hidden_wrapper_failure_probes_private_db_only(self):
        calls=[]
        def call(args,timeout,**env):
            calls.append((args,timeout,env))
            if len(calls)==1:
                return reply(1,"","==> ERROR: Cannot fetch updates\n")
            self.assertEqual(args[:5],["/usr/bin/fakeroot","--","/usr/bin/pacman","-Sy","--disable-sandbox-filesystem"])
            self.assertEqual(args[5:],["--dbpath",calls[0][2]["CHECKUPDATES_DB"],"--logfile","/dev/null"])
            self.assertLessEqual(timeout,30)
            return reply(1,"","error: failed retrieving file 'cachyos-v3.db' from mirror : 404")
        with self.assertRaises(RepositoryIndexDownloadError):
            collect({},call,lambda _:False)
        self.assertEqual(len(calls),2)
        for diagnostic in (reply(0),reply(1,"","error: invalid or corrupted database (PGP signature)")):
            replies=iter([reply(1,"","==> ERROR: Cannot fetch updates\n"),diagnostic])
            with self.assertRaises(ValueError) as exc:
                collect({},lambda *a,**kw:next(replies),lambda _:False)
            self.assertNotIsInstance(exc.exception,RepositoryIndexDownloadError)

    def test_no_cache(self):
        with self.assertRaises(ValueError):
            self.check([reply(1)])
        self.assertIsNone(status(self.state)["count"])

    def test_preferences(self):
        prefs="NoFlatpak\nNoAUR\nNoVersion\nNoNotification\nUpdateCheckTimeout = 90\n"
        self.config.write_text(prefs)
        self.assertEqual(self.check(self.ok[:1])['groups']['packages'],['linux'])
        self.assertEqual(self.config.read_text(),prefs)
        self.config.write_text("AURHelper = /tmp/untrusted")
        with self.assertRaises(ValueError):
            preferences(self.config)

    def test_busy(self):
        import fcntl
        self.check(self.ok)
        with (self.state/"consulta.lock").open() as f:
            fcntl.flock(f,fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                self.check([])
            self.assertEqual(status(self.state)["state"],"busy")
        self.assertEqual(status(self.state)["count"],1)


if __name__=="__main__":
    unittest.main()
