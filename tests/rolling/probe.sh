#!/bin/bash
# Disposable guest only. Sign two versions with a fresh, guest-only key.
set -Eeuox pipefail
grep -q 'labfs=' /proc/cmdline
systemd-detect-virt --vm
test "$(cat /etc/hostname)" = ayus-lab
mkdir /probe
cd /probe
install -d -o tester -g tester /home/tester/probe
gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Guest test <test@example.invalid>' ed25519 sign 1d
key=$(gpg --batch --with-colons --list-keys test@example.invalid | awk -F: '$1=="fpr"&&!n++{print $10}')
gpg --export "$key" >public.gpg
pacman-key --add public.gpg
pacman-key --lsign-key "$key"
cat >>/etc/pacman.conf <<'CONF'

[probe]
SigLevel = PackageRequired DatabaseRequired TrustedOnly
Server = file:///probe
CONF
for version in 1 2; do
    cat >/home/tester/probe/PKGBUILD <<PKG
pkgname=ayusos-software-probe
pkgver=$version
pkgrel=1
arch=(any)
license=(MIT)
package() {
    install -d "\$pkgdir/opt/ayusos-test"
    echo '$version' >"\$pkgdir/opt/ayusos-test/value"
}
PKG
    (cd /home/tester/probe; runuser -u tester -- env HOME=/home/tester makepkg --cleanbuild --noconfirm)
    archive=ayusos-software-probe-$version-1-any.pkg.tar.zst
    cp /home/tester/probe/"$archive" .
    gpg --batch --detach-sign "$archive"
    repo-add -s -k "$key" probe.db.tar.gz "$archive"
    if [[ $version == 1 ]]; then pacman -Syu --noconfirm ayusos-software-probe; fi
done
test "$(cat /opt/ayusos-test/value)" = 1
runuser -u tester -- /usr/bin/ayusos-software-plan >/tmp/proposal
token=$(python - <<'PY'
import json
r=json.load(open('/tmp/proposal'))
assert r["state"]=="ready" and [x[0] for x in r["plan"][3]]==["ayusos-software-probe"], r.get('reason')
print(r["id"])
PY
)
echo 'REAL_SIGNED_PROBE_PREVIEW'
# Never mark remote notices read in a headless test. Verify the real
# transaction through Pacman and keep the GUI gate for an attended test.
pacman -Syu --noconfirm
test "$(cat /opt/ayusos-test/value)" = 2
pacman -Dk
if [[ $(findmnt -no FSTYPE --target /) == btrfs ]]; then
    snapper -c root list | tee /tmp/snaps
    grep -q 'post' /tmp/snaps
else
    test ! -e /.snapshots
fi
echo "REAL_SIGNED_PROBE_UPGRADED $token"
