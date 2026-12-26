#!/bin/bash
set -Eeuo pipefail
trap 'echo "WAYLAND_ERROR $LINENO"' ERR
cd /run/desktop
exec >output 2>&1
export YDOTOOL_SOCKET=/run/lab-input
systemctl --user status plasma-polkit-agent.service --no-pager || :
trap 'touch /run/desktop/done' EXIT
echo "$XDG_SESSION_TYPE $WAYLAND_DISPLAY"
test "$XDG_SESSION_TYPE" = wayland
test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
pgrep -x kwin_wayland
pgrep -x plasmashell
systemctl --user status arch-update.timer --no-pager || :
systemctl --user is-enabled arch-update.timer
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
flock .local/state/arch-update/operation.lock python /run/desktop/menu.py blocked
if [[ $(cat /opt/ayusos-test/value) == 1 ]]; then
    systemctl --user start ayusos-software-check.service || { journalctl --user -u ayusos-software-check.service --no-pager; exit 1; }
    python3 -I /usr/lib/ayusos/software-update-status.py | tee /run/desktop/status
    grep -Fq ayusos-software-probe /run/desktop/status
    python3 -I /usr/lib/ayusos/software-preflight.py >/run/desktop/report
    digest=$(python - <<'CHECK'
import json
r=json.load(open('/run/desktop/report'))
assert [x[0] for x in r['repository_plan']['plan'][3]]==['ayusos-software-probe']
assert not r['repository_plan']['removals'] and r['flatpak_plan']['operations']==2, r['flatpak_plan']
assert sorted(x['scope'].split(':')[0] for x in r['flatpak_plan']['scopes'] if len(x['plan'][3])==1)==['system','user']
print(r['arch_news']['digest'])
CHECK
)
    python3 -I /usr/lib/ayusos/software-preflight.py --ack-news "$digest"
fi
QT_QPA_PLATFORM=wayland /usr/bin/ayusos-control-center &
sleep 6
timeout 60 python /run/desktop/center.py center
for i in {1..20}; do
    if pgrep -fa '^/usr/bin/cachyos-pi --updates'; then echo CENTER_CLICK_PASS; break; fi
    sleep 1
done
grep -Fxq CENTER_CLICK_PASS /run/desktop/output
if [[ $(cat /opt/ayusos-test/value) == 1 ]]; then
    timeout 60 python /run/desktop/center.py update
    timeout 60 python /run/desktop/center.py auth
    for i in {1..70}; do
        if grep -q ' verificado$' .local/state/arch-update/historial; then break; fi
        sleep 1
    done
    test "$(cat /opt/ayusos-test/value)" = 2
    grep " verificado$" .local/state/arch-update/historial
    echo UPDATE_ACTION_RETURNED
    systemctl show cups.service -p Names -p Id -p ActiveState
    for i in {1..45}; do
        if /usr/lib/ayusos/software-restart probe; then break; else echo "GUARD_WAIT $?"; fi
        sleep 1
    done
    /usr/lib/ayusos/software-restart probe
    previous=$(systemctl show cups.service -p InvocationID --value)
    test -n "$previous"
    /usr/lib/ayusos/software-restart cups.service &
    request=$!
    sleep 2
    if kill -0 "$request" 2>/dev/null; then
        timeout 60 python /run/desktop/center.py auth || echo NO_SERVICE_PROMPT
    fi
    rc=0
    wait "$request" || rc=$?
    echo "SERVICE_RESULT $rc"
    next=$(systemctl show cups.service -p InvocationID --value)
    if [[ $rc == 0 && -n $next && $previous != "$next" ]] && systemctl is-active cups.service; then
        echo "CUPS_RESTART_PASS $previous $next"
    else
        echo CUPS_RESTART_UNVERIFIED
    fi
fi
test "$(cat /opt/ayusos-test/value)" = 2
grep -q ' verificado$' .local/state/arch-update/historial
for scope in user system; do
    test "$(flatpak --"$scope" info --show-commit org.ayusos.PlanApp)" = "$(cat /probe/expected)"
    echo "FLATPAK_PASS $scope $(cat /probe/expected)"
done
echo WAYLAND_PASS
if grep -q UPDATE_ACTION_RETURNED /run/desktop/output; then
    touch /run/desktop/done
    for i in {1..25}; do [[ -f /run/desktop/request ]] && break; sleep 1; done
    test -f /run/desktop/request
    python /run/desktop/menu.py request
    python /run/desktop/center.py confirm
    touch /run/desktop/confirmed
fi
