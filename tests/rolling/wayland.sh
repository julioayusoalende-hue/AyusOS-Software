#!/bin/bash
set -Eeuo pipefail
cd /run/desktop
exec >output 2>&1
trap 'touch done' EXIT
echo "$XDG_SESSION_TYPE $WAYLAND_DISPLAY"
test "$XDG_SESSION_TYPE" = wayland
test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
pgrep -x kwin_wayland
pgrep -x plasmashell
systemctl --user is-active arch-update.timer
systemctl --user show arch-update.timer -p Triggers
for i in {1..45}; do
    if pgrep -u "$UID" -f '^/usr/bin/ayusos-software-tray' && busctl --user get-property org.kde.StatusNotifierWatcher /StatusNotifierWatcher org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems | grep StatusNotifierItem; then
        echo TRAY_AUTO_PASS
        break
    fi
    sleep 1
done
grep -Fxq TRAY_AUTO_PASS output
cd "$HOME"
sha256sum -c original
flock .local/state/arch-update/operation.lock bash -c '
    /usr/lib/ayusos/software-restart probe
    test $? = 17'
echo RESTART_DENIED_DURING_OPERATION
QT_QPA_PLATFORM=wayland "$HOME/center/ayusos-control-center" &
sleep 6
timeout 40 python /run/desktop/center.py
for i in {1..20}; do
    if pgrep -fa '^/usr/bin/cachyos-pi --updates'; then echo CENTER_CLICK_PASS; echo WAYLAND_PASS; exit 0; fi
    sleep 1
done
exit 1
