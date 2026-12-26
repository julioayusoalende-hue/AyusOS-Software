import fcntl
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch, Mock, call
import schedule as s


class ScheduleTests(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.parent=Path(tmp.name)
        self.state_dir=self.parent/'arch-update'
        self.state_dir.mkdir(mode=0o700)
        self.stamp=self.state_dir/'last_updates_check_time'
        self.addCleanup(patch.stopall)
        patch.dict(os.environ,XDG_STATE_HOME=tmp.name).start()
        self.runner=Mock(return_value=Mock(returncode=0))
        self.now=200000

    def put(self, value):
        self.stamp.write_text(str(value)+'\n')

    def invoke(self, mode, freq='3'):
        with patch.object(s,'state',return_value=freq):
            return s.scheduled(mode,now=lambda:self.now,runner=self.runner)

    def test_overdue_once(self):
        self.put(self.now-4*3600)
        def finish(*args,**kwargs):
            self.put(self.now)
            return Mock(returncode=0)
        self.runner.side_effect=finish
        self.assertEqual(self.invoke('missed'),0)
        self.assertEqual(self.invoke('missed'),0)
        self.assertEqual(self.invoke('automatic'),0)
        self.runner.assert_called_once()
        self.now+=3*3600
        self.assertEqual(self.invoke('automatic'),0)
        self.assertEqual(self.runner.call_count,2)

    def test_disabled_and_recent(self):
        self.put(self.now-4*3600)
        self.assertEqual(self.invoke('missed','0'),0)
        self.assertEqual(self.invoke('automatic','0'),0)
        self.put(self.now-200)
        self.assertEqual(self.invoke('missed','6'),0)
        self.put(self.now-120)
        self.assertEqual(self.invoke('automatic'),0)
        self.runner.assert_not_called()

    def test_fresh_uses_startup_timer(self):
        self.assertEqual(self.invoke('missed'),0)
        self.runner.assert_not_called()
        self.assertEqual(self.invoke('automatic'),0)
        self.runner.assert_called_once()

    def test_bad_stamp_recovers_on_normal_start(self):
        self.put('contenido antiguo no válido')
        self.assertEqual(self.invoke('missed'),0)
        self.runner.assert_not_called()
        self.assertEqual(self.invoke('automatic'),0)
        self.runner.assert_called_once()

    def test_failed_query_is_not_success(self):
        self.put(self.now-5*3600)
        self.runner.return_value.returncode=1
        self.assertEqual(self.invoke('missed'),1)
        self.assertEqual(self.stamp.read_text().strip(),str(self.now-5*3600))
        self.runner.return_value.returncode=0
        self.assertEqual(self.invoke('missed'),0)
        self.assertEqual(self.runner.call_count,2)

    def test_single_scheduler_and_safe_stamp(self):
        self.put(self.now-4*3600)
        with (self.state_dir/'schedule-check.lock').open('w') as held:
            os.fchmod(held.fileno(),0o600)
            fcntl.flock(held,fcntl.LOCK_EX)
            self.assertEqual(self.invoke('automatic'),17)
            self.assertEqual(self.invoke('missed'),17)
        self.runner.assert_not_called()
        self.stamp.unlink()
        self.stamp.symlink_to('/etc/hostname')
        with self.assertRaises(OSError): self.invoke('missed')

    def test_enabled_inactive_is_not_disabled(self):
        props='LoadState=loaded\nActiveState=inactive\nUnitFileState=enabled\nDropInPaths=\nUnit=ayusos-software-check.service'
        with patch.object(s,'ctl',side_effect=[props,'{ OnUnitActiveUSec=3h ; next_elapse=0 }\n{ OnStartupUSec=2min ; next_elapse=0 }']):
            self.assertEqual(s.state(),'3')

    def test_off_persists_even_when_inactive(self):
        base=self.parent/'systemd/user'
        mask=base/s.UNIT
        drop=base/(s.UNIT+'.d')/'90-ayusos-software.conf'
        with patch.multiple(s,BASE=base,MASK=mask,DROP=drop),patch.object(s,'state',side_effect=['0','0']),patch.object(s,'ctl',return_value='inactive') as ctl:
            s.change('0')
            self.assertEqual(os.readlink(mask),'/dev/null')
            self.assertIn(call('stop',s.UNIT),ctl.call_args_list)


if __name__=='__main__':
    unittest.main()
