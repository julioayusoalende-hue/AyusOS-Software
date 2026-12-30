#!/usr/bin/env bash
# Real tray binary and GUI, real read-only checker, isolated test query source.
set -euo pipefail
out=$(realpath -- "${1:?evidence directory}")
test "$(id -u)" -ne 0
test -n "${DISPLAY:-}"
tmp=$(mktemp -d)
tray= host=
cleanup() {
    [[ -z "$tray" ]] || kill "$tray" 2>/dev/null || :
    [[ -z "$host" ]] || kill "$host" 2>/dev/null || :
    pkill -u "$(id -u)" -x cachyos-pi 2>/dev/null || :
    rm -rf -- "$tmp"
}
trap cleanup EXIT
export XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/config" XDG_RUNTIME_DIR="$tmp/runtime"
trap 'r=$?; echo "TRAY_TEST_ERROR line=$LINENO status=$r"; cat "$XDG_STATE_HOME/probes" 2>/dev/null || :; cat "$out/tray.log" 2>/dev/null || :' ERR
export QT_QPA_PLATFORM=xcb QT_QUICK_BACKEND=software LANG=C.UTF-8 LC_ALL=C.UTF-8
unset DBUS_SESSION_BUS_ADDRESS
mkdir -p "$XDG_STATE_HOME/arch-update" "$XDG_CONFIG_HOME/arch-update"
mkdir -m 700 "$XDG_RUNTIME_DIR"
printf 'NoAUR\nNoFlatpak\n' > "$XDG_CONFIG_HOME/arch-update/arch-update.conf"
state="$XDG_STATE_HOME/arch-update"
# State cache and query fixture are private to the disposable test user.
touch "$state/consulta.lock"
gcc -Wall -Wextra -Werror tests/tray-test-host.c -lX11 -o "$tmp/host"
"$tmp/host" >"$out/tray-host.log" 2>&1 & host=$!
wait_for() {
    for _ in $(seq 1 50); do
        if "$@"; then return 0; fi
        sleep 0.3
    done
    echo "Timeout: $*" >&2
    cat "$out/tray-host.log" "$out/tray.log" >&2 || :
    if [[ -f "$XDG_STATE_HOME/probes" ]]; then echo "PROBE_COUNT $(wc -l < "$XDG_STATE_HOME/probes")" >&2; fi
    if [[ -f "$XDG_STATE_HOME/arch-update/tray_icon" ]]; then cat "$XDG_STATE_HOME/arch-update/tray_icon" >&2; fi
    ps -u "$(id -u)" -o pid,comm,args >&2 || :
    return 1
}
wait_for grep -q '^READY ' "$out/tray-host.log"
hostwid=$(awk '/^READY /{print $2; exit}' "$out/tray-host.log")
/usr/bin/ayusos-software-tray >"$out/tray.log" 2>&1 & tray=$!
wait_for grep -q '^ICON ' "$out/tray-host.log"
icon=$(awk '/^ICON /{print $2; exit}' "$out/tray-host.log")
activate() {
    # With no window manager an already opened GUI can cover the test host.
    # Bring the actual tray host to the top before every real pointer click.
    xdotool windowraise "$hostwid"
    xdotool mousemove --window "$icon" 12 12 click 1
}
calls() { [[ -f "$XDG_STATE_HOME/probes" ]] && [[ $(wc -l < "$XDG_STATE_HOME/probes") == "$1" ]]; }
ready() { [[ -f "$state/tray_icon" ]] && grep -Fxq arch-update-blue "$state/tray_icon"; }
visible() { xdotool search --onlyvisible --name '^AyusOS Software$' >/dev/null 2>&1; }
activate
wait_for calls 1
wait_for visible
if flock -n "$state/consulta.lock" true; then echo "Missing real check lock"; exit 1; fi
touch "$XDG_STATE_HOME/release-probe"
wait_for ready
wait_for flock -n "$state/consulta.lock" true
test ! -s "$state/last_updates_check_packages"
wid=$(xdotool search --onlyvisible --name '^AyusOS Software$' | head -1)
seen_update() {
    magick import -window "$wid" "$out/tray-open.png"
    tesseract "$out/tray-open.png" "$out/tray-open" -l eng --psm 6 >/dev/null 2>&1
    grep -qi 'Actualizaciones' "$out/tray-open.txt" && grep -qi 'sistema' "$out/tray-open.txt"
}
wait_for seen_update
rm "$XDG_STATE_HOME/release-probe"
echo TRAY_COLD_OPEN_AND_CHECK_PASS
# Another click while the GUI is open starts a fresh query. A rapid click while
# this query holds the lock may open the usual view but never starts another probe.
activate
wait_for calls 2
if flock -n "$state/consulta.lock" true; then echo "Missing in-flight check lock"; exit 1; fi
activate
sleep 1
calls 2
touch "$XDG_STATE_HOME/release-probe"
wait_for ready
wait_for flock -n "$state/consulta.lock" true
rm "$XDG_STATE_HOME/release-probe"
echo TRAY_WARM_CHECK_AND_NO_DUPLICATE_PASS
# A scheduled check or package operation owns the same lock. The tray may
# open the view, but must not run a real package probe until another click.
flock -x "$state/consulta.lock" bash -c 'touch "$XDG_STATE_HOME/locked"; while [[ ! -e "$XDG_STATE_HOME/unlock" ]]; do sleep .1; done' &
lock_pid=$!
wait_for test -f "$XDG_STATE_HOME/locked"
count_before=$(pgrep -u "$(id -u)" -fc '^(/usr/bin/)?cachyos-pi --updates-from-tray$' || :)
activate
opened_new() { [[ $(pgrep -u "$(id -u)" -fc '^(/usr/bin/)?cachyos-pi --updates-from-tray$' || :) -gt $count_before ]]; }
wait_for opened_new
calls 2
touch "$XDG_STATE_HOME/unlock"
wait "$lock_pid"
sleep 1
echo TRAY_EXISTING_LOCK_PASS
# A failing query cannot keep the previous successful count.
touch "$XDG_STATE_HOME/fail-probe"
activate
wait_for calls 3
wait_for grep -Fxq dialog-warning "$state/tray_icon"
sleep 4
grep -Fxq dialog-warning "$state/tray_icon"
calls 3
cmp <(printf 'NoAUR\nNoFlatpak\n') "$XDG_CONFIG_HOME/arch-update/arch-update.conf"
echo TRAY_FAILURE_AND_PREFERENCES_PASS

# A separate tray checker publishes a typed error shared with the GUI. No
# duplicate check or stale count, and the same ordinary tray activation offers
# the guided repair button only for this known index retrieval failure.
rm "$XDG_STATE_HOME/fail-probe"
touch "$XDG_STATE_HOME/index-probe"
activate
wait_for calls 4
wait_for grep -q 'repository-index-download' "$state/last_updates_failure"
seen_mirror_action() {
    local wid
    wid=$(xdotool search --onlyvisible --name '^AyusOS Software$' | tail -1)
    magick import -window "$wid" "$out/tray-index.png"
    tesseract "$out/tray-index.png" "$out/tray-index" -l eng --psm 6 >/dev/null 2>&1
    grep -qi 'Reparar servidores' "$out/tray-index.txt"
}
wait_for seen_mirror_action
calls 4
echo TRAY_TYPED_INDEX_REPAIR_ACTION_PASS
