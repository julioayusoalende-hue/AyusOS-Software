#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Disposable GitHub Arch container only. Validate the actual read-only plan
# exporter against a locally signed repository, not a mock of libalpm.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && $(id -u) == 0 ]]
out=$(realpath -- "${1:?Indica dónde guardar resultados de prueba}")
test -x /usr/bin/ayusos-software-plan
test -d /home/ayus-test
root=$(mktemp -d /tmp/ayusos-plan-fixture.XXXXXX)
chmod 755 "$root"
cp -a /etc/pacman.conf "$root/pacman.conf.original"
lock=/var/lib/pacman/db.lck
owned_lock=false
cleanup() {
    if [[ $owned_lock == true ]]; then rm -f -- "$lock"; fi
    cp -a "$root/pacman.conf.original" /etc/pacman.conf
    rm -rf -- "$root"
}
trap cleanup EXIT
mkdir -p "$root/repo"
install -d -o ayus-test -g ayus-test "$root/build"
export GNUPGHOME="$root/gnupg"
install -d -m 700 "$GNUPGHOME"
gpg --batch --passphrase '' --quick-generate-key 'AyusOS disposable plan test' ed25519 sign 0
fingerprint=$(gpg --batch --with-colons --list-secret-keys | awk -F: '$1=="fpr" {print $10;exit}')
[[ $fingerprint =~ ^[0-9A-F]{40}$ ]]
gpg --batch --armor --export "$fingerprint" > "$root/lab-key.asc"
pacman-key --init
pacman-key --add "$root/lab-key.asc"
pacman-key --lsign-key "$fingerprint"

cat > /etc/pacman.conf <<CONF
[options]
Architecture = auto
SigLevel = Required DatabaseOptional
DisableSandboxNetwork
[ayus-plan-lab]
Server = file://$root/repo
CONF
build() {
    local version=$1
    rm -rf -- "$root/build/src" "$root/build/pkg"
    cat > "$root/build/PKGBUILD" <<PKG
pkgname=ayus-plan-test-fixture
pkgver=$version
pkgrel=1
pkgdesc='Disposable repository-plan test'
arch=('any')
license=('GPL-3.0-or-later')
package() {
    install -d "\$pkgdir/usr/share/ayus-plan-test-fixture"
    printf '%s\\n' '$version' > "\$pkgdir/usr/share/ayus-plan-test-fixture/value"
}
PKG
    chown ayus-test:ayus-test "$root/build/PKGBUILD"
    (cd "$root/build" && runuser -u ayus-test -- env HOME=/home/ayus-test makepkg --noconfirm --cleanbuild)
    local file="$root/build/ayus-plan-test-fixture-$version-1-any.pkg.tar.zst"
    test -f "$file"
    install -m644 "$file" "$root/repo/"
    gpg --batch --local-user "$fingerprint" --detach-sign "$root/repo/${file##*/}"
    repo-add "$root/repo/ayus-plan-lab.db.tar.gz" "$root/repo/${file##*/}"
}
build 1.0
pacman -Syy --noconfirm ayus-plan-test-fixture
test "$(pacman -Q ayus-plan-test-fixture)" == 'ayus-plan-test-fixture 1.0-1'
build 2.0
hash=$(sha256sum "$root/repo/ayus-plan-test-fixture-2.0-1-any.pkg.tar.zst" | awk '{print $1}')
# Preserve the real installed inventory and file content: preview must never mutate them.
pacman -Q > "$root/before"
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-plan.json"
python - "$out/repo-plan.json" "$hash" <<'PY'
import json,sys
report=json.load(open(sys.argv[1]))
assert report["state"] == "ready", report
assert report["needs_attention"] is False, report
assert len(report["id"]) == 64
assert report["plan"][3] == [["ayus-plan-test-fixture","1.0-1","2.0-1","ayus-plan-lab","any",sys.argv[2]]], report
assert report["plan"][4] == [], report
PY
pacman -Q > "$root/after"
cmp "$root/before" "$root/after"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" == '1.0'
[[ ! -e "$lock" && ! -L "$lock" ]]
# A live database lock means stop, never clear it or present stale results.
( set -o noclobber; printf 'ayus-plan-lab\n' > "$lock" )
owned_lock=true
set +e
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-plan-locked.json"
rc=$?
set -e
test "$rc" -eq 5
grep -Fq '"reason":"system-unavailable"' "$out/repo-plan-locked.json"
grep -Fxq 'ayus-plan-lab' "$lock"
rm -f -- "$lock"
owned_lock=false
printf 'AYUSOS_REAL_SIGNED_REPO_PLAN_NO_MUTATIONS_PASS\n'
