import unittest
from unittest.mock import patch, Mock, call
from pathlib import Path
from tempfile import TemporaryDirectory
import contextlib
import schedule as s


class Schedule(unittest.TestCase):
    def test_overdue(self):
        self.assertTrue(s.overdue(10,3,10810))
        for last, hours in [(11,3),(0,3),(10,0),(99999,1)]:
            self.assertFalse(s.overdue(last,hours,10810))

    def test_properties(self):
        show='ActiveState=active\nLoadState=loaded\nUnit=ayusos-software-check.service'
        for value, expected in [('3h','3'),('1d','24')]:
            with patch.object(s,'ctl',side_effect=[show,'{ OnStartupUSec=2min ; }\n{ OnUnitActiveUSec='+value+' ; }']):
                self.assertEqual(s.state(),expected)
        with patch.object(s,'ctl',return_value='ActiveState=inactive\nLoadState=masked'):
            self.assertEqual(s.state(),'0')

    def test_inactive_enabled_is_not_disabled(self):
        show='ActiveState=inactive\nLoadState=loaded\nUnitFileState=enabled\nUnit=ayusos-software-check.service'
        with patch.object(s,'ctl',side_effect=[show,'{ OnStartupUSec=2min ; }\n{ OnUnitActiveUSec=3h ; }']):
            self.assertEqual(s.state(),'3')

    def test_explicit_off_persists_even_if_inactive(self):
        with TemporaryDirectory() as directory:
            base=Path(directory)/'systemd/user'
            mask=base/s.UNIT
            drop=base/(s.UNIT+'.d')/'90-ayusos-software.conf'
            with patch.multiple(s,BASE=base,MASK=mask,DROP=drop),patch.object(s,'state',side_effect=['0','0']),patch.object(s,'ctl',return_value='inactive') as ctl:
                s.change('0')
                self.assertEqual(s.os.readlink(mask),'/dev/null')
                self.assertIn(call('stop',s.UNIT),ctl.call_args_list)

    def test_off_stops_loaded_timer_before_masking(self):
        # Real Arch systemd transitions a live timer to failed if masked
        # before stopping it. Keep the unit loaded until stop has completed.
        with TemporaryDirectory() as directory:
            base=Path(directory)/'systemd/user'
            mask=base/s.UNIT
            drop=base/(s.UNIT+'.d')/'90-ayusos-software.conf'
            events=[]
            def ctl(*args):
                events.append((args,mask.is_symlink()))
                if args==('show',s.UNIT,'-p','ActiveState','--value'):
                    return 'active'
                return ''
            with patch.multiple(s,BASE=base,MASK=mask,DROP=drop),patch.object(s,'state',side_effect=['24','0']),patch.object(s,'ctl',side_effect=ctl):
                s.change('0')
            self.assertIn((('stop',s.UNIT),False),events)
            self.assertIn((('daemon-reload',),True),events)
            self.assertEqual([x for x in events if x[0][0]=='stop'],[(('stop',s.UNIT),False)])
            self.assertTrue(mask.is_symlink())
            self.assertEqual(s.os.readlink(mask),'/dev/null')

    def test_last_success_bounded_and_no_symlink(self):
        with TemporaryDirectory() as directory:
            root=Path(directory)
            stamp=root/'last_updates_check_time'
            self.assertEqual(s.last_success(root),0)
            stamp.write_text('123456\n2026-12-26 12:00:00\n')
            self.assertEqual(s.last_success(root),123456)
            stamp.unlink()
            stamp.symlink_to('/etc/hostname')
            with self.assertRaises(OSError): s.last_success(root)

    def test_retry_then_success(self):
        with TemporaryDirectory() as directory, patch.dict(s.os.environ,XDG_STATE_HOME=directory), \
             patch.object(s,'state',return_value='3'), patch.object(s.time,'sleep') as delay:
            probe=Mock(side_effect=[BlockingIOError(),ValueError(),None])
            with patch.object(s.runpy,'run_path',side_effect=[
                    {'guard':lambda **kw:contextlib.nullcontext()},{'publish':probe}]):
                s.scheduled(False)
            self.assertEqual(probe.call_count,3)
            self.assertEqual([x.args[0] for x in delay.call_args_list],[60,120])

    def test_recent_and_disabled(self):
        with TemporaryDirectory() as directory, patch.dict(s.os.environ,XDG_STATE_HOME=directory), \
             patch.object(s,'ctl') as ctl, patch.object(s,'state',return_value='0'):
            s.scheduled(False)
            s.scheduled(True)
            ctl.assert_not_called()
            with patch.object(s,'state',return_value='3'),patch.object(s,'last_success',return_value=1):
                s.scheduled(True)
            ctl.assert_called_once_with('--no-block','start','ayusos-software-check.service')

    def test_custom(self):
        with TemporaryDirectory() as directory:
            base=Path(directory)/'systemd/user'
            file=base/'arch-update.timer.d/90-ayusos-software.conf'
            file.parent.mkdir(parents=True)
            file.write_text('custom')
            with patch.object(s,'BASE',base),patch.object(s,'DROP',file), self.assertRaises(ValueError):
                s.change('3')
            self.assertEqual(file.read_text(),'custom')


if __name__=='__main__':
    unittest.main()
