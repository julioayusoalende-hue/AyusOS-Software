#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Stage the fork's own CMake installation for packaging by AyusOS.
# No package install, no root, no upstream package archive.
set -euo pipefail

src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
build=$(realpath -- "${1:?Indica el directorio compilado}")
out=$(realpath -m -- "${2:?Indica un directorio de staging nuevo}")
[[ ! -e "$out" ]] || { echo "El staging debe ser nuevo y estar vacío: $out" >&2; exit 1; }
[[ -f "$build/CMakeCache.txt" ]] || { echo "Falta la configuración de CMake." >&2; exit 1; }
grep -Eq '^CMAKE_INSTALL_PREFIX:(PATH|STRING|UNINITIALIZED)=/usr$' "$build/CMakeCache.txt" || { echo 'CMake debe instalar en /usr.' >&2; exit 1; }
grep -Eq '^CMAKE_INSTALL_LIBDIR:(PATH|STRING|UNINITIALIZED)=lib$' "$build/CMakeCache.txt" || { echo 'CMake debe instalar las bibliotecas en /usr/lib.' >&2; exit 1; }
umask 022
mkdir -p -- "$out"
DESTDIR="$out" cmake --install "$build"
for program in usr/lib/ayusos/software-schedule usr/lib/ayusos/software-operation.py usr/lib/ayusos/software-restart usr/bin/ayusos-software-tray usr/lib/ayusos/software-check.py usr/lib/ayusos/software-review.py usr/lib/ayusos/software-execute.py usr/lib/ayusos/software-commit usr/bin/cachyos-pi usr/bin/cachyos-pi-scan usr/bin/ayusos-software-plan usr/bin/ayusos-flatpak-plan usr/lib/cachyos-pi/cachyos-pi-helper usr/lib/ayusos/software-update-status.py usr/lib/ayusos/software-preflight.py usr/lib/ayusos/software-postflight.py; do
    test -f "$out/$program" && test -x "$out/$program"
done
test -f "$out/usr/share/polkit-1/actions/org.cachyos.cachyos-pi.policy"
test -f "$out/usr/share/polkit-1/actions/org.ayusos.software.policy"
test -f "$out/usr/share/metainfo/org.cachyos.cachyos-pi.metainfo.xml"
test -f "$out/usr/share/licenses/ayusos-software/LICENSE"
test -f "$out/usr/share/licenses/ayusos-software/THIRD-PARTY.md"
cmp -- "$src/packaging/source-pins.tsv" "$out/usr/share/ayusos-software/build/source-pins.tsv"
cmp -- "$src/packaging/version.tsv" "$out/usr/share/ayusos-software/build/version.tsv"
test -f "$out/usr/share/icons/hicolor/scalable/apps/ayusos-software.svg"
grep -Fxq 'Name=AyusOS Software' "$out/usr/share/applications/cachyos-pi.desktop"
grep -Fxq 'Exec=/usr/bin/cachyos-pi --updates' "$out/usr/share/applications/cachyos-pi.desktop"
grep -Fxq 'Icon=ayusos-software' "$out/usr/share/applications/cachyos-pi.desktop"
cmp -- "$src/icons/ayusos-software.svg" "$out/usr/share/icons/hicolor/scalable/apps/ayusos-software.svg"
cmp -- "$src/icons/cachyos-pi.png" "$out/usr/share/icons/hicolor/256x256/apps/cachyos-pi.png"
cmp -- "$src/tools/ayusos/gui_status.py" "$out/usr/lib/ayusos/software-update-status.py"
cmp -- "$src/tools/ayusos/preflight.py" "$out/usr/lib/ayusos/software-preflight.py"
cmp -- "$src/tools/ayusos/postflight.py" "$out/usr/lib/ayusos/software-postflight.py"
# Packaging metadata deliberately emitted outside the filesystem image.
install -m644 -- "$src/packaging/runtime.tsv" "$out.runtime.tsv"
install -m644 -- "$src/packaging/version.tsv" "$out.version.tsv"
printf 'AYUSOS_SOFTWARE_OWN_STAGE_OK\n'
