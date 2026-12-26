set -euo pipefail
test -e /.dockerenv
suffix=$1
sed -i '/^\[options\]/a DisableSandboxNetwork' /etc/pacman.conf
pacman -Syu --needed --noconfirm base-devel python
pacman -S --needed --noconfirm qt6-base qt6-declarative qt6-svg kirigami breeze-icons polkit util-linux pacman-contrib desktop-file-utils ttf-dejavu python-gobject
useradd -m builder
cp -r /linux/branding/control-center /home/builder/center
sed -i "s/^pkgrel=9$/pkgrel=9.$suffix/" /home/builder/center/PKGBUILD
chown -R builder /home/builder/center /packages
(cd /home/builder/center && runuser -u builder -- env PKGDEST=/packages makepkg --cleanbuild --noconfirm)
cd /home/builder
pkg=ayusos-apps-2026.12.26.3-1.519526620440001-x86_64.pkg.tar.zst
curl -fsSLO --retry 3 "https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Rolling/b99b5aa77ec118379e7b40af91f58c89c949ea85/x86_64/$pkg"
echo "7a184a376d40d76d27815397531ae6678839b85be1c51126e39b7fdf2ac38462  $pkg" | sha256sum -c
mkdir base
cp /packaging/ayusos-apps.install .
bsdtar -C base -xf "$pkg"
install -Dm644 /packaging/ayusos-migration.service base/usr/lib/systemd/user/ayusos-migration.service
tar -C base -xzf /stage/software-stage.tar.gz usr/bin/cachyos-pi usr/bin/ayusos-software-tray usr/lib/ayusos/software-restart usr/lib/ayusos/software-execute.py usr/lib/ayusos/software-schedule
install -m755 /scripts-src/restart.py base/usr/lib/ayusos/software-restart
install -m755 /scripts-src/schedule.py base/usr/lib/ayusos/software-schedule
install -m644 /packaging/version.tsv base/usr/share/ayusos-software/build/version.tsv
install -m644 /packaging/ayusos-software-check.service base/usr/lib/systemd/user/
bash /packaging/install-updater.sh base
bsdtar -C base -xf "$pkg" etc/xdg/autostart/arch-update-tray.desktop usr/share/applications/arch-update.desktop usr/share/applications/arch-update-tray.desktop
for file in /packaging/{install-updater.sh,ayusos-software-check.*}; do install -m644 "$file" base/usr/share/ayusos-software/; done
test -x base/usr/lib/ayusos/software-schedule
grep -Fxq "compatible-upstream|2.1.0-1" base/usr/share/ayusos-software/build/version.tsv
python - "$suffix" >PKGBUILD <<'PY'
import sys,shlex
print(f"""pkgname=ayusos-apps
pkgver=2026.12.26.3
install=ayusos-apps.install
pkgrel=2.{sys.argv[1]}
arch=(x86_64)
license=(GPL-3.0-or-later)
options=(!debug !strip)
pkgdesc='AyusOS Software · prueba aislada'
package() {{ cp -a --no-preserve=ownership "$startdir/base/usr" "$pkgdir/"; if test -d "$startdir/base/etc"; then cp -a --no-preserve=ownership "$startdir/base/etc" "$pkgdir/"; fi; }}
""")
for line in open('base/.PKGINFO'):
    key,_,value=line.strip().partition(' = ')
    target={'depend':'depends','optdepend':'optdepends','provides':'provides','conflict':'conflicts','replaces':'replaces','backup':'backup'}.get(key)
    if value=='ayusos-control-center>=1.0.0-8': value='ayusos-control-center>=1.0.0-9'
    if target: print(target+'+=('+shlex.quote(value)+')')
PY
chown builder /packages
runuser -u builder -- env PKGDEST=/packages makepkg --nodeps --noconfirm
