#!/bin/bash
set -Eeuo pipefail
test "$(cat /etc/hostname)" = ayus-lab
grep -q 'labfs=' /proc/cmdline
test ! -e /var/lib/pacman/db.lck
if systemctl is-enabled --quiet ayusos-maintenance.timer; then exit 1; fi
cat >/run/probe-lock.py <<'PY'
import sys,time
from pathlib import Path
sys.path.insert(0, '/usr/lib/ayusos-control-center')
import maintenance
with maintenance.transaction():
    Path('/run/maintenance-held').touch()
    time.sleep(60)
PY
systemd-run --unit=probe-lock --property=SuccessExitStatus=143 /usr/bin/python3 -I /run/probe-lock.py
for i in {1..40}; do [[ -f /run/maintenance-held ]] && break; sleep .2; done
test -f /run/maintenance-held
owner=$(stat -c '%d:%i' /var/lib/pacman/db.lck)
if pacman -Syu --noconfirm > /run/refused 2>&1; then exit 1; fi
grep -i 'lock' /run/refused
if runuser -u tester -- /usr/bin/ayusos-software-plan; then exit 1; fi
systemctl start ayusos-maintenance.service
test "$(stat -c '%d:%i' /var/lib/pacman/db.lck)" = "$owner"
systemctl stop probe-lock.service
test ! -e /var/lib/pacman/db.lck
echo MAINTENANCE_OFF_LOCK_SIGTERM_PASS
