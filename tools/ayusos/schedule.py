#!/usr/bin/python3 -I
"""Manage just the existing per-user check timer, never a checking process."""
import fcntl
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time

UNIT = 'arch-update.timer'
BASE = Path(os.environ.get('XDG_CONFIG_HOME') or Path.home()/'.config')/'systemd/user'
MASK = BASE/UNIT
DROP = BASE/(UNIT+'.d')/'90-ayusos-software.conf'
VALUES = ('0','1','3','6','12','24')
RECENT_SECONDS = 180  # Catch-up and startup timer should not query twice.
CHECK = '/usr/lib/ayusos/software-check.py'


def config(value):
    # An empty monotonic directive clears all vendor monotonic triggers.
    suffix = '' if value=='0' else f'[Timer]\nOnStartupSec=\nOnActiveSec=2min\nOnUnitActiveSec={value}h\n'
    return '# AyusOS Software '+value+'\n'+suffix


def ctl(*args):
    return subprocess.run(['/usr/bin/systemctl','--user',*args],capture_output=True,
                          env=dict(os.environ,LC_ALL='C'),text=True,check=True,timeout=15).stdout.strip()


def state():
    props = dict(line.split('=',1) for line in ctl('show',UNIT,'-p',
                 'LoadState,ActiveState,UnitFileState,DropInPaths,TimersMonotonic,Unit').splitlines())
    if props['ActiveState']=='inactive' and (props['LoadState']=='masked' or
            (props['LoadState']=='loaded' and props['UnitFileState'] in ('disabled','static','indirect'))):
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
            write(config(value))
            if value=='0':
                MASK.symlink_to('/dev/null')
            ctl('daemon-reload')
            if value!='0' and ctl('show',UNIT,'-p','UnitFileState','--value')=='disabled':
                ctl('enable',UNIT)
                enabled=True
            ctl('stop' if value=='0' else 'restart',UNIT)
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


def read_stamp(root):
    try:
        fd=os.open('last_updates_check_time',os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=root)
    except FileNotFoundError:
        return None
    with os.fdopen(fd,'rb') as handle:
        info=os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or info.st_nlink!=1 or info.st_size>512:
            raise ValueError('timestamp')
        data=handle.read(513)
    first=data.split(b'\n',1)[0]
    if not first.isdigit() or len(first)>12:
        return None  # The normal startup check can repair a malformed old stamp.
    return int(first)


def scheduled(mode, now=time.time, runner=subprocess.run):
    """One query on missed deadline after login, with a durable success stamp.

    The normal timer remains monotonic. The login oneshot supplies persistence;
    both entry points serialize and recheck the timestamp before starting.
    Manual checks are still independent and share check.py's consulta.lock.
    """
    if mode not in ('automatic','missed'):
        raise ValueError('mode')
    directory=Path(os.environ.get('XDG_STATE_HOME') or Path.home()/'.local/state')/'arch-update'
    directory.mkdir(mode=0o700,parents=True,exist_ok=True)
    root=os.open(directory,os.O_DIRECTORY|os.O_NOFOLLOW)
    fd=None
    try:
        info=os.fstat(root)
        if info.st_uid!=os.getuid() or info.st_mode & 0o022:
            raise ValueError('directory')
        fd=os.open('schedule-check.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW|os.O_NONBLOCK,0o600,dir_fd=root)
        info=os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or info.st_nlink!=1 or info.st_mode & 0o022:
            raise ValueError('lock')
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        hours=state()  # Read after acquiring the scheduler lock.
        if hours=='0':
            return 0
        if hours not in VALUES:
            raise ValueError('interval')
        last=read_stamp(root)
        age=now()-last if last is not None else None
        if mode=='missed' and (age is None or 0<=age<int(hours)*3600):
            return 0  # First-ever check uses normal 2-minute startup timer.
        if age is not None and 0<=age<RECENT_SECONDS:
            return 0
        # check.py writes the timestamp only on a verified successful query.
        return runner(['/usr/bin/python3','-I',CHECK],stdin=subprocess.DEVNULL).returncode
    except BlockingIOError:
        return 17
    finally:
        if fd is not None:
            os.close(fd)
        os.close(root)


if __name__=='__main__':
    if os.geteuid()==0:
        sys.exit(5)
    try:
        arg,=sys.argv[1:]
        if arg in ('automatic','missed'):
            sys.exit(scheduled(arg))
        if arg!='read':
            change(arg)
        print(json.dumps(dict(hours=state())))
    except (OSError,KeyError,ValueError,subprocess.SubprocessError):
        print('Revisa la configuración personal del temporizador.',file=sys.stderr)
        sys.exit(5)
