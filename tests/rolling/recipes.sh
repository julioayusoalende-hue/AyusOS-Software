#!/bin/bash
set -Eeuo pipefail
test "$(cat /etc/hostname)" = ayus-lab
grep -qw labfs=ext4 /proc/cmdline
mkdir /opt/fixture
cd /opt/fixture
chmod 755 /opt/fixture
tar xf /dev/vdc
sha256sum -c SHA256SUMS
install -d -o tester -g tester /home/tester/recipes
install -m644 /root/local-rpc.py /opt/fixture/
cd /home/tester/recipes
runuser -u tester -- bash -e <<'RECIPE'
mkdir -p ~/.config/CachyOS ~/.config/pacman
printf '[aur]\nenabled=true\n' >~/.config/CachyOS/cachyos-pi.conf
gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Disposable recipes <recipes@example.invalid>' ed25519 sign 1d
gpg --export recipes@example.invalid >public.gpg
key=$(gpg --batch --with-colons --list-keys recipes@example.invalid | awk -F: '$1=="fpr"&&!n++{print $10}')
printf 'GPGKEY=%s\nBUILDENV+=(sign)\n' "$key" >~/.config/pacman/makepkg.conf
for name in lab-lib lab-app; do
    mkdir "$name"
    (
      cd "$name"
      git init -q
      for v in 1 2; do
        cat >PKGBUILD <<PKG
pkgname=$name
pkgver=$v
pkgrel=1
arch=(any)
license=(MIT)
package() {
  install -d "\$pkgdir/opt/recipes"
  echo "$v" >"\$pkgdir/opt/recipes/$name"
}
PKG
        if [[ $name == lab-app && $v == 2 ]]; then echo "depends=('lab-lib=2-1')" >>PKGBUILD; fi
        makepkg --printsrcinfo >.SRCINFO
        git add PKGBUILD .SRCINFO
        git -c user.name=Fixture -c user.email=test@example.invalid commit -qm "reviewed $v"
        if [[ $v == 1 ]]; then makepkg --sign --noconfirm; fi
      done
      git rev-parse HEAD
      sha256sum PKGBUILD .SRCINFO
      git clone --bare . "../$name.git"
    )
done
RECIPE
key=$(gpg --batch --with-colons --show-keys public.gpg | awk -F: '$1=="fpr"&&!n++{print $10}')
pacman-key --add public.gpg
pacman-key --lsign-key "$key"
pacman -U --noconfirm lab-{app,lib}/*.pkg.tar.zst
for name in lab-lib lab-app; do
    test "$(cat /opt/recipes/$name)" = 1
    cp -r "$name.git" /opt/fixture/
    chmod -R a+rX "/opt/fixture/$name.git"
done
cd /opt/fixture
chmod 755 /opt/fixture
runuser -u nobody -- python3 -u local-rpc.py &
sleep 1
runuser -u tester -- git clone -q http://127.0.0.1:18888/lab-app.git /home/tester/test-clone
cmp /home/tester/test-clone/PKGBUILD /home/tester/recipes/lab-app/PKGBUILD
curl -fsS 'http://127.0.0.1:18888/rpc/v5/info?arg%5B%5D=lab-app'
