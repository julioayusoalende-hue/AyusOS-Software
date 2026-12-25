#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unprivileged post-update verification for the future native system stage.

Uses the installed, already tested AyusOS review helper; never changes /etc,
restarts a service, creates a snapshot or reboots. Unknown is not success.
"""
import json
import os
from pathlib import Path
import platform
import stat
import subprocess
import time

REVIEW = "/usr/share/arch-update/lib/review.py"
MAX_REPORT = 1024 * 1024


def gate(state, **fields):
    return {"state": state, **fields}


def command(args, timeout=100):
    return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True,
                          text=True, errors="replace", timeout=timeout, check=False,
                          env={**os.environ, "PATH": "/usr/bin", "LC_ALL": "C"})


def database_check(run=command):
    try:
        # A failed lock or dependency check is not an invitation to erase a
        # lock or run automatic repairs.
        config = run(["/usr/bin/pacman-conf", "DBPath"], timeout=10)
        paths = config.stdout.splitlines()
        if config.returncode or config.stderr.strip() or len(paths)!=1 or not paths[0].startswith("/"):
            return gate("failed")
        db = Path(paths[0])
        if os.path.lexists(db / "db.lck"):
            return gate("busy")
        result = run(["/usr/bin/pacman", "-Dk"])
        if result.returncode or result.stderr.strip() or os.path.lexists(db / "db.lck"):
            return gate("failed")
        return gate("clear")
    except (OSError, ValueError, subprocess.SubprocessError):
        return gate("failed")


def state_root(directory):
    root = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    if os.fstat(root).st_uid != os.getuid():
        os.close(root)
        raise ValueError("state owner")
    return root


def read_pending(directory, started):
    """Read only a newly completed, bounded report belonging to this user."""
    root = fd = None
    try:
        root = state_root(directory)
        # A dangling symlink marker counts as incomplete too.
        try:
            os.stat("revision.incompleta", dir_fd=root, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            raise ValueError("incomplete configuration review")
        fd = os.open("pendientes.json", os.O_RDONLY | os.O_NOFOLLOW |
                     os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=root)
        entry = os.fstat(fd)
        if (not stat.S_ISREG(entry.st_mode) or entry.st_uid != os.getuid() or entry.st_nlink != 1
                or entry.st_size > MAX_REPORT or entry.st_mtime_ns < started):
            raise ValueError("stale or invalid review report")
        with os.fdopen(fd, "rb", closefd=False) as handle:
            data = handle.read(MAX_REPORT + 1)
        if len(data) > MAX_REPORT or os.fstat(fd).st_ctime_ns != entry.st_ctime_ns:
            raise ValueError("review report changed")
        rows = json.loads(data)
        if (not isinstance(rows, list) or len(rows) > 10000 or len(set(rows)) != len(rows)
                or any(not isinstance(row, str) or not row.startswith("/") or len(row) > 4096
                       or not row.endswith((".pacnew", ".pacsave")) for row in rows)):
            raise ValueError("invalid review report")
        return rows
    finally:
        if fd is not None:
            os.close(fd)
        if root is not None:
            os.close(root)


def configuration_review(directory, run=command, now=time.time_ns):
    try:
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        root = state_root(directory)
        os.close(root)
        started = now()
        result = run(["/usr/bin/python3", "-I", REVIEW, str(directory)], timeout=100)
        if result.returncode:
            return gate("failed")
        rows = read_pending(directory, started)
        # Do not show routine file lists in the default UI; a details view can
        # retrieve the existing Control Center report on request.
        return gate("attention" if rows else "clear", count=len(rows))
    except (OSError, ValueError, TypeError, subprocess.SubprocessError):
        return gate("failed")


def reboot_check(root=Path("/"), kernel=platform.release):
    try:
        release = kernel()
        if not release or "/" in release or release in (".",".."):
            return gate("unknown")
        needed = os.path.lexists(root / "run/reboot-required") or not (root / "usr/lib/modules" / release / "vmlinuz").is_file()
        return gate("attention" if needed else "clear", recommended=needed)
    except OSError:
        return gate("unknown")


def postflight(directory):
    return {"protocol": 1, "database": database_check(),
            "configuration": configuration_review(directory), "reboot": reboot_check(),
            # These require the future narrow privileged helper. Never claim
            # that an unprivileged result verified or performed them.
            "services": gate("not_checked"), "snapshot": gate("not_checked")}


def main():
    if os.geteuid() == 0:
        raise SystemExit("Postflight must run as the logged-in user")
    directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "arch-update"
    print(json.dumps(postflight(directory), ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main()
