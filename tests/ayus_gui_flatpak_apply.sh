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
/usr/bin/cachyos-pi >"$out/flatpak-gui.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
wid=$(timeout 30s xdotool search --sync --onlyvisible --name '^AyusOS Software$' | head -1)
xdotool windowmove "$wid" 10 10
xdotool windowsize "$wid" 1220 800
xdotool mousemove --window "$wid" 100 238 click 1

# Derive input positions from recognized text in every screenshot instead of
# reusing the positions of a previous screen or depending on one font.
click_text() {
    local word=$1 next=$2 image=$3 coords
    for attempt in $(seq 1 30); do
        sleep 1
        magick import -window "$wid" "$out/$image.png"
        tesseract "$out/$image.png" "$out/$image" -l eng --psm 11 tsv >/dev/null 2>&1
        if coords=$(python - "$out/$image.tsv" "$word" "$next" <<'PY2'
import csv,sys
rows=list(csv.DictReader(open(sys.argv[1]),delimiter="\t"))
words=[r for r in rows if r.get("text","").strip()]
word=sys.argv[2].casefold()
suffix=sys.argv[3].casefold()
for i,r in enumerate(words):
    if r["text"].casefold()!=word:
        continue
    if suffix:
        if i+1>=len(words) or words[i+1]["text"].casefold()!=suffix:
            continue
        if any(words[i+1][key]!=r[key] for key in ["block_num","par_num","line_num"]):
            continue
    # The final confirmation is inside the modal, not the sidebar.
    if word=="update" and int(r["left"])<300:
        continue
    print(int(r["left"])+int(r["width"])//2,int(r["top"])+int(r["height"])//2)
    break
else:
    sys.exit(1)
PY2
        ); then
            read -r x y <<<"$coords"
            xdotool mousemove --window "$wid" "$x" "$y" click 1
            return
        fi
    done
    cat "$out/$image.tsv"
    cat "$out/flatpak-gui.log"
    return 1
}
click_text Preparar "" flatpak-gui-prepare
click_text Actualizar todo flatpak-gui-ready
click_text Update "" flatpak-gui-confirm
for attempt in $(seq 1 45); do
    sleep 1
    if [[ $(flatpak --user info --show-commit org.ayusos.PlanApp) == "$expected" ]]; then
        magick import -window "$wid" "$out/flatpak-gui-applied.png"
        printf 'AYUSOS_FLATPAK_GRAPHICAL_EXACT_UPDATE_FIXTURE_PASS\n'
        exit 0
    fi
done
cat "$out/flatpak-gui.log"
exit 1
