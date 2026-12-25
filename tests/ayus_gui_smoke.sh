#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Run only in a disposable Xvfb CI session as an unprivileged user. The
# update-state fixture contains display-only fictitious package names.
set -euo pipefail
out=$(realpath -- "${1:?Indica dónde guardar capturas de la prueba}")
test "$(id -u)" -ne 0
test -n "${DISPLAY:-}"
tmp=$(mktemp -d)
pid=
cleanup() {
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
export XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/config" XDG_RUNTIME_DIR="$tmp/runtime"
export QT_QPA_PLATFORM=xcb QT_QUICK_BACKEND=software LANG=C.UTF-8 LC_ALL=C.UTF-8
mkdir -p "$XDG_STATE_HOME/arch-update" "$XDG_CONFIG_HOME"
mkdir -m 700 "$XDG_RUNTIME_DIR"
state="$XDG_STATE_HOME/arch-update"
touch "$state/consulta.lock"
printf '%s\n' ayusospending >"$state/tray_icon"
printf '%s\n' "$(date +%s)" >"$state/last_updates_check_time"
printf '%s\n' 'RepoExample 1 -> 2' >"$state/last_updates_check_packages"
printf '%s\n' 'AurExample 1 -> 2' >"$state/last_updates_check_aur"
printf '%s\n' 'FlatExample 2.0' >"$state/last_updates_check_flatpak"
cat "$state"/last_updates_check_{packages,aur,flatpak} >"$state/last_updates_check"

/usr/bin/cachyos-pi >"$out/gui.log" 2>&1 &
pid=$!
timeout 30s xdotool search --sync --onlyvisible --name '^AyusOS Software$' >"$tmp/windows"
read -r wid <"$tmp/windows"
test -n "$wid"
xdotool windowmove "$wid" 10 10
xdotool windowsize "$wid" 1220 800
xdotool mousemove --window "$wid" 100 238 click 1

capture_text() {
    local image=$1
    magick import -window "$wid" "$out/$image.png"
    tesseract "$out/$image.png" "$out/$image" -l eng --psm 6 >/dev/null 2>&1
    tr -d '[:space:]' <"$out/$image.txt" | tr '[:upper:]' '[:lower:]'
}
found=false
for attempt in $(seq 1 12); do
    sleep 1
    text=$(capture_text available)
    if [[ "$text" == *repoexample* && "$text" == *aurexample* && "$text" == *flatexample* ]]; then
        found=true
        break
    fi
done
if [[ "$found" != true ]]; then
    cat "$out/available.txt"
    cat "$out/gui.log"
    echo 'No se visualizaron las tres fuentes de actualizaciones.' >&2
    exit 1
fi

# Simulate failure only by replacing the private user-level fixture icon.
# The same GUI must lose the stale update count and must not say it is current.
printf '%s\n' dialog-warning >"$state/tray_icon"
found=false
for attempt in $(seq 1 18); do
    sleep 1
    text=$(capture_text unconfirmed)
    if [[ "$text" == *confirmar* && "$text" != *repoexample* && "$text" != *aurexample* && "$text" != *flatexample* ]]; then
        found=true
        break
    fi
done
if [[ "$found" != true ]]; then
    cat "$out/unconfirmed.txt"
    cat "$out/gui.log"
    echo 'La vista no reflejó el estado sin confirmar.' >&2
    exit 1
fi
if grep -E 'UpdatesPage\.qml:.*(TypeError|ReferenceError|Cannot assign|Unable to assign)' "$out/gui.log"; then
    exit 1
fi
printf 'AYUSOS_GUI_THREE_SOURCES_AND_WARNING_PASS\n'
