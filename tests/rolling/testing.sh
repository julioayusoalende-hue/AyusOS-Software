#!/bin/bash
set -Eeuo pipefail
test -f /.dockerenv
[[ $1 =~ ^[0-9]{15,17}$ ]]
sed -i '/^\[options\]/a DisableSandboxNetwork' /etc/pacman.conf
pacman -Syu --noconfirm --needed base-devel git qt6-base qt6-declarative qt6-svg kirigami breeze-icons polkit util-linux pacman-contrib desktop-file-utils ttf-dejavu
useradd -m builder
chown builder /outputs
cd /home/builder
cp -r /src/branding/control-center center
mkdir apps stage stage/apps
chown -R builder .
sed -i "s/^pkgrel=8$/pkgrel=8.$1/" center/PKGBUILD
sed -e '/^package_ayusos-branding()/,$d' -e 's/^pkgname=(ayusos-apps ayusos-branding)/pkgname=ayusos-apps/' -e 's/^package_ayusos-apps()/package()/' -e "s/^pkgrel=1$/pkgrel=1.$1/" /src/branding/packages/PKGBUILD > apps/PKGBUILD
runuser -u builder -- bash -euo pipefail <<'BUILD'
export HOME=/home/builder PKGDEST=/outputs AYUSOS_PACKAGE_VERSION=2026.12.25.95 AYUSOS_PACKAGE_STAGE=$PWD/stage
cd stage
old=ayusos-apps-2026.12.25.95-1.517604663610001-x86_64.pkg.tar.zst
for f in "$old" "$old.sig"; do
    curl -fsSL --retry 4 "https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Rolling/910ca02ade84789579da90ae65d36c302a6de2f4/x86_64/$f" -o "$f"
done
echo "f933ab4955bea343eca4976f0b8488e9fc457e20944f2a99aba13c3d5c05dca7  $old" | sha256sum -c -
gpg --import /src/branding/packages/ayusos.asc
gpg --status-fd=1 --verify "$old.sig" "$old" | grep 'VALIDSIG .*6CE1E4751A400903E43BE89C57F5D9D9BB75A13D'
bsdtar -xf "$old" -C apps
awk -F' = ' '/^depend = /{print $2}' apps/.PKGINFO | grep -Ev '^(ayusos-branding|ayusos-control-center|libnotify|htmlq|libalpm.so)' >deps
awk -F'|' '$1=="depend"{print $2}' /candidate/packaging/runtime.tsv >>deps
sort -u deps >apps.depends
awk -F'|' '$1=="optdepend"{print $2}' /candidate/packaging/runtime.tsv >apps.optdepends
for k in replaces provides; do
    awk -F' = ' -v k="$k" '$1==k && $2!~/^cachy-update/{print $2}' apps/.PKGINFO >apps.$k
done
cd apps
test ! -e .INSTALL
unlink .PKGINFO
unlink .MTREE
unlink .BUILDINFO
find usr etc -depth \( -iname '*arch-update*' -o -iname '*cachy-update*' -o -iname '*cachyos-pi*' \) -exec rm -rf -- {} +
tar -xzf /stage/software-stage.tar.gz
bash /candidate/packaging/install-updater.sh "$PWD"
cd ../../center
makepkg --verifysource
makepkg --cleanbuild --noconfirm
cd ../apps
makepkg --cleanbuild --noconfirm
cd /outputs
sha256sum *.pkg.tar.zst >SHA256SUMS
for f in *.pkg.tar.zst; do bsdtar -xOf "$f" .PKGINFO; done >metadata
grep -Fx 'depend = ayusos-control-center>=1.0.0-8' metadata
grep -Fx 'provides = cachyos-packageinstaller=2.1.0-1' metadata
BUILD
