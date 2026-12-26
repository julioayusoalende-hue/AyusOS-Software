#!/bin/bash
set -Eeuo pipefail
trap 'echo "GUEST_ERROR $LINENO"; tail -10 /run/input-log || :; journalctl -b -u polkit --no-pager | tail -15; tail -3 /home/tester/.local/state/arch-update/historial; tail -60 /run/desktop/output || true; journalctl -b -u getty@tty1 --no-pager | tail -25' ERR
test "$(cat /etc/hostname)" = ayus-lab
grep -q labfs=ext4 /proc/cmdline
test -d /sys/firmware/efi
echo "BOOT_ID $(cat /proc/sys/kernel/random/boot_id)"
user() { runuser -u tester -- env HOME=/home/tester "$@"; }
if [[ ! -f /root/firstboot ]]; then
    mkdir -p /run/lab/stage
    tar -xzf /dev/vdb -C /run/lab/stage
    pacman -Syu --noconfirm
    sha256sum /usr/bin/cachyos-pi >/root/previous-software
    user mkdir -p /home/tester/.config/autostart /home/tester/.config/systemd/user/timers.target.wants
    user ln -sf /usr/lib/systemd/user/arch-update.timer /home/tester/.config/systemd/user/timers.target.wants/arch-update.timer
    bash /root/migrate.sh
    cmp /usr/lib/ayusos/software-operation.py /run/lab/stage/usr/lib/ayusos/software-operation.py
    if [[ -b /dev/vdc ]]; then
        bash /root/recipes.sh
    else
        user bash -ec 'cd "$HOME"; cp -r /opt/lab-center center; cd center; bash build.sh'
        bash /root/desktop-probe.sh
    fi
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
systemctl is-enabled --global arch-update.timer || :
install -d -o tester -g tester /run/desktop
systemctl start cups.service
modprobe uinput
ydotoold --socket-path=/run/lab-input --socket-own="$(id -u tester):$(id -g tester)" --socket-perm=0600 >/run/input-log 2>&1 &
install -m600 -o tester /dev/null /run/desktop/credential
openssl rand -hex 18 | tr -d "\n" >/run/desktop/credential
{ printf "tester:"; cat /run/desktop/credential; echo; } | chpasswd
install -m755 /root/{center.py,wayland.sh,menu.py} /run/desktop
if [[ -b /dev/vdc ]]; then
    install -m755 /root/aur-login.sh /run/desktop/wayland.sh
    install -m644 /root/aur-ui.py /run/desktop/
fi
mkdir -p /run/systemd/system/getty@tty1.service.d
cat >/run/systemd/system/getty@tty1.service.d/test.conf <<'UNIT'
[Service]
ExecStart=
ExecStart=-/usr/bin/agetty --autologin tester --noclear %I linux
Restart=no
UNIT
systemctl daemon-reload
systemctl stop "user@$(id -u tester).service"
ls -l /home/tester/.config/systemd/user/timers.target.wants/
touch /run/desktop/output
chown tester:tester /run/desktop/output
systemctl restart getty@tty1
tail -n +1 -F /run/desktop/output &
for i in {1..370}; do [[ -f /run/desktop/done ]] && break; sleep 1; done
tail -25 /run/desktop/plasma.log || :
cat /run/desktop/output
if [[ -b /dev/vdc ]]; then
    grep -Fxq AUR_QML_PASS /run/desktop/output
    pacman -Q lab-app lab-lib
    pacman -Dk
    echo AUR_COMPLETE
    exit 0
fi
grep -Fxq WAYLAND_PASS /run/desktop/output
if [[ ! -f /root/firstboot ]]; then
    test "$(pacman -Q ayusos-software-probe)" = "ayusos-software-probe 2-1"
    grep -q " verificado$" /home/tester/.local/state/arch-update/historial
    user bash -ec 'cd "$HOME"; head -n2 original | sha256sum -c -; head -n1 .local/state/arch-update/historial | grep -Fx before'
    user bash -ec 'cd "$HOME"; sha256sum Documents/user-file .config/arch-update/arch-update.conf .local/state/arch-update/historial >original'
    cat /proc/sys/kernel/random/boot_id >/root/firstboot
    touch /run/desktop/request
    echo BOOT_COMPLETE_1
    for i in {1..60}; do
        if [[ -f /run/desktop/confirmed ]]; then echo TRAY_CONFIRM_ACCEPTED; break; fi
        sleep 1
    done
    sleep 15
    cat /run/desktop/output
    echo GUEST_REBOOT_FAILED
    exit 1
else
    loginctl terminate-user tester
    sleep 4
    sed -i '/^\[migration\]$/,+3d' /etc/pacman.conf
    pacman -Syu --noconfirm ayusos/ayusos-apps
    pacman -Dk
    sha256sum -c /root/previous-software
    user bash -ec 'cd "$HOME"; sha256sum -c original'
    echo ROLLBACK_PASS
    echo BOOT_COMPLETE_2
fi
