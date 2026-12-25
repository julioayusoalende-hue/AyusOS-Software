#!/usr/bin/python3 -I
"""Archive reviewed templates privately. Never write to /etc."""
import hashlib
import json
import os
from pathlib import Path
import stat
import fcntl
import subprocess
import sys
import tempfile


MIRRORS = {'/etc/pacman.d/'+n+'mirrorlist' for n in ('','cachyos-','cachyos-v3-','cachyos-v4-')}


def read_regular(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as f:
        meta = os.fstat(fd)
        if not stat.S_ISREG(meta.st_mode) or meta.st_nlink != 1 or meta.st_size > 1048576:
            raise ValueError('Archivo no admitido')
        data = f.read(1048577)
        if len(data) > 1048576 or os.fstat(fd).st_ctime_ns != meta.st_ctime_ns:
            raise ValueError('Archivo modificado')
        return data


def write(path, data):
    f = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with f:
            f.write(data)
        os.replace(f.name, path)
    finally:
        Path(f.name).unlink(missing_ok=True)


def scan(state, files, root=Path('/'), show=False):
    archive = state/'archivo'
    archive.mkdir(mode=0o700,parents=True,exist_ok=True)
    if archive.is_symlink() or archive.stat().st_uid != os.getuid():
        raise ValueError('Archivo privado no disponible')
    archive.chmod(0o700)
    slots = 128 - sum(1 for _ in archive.iterdir())
    pending = {}
    count = 0
    for name in sorted(set(files)):
        path = name.removesuffix('.pacnew').removesuffix('.pacsave')
        pending[name] = None
        if name not in (path+'.pacnew', path+'.pacsave') or path not in MIRRORS | {'/etc/resolv.conf','/etc/pacman.conf'}:
            continue
        a, b = [root/n[1:] for n in (path,name)]
        try:
            if b.parent.resolve(strict=True) != b.parent.absolute():
                continue
            new = read_regular(b)
            dest = archive/(b.name+'-'+hashlib.sha256(new).hexdigest())
            if os.path.lexists(dest):
                if read_regular(dest) != new:
                    continue
            elif slots > 0:
                write(dest,new)
                slots -= 1
                count += 1
            else:
                continue  # Never evict a potentially pending copy.
            if (name.endswith('.pacnew') and new == read_regular(a)
                    and any(line.strip() and not line.lstrip().startswith(b'#') for line in new.splitlines())):
                del pending[name]
        except (OSError, ValueError):
            continue
    report = state/'pendientes.json'
    data = json.dumps(list(pending),ensure_ascii=True).encode()
    changed = not report.exists() or read_regular(report)!=data
    write(report,data)  # mtime records the last completed scan
    if count:
        print(f'Configuración conservada · Propuestas archivadas · {count}.')
    if show or changed:
        if pending:
            print('Cambios pendientes de revisión. Se conserva la configuración actual.')
            for name in pending:
                print('  '+ascii(name))
        elif show:
            print('No hay cambios pendientes de revisión.')
    if show:
        print('Copias archivadas en',archive)
        print('Para comparar o fusionar archivos, ejecuta sudo pacdiff.')


def main(state):
    if os.geteuid() == 0:
        raise ValueError('Solo para la sesión de usuario')
    os.umask(0o077)
    state.mkdir(mode=0o700,parents=True,exist_ok=True)
    if state.is_symlink() or state.stat().st_uid != os.getuid():
        raise ValueError('Directorio de estado no válido')
    fd = os.open(state/'revision.lock', os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW|os.O_NONBLOCK, 0o600)
    with os.fdopen(fd, 'r+') as lock:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid():
            raise ValueError('Bloqueo no válido')
        fcntl.flock(lock, fcntl.LOCK_EX)
        marker = state/'revision.incompleta'
        write(marker,b'')
        result = subprocess.run(['/usr/bin/pacdiff','-o'],capture_output=True,check=True,timeout=60,
                                env={'PATH':'/usr/bin','LC_ALL':'C','HOME':str(Path.home())})
        if result.stderr or len(result.stdout)>1048576:
            raise ValueError('Consulta incompleta')
        paths = result.stdout.decode().splitlines()
        if any(not p.startswith('/') or not p.endswith(('.pacnew','.pacsave','.pacorig'))
               or '..' in Path(p).parts or not p.isprintable() for p in paths):
            raise ValueError('Ruta no admitida')
        scan(state,paths)
        marker.unlink()


if __name__ == '__main__':
    try:
        main(Path(sys.argv[1]))
    except (OSError,ValueError,subprocess.SubprocessError):
        sys.exit('No se pudo completar la revisión. Se conserva el último informe.')
