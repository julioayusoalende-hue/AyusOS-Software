#!/bin/bash
set -Eeuo pipefail
trap 'echo "GUEST_ERROR $LINENO"; tail -60 /run/desktop/output || true; journalctl -b -u getty@tty1 --no-pager | tail -25' ERR
test "$(cat /etc/hostname)" = ayus-lab
grep -q labfs=ext4 /proc/cmdline
test -d /sys/firmware/efi
user() { runuser -u tester -- env HOME=/home/tester "$@"; }
if [[ ! -f /root/firstboot ]]; then
    mkdir -p /run/lab/stage
    tar -xzf /dev/vdb -C /run/lab/stage
    pacman -Syu --noconfirm
    sha256sum /usr/bin/cachyos-pi >/root/previous-software
    bash /root/migrate.sh
    cmp /usr/lib/ayusos/software-operation.py /run/lab/stage/usr/lib/ayusos/software-operation.py
    user bash -ec 'cd "$HOME"; cp -r /opt/lab-center center; cd center; bash build.sh'
    bash /root/lock.sh
    user mkdir -p /home/tester/.config/autostart /home/tester/.config/systemd/user/timers.target.wants
    user ln -sf /usr/lib/systemd/user/arch-update.timer /home/tester/.config/systemd/user/timers.target.wants/arch-update.timer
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
else
    test "$(cat /root/firstboot)" != "$(cat /proc/sys/kernel/random/boot_id)"
    user bash -ec 'cd "$HOME"; sha256sum -c original'
fi
install -d -o tester -g tester /run/desktop
install -m755 /root/{center.py,wayland.sh} /run/desktop
mkdir -p /run/systemd/system/getty@tty1.service.d
cat >/run/systemd/system/getty@tty1.service.d/test.conf <<'UNIT'
[Service]
ExecStart=
ExecStart=-/usr/bin/agetty --autologin tester --noclear %I linux
Restart=no
UNIT
systemctl daemon-reload
systemctl restart getty@tty1
for i in {1..200}; do [[ -f /run/desktop/done ]] && break; sleep 1; done
tail -25 /run/desktop/plasma.log || :
cat /run/desktop/output
grep -Fxq WAYLAND_PASS /run/desktop/output
loginctl terminate-user tester
sleep 4
if [[ ! -f /root/firstboot ]]; then
    cat /proc/sys/kernel/random/boot_id >/root/firstboot
    echo BOOT_COMPLETE_1
else
    sed -i '/^\[migration\]$/,+3d' /etc/pacman.conf
    pacman -Syu --noconfirm ayusos/ayusos-apps
    pacman -Dk
    sha256sum -c /root/previous-software
    user bash -ec 'cd "$HOME"; sha256sum -c original'
    echo ROLLBACK_PASS
    echo BOOT_COMPLETE_2
fi
