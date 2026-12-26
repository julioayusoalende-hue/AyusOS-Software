#!/bin/bash
set -Eeuo pipefail
systemd-detect-virt --vm
test "$(cat /etc/hostname)" = ayus-lab
cd /probe
key=$(gpg --batch --with-colons --list-keys test@example.invalid | awk -F: '$1=="fpr"&&!n++{print $10}')
mkdir future
cd future
new(){
    local package=$1 version=$2 meta=$3
    cat >/home/tester/probe/PKGBUILD <<PKG
pkgname=$package
pkgver=$version
pkgrel=1
arch=(any)
license=(MIT)
$meta
package() { install -Dm644 /etc/hostname "\$pkgdir/opt/$package"; }
PKG
    (cd /home/tester/probe; runuser -u tester -- makepkg --nodeps --cleanbuild --noconfirm)
    f=$package-$version-1-any.pkg.tar.zst
    cp "/home/tester/probe/$f" .
    gpg --batch -u "$key" --detach-sign "$f"
    repo-add -s -k "$key" future.db.tar.gz "$f"
}
sha256sum /usr/bin/cachyos-pi /usr/lib/ayusos/software-restart >/tmp/binaries
for f in /usr/bin/{cachyos-pi,ayusos-software-tray,ayusos-software-plan,ayusos-flatpak-plan} /usr/lib/ayusos/software-commit; do
    libraries=$(ldd "$f")
    if grep -F 'not found' <<<"$libraries"; then exit 1; fi
done
pacman -Qi ayusos-apps | grep -F 'cachyos-packageinstaller=2.1.0-1'
cat >>/etc/pacman.conf <<'CONF'
[future]
SigLevel = PackageRequired DatabaseRequired TrustedOnly
Server = file:///probe/future
CONF
new lab-security 1 ''
new lab-consumer 1 "depends=('cachyos-packageinstaller>=2.1.0-1')"
pacman -Syu --noconfirm lab-security lab-consumer
new cachyos-packageinstaller 99 ''
new cachy-update 99 ''
new lab-security 2 ''
pacman -Syu --noconfirm
pacman -Q lab-security | grep '2-1'
sha256sum -c /tmp/binaries
new lab-consumer 2 "depends=('cachyos-packageinstaller>=99' 'cachy-update>=99')"
new lab-security 3 ''
if pacman -Syu --noconfirm; then exit 1; fi
pacman -Q lab-security | grep '2-1'
pacman -Q lab-consumer | grep '1-1'
if pacman -Qq | grep -Ex 'cachyos-packageinstaller|cachy-update'; then exit 1; fi
sha256sum -c /tmp/binaries
pacman -Dk
sed -i '/^\[future\]/,$d' /etc/pacman.conf
echo FUTURE_MAJOR_DENIED
