#!/usr/bin/env bash
set -euo pipefail
out=$1
test "$(id -u)" != 0
export LANG=es_ES.UTF-8 LC_ALL=es_ES.UTF-8 LANGUAGE=es QT_QPA_PLATFORM=xcb QT_QUICK_BACKEND=software
export XDG_CONFIG_HOME="$out/preferences" XDG_RUNTIME_DIR="$out/runtime"
mkdir -pm700 "$XDG_CONFIG_HOME" "$XDG_RUNTIME_DIR"
cachyos-pi >"$out/descubrir.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || :' EXIT
wid=$(timeout 25 xdotool search --sync --onlyvisible --name '^AyusOS Software$'|head -1)
xdotool windowmove "$wid" 0 0
xdotool windowsize "$wid" 1240 960
for i in {1..8}; do
    sleep 2
    magick import -window "$wid" "$out/descubrir.png"
    tesseract "$out/descubrir.png" "$out/descubrir" -l spa --psm 11 2>/dev/null
    if grep -Fq 'Software para AyusOS' "$out/descubrir.txt" && grep -Fq Base "$out/descubrir.txt"; then break; fi
done
cat "$out/descubrir.txt"
xdotool mousemove --window "$wid" 890 700 click --repeat 4 5
sleep 2
magick import -window "$wid" "$out/categorias.png"
tesseract "$out/categorias.png" "$out/categorias" -l spa --psm 11 2>/dev/null
cat "$out/categorias.txt"
if grep -Ei 'Software para CachyOS|Browsers' "$out/"{categorias,descubrir}.txt; then exit 1; fi
test -s "$out/descubrir.png"
