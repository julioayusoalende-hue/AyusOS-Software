#!/bin/bash
# Disposable migration fixture. No publisher credentials, no exported package.
set -Eeuo pipefail
test "$(cat /etc/hostname)" = ayus-lab
grep -q 'labfs=' /proc/cmdline
systemd-detect-virt --vm
pacman -Q ayusos-apps ayusos-control-center | tee /root/stable
grep -Fx 'ayusos-apps 2026.12.25.95-1.517604663610001' /root/stable
grep -Fx 'ayusos-control-center 1.0.0-7.517604663610001' /root/stable
snapper -c root create-config /
snapper create --print-number --description stable
as_user() { runuser -u tester -- env HOME=/home/tester "$@"; }
mkdir -m755 /migration
cd /migration
mkdir incoming
tar -C incoming -xf /dev/vdc
(cd incoming && sha256sum -c SHA256SUMS)
gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Migration <migration@example.invalid>' ed25519 sign 1d
key=$(gpg --batch --with-colons --list-keys migration@example.invalid | awk -F: '$1=="fpr"&&!n++{print $10}')
gpg --export "$key" >public.gpg
pacman-key --add public.gpg
pacman-key --lsign-key "$key"
cd incoming
for f in *.pkg.tar.zst; do
    read -r name version < <(pacman -Qp "$f")
    test "$(vercmp "$version" "$(pacman -Q "$name" | cut -d' ' -f2)")" = 1
    gpg --batch --local-user "$key" --detach-sign "$f"
done
repo-add -s -k "$key" migration.db.tar.gz *.pkg.tar.zst
gpg --batch --local-user "$key" --detach-sign SHA256SUMS
cd ..
publish() (
    set -e
    flock -x 9
    cd "$1"
    test ! -e "../$2" || exit 10
    gpg --verify SHA256SUMS.sig SHA256SUMS || exit 11
    sha256sum -c SHA256SUMS || exit 12
    for f in *.pkg.tar.zst migration.db migration.files; do
        gpg --verify "$f.sig" "$f" || exit 13
    done
    cd ..
    mv -T "$1" "$2" || exit 14
    ln -s "$2" next && mv -T next current
) 9>/migration/.lock
publish incoming release
cp -a release duplicate
if publish duplicate release; then exit 1; else test "$?" = 10; fi
printf corrupt >>duplicate/migration.db
if publish duplicate other; then exit 1; else test "$?" = 13; fi
printf corrupt >>duplicate/ayusos-apps-*.pkg.tar.zst
if publish duplicate other; then exit 1; else test "$?" = 12; fi
test "$(readlink current)" = release
(cd current && sha256sum -c SHA256SUMS)
echo IMMUTABLE_SIGNED_SWITCH_PASS
sed -i '/^Include = \/etc\/pacman.d\/ayusos.conf/i[migration]\nSigLevel = PackageRequired DatabaseRequired TrustedOnly\nServer = file:///migration/current\n' /etc/pacman.conf
as_user bash -ec 'cd "$HOME"; mkdir -p .config/arch-update Documents .local/state/arch-update; printf "%s\n" NoAUR NoNotification "UpdateCheckTimeout = 120" > .config/arch-update/arch-update.conf; echo saved > Documents/user-file; echo before > .local/state/arch-update/historial; sha256sum Documents/user-file .config/arch-update/arch-update.conf .local/state/arch-update/historial > original'
pacman -Syu --noconfirm
for f in current/*.pkg.tar.zst; do
    test "$(pacman -Qp "$f")" = "$(pacman -Q "$(pacman -Qpq "$f")")"
done
snapper create --print-number --description candidate
snapper list
pacman -Dk
pacman -Q ayusos-apps
pacman -Qo /usr/lib/ayusos/software-commit
cmp /usr/bin/cachyos-pi /run/lab/stage/usr/bin/cachyos-pi
as_user bash -ec 'cd "$HOME"; sha256sum -c original'
echo SIGNED_MIGRATION_DATA_PASS
test ! -e /usr/share/arch-update/lib/check_updates.sh
test "$(readlink -f /usr/lib/arch-update/arch-update-tray)" = /usr/bin/ayusos-software-tray
echo NATIVE_PACKAGE_PASS
