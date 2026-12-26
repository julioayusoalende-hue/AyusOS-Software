#!/bin/bash
set -Eeuo pipefail
trap 'echo "GUEST_ERROR $LINENO"; tail -10 /run/input-log || :; journalctl -b -u polkit --no-pager | tail -15; tail -3 /home/tester/.local/state/arch-update/historial; tail -60 /run/desktop/output || true; journalctl -b -u getty@tty1 --no-pager | tail -25' ERR
test "$(cat /etc/hostname)" = ayus-lab
grep -q labfs=btrfs /proc/cmdline
test -d /sys/firmware/efi
echo "BOOT_ID $(cat /proc/sys/kernel/random/boot_id)"
user() { runuser -u tester -- env HOME=/home/tester "$@"; }
if [[ ! -f /root/migration ]]; then
    pacman -Q ayusos-apps | grep -Fx 'ayusos-apps 2026.12.25.95-1.517604663610001'
    test -f /usr/share/arch-update/lib/check_updates.sh
    test ! -e /run/ayusos-software-migrated
fi
bash /root/fixture.sh
user mkdir -p /home/tester/.config/autostart /home/tester/.local/state/arch-update
    cat >/home/tester/.config/autostart/lab.desktop <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Desktop checks
Exec=/run/desktop/wayland.sh
DESKTOP
    cat > /home/tester/.bash_profile <<'LOGIN'
if [[ $(tty) == /dev/tty1 ]]; then
    export XDG_SESSION_TYPE=wayland LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1
    exec /usr/bin/startplasma-wayland >>/run/desktop/plasma.log 2>&1
fi
LOGIN
systemctl --global enable arch-update.timer
systemctl is-enabled --global arch-update.timer || :
install -d -o tester -g tester /run/desktop
systemctl restart cups.service
systemctl show cups.service -p Names -p ExecStart
modprobe uinput
ydotoold --socket-path=/run/lab-input --socket-own="$(id -u tester):$(id -g tester)" --socket-perm=0600 >/run/input-log 2>&1 &
install -m600 -o tester /dev/null /run/desktop/credential
openssl rand -hex 18 | tr -d "\n" >/run/desktop/credential
{ printf "tester:"; cat /run/desktop/credential; echo; } | chpasswd
install -m755 /root/{center.py,wayland.sh} /run/desktop
mkdir -p /run/systemd/system/getty@tty1.service.d
cat >/run/systemd/system/getty@tty1.service.d/test.conf <<'UNIT'
[Service]
ExecStart=
ExecStart=-/usr/bin/agetty --autologin tester --noclear %I linux
Restart=no
UNIT
systemctl daemon-reload
systemctl stop "user@$(id -u tester).service"

touch /run/desktop/output
chown tester:tester /run/desktop/output
systemctl restart getty@tty1
tail -n +1 -F /run/desktop/output &
if [[ ! -f /root/migration ]]; then
    for i in {1..80}; do test ! -e /run/desktop/done && test ! -e /run/desktop/ready || break; sleep 1; done
    test -e /run/desktop/ready
    systemctl --user -M 1000@.host show arch-update.timer -p ActiveState -p Unit || :
    pacman -Syu --noconfirm
    test -e /run/ayusos-software-migrated
    test ! -e /usr/share/arch-update/lib/check_updates.sh
    test "$(readlink -f /usr/lib/arch-update/arch-update-tray)" = /usr/bin/ayusos-software-tray
    pacman -Q ayusos-apps | grep '2026.12.26.3-2.'
    journalctl -b --no-pager -u user@1000.service | grep -i migration || :
    systemctl --user -M 1000@.host status ayusos-migration.service --no-pager || :
    cat /proc/sys/kernel/random/boot_id >/root/migration
    touch /run/upgraded
    for i in {1..160}; do
        if test -e /run/desktop/done; then journalctl -b --no-pager | grep -i migration | tail; false; fi
        sleep 1
    done
    exit 1
fi
test "$(cat /root/migration)" != "$(cat /proc/sys/kernel/random/boot_id)"
for i in {1..370}; do [[ -f /run/desktop/done ]] && break; sleep 1; done
tail -25 /run/desktop/plasma.log || :
cat /run/desktop/output
grep -Fxq UI_DONE /run/desktop/output
test "$(cat /opt/ayusos-test/value)" = 2
grep ' verificado$' /home/tester/.local/state/arch-update/historial
pacman -Dk
bash /root/future.sh
sed -i '/^\[migration\]/,+2d' /etc/pacman.conf
pacman -Syu --noconfirm ayusos-testing/ayusos-apps ayusos-testing/ayusos-control-center
pacman -Q ayusos-apps | grep -Fx 'ayusos-apps 2026.12.26.3-1.519526620440001'
echo RESTART_UI_PASS
