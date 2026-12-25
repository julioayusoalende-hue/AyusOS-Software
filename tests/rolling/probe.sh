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
# Test consent is scoped to the single locally signed dummy upgrade.
# Print the live feed for the audit. No user's news record is written.
runuser -u tester -- /usr/bin/python3 -I /usr/lib/ayusos/software-preflight.py >/tmp/before
news=$(python - "$token" <<'CHECK'
import json,sys
r=json.load(open('/tmp/before'))
for gate in ('doctor','cache','repository_plan','flatpak_plan'):
    assert r[gate]['state']=='clear',r[gate]
assert r['repository_plan']['id']==sys.argv[1]
assert r['repository_plan']['native_config_attention']==[]
n=r['arch_news']
assert n['state'] in ('attention','clear')
for item in n.get('articles',[n]): print(item['title'],file=sys.stderr)
print(n['digest'])
CHECK
)
# Exercise an unavailable repository, preserving the signed configuration.
mv probe.db probe.disabled
if runuser -u tester -- /usr/bin/ayusos-software-plan; then exit 1; fi
mv probe.disabled probe.db
test "$(cat /opt/ayusos-test/value)" = 1
echo REAL_NETWORK_FAILURE_BLOCKED
printf '%s\n' "$news" > /probe/lab-feed
/usr/lib/ayusos/software-commit "$token" "$news" | tee /tmp/applied
python - "$token" <<'CHECK'
import sys,json
assert json.load(open('/tmp/applied')) == {'protocol':1,'id':sys.argv[1],'state':'applied'}
CHECK
test "$(cat /opt/ayusos-test/value)" = 2
pacman -Dk
if [[ $(findmnt -no FSTYPE --target /) == btrfs ]]; then
    snapper -c root list | tee /tmp/snaps
    grep -q 'post' /tmp/snaps
else
    test ! -e /.snapshots
fi
echo "REAL_SIGNED_PROBE_UPGRADED $token"

for version in 3; do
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
