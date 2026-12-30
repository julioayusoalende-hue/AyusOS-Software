#!/bin/bash
# Disposable Xvfb session. Only checkupdates and the fixed CC destination are
# fixtures; the real checker, typed status, Qt GUI and QProcess launch run.
set -euo pipefail
test "$(id -u)" -ne 0
test -n "${DISPLAY:-}"
out=$(realpath "$1")
tmp=$(mktemp -d); pid=
cleanup() { if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"; }
trap cleanup EXIT
export XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/config" XDG_RUNTIME_DIR="$tmp/runtime"
export QT_QPA_PLATFORM=xcb QT_QUICK_BACKEND=software LANG=C.UTF-8 LC_ALL=C.UTF-8
mkdir -p "$XDG_STATE_HOME/arch-update" "$XDG_CONFIG_HOME"; mkdir -m700 "$XDG_RUNTIME_DIR"
launch() {
    /usr/bin/cachyos-pi --updates-from-tray >"$out/mirror-gui.log" 2>&1 & pid=$!
    timeout 30s xdotool search --sync --onlyvisible --name '^AyusOS Software$' >"$tmp/windows"
    read -r wid <"$tmp/windows"; xdotool windowmove "$wid" 10 10; xdotool windowsize "$wid" 1220 800
}
capture() {
    magick import -window "$wid" "$out/mirror-$1.png"
    tesseract "$out/mirror-$1.png" "$out/mirror-$1" -l eng --psm 6 >/dev/null 2>&1
    tr -d '[:space:]' <"$out/mirror-$1.txt"|tr '[:upper:]' '[:lower:]'
}
# Generic trust failure must not present mirror repair.
printf '%s\n' trust >"$XDG_STATE_HOME/fail-mode"
launch
ok=false
for _ in $(seq 1 15); do
    sleep 1; text=$(capture generic)
    if [[ "$text" == *confirmar* && "$text" != *buscando* ]]; then ok=true; break; fi
done
[[ $ok == true && "$text" != *repararservidores* ]]
kill "$pid"; wait "$pid" || true; pid=
echo AYUSOS_GUI_TRUST_FAILURE_NO_MIRROR_ACTION_PASS
# Actual checker classifies C-locale typed index retrieval diagnostic. Click
# the offered control and verify the destination received exactly one flag.
printf '%s\n' index >"$XDG_STATE_HOME/fail-mode"
launch
ok=false
for _ in $(seq 1 15); do
    sleep 1; text=$(capture index)
    if [[ "$text" == *repararservidores* ]]; then ok=true; break; fi
done
[[ $ok == true ]]
tesseract "$out/mirror-index.png" stdout -l eng --psm 6 tsv >"$tmp/coordinates" 2>/dev/null
read -r x y < <(awk -F '\t' 'tolower($12)=="reparar" {print $7+int($9/2),$8+int($10/2);exit}' "$tmp/coordinates")
test -n "$x"; test -n "$y"
xdotool mousemove --window "$wid" "$x" "$y" click 1
for _ in $(seq 1 10); do [[ ! -f "$XDG_STATE_HOME/mirror-opened" ]] || break; sleep 1; done
grep -Fxq -- '--repair-official-mirrors' "$XDG_STATE_HOME/mirror-opened"
[[ $(wc -l <"$XDG_STATE_HOME/mirror-opened") = 1 ]]
[[ ! -e /var/lib/pacman/db.lck ]]
echo AYUSOS_GUI_TYPED_INDEX_FIXED_DEEP_LINK_PASS
