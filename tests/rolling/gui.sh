#!/bin/bash
# This script runs as the lab's temporary desktop user, after system login.
set -Eeuo pipefail
test "$(id -un)" = tester
test "$(cat /etc/hostname)" = ayus-lab
grep -q 'labfs=' /proc/cmdline
export LANG=C.UTF-8 LC_ALL=C.UTF-8 QT_QUICK_BACKEND=software QT_QPA_PLATFORM=xcb
cd /run/flat-test
mkdir -p "$HOME/.config/arch-update"
printf 'NoAUR\nNoNotification\nUpdateCheckTimeout = 120\n' >"$HOME/.config/arch-update/arch-update.conf"
sha256sum "$HOME/.config/arch-update/arch-update.conf" >prefs
test ! -e /usr/share/arch-update/lib/check_updates.sh
systemctl --user start arch-update.timer
systemctl --user is-active arch-update.timer
systemctl --user start ayusos-software-check.service || { journalctl --user -u ayusos-software-check.service; exit 1; }
systemctl --user stop arch-update.timer
/usr/bin/arch-update --check
echo TIMER_CHECK_PASS
"$HOME/center/ayusos-control-center" --self-test
echo CONTROL_CENTER_QML_PASS
/usr/bin/python3 -I /usr/lib/ayusos/software-update-status.py | tee tray
grep -Fq ayusos-software-probe tray
# A dedicated, disposable profile. No real user's reviewed records are used.
# Only the one test package is allowed. Never auto-acknowledge a changed feed.
python -I /usr/lib/ayusos/software-preflight.py >/run/flat-test/news
digest=$(python - <<'PY'
import json
r=json.load(open("news"))
assert [x[0] for x in r['repository_plan']['plan'][3]]==['ayusos-software-probe']
assert not r['repository_plan']['removals'] and not r['flatpak_plan']['operations']
assert r['arch_news']['digest']==open('/probe/lab-feed').read().strip()
print(r['arch_news']['digest'])
PY
)
python -I /usr/lib/ayusos/software-preflight.py --ack-news "$digest"
agent=$(pacman -Qlq polkit-gnome | grep '/polkit-gnome-authentication-agent-1$')
test -x "$agent"
"$agent" >agent.log 2>&1 &
agent_pid=$!
export XDG_CURRENT_DESKTOP=KDE KDE_FULL_SESSION=true LIBGL_ALWAYS_SOFTWARE=1
dbus-update-activation-environment --systemd DISPLAY XAUTHORITY XDG_CURRENT_DESKTOP QT_QPA_PLATFORM QT_QUICK_BACKEND
kded6 >kded.log 2>&1 &
plasmashell --replace >plasma.log 2>&1 &
shell_pid=$!
watcher() { busctl --user get-property org.kde.StatusNotifierWatcher /StatusNotifierWatcher org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems; }
for i in {1..30}; do watcher 2>/dev/null && break; sleep 1; done
kill -0 "$shell_pid" || { tail -25 plasma.log; exit 1; }
watcher
/usr/bin/arch-update --tray >gui.log 2>&1 &
tray_pid=$!
for i in {1..25}; do
    items=$(watcher)
    bus=$(busctl --user --no-pager list | awk -v pid="$tray_pid" -v items="$items" '$2==pid && index(items,"\"" $1 "/StatusNotifierItem\""){print $1}')
    if [[ -n $bus ]]; then break; fi
    sleep 1
done
busctl --user list | grep -E 'StatusNotifier|ayusos' || :
watcher | grep -F "$bus/StatusNotifierItem"
test -n "$bus"
busctl --user call "$bus" /StatusNotifierItem org.kde.StatusNotifierItem Activate ii 0 0
echo PLASMA_TRAY_ACTIVATE_PASS
cleanup() {
    cat agent.log gui.log
    kill "$tray_pid" "$shell_pid" "$agent_pid" 2>/dev/null || true
}
trap cleanup EXIT
wid=$(timeout 20s xdotool search --sync --onlyvisible --name '^AyusOS Software$' | head -1)
xdotool windowraise "$wid"
xdotool windowmove "$wid" 10 10
xdotool windowsize "$wid" 1220 800
x= y=
for i in {1..24}; do
    sleep 1
    magick import -window "$wid" gui.png
    magick gui.png -resize 200% -colorspace Gray -contrast-stretch 1%x1% zoom.png
    tesseract zoom.png stdout --psm 11 tsv >buttons
    if read -r x y < <(awk 'tolower($12)=="actualizar" {x=$7+int($9/2);y=$8+int($10/2);line=$5;next}
         x && $5==line && tolower($12)=="todo" {print int(x/2),int(y/2);exit}' buttons); then break; fi
done
tesseract gui.png stdout >screen
cat screen
if [[ -z $x ]] && grep -Fq 'ayusos-software-probe 2-1 -> 3-1' screen && grep -Fq 'Comprobaciones previas completadas' screen; then
    # Identical 1220x800 layout as the original verified fixture.
    x=321 y=177
    echo FIXED_LAYOUT_CLICK
fi
xdotool windowraise "$wid"
[[ $x =~ ^[0-9]+$ && $y =~ ^[0-9]+$ ]] && (( x>200 && x<1220 && y>0 && y<800 )) || exit 1
test "$(cat /opt/ayusos-test/value)" = 2
echo "QML_ORDINARY_CLICK $x $y"
xdotool mousemove --window "$wid" "$x" "$y" click 1
# No policy exceptions. Submit a throwaway password only to our test agent.
auth=$(timeout 60s xdotool search --onlyvisible --sync --all --pid "$agent_pid" --name 'Authenticate|Authentication' | head -1)
test "$(xdotool getwindowpid "$auth")" = "$agent_pid"
xdotool windowfocus --sync "$auth"
sleep 1
test "$(xdotool getwindowfocus)" = "$auth"
xdotool type --file /run/flat-test/credential
xdotool key Return
state="$HOME/.local/state/arch-update"
for i in {1..80}; do
    sleep 1
    if [[ $(cat /opt/ayusos-test/value) == 3 ]] && grep -qs ' verificado$' "$state/historial"; then
        sha256sum -c prefs
        echo GRAPHICAL_PACMAN_AUTH_PASS
        /run/flat-test/aur.sh "$agent_pid"
        exit 0
    fi
done
magick import -window "$wid" final.png
tesseract final.png stdout
exit 1
