import contextlib
import fcntl
import io
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import execute


class History(unittest.TestCase):
    tokens = ["a"*64, "b"*64, "-", "-"]

    def setUp(self):
        self.stack = contextlib.ExitStack()
        self.addCleanup(self.stack.close)
        home = self.stack.enter_context(tempfile.TemporaryDirectory())
        self.root = Path(home)/"arch-update"
        self.root.mkdir()
        self.log = self.root/"historial"
        self.stack.enter_context(patch.dict(os.environ, XDG_STATE_HOME=home))
        self.stack.enter_context(patch.object(os, 'geteuid', return_value=1000))
        self.run_stage = self.stack.enter_context(patch.object(execute, "run"))
        self.post = self.stack.enter_context(patch.object(execute, "invoke"))
        self.post.return_value = {k: {"state":"clear"} for k in ("database","configuration","reboot")}
        self.output = self.stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
        self.stack.enter_context(contextlib.redirect_stderr(io.StringIO()))

    def released(self):
        with (self.root/"consulta.lock").open() as f:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_post_failure(self):
        before = len(os.listdir('/proc/self/fd'))
        for i, error in enumerate([ValueError(), OSError(), subprocess.TimeoutExpired('check',140),
                                    KeyError(), RuntimeError()],1):
            self.post.side_effect = error
            try:
                result = execute.main(self.tokens)
            except Exception:
                result = 5
            self.assertTrue(self.log.exists())
            self.assertEqual(result,5)
            self.assertEqual(self.log.read_text().count('incompleto'), i)
            self.assertNotIn('verificado', self.log.read_text())
            self.assertEqual(self.output.getvalue(),'')
            self.released()
        self.assertEqual(len(os.listdir('/proc/self/fd')),before)

    def test_original_error_preserved(self):
        self.run_stage.side_effect = ValueError("original")
        self.post.side_effect = ValueError("secondary")
        with self.assertRaisesRegex(ValueError,'original'):
            execute.main(self.tokens)
        self.assertIn('incompleto',self.log.read_text())
        self.released()

    def test_invalid_result_and_recovery(self):
        self.post.return_value['configuration']['state']='failed'
        self.assertEqual(execute.main(self.tokens),5)
        self.post.return_value['configuration']['state']='attention'
        self.assertEqual(execute.main(self.tokens),0)
        self.assertEqual([line.split()[-1] for line in self.log.read_text().splitlines()],
                         ['incompleto','verificado'])
        self.released()

    def test_history_link_and_contention(self):
        self.log.symlink_to(self.root/'other')
        before = len(os.listdir('/proc/self/fd'))
        with self.assertRaises(OSError):
            execute.main(self.tokens)
        self.assertFalse((self.root/'other').exists())
        self.released()
        with (self.root/'consulta.lock').open() as held:
            fcntl.flock(held,fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                execute.main(self.tokens)
        self.assertEqual(len(os.listdir('/proc/self/fd')),before)

    def test_rotation(self):
        self.log.write_bytes(b'x'*262144)
        self.assertEqual(execute.main(self.tokens),0)
        self.assertTrue(self.log.read_text().endswith(" verificado\n"))
        self.assertEqual((self.root/'historial.1').stat().st_size,262144)
        self.released()


if __name__ == "__main__":
    unittest.main()
