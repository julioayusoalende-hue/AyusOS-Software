#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Test only GUI wiring with a simulated Doctor/repository result and a real
# signed local Flatpak plan; not a full AyusOS installed-system validation.
set -euo pipefail
out=$(realpath -- "${1:?Indica dónde guardar capturas}")
expected=${2:?Indica el commit de la actualización fixture}
test "$(id -u)" -ne 0
test -n "$DISPLAY"
mkdir -p "$XDG_STATE_HOME/arch-update"
state="$XDG_STATE_HOME/arch-update"
touch "$state/consulta.lock"
printf '%s\n' ayusospending >"$state/tray_icon"
printf '%s\n' "$(date +%s)" >"$state/last_updates_check_time"
: >"$state/last_updates_check_packages"
: >"$state/last_updates_check_aur"
printf 'PlanApp 4.0\n' >"$state/last_updates_check_flatpak"
cp "$state/last_updates_check_flatpak" "$state/last_updates_check"

export QT_QPA_PLATFORM=xcb QT_QUICK_BACKEND=software LANG=C.UTF-8 LC_ALL=C.UTF-8
/usr/bin/cachyos-pi --updates >"$out/flatpak-gui.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
wid=$(timeout 30s xdotool search --sync --onlyvisible --name '^AyusOS Software$' | head -1)
xdotool windowmove "$wid" 10 10
xdotool windowsize "$wid" 1220 800

# Use the visible Spanish label in the actual window, not application logs.
x= y=
for attempt in $(seq 1 20); do
    sleep 1
    magick import -window "$wid" "$out/flatpak-gui-ready.png"
    tesseract "$out/flatpak-gui-ready.png" stdout tsv > "$out/buttons.tsv"
    if read -r x y < <(awk 'tolower($12)=="actualizar" {x=$7+int($9/2);y=$8+int($10/2);line=$5;next}
            x && $5==line && tolower($12)=="todo" {print x,y;exit}' "$out/buttons.tsv"); then break; fi
done
cat "$out/flatpak-gui.log"
tesseract "$out/flatpak-gui-ready.png" stdout || true
echo "AYUS_CLICK $x $y"
[[ $x =~ ^[0-9]+$ && $y =~ ^[0-9]+$ ]] && (( x > 200 && x < 1220 && y > 0 && y < 800 )) || exit 1
test "$(flatpak --user info --show-commit org.ayusos.PlanApp)" != "$expected"
xdotool mousemove --window "$wid" "$x" "$y" click 1
for attempt in $(seq 1 45); do
    sleep 1
    if [[ $(flatpak --user info --show-commit org.ayusos.PlanApp) == "$expected" ]] && grep -q " verificado$" "$state/historial"; then
        magick import -window "$wid" "$out/flatpak-gui-applied.png"
        printf 'AYUSOS_FLATPAK_GRAPHICAL_EXACT_UPDATE_FIXTURE_PASS\n'
        exit 0
    fi
done
cat "$out/flatpak-gui.log"
magick import -window "$wid" "$out/failed.png"
tesseract "$out/failed.png" stdout || true
exit 1
