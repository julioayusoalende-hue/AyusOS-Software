#!/bin/bash
# Package staging only. Call before makepkg, never on a live installation.
set -euo pipefail
apps=$(realpath -e "${1:?staging}")
[[ $apps != / && ! "$apps/usr" -ef /usr && -x $apps/usr/bin/ayusos-software-tray ]]
src=$(cd "$(dirname "$0")" && pwd)
for sub in usr/bin usr/share/applications usr/lib/systemd/user usr/lib/arch-update etc/xdg/autostart; do
    [[ $(realpath -m "$apps/$sub") == "$apps/$sub" ]]
done
install -Dm755 "$src/update-compat" "$apps/usr/bin/arch-update"
ln -sfnT arch-update "$apps/usr/bin/cachy-update"
install -Dm644 "$src/ayusos-updates.desktop" "$apps/usr/share/applications/arch-update.desktop"
install -Dm644 "$src/ayusos-software-tray.desktop" "$apps/usr/share/applications/arch-update-tray.desktop"
install -Dm644 "$src/ayusos-software-tray.desktop" "$apps/etc/xdg/autostart/arch-update-tray.desktop"
# Retain filenames for existing timers, autostart exclusions and launchers.
install -Dm644 "$src/ayusos-software-check.timer" "$apps/usr/lib/systemd/user/arch-update.timer"
install -Dm644 "$src/ayusos-software-check.service" "$apps/usr/lib/systemd/user/arch-update.service"
mkdir -p "$apps/usr/lib/arch-update"
ln -sfnT ../../bin/ayusos-software-tray "$apps/usr/lib/arch-update/arch-update-tray"
install -Dm644 "$src/ayusos-migration.service" "$apps/usr/lib/systemd/user/ayusos-migration.service"
install -Dm644 "$src/ayusos-software-resume.service" "$apps/usr/lib/systemd/user/ayusos-software-resume.service"
install -Dm644 "$src/00-ayusos-software.hook" "$apps/usr/share/libalpm/hooks/00-ayusos-software.hook"
# Legacy and native timer names must resolve to one scheduler.
ln -sfnT arch-update.timer "$apps/usr/lib/systemd/user/ayusos-software-check.timer"
