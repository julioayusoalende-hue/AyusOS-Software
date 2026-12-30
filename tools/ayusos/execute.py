#!/usr/bin/python3 -I
"""Sequence only exact reviewed operations. Runs as the desktop user."""
from contextlib import ExitStack
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import stat
import subprocess
import sys
import time

LIB = "/usr/lib/ayusos/"
HASH = re.compile("[0-9a-f]{64}")


class PreTransactionDownloadError(ValueError):
    """Fixed privileged helper reported failure before package installation."""


def invoke(argv, timeout=None):
    # Never apply a deadline to a process that can be installing packages.
    result = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            env={**os.environ, "PATH": "/usr/bin"}, timeout=timeout)
    if (result.returncode in (6,7) and not result.stdout
            and argv[:2] == ["/usr/bin/pkexec", LIB+"software-commit"] and len(argv) == 4):
        raise PreTransactionDownloadError("index retrieval" if result.returncode==7 else "package retrieval")
    if result.returncode or len(result.stdout) > 8*1024*1024:
        raise ValueError("process")
    data = json.loads(result.stdout)
    if not isinstance(data, dict) or data.get("protocol") != 1:
        raise ValueError("protocol")
    return data


def stages(tokens, report):
    if len(tokens) != 4 or not all(t == "-" or HASH.fullmatch(t) for t in tokens):
        raise ValueError("identity")
    repo, news, system, user = tokens
    if any(report[k]["state"] != "clear" for k in ("doctor", "cache", "repository_plan")):
        raise ValueError("preflight")
    plan = report["repository_plan"]
    if plan["removals"] or bool(plan["additions"]) != (repo != "-"):
        raise ValueError("changed package set")
    commands = []
    if repo != "-":
        if (news == "-" or report["arch_news"]["state"] != "clear"
                or report["arch_news"]["digest"] != news or plan["id"] != repo
                or plan.get("native_config_attention") != []):
            raise ValueError("changed system plan")
        commands.append(("sistema", repo, ["/usr/bin/pkexec", LIB+"software-commit", repo, news]))
    flat = report["flatpak_plan"]
    if flat["state"] not in ("clear", "not_installed"):
        raise ValueError("flatpak")
    scopes = flat.get("scopes", [])
    if len({s["scope"] for s in scopes}) != len(scopes) or any(s["needs_attention"] for s in scopes):
        raise ValueError("unsafe scope")
    pending = {s["scope"]: s["id"] for s in flat.get("scopes", []) if s["plan"][3]}
    for scope, expected, verb in (("system:default", system, "--apply-system-plan"),
                                  ("user", user, "--apply-user-plan")):
        if expected != pending.pop(scope, "-"):
            raise ValueError("changed scope")
        if expected != "-":
            commands.append((scope, expected, ["/usr/bin/ayusos-flatpak-plan", verb, expected]))
    if pending or not commands:
        raise ValueError("unsupported")
    return commands


def run(tokens, call=invoke):
    report=call(["/usr/bin/python3", "-I", LIB+"software-preflight.py"],430)
    if report.get("repository_plan",{}).get("state")=="failed" and report.get("repository_plan",{}).get("reason")=="repository-index-download":
        raise PreTransactionDownloadError("index retrieval")
    actions=stages(tokens,report)
    for label, expected, args in actions:
        print("Actualizando", label, file=sys.stderr, flush=True)
        result = call(args)
        if result.get("state") != "applied" or result.get("id") != expected:
            raise ValueError("unverified result")
        if label != "sistema" and result.get("scope") != label:
            raise ValueError("wrong installation")
        print("Verificado", label, file=sys.stderr, flush=True)


def private(root, name, flags):
    fd = os.open(name, flags | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=root)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            raise ValueError("unsafe file")
        return fd
    except BaseException:
        os.close(fd)
        raise


def record(root, identity, success):
    flags = os.O_WRONLY | os.O_APPEND
    with ExitStack() as files:
        fd = private(root, "historial", flags)
        files.callback(os.close, fd)
        if os.fstat(fd).st_size >= 262144:
            os.replace("historial", "historial.1", src_dir_fd=root, dst_dir_fd=root)
            fd = private(root, "historial", flags | os.O_EXCL)
            files.callback(os.close, fd)
        result = "verificado" if success else "incompleto"
        line = f"{time.strftime('%FT%T')} {identity} {result}\n".encode()
        if os.write(fd, line) != len(line):
            raise OSError("incomplete history")
        os.fsync(fd)


def verify():
    summary = invoke(["/usr/bin/python3", "-I", LIB+"software-postflight.py"], 140)
    config = summary["configuration"]["state"]
    reboot = summary["reboot"]["state"]
    if config == "attention":
        print("Hay conflictos de configuración. Abre Revisiones en el Centro de Control.", file=sys.stderr)
    elif config != "clear":
        print("Revisión de configuración sin confirmar.", file=sys.stderr)
    if reboot == "attention":
        print("Reinicio recomendado. Guarda tu trabajo antes de reiniciar.", file=sys.stderr)
    return (summary["database"]["state"] == "clear" and config in ("attention","clear")
            and reboot in ("attention","clear"))


def main(tokens):
    if os.geteuid() == 0 or len(tokens) != 4:
        return 5
    directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home()/".local/state")/"arch-update"
    with ExitStack() as files:
        root = os.open(directory, os.O_DIRECTORY | os.O_NOFOLLOW)
        files.callback(os.close, root)
        if os.fstat(root).st_uid != os.getuid():
            return 5
        lock = private(root, "consulta.lock", os.O_RDWR)
        files.callback(os.close, lock)
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        identity = hashlib.sha256(":".join(tokens).encode()).hexdigest()
        hints = None
        if tokens[0] != "-":
            try:
                hints = runpy.run_path(LIB+"software-restart")
                previous = hints["inventory"]()
            except Exception:
                hints = None
        applied = False
        success = False
        download_failed = None
        verified = False
        try:
            run(tokens)
            applied = True
        except PreTransactionDownloadError as exc:
            download_failed = str(exc)
        finally:
            # A partial installation still needs verification. Never replace
            # the original failure with a diagnostic failure.
            try:
                verified = tokens[0] == "-" or verify()
                success = applied and verified
            except Exception:
                print("No se pudo verificar el resultado posterior.", file=sys.stderr)
            finally:
                try:
                    record(root, identity, success)
                except Exception:
                    print("No se pudo guardar el historial.", file=sys.stderr)
                    if applied:
                        raise
        offer = False
        if success and tokens[0] != "-":
            try:
                if hints is None:
                    raise ValueError("diagnostic")
                offer = hints["recommendations"](directory, previous)
            except Exception:
                print("Revisión de reinicios sin confirmar. Consulta la bandeja.", file=sys.stderr)
    if download_failed and verified:
        index=download_failed=="index retrieval"
        print(json.dumps({"protocol":1,"state":"index-download-failed-before-install" if index else "download-failed-before-install","id":identity}))
        return 7 if index else 6
    if not success:
        return 5
    print(json.dumps({"protocol": 1, "state": "applied", "id": identity, "offer": offer}))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
        sys.exit("Actualización sin confirmar. Comprueba el estado antes de reintentar.")
