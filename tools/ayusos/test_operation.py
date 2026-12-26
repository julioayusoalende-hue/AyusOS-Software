import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

SUPERVISOR = Path(__file__).with_name("operation.py").resolve()


class Owner(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def free(self, name="operation.lock"):
        with (self.root/name).open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except BlockingIOError:
                return False

    def start(self, code):
        with (self.root/"operation.lock").open("a") as fd:
            fcntl.flock(fd, fcntl.LOCK_EX)
            p = subprocess.Popen([sys.executable, "-I", SUPERVISOR, str(fd.fileno()),
                                  sys.executable, "-c", "import os,time,signal\n"+code],
                                 cwd=self.root, pass_fds=(fd.fileno(),), start_new_session=True,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.addCleanup(self.stop, p)
        # Simulate closing every GUI descriptor, including both output pipes.
        p.stdout.close()
        p.stderr.close()
        for _ in range(300):
            if (self.root/"ready").exists():
                break
            time.sleep(.01)
        self.assertTrue((self.root/"ready").exists())
        self.assertFalse(self.free())
        self.assertTrue(self.free("consulta.lock"))
        return p

    def stop(self, p):
        if p.poll() is None:
            os.killpg(p.pid, signal.SIGKILL)
            p.wait()

    def test_lost_gui(self):
        p = self.start("""open('ready','w').close()
while not os.path.exists('go'): time.sleep(.01)
for fd in (1,2): os.write(fd,b'x'*300000)
""")
        p.terminate()
        self.assertFalse(self.free())
        (self.root/"go").touch()
        self.assertEqual(p.wait(5),0)
        self.assertTrue(self.free())

    def test_cancel(self):
        p = self.start("signal.signal(signal.SIGINT,signal.SIG_DFL);open('ready','w').close();time.sleep(30)")
        os.killpg(p.pid, signal.SIGINT)
        self.assertEqual(p.wait(5),130)
        self.assertTrue(self.free())

    def test_orphan(self):
        p = self.start("""if os.fork(): os._exit(19)
os.close(1)
os.close(2)
open('ready','w').close()
while not os.path.exists('go'): time.sleep(.01)
""")
        time.sleep(.12)
        self.assertFalse(self.free())
        (self.root/"go").touch()
        self.assertEqual(p.wait(5),19)
        self.assertTrue(self.free())


if __name__ == "__main__":
    unittest.main()
