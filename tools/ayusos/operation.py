#!/usr/bin/python3 -I
"""Unprivileged owner of the inherited GUI flock, including orphaned builds."""
import ctypes
import fcntl
import os
import selectors
import signal
import stat
import subprocess
import sys


def relay(streams):
    # Keep draining both pipes even after the graphical reader disappears.
    with selectors.DefaultSelector() as poll:
        for source, dest in streams:
            poll.register(source, selectors.EVENT_READ, dest)
        while poll.get_map():
            for key, _ in poll.select():
                chunk = os.read(key.fd, 65536)
                if not chunk:
                    poll.unregister(key.fd)
                    continue
                if key.data is not None:
                    try:
                        while chunk:
                            chunk = chunk[os.write(key.data, chunk):]
                    except OSError:
                        poll.modify(key.fd, selectors.EVENT_READ, None)


def main(lock, argv):
    os.set_inheritable(lock, False)
    info = os.fstat(lock)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
        return 5
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    # PR_SET_CHILD_SUBREAPER. An abandoned makepkg child still counts.
    if ctypes.CDLL(None).prctl(36, 1, 0, 0, 0):
        return 5
    # The UI sends SIGINT to the process group for cancellable operations.
    # Caught signals reset to default on exec. Never kill a package transaction.
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda *_: None)
    child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, close_fds=True)
    try:
        relay(((child.stdout, 1), (child.stderr, 2)))
    finally:
        result = child.wait()
        while True:
            try:
                os.waitpid(-1, 0)
            except ChildProcessError:
                break
    return result if result >= 0 else 128-result


if __name__ == "__main__":
    sys.exit(main(int(sys.argv[1]), sys.argv[2:]))
