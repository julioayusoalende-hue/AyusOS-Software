#!/usr/bin/python3 -I
"""Tray action guard. The privileged entry accepts only fixed operations."""
from contextlib import contextmanager, ExitStack
import fcntl
import hashlib
import json
import re
import runpy
import tempfile
import time
import os
from pathlib import Path
import stat
import subprocess
import sys

SELF = "/usr/lib/ayusos/software-restart"
ALLOWED = ("cups.service", "colord.service", "avahi-daemon.service")
SYSTEM = "/usr/bin/systemctl"
DEFAULT = Path("/var/lib/pacman")
ENV = {"PATH": "/usr/bin", "LC_ALL": "C"}


def read(*args):
    result = subprocess.run(args, env=ENV, stdin=subprocess.DEVNULL, capture_output=True,
                            text=True, timeout=5, check=True)
    if result.stderr.strip():
        raise ValueError("diagnostic")
    return result.stdout.splitlines()


def unit(name):
    fields = dict(line.split("=", 1) for line in read(
        SYSTEM, "show", "--property=LoadState,ActiveState,Id,Names", "--", name))
    if fields["LoadState"] != "loaded" or fields["Id"] != name:
        raise ValueError("unit")
    return fields


def idle():
    path, = read("/usr/bin/pacman-conf", "DBPath")
    if not path.startswith("/"):
        raise ValueError("DBPath")
    if unit("ayusos-maintenance.service")["ActiveState"] != "inactive":
        raise BlockingIOError()
    for db in {DEFAULT, Path(path)}:
        if not db.is_dir():
            raise ValueError("database")
        try:
            (db / "db.lck").lstat()
        except FileNotFoundError:
            continue
        raise BlockingIOError()


@contextmanager
def guard(operation_only=False):
    directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home()/".local/state")/"arch-update"
    root = os.open(directory, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(root)
        if info.st_uid != os.getuid() or info.st_mode & 0o022:
            raise ValueError("directory")
        with ExitStack() as files:
            for name in (("operation.lock",) if operation_only else ("operation.lock","consulta.lock")):
                fd = os.open(name, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=root)
                files.callback(os.close, fd)
                info = os.fstat(fd)
                if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                        or info.st_nlink != 1 or info.st_mode & 0o022):
                    raise ValueError("lock")
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            idle()
            yield
    finally:
        os.close(root)


def inventory():
    # Compare actual running instances across the verified native transaction.
    # Do not rely on package labels or guess by matching unit names.
    lines = read(SYSTEM, "show", "--no-pager",
                 "-p", "Id,Names,ActiveState,MainPID,InvocationID,ExecStart", "--", "*.service")
    result = {}
    for block in "\n".join(lines).split("\n\n"):
        fields = dict(s.split("=", 1) for s in block.splitlines() if "=" in s)
        name = fields.get("Id","")
        if fields.get("ActiveState") != "active" or fields.get("MainPID","0") == "0":
            continue
        match = re.match(r"\{ path=(/usr/(?:s?bin|lib)/[\w./+-]+) ;", fields.get("ExecStart",""))
        if not match or not fields.get("InvocationID") or not re.fullmatch(r"[\w@.-]+\.service", name):
            continue
        path = Path(match[1])
        try:
            meta = path.stat()
            if meta.st_uid or meta.st_mode & 0o022 or not stat.S_ISREG(meta.st_mode):
                continue
            result[name] = [fields["InvocationID"], fields["MainPID"], str(path),
                            fields.get("Names"), meta.st_dev, meta.st_ino, meta.st_ctime_ns]
        except FileNotFoundError:
            continue
    return result


def affected(before, after):
    return {key: value for key, value in after.items()
            if key in before and value[:4] == before[key][:4] and value[4:6] != before[key][4:6]}


def identity(row):
    return hashlib.sha256(json.dumps(row).encode()).hexdigest()


def migrated():
    marker = Path("/run/ayusos-software-migrated")
    try:
        st = marker.lstat()
    except FileNotFoundError:
        return False
    return (st.st_uid == 0 and stat.S_ISREG(st.st_mode) and not st.st_mode & 0o022
            and marker.read_bytes() == Path("/proc/sys/kernel/random/boot_id").read_bytes())


def migration():
    if not migrated():
        return 0
    directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home()/".local/state")/"arch-update"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    marker = directory / ("aviso-" + Path("/proc/sys/kernel/random/boot_id").read_text().strip())
    for _ in range(300):
        if marker.exists():
            return 0
        try:
            with guard():
                marker.touch(mode=0o600, exist_ok=False)
        except (BlockingIOError, FileExistsError):
            time.sleep(2)
            continue
        return subprocess.run(["/usr/bin/ayusos-software-tray","--after-update"]).returncode
    return 17


def reboot_needed():
    return runpy.run_path("/usr/lib/ayusos/software-postflight.py")["reboot_check"]()["state"] == "attention"


def recommendations(directory, previous):
    current = inventory()
    rows = affected(previous, current)
    boot = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    try:
        old = pending(directory, current)
        rows.update(old["services"])
    except FileNotFoundError:
        pass
    data = dict(boot=boot, services=rows, reboot=reboot_needed())
    with tempfile.NamedTemporaryFile(mode="w", dir=directory, delete=False) as out:
        json.dump(data, out)
    os.replace(out.name, directory/"reinicios.json")
    return bool(rows or data["reboot"])


def pending(directory, current=None):
    fd = os.open(directory/"reinicios.json", os.O_RDONLY|os.O_NONBLOCK|os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as f:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > 131072:
            raise ValueError("report")
        data = json.loads(f.read(131073))
    if data["boot"] != Path("/proc/sys/kernel/random/boot_id").read_text().strip():
        return dict(services={}, reboot=False)
    if current is None:
        current = inventory()
    return dict(services={k:v for k,v in current.items() if data["services"].get(k)==v},
                reboot=data["reboot"] is True and reboot_needed())


def stale(name, token):
    row = inventory().get(name)
    if name not in ALLOWED or not row or row[3]!=name or identity(row)!=token:
        raise ValueError("service changed")
    # A privileged read confirms the old executable really is still mapped.
    old = os.stat("/proc/"+row[1]+"/exe")
    if (old.st_dev, old.st_ino)==tuple(row[4:6]):
        raise ValueError("already current")


def privileged(action):
    action, sep, token = action.partition(":")
    if sep and action not in ALLOWED:
        raise ValueError("action")
    if action == "inspect":
        command = ["/usr/bin/checkservices", "-F", "-P", "-R", "-L", "-S"]
    elif action in ALLOWED:
        fields = unit(action)
        if fields["Names"].split() != [action] or fields["ActiveState"] != "active":
            raise ValueError("alias or inactive")
        command = [SYSTEM, "--no-ask-password", "try-restart", "--", action]
    else:
        raise ValueError("action")
    # pkexec has finished authenticating. Wait for the unprivileged lock holder.
    print("ready", flush=True)
    if sys.stdin.buffer.readline(4) != b"go\n":
        return 126
    idle()
    if sep:
        stale(action, token)
    rc = subprocess.run(command, env=ENV, stdin=subprocess.DEVNULL).returncode
    if sep and not rc:
        new = inventory().get(action)
        if not new or identity(new)==token:
            return 5
    return rc


def main(action):
    if os.geteuid() == 0:
        return privileged(action)
    if action=="migration":
        return migration()
    with guard():
        if action == "probe":
            return 0
        if action == "pending":
            directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home()/".local/state")/"arch-update"
            try:
                data = pending(directory)
            except FileNotFoundError:
                data = dict(services={}, reboot=False)
            if migrated():
                print("migration")
            elif data["reboot"]:
                print("recommended")
            for name, row in data["services"].items():
                print(name+":"+identity(row) if name in ALLOWED and row[3]==name else "manual:"+name)
            return 0
        if action == "migration-reboot" and not migrated():
            return 5
        if action == "recommended" and not reboot_needed():
            return 5
        if action in ("reboot","recommended","migration-reboot"):
            # The tray already confirmed. No interactive authentication under lock.
            return subprocess.run(["/usr/bin/busctl", "--system", "--allow-interactive-authorization=no",
                "call", "org.freedesktop.login1", "/org/freedesktop/login1",
                "org.freedesktop.login1.Manager", "Reboot", "b", "false"],
                stdin=subprocess.DEVNULL, timeout=15).returncode
    if action != "inspect" and action.partition(":")[0] not in ALLOWED:
        return 5
    with subprocess.Popen(["/usr/bin/pkexec", SELF, action], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as child:
        try:
            if child.stdout.readline(16) != b"ready\n":
                return 126 if child.wait() == 126 else 5
            with guard():
                output, _ = child.communicate(b"go\n")
                if child.returncode == 0:
                    sys.stdout.buffer.write(output)
                return child.returncode
        finally:
            child.stdin.close()


if __name__ == "__main__":
    try:
        action, = sys.argv[1:]
        sys.exit(main(action))
    except BlockingIOError:
        sys.exit(17)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        sys.exit(5)
