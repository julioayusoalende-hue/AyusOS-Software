#!/usr/bin/python3 -I
"""Manage just the existing per-user check timer, never a checking process."""
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import stat
import sys
import tempfile
import time
import runpy

UNIT = 'arch-update.timer'
BASE = Path(os.environ.get('XDG_CONFIG_HOME') or Path.home()/'.config')/'systemd/user'
MASK = BASE/UNIT
DROP = BASE/(UNIT+'.d')/'90-ayusos-software.conf'
VALUES = ('0','1','3','6','12','24')


def config(value):
    # An empty monotonic directive clears all vendor monotonic triggers.
    suffix = '' if value=='0' else f'[Timer]\nOnStartupSec=\nOnActiveSec=2min\nOnUnitActiveSec={value}h\n'
    return '# AyusOS Software '+value+'\n'+suffix


def ctl(*args):
    return subprocess.run(['/usr/bin/systemctl','--user',*args],capture_output=True,
                          env=dict(os.environ,LC_ALL='C'),text=True,check=True,timeout=15).stdout.strip()


def state():
    props = dict(line.split('=',1) for line in ctl('show',UNIT,'-p',
                 'LoadState,ActiveState,UnitFileState,DropInPaths,Unit').splitlines())
    if props['ActiveState']=='inactive' and (props['LoadState']=='masked' or
            (props['LoadState']=='loaded' and props.get('UnitFileState') in ('disabled','static','indirect'))):
        return '0'
    if props['ActiveState'] not in ('active','inactive') or props['LoadState']!='loaded' or props['Unit']!='ayusos-software-check.service':
        raise ValueError()
    timers=ctl('show',UNIT,'-p','TimersMonotonic','--value')
    match=re.findall(r'OnUnitActiveUSec=(\d+)(h|d) ',timers)
    if len(match)!=1 or not re.search(r'On(?:Active|Startup)USec=2min ',timers):
        raise ValueError()
    return str(int(match[0][0])*(24 if match[0][1]=='d' else 1))


def write(data):
    if data is None:
        DROP.unlink(missing_ok=True)
        return
    with tempfile.NamedTemporaryFile(dir=DROP.parent,mode='w',delete=False) as out:
        out.write(data)
    os.replace(out.name,DROP)


def change(value):
    if value not in VALUES:
        raise ValueError()
    for parent in (BASE.parent,BASE,DROP.parent):
        parent.mkdir(mode=0o700,parents=True,exist_ok=True)
        if parent.is_symlink() or parent.stat().st_uid!=os.getuid() or parent.stat().st_mode & 0o022:
            raise ValueError()
    fd=os.open(DROP.parent,os.O_DIRECTORY|os.O_NOFOLLOW)
    try:
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        if DROP.is_symlink():
            raise ValueError()
        old=DROP.read_text() if DROP.exists() else None
        if old is not None and old not in [config(v) for v in VALUES]:
            raise ValueError()
        masked=os.path.lexists(MASK)
        if masked and (not MASK.is_symlink() or os.readlink(MASK)!='/dev/null' or old!=config('0')):
            raise ValueError()
        if any(f!=DROP for f in DROP.parent.glob('*.conf')):
            raise ValueError()
        previous=state()
        was_active=ctl('show',UNIT,'-p','ActiveState','--value')=='active'
        # A stopped but enabled timer would start again on login. Explicit OFF
        # must persist, even if the current readout already says inactive.
        if previous==value and ((value=='0' and masked) or (value!='0' and was_active)):
            return
        enabled=False
        try:
            if masked:
                MASK.unlink()
            # Stop the timer while its unit is still loaded. After masking and
            # reloading systemd may no longer accept a stop job for it.
            # The checking service itself is never stopped.
            if value=='0':
                ctl('stop',UNIT)
            write(config(value))
            if value=='0':
                MASK.symlink_to('/dev/null')
            ctl('daemon-reload')
            if value!='0':
                if ctl('show',UNIT,'-p','UnitFileState','--value')=='disabled':
                    ctl('enable',UNIT)
                    enabled=True
                ctl('restart',UNIT)
            if state()!=value:
                raise ValueError()
        except Exception:
            if value=='0' and MASK.is_symlink() and os.readlink(MASK)=='/dev/null':
                MASK.unlink()
            if enabled:
                ctl('disable',UNIT)
            if masked:
                MASK.symlink_to('/dev/null')
            write(old)
            ctl('daemon-reload')
            ctl('restart' if was_active else 'stop',UNIT)
            raise
    finally:
        os.close(fd)


def last_success(directory):
    try:
        root=os.open(directory,os.O_DIRECTORY|os.O_NOFOLLOW)
        try:
            info=os.fstat(root)
            if info.st_uid!=os.getuid() or info.st_mode & 0o022:
                raise ValueError('state')
            fd=os.open('last_updates_check_time',os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=root)
            with os.fdopen(fd,'rb') as f:
                info=os.fstat(f.fileno())
                if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or info.st_nlink!=1 or info.st_size>512:
                    raise ValueError('timestamp')
                first=f.read(513).split(b'\n',1)[0]
                return int(first) if first.isdigit() and len(first)<=12 else 0
        finally:
            os.close(root)
    except FileNotFoundError:
        return 0


def overdue(last, hours, now):
    return hours > 0 and 0 < last <= now-hours*3600


def scheduled(missed):
    directory=Path(os.environ.get('XDG_STATE_HOME') or Path.home()/'.local/state')/'arch-update'
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    hours=int(state())
    if not hours:
        return
    if missed:
        # The manager coalesces simultaneous starts of this same oneshot.
        if overdue(last_success(directory),hours,time.time()):
            ctl('--no-block','start','ayusos-software-check.service')
        return
    guard=runpy.run_path('/usr/lib/ayusos/software-restart')['guard']
    check=runpy.run_path('/usr/lib/ayusos/software-check.py')['publish']
    config_path=Path(os.environ.get('XDG_CONFIG_HOME') or Path.home()/'.config')/'arch-update/arch-update.conf'
    delay=60
    while int(state())==hours:
        try:
            # Lock order is the same as Software. publish takes consulta.lock.
            with guard(operation_only=True):
                age=time.time()-last_success(directory)
                if 0 <= age < 180:
                    return
                check(directory,config_path)
                return
        except (OSError,ValueError,KeyError,IndexError,TypeError,subprocess.SubprocessError):
            print('Consulta pendiente. Se volverá a intentar si sigue programada.',flush=True)
        time.sleep(delay)
        delay=min(600,2*delay)


if __name__=='__main__':
    if os.geteuid()==0:
        sys.exit(5)
    try:
        arg,=sys.argv[1:]
        if arg in ('automatic','missed'):
            scheduled(arg=='missed')
            sys.exit(0)
        if arg!='read':
            change(arg)
        print(json.dumps(dict(hours=state())))
    except (OSError,KeyError,ValueError,subprocess.SubprocessError):
        sys.exit('Revisa la configuración personal del temporizador.')
