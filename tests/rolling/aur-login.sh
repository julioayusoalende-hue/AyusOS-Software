#!/bin/bash
set -Eeuo pipefail
cd /run/desktop
exec >output 2>&1
trap 'touch done' EXIT
trap 'echo "AUR_UI_ERROR $LINENO"; tail -40 client.log || :' ERR
export YDOTOOL_SOCKET=/run/lab-input
test "$XDG_SESSION_TYPE" = wayland
pgrep -x kwin_wayland
pgrep -x plasmashell
QT_QPA_PLATFORM=wayland /opt/fixture/cachyos-pi >client.log 2>&1 &
sleep 6
timeout 170 python3 aur-ui.py
timeout 55 python3 center.py auth
for i in {1..80}; do
    if [[ $(cat /opt/recipes/lab-app) == 2 ]]; then break; fi
    sleep 1
done
for name in lab-lib lab-app; do
    test "$(cat /opt/recipes/$name)" = 2
    test "$(pacman -Q "$name")" = "$name 2-1"
done
pacman -T lab-lib=2-1
echo AUR_QML_PASS
