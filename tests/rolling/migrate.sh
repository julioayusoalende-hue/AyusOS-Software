#!/bin/bash
# Disposable migration fixture. No publisher credentials, no exported package.
set -Eeuo pipefail
test "$(cat /etc/hostname)" = ayus-lab
grep -q 'labfs=' /proc/cmdline
systemd-detect-virt --vm
cd /var/tmp
version=$(pacman -Q ayusos-apps | cut -d' ' -f2)
[[ $version =~ ^[0-9.]+-[0-9.]+$ ]]
pacman -Sw --noconfirm ayusos/ayusos-apps
old=/var/cache/pacman/pkg/ayusos-apps-$version-x86_64.pkg.tar.zst
test -s "$old"
mkdir -m755 /migration
install -d -o tester -g tester /home/tester/migrate
cd /home/tester/migrate
as_user() { runuser -u tester -- env HOME=/home/tester "$@"; }
as_user mkdir payload
as_user bsdtar -xf "$old" -C payload
test ! -e payload/.INSTALL
test ! -e payload/.CHANGELOG
# Preserve the other bundled programs and all original dependency metadata.
python - "$version" <<'PY'
import sys,shlex
from pathlib import Path
import collections
fields=collections.defaultdict(list)
for line in Path('payload/.PKGINFO').read_text().splitlines():
    if ' = ' in line:
        key,val=line.split(' = ',1)
        fields[key].append(val)
assert fields['pkgname']==['ayusos-apps'] and fields['pkgver']==[sys.argv[1]]
ver,rel=sys.argv[1].rsplit('-',1)
fields['depend'] += ['pacman-contrib','python','qt6-base','qt6-declarative','qt6-svg','polkit','appstream-qt']
with open('PKGBUILD','w') as f:
    print(f"pkgname=ayusos-apps\npkgver={ver}.99\npkgrel=1\narch=(x86_64)\noptions=(!strip !debug)\npkgdesc='Local migration fixture'",file=f)
    for key in ('depend','optdepend','provides','conflict','replaces','license','backup'):
        name=key+'s' if key in ('depend','optdepend','conflict') else key
        print(name+'=('+shlex.join(list(dict.fromkeys(fields[key])))+')',file=f)
    print('package() { cp -a --no-preserve=ownership "$startdir/payload/." "$pkgdir/"; }',file=f)
PY
unlink payload/.PKGINFO
unlink payload/.MTREE
unlink payload/.BUILDINFO
cp -a /run/lab/stage/usr/. payload/usr/
tray=payload/usr/share/applications/arch-update.desktop
sed -i '/^\[Desktop Entry\]$/,/^\[/ { s|^Exec=.*|Exec=/usr/bin/cachyos-pi --updates|; s|^Terminal=.*|Terminal=false|; }' "$tray"
grep -Fxq 'Exec=/usr/bin/cachyos-pi --updates' "$tray"
file=payload/usr/share/arch-update/lib/check_updates.sh
test "$(grep -c 'flatpak remote-ls --updates --cached --columns=' "$file")" = 2
sed -i 's/flatpak remote-ls --updates --cached --columns=/flatpak remote-ls --updates --columns=/g' "$file"
as_user makepkg --cleanbuild --noconfirm
cp ayusos-apps-*.pkg.tar.zst /migration/
cd /migration
gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Migration <migration@example.invalid>' ed25519 sign 1d
key=$(gpg --batch --with-colons --list-keys migration@example.invalid | awk -F: '$1=="fpr"&&!n++{print $10}')
gpg --export "$key" >public.gpg
pacman-key --add public.gpg
pacman-key --lsign-key "$key"
gpg --batch --local-user "$key" --detach-sign ayusos-apps-*.pkg.tar.zst
repo-add -s -k "$key" migration.db.tar.gz ayusos-apps-*.pkg.tar.zst
sed -i '/^Include = \/etc\/pacman.d\/ayusos.conf/i[migration]\nSigLevel = PackageRequired DatabaseRequired TrustedOnly\nServer = file:///migration\n' /etc/pacman.conf
as_user bash -ec 'cd "$HOME"; mkdir -p .config/arch-update Documents .local/state/arch-update; echo NoNotification > .config/arch-update/arch-update.conf; echo saved > Documents/user-file; echo before > .local/state/arch-update/historial; sha256sum Documents/user-file .config/arch-update/arch-update.conf .local/state/arch-update/historial > original'
pacman -Syu --noconfirm migration/ayusos-apps
pacman -Dk
pacman -Q ayusos-apps
pacman -Qo /usr/lib/ayusos/software-commit
cmp /usr/bin/cachyos-pi /run/lab/stage/usr/bin/cachyos-pi
as_user bash -ec 'cd "$HOME"; sha256sum -c original'
echo SIGNED_MIGRATION_DATA_PASS
