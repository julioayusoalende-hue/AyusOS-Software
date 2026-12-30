#!/usr/bin/python3 -I
"""Read-only package probes. Keep the existing on-disk protocol for rollback."""
from contextlib import ExitStack
import fcntl
import json
import os
import re
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time

SOURCES = ("packages", "aur", "flatpak")
HELPERS = ("paru", "yay", "pikaur")


class RepositoryIndexDownloadError(ValueError):
    """A fixed C-locale package database retrieval failure, not a trust error."""


def index_retrieval_error(stderr):
    return bool(re.search(r"(?m)^(?:error: )?failed retrieving file '[A-Za-z0-9_+\-]{1,128}\.db(?:\.sig)?' from ",stderr))


def hidden_refresh_error(stderr):
    # checkupdates deliberately suppresses Pacman's stderr for this generic
    # failure. Reproduce only that refresh inside its private database,
    # never refresh the real sync DB or turn a successful diagnostic into consent.
    return any(line.strip() in ("==> ERROR: Cannot fetch updates", "==> ERROR: Cannot fetch updates.") for line in stderr.splitlines())


def preferences(path):
    options = {}
    try:
        data = path.read_text()
    except FileNotFoundError:
        return options
    for raw in data.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        options[key.strip()] = value.strip() if sep else True
    if "AURHelper" in options and options["AURHelper"] not in HELPERS:
        raise ValueError("AURHelper")
    timeout = int(options.get("UpdateCheckTimeout", 120))
    if not 1 <= timeout <= 3600:
        raise ValueError("UpdateCheckTimeout")
    return options


def query(args, timeout, **env):
    return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                          timeout=timeout, env={**os.environ, **env, "PATH":"/usr/bin", "LC_ALL":"C"})


def collect(options, call=query, exists=os.path.isfile):
    timeout = int(options.get("UpdateCheckTimeout", 120))
    with tempfile.TemporaryDirectory() as db:
        result = call(["/usr/bin/checkupdates","--nocolor"],timeout,CHECKUPDATES_DB=db)
        typed=result.returncode not in (0,2) and index_retrieval_error(result.stderr)
        if result.returncode not in (0,2) and not typed and hidden_refresh_error(result.stderr):
            try:
                diagnostic=call(["/usr/bin/fakeroot","--","/usr/bin/pacman","-Sy","--disable-sandbox-filesystem",
                                 "--dbpath",db,"--logfile","/dev/null"],min(timeout,30))
                typed=diagnostic.returncode!=0 and index_retrieval_error(diagnostic.stderr)
            except (OSError,subprocess.SubprocessError):
                pass
        if typed:
            raise RepositoryIndexDownloadError("repository index download")
    if result.returncode not in (0,2) or result.stderr.strip() or (
            (result.returncode == 2) != (not result.stdout.strip())):
        raise ValueError("Pacman")
    groups = {"packages":result.stdout.splitlines(), "aur":[], "flatpak":[]}
    if "NoAUR" not in options:
        helper = options.get("AURHelper") or next((h for h in HELPERS if exists("/usr/bin/"+h)),None)
        if helper:
            result = call(["/usr/bin/"+helper,"--color","never","-Qua"],timeout)
            if result.stderr.strip() or (result.returncode and not (
                    helper=="paru" and result.returncode==1 and not result.stdout.strip())):
                raise ValueError("AUR")
            groups["aur"] = [r for r in result.stdout.splitlines() if not r.endswith("[ignored]")]
    if "NoFlatpak" not in options and exists("/usr/bin/flatpak"):
        result = call(["/usr/bin/ayusos-flatpak-plan"],timeout)
        if result.returncode:
            raise ValueError("Flatpak")
        report = json.loads(result.stdout)
        if report["protocol"] != 1 or report["state"] != "ready":
            raise ValueError("Flatpak")
        seen = set()
        for scope in report["scopes"]:
            name = scope["scope"]
            version, installation, _, rows = scope["plan"]
            if name in seen or name!=installation or version!=1 or not isinstance(rows,list):
                raise ValueError("Flatpak")
            seen.add(name)
            for row in rows:
                if len(row)!=15 or row[0]!=name:
                    raise ValueError("Flatpak")
                groups["flatpak"].append(row[1].split("/")[1]+" ("+name+")")
        if not {"system:default","user"} <= seen:
            raise ValueError("Flatpak")
    for k in SOURCES:
        if len(groups[k])>10000:
            raise ValueError(k)
        for i,line in enumerate(groups[k]):
            if not line.strip() or len(line)>1024 or not line.isprintable():
                raise ValueError(k)
            if k!="flatpak" and "NoVersion" in options:
                groups[k][i] = line.split()[0]
    return groups


def publish(directory, config, probe=collect):
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with ExitStack() as stack:
        root = os.open(directory,os.O_DIRECTORY|os.O_NOFOLLOW)
        stack.callback(os.close,root)
        info = os.fstat(root)
        if info.st_uid!=os.getuid() or info.st_mode & 0o022:
            raise ValueError("state")
        lock = os.open("consulta.lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW|os.O_NONBLOCK,0o600,dir_fd=root)
        stack.callback(os.close,lock)
        meta=os.fstat(lock)
        if not stat.S_ISREG(meta.st_mode) or meta.st_uid!=os.getuid() or meta.st_nlink!=1:
            raise ValueError("lock")
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)

        def save(name, value):
            with tempfile.NamedTemporaryFile(dir=directory,delete=False,mode="w") as out:
                stack.callback(Path(out.name).unlink,missing_ok=True)
                out.write(value)
                out.flush()
                os.fsync(out.fileno())
            os.replace(out.name,name,dst_dir_fd=root)

        # The icon is the final commit marker. Any interrupted check stays unconfirmed.
        save("tray_icon","dialog-warning\n")
        options = preferences(config)
        try:
            groups=probe(options)
        except RepositoryIndexDownloadError:
            # The tray/timer checker runs in a separate process. Publish only
            # a bounded reason tied to the exact warning icon just committed.
            # Even a legacy checker replaces that icon, invalidating the hint.
            icon=os.stat("tray_icon",dir_fd=root,follow_symlinks=False)
            save("last_updates_failure",json.dumps({"protocol":1,"reason":"repository-index-download",
                "at":int(time.time()),"icon":[icon.st_dev,icon.st_ino,icon.st_mtime_ns]})+"\n")
            raise
        all_rows = ""
        for key in SOURCES:
            data = "".join(r+"\n" for r in groups[key])
            all_rows += data
            if len(all_rows.encode())>2097152:
                raise ValueError("oversized")
        for key in SOURCES:
            save("last_updates_check_"+key,"".join(r+"\n" for r in groups[key]))
        save("last_updates_check",all_rows)
        save("last_updates_check_time",str(int(time.time()))+"\n"+time.strftime("%F %T")+"\n")
        save("tray_icon","ayusospending\n" if all_rows else "arch-update-blue\n")


if __name__=="__main__":
    if os.geteuid()==0:
        sys.exit(5)
    state=Path(os.environ.get("XDG_STATE_HOME") or Path.home()/".local/state")/"arch-update"
    config=Path(os.environ.get("XDG_CONFIG_HOME") or Path.home()/".config")/"arch-update/arch-update.conf"
    try:
        publish(state,config)
    except BlockingIOError:
        sys.exit(17)
    except RepositoryIndexDownloadError:
        sys.exit(19)
    except (OSError,ValueError,IndexError,KeyError,TypeError,subprocess.SubprocessError):
        sys.exit("No se pudo confirmar la lista de actualizaciones.")
