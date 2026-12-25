#!/usr/bin/python3 -I
"""Sequence only exact reviewed operations. Runs as the desktop user."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time

LIB = "/usr/lib/ayusos/"
HASH = re.compile("[0-9a-f]{64}")


def invoke(argv, timeout=None):
    # Never apply a deadline to a process that can be installing packages.
    result = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            env={**os.environ, "PATH": "/usr/bin"}, timeout=timeout)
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
    actions = stages(tokens, call(["/usr/bin/python3", "-I", LIB+"software-preflight.py"], 430))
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
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
        os.close(fd)
        raise ValueError("unsafe file")
    return fd


def main(tokens):
    if os.geteuid() == 0 or len(tokens) != 4:
        return 5
    directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home()/".local/state")/"arch-update"
    root = os.open(directory, os.O_DIRECTORY | os.O_NOFOLLOW)
    if os.fstat(root).st_uid != os.getuid():
        return 5
    lock = private(root, "consulta.lock", os.O_RDWR)
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    identity = hashlib.sha256(":".join(tokens).encode()).hexdigest()
    success = False
    try:
        run(tokens)
        success = True
    finally:
        if tokens[0] != "-":
            summary = invoke(["/usr/bin/python3", "-I", LIB+"software-postflight.py"], 140)
            if summary["database"]["state"] != "clear":
                success = False
            if summary["configuration"]["state"] == "attention":
                print("Hay conflictos de configuración. Abre Revisiones en el Centro de Control.", file=sys.stderr)
            elif summary["configuration"]["state"] != "clear":
                print("Revisión de configuración sin confirmar.", file=sys.stderr)
            if summary["reboot"]["state"] == "attention":
                print("Reinicio recomendado. Guarda tu trabajo antes de reiniciar.", file=sys.stderr)
        with os.fdopen(private(root, "historial", os.O_WRONLY | os.O_APPEND), "a") as log:
            if os.fstat(log.fileno()).st_size >= 262144:
                os.replace("historial", "historial.1", src_dir_fd=root, dst_dir_fd=root)
                with os.fdopen(private(root, "historial", os.O_WRONLY | os.O_APPEND), "a") as rotated:
                    print(time.strftime("%FT%T"), identity, "verificado" if success else "incompleto", file=rotated)
            else:
                print(time.strftime("%FT%T"), identity, "verificado" if success else "incompleto", file=log)
        os.close(lock)
        os.close(root)
    if not success:
        return 5
    print(json.dumps({"protocol": 1, "state": "applied", "id": identity}))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
        sys.exit("Actualización sin confirmar. Comprueba el estado antes de reintentar.")
