#!/usr/bin/python3 -I
"""Tray action guard. The privileged entry accepts only fixed operations."""
from contextlib import contextmanager, ExitStack
import fcntl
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
def guard():
    directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home()/".local/state")/"arch-update"
    root = os.open(directory, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(root)
        if info.st_uid != os.getuid() or info.st_mode & 0o022:
            raise ValueError("directory")
        with ExitStack() as files:
            for name in ("operation.lock", "consulta.lock"):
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


def privileged(action):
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
    return subprocess.run(command, env=ENV, stdin=subprocess.DEVNULL).returncode


def main(action):
    if os.geteuid() == 0:
        return privileged(action)
    with guard():
        if action == "probe":
            return 0
        if action == "reboot":
            # The tray already confirmed. No interactive authentication under lock.
            return subprocess.run(["/usr/bin/busctl", "--system", "--allow-interactive-authorization=no",
                "call", "org.freedesktop.login1", "/org/freedesktop/login1",
                "org.freedesktop.login1.Manager", "Reboot", "b", "false"],
                stdin=subprocess.DEVNULL, timeout=15).returncode
    if action not in (*ALLOWED, "inspect"):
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
