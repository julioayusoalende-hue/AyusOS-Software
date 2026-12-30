#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Read the same last confirmed update state used by the AyusOS tray.
The UI must never interpret a failed, old or concurrent check as 'up to date'.
No privilege, network access, package changes or shell execution.
"""
import fcntl
import platform
import json
import os
from pathlib import Path
import stat
import time

MAX_BYTES = 2 * 1024 * 1024
MAX_ROWS = 10000
MAX_AGE = 4 * 60 * 60
SOURCES = ("packages", "aur", "flatpak")


def read_file(root, name):
    flags = os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK | os.O_NOFOLLOW
    fd = os.open(name, flags, dir_fd=root)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_size > MAX_BYTES:
            raise ValueError("invalid state file")
        with os.fdopen(fd, "rb", closefd=False) as handle:
            data = handle.read(MAX_BYTES + 1)
        if len(data) > MAX_BYTES:
            raise ValueError("state file too large")
        return data.decode("utf-8", "strict")
    finally:
        os.close(fd)


def rows(data):
    lines = [line.strip() for line in data.splitlines() if line.strip()]
    if len(lines) > MAX_ROWS or any(len(line) > 1024 or any(ord(char) < 32 or ord(char) == 127 for char in line) for line in lines):
        raise ValueError("invalid update rows")
    return lines


def review_status(root, now):
    try:
        try:
            os.stat("revision.incompleta", dir_fd=root, follow_symlinks=False)
            return {"state": "failed"}
        except FileNotFoundError:
            pass
        info = os.stat("pendientes.json", dir_fd=root, follow_symlinks=False)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 <= now-info.st_mtime <= MAX_AGE:
            return {"state": "stale"}
        paths = json.loads(read_file(root,"pendientes.json"))
        if not isinstance(paths,list) or len(paths)>MAX_ROWS or any(
                not isinstance(p,str) or not p.startswith("/") or not p.isprintable()
                or ".." in Path(p).parts or not p.endswith((".pacnew",".pacsave",".pacorig")) for p in paths):
            return {"state":"failed"}
        return {"state":"attention" if paths else "clear", "count":len(paths),
                "examples":[p[:128] for p in paths[:3]]}
    except FileNotFoundError:
        return {"state":"missing"}
    except (ValueError,OSError,RecursionError):
        return {"state":"failed"}


def failure_hint(root,now):
    try:
        marker=os.stat("last_updates_failure",dir_fd=root,follow_symlinks=False)
        icon=os.stat("tray_icon",dir_fd=root,follow_symlinks=False)
        if (not stat.S_ISREG(marker.st_mode) or marker.st_uid!=os.getuid() or marker.st_nlink!=1
                or marker.st_mode&0o022 or marker.st_size>1024 or not stat.S_ISREG(icon.st_mode)
                or icon.st_uid!=os.getuid() or icon.st_nlink!=1):
            return {}
        data=json.loads(read_file(root,"last_updates_failure"))
        if (not isinstance(data,dict) or set(data)!={"protocol","reason","at","icon"}
                or data.get("protocol")!=1 or data.get("reason")!="repository-index-download"
                or type(data.get("at")) is not int or not 0<=now-data["at"]<=MAX_AGE
                or data.get("icon")!=[icon.st_dev,icon.st_ino,icon.st_mtime_ns]):
            return {}
        return {"failure":"repository-index-download","failure_at":data["at"]}
    except (OSError,ValueError,TypeError,UnicodeError,RecursionError):
        return {}


def status(state_dir, now=None):
    now = time.time() if now is None else now
    result = {"protocol": 1, "state": "unconfirmed", "checked_at": None,
              "count": None, "groups": {source: [] for source in SOURCES}}
    root = lock = None
    try:
        root = os.open(state_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC | os.O_NOFOLLOW)
        st = os.fstat(root)
        if st.st_uid != os.getuid():
            return result
        result["review"] = review_status(root,now)
        result["reboot"] = (os.path.lexists("/run/reboot-required")
                            or not (Path("/usr/lib/modules")/platform.release()/"vmlinuz").is_file())
        lock = os.open("consulta.lock", os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=root)
        st = os.fstat(lock)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
            return result
        try:
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except BlockingIOError:
            result["state"] = "busy"
            return result
        icon = read_file(root, "tray_icon").strip()
        if icon=="dialog-warning":
            result.update(failure_hint(root,now))
            return result
        if not (icon == "ayusospending" or icon.startswith("cachy-update-") or icon.startswith("arch-update-")):
            return result
        timestamp = int(read_file(root, "last_updates_check_time").splitlines()[0])
        if timestamp <= 0 or timestamp > now + 60:
            return result
        result["checked_at"] = timestamp
        if now - timestamp > MAX_AGE:
            result["state"] = "stale"
            return result
        groups = {source: rows(read_file(root, "last_updates_check_" + source)) for source in SOURCES}
        combined = rows(read_file(root, "last_updates_check"))
        if bool(combined) != (icon == "ayusospending"):
            return result
        if combined != [line for source in SOURCES for line in groups[source]]:
            return result
        result.update(state="ready", count=len(combined), groups=groups)
        return result
    except (OSError, ValueError, UnicodeError, IndexError):
        return result
    finally:
        if lock is not None:
            os.close(lock)
        if root is not None:
            os.close(root)


def main():
    directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "arch-update"
    print(json.dumps(status(directory), ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main()
