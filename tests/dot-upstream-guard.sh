#!/bin/bash
# Test only; modifies a disposable CI container, never the host or a published index.
set -Eeuo pipefail
test "$GITHUB_ACTIONS" = true
test "$GITHUB_REF" = refs/heads/ci/dot-upstream-guard-1ab1521
test -f /.dockerenv
cd "$GITHUB_WORKSPACE/candidate"
cat > /tmp/expected-apps.sha256 <<'SUMS'
d2706d195604b5125ede3dbddae27023bd7380aba088feaa216b3dfaeecce514  ayusos-apps-2026.12.26.3-2.520218000490001-x86_64.pkg.tar.zst
c997a864bc01da799d6f388568234fc40ce8ed69c6beb0f011a78f3ac916e50d  ayusos-control-center-1.0.0-9.520218000490001-x86_64.pkg.tar.zst
SUMS
cmp SHA256SUMS /tmp/expected-apps.sha256
sha256sum -c /tmp/expected-apps.sha256
root=$(mktemp -d)
chmod 755 "$root"
install -d "$root/candidate" "$root/future"
export GNUPGHOME="$root/ephemeral"
mkdir -m700 "$GNUPGHOME"
trap 'rm -rf -- "$root"' EXIT
cp -- *.pkg.tar.zst "$root/candidate/"
# Production public key only; no secret access.
curl -fsSL --retry 3 'https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Linux/a6930227824adbe62e987452a10f3b6b26b524f2/branding/packages/ayusos.asc' -o "$root/ayusos.asc"
official=6CE1E4751A400903E43BE89C57F5D9D9BB75A13D
test "$(gpg --show-keys --with-colons "$root/ayusos.asc" | awk -F: '$1=="fpr"&&!n++{print $10}')" = "$official"
pacman-key --add "$root/ayusos.asc"
pacman-key --lsign-key "$official"
# Consume the exact public signed repository via Git objects, avoiding transient raw HTTP 503s.
git init -q "$root/public"
git -C "$root/public" fetch -q --depth 1 https://github.com/julioayusoalende-hue/AyusOS-Rolling.git b99b5aa77ec118379e7b40af91f58c89c949ea85
test "$(git -C "$root/public" rev-parse FETCH_HEAD:x86_64)" = db96d6f288ec1119a4d4e2aeff3abe904de866c4
git -C "$root/public" archive FETCH_HEAD x86_64 | tar -xf - -C "$root"
(cd "$root/x86_64"; sha256sum -c five.sha256)
gpg --batch --pinentry-mode loopback --passphrase '' --quick-gen-key 'Disposable upstream fixture <fixture@example.invalid>' ed25519 sign 1d
key=$(gpg --batch --with-colons --list-secret-keys fixture@example.invalid | awk -F: '$1=="fpr"&&!n++{print $10}')
gpg --export "$key" > "$root/lab.gpg"
pacman-key --add "$root/lab.gpg"
pacman-key --lsign-key "$key"
(
  cd "$root/candidate"
  for f in *.pkg.tar.zst; do gpg --batch -u "$key" --detach-sign "$f"; done
  repo-add -s -k "$key" migration.db.tar.gz *.pkg.tar.zst
)
# Place both signed AyusOS repos and simulated upstream before real upstream.
# No change to stable/production configuration: this is a CI container only.
awk -v root="$root" '
  !done && /^\[[^]]+\]$/ && $0!="[options]" {
    print "[migration]\nSigLevel = PackageRequired DatabaseRequired TrustedOnly\nServer = file://" root "/candidate\n"
    print "[ayusos-testing]\nSigLevel = PackageRequired DatabaseRequired TrustedOnly\nServer = file://" root "/x86_64\n"
    done=1
  } {print}
  END { if (!done) exit 1 }
' /etc/pacman.conf > "$root/pacman.conf"
cp "$root/pacman.conf" /etc/pacman.conf
pacman -Syu --noconfirm migration/ayusos-apps migration/ayusos-control-center ayusos-testing/ayusos-branding
pacman -Q ayusos-apps ayusos-control-center ayusos-branding
test "$(pacman -Q ayusos-apps)" = 'ayusos-apps 2026.12.26.3-2.520218000490001'
test "$(pacman -Q ayusos-control-center)" = 'ayusos-control-center 1.0.0-9.520218000490001'
echo '13d85b18b3ed49d10f15c95ff5dca691657a385bd9f1b5cd2ffc3bd6a539351e  /var/cache/pacman/pkg/ayusos-branding-2026.12.26.3-1.519526620440001-x86_64.pkg.tar.zst' | sha256sum -c -
pacman -Qi ayusos-apps | grep -F 'cachyos-packageinstaller=2.1.0-1'
for file in /usr/bin/{cachyos-pi,ayusos-software-tray,ayusos-software-plan,ayusos-flatpak-plan} /usr/lib/ayusos/software-commit; do
  libraries=$(ldd "$file")
  if grep -F 'not found' <<<"$libraries"; then exit 1; fi
done
sha256sum /usr/bin/cachyos-pi /usr/lib/ayusos/software-restart > "$root/binaries"
useradd -m fixturebuilder
install -d -o fixturebuilder /home/fixturebuilder/lab
new() {
  local package=$1 version=$2 meta=$3
  cat > /home/fixturebuilder/lab/PKGBUILD <<PKG
pkgname=$package
pkgver=$version
pkgrel=1
arch=(any)
license=(MIT)
$meta
package() { install -Dm644 /etc/hostname "\$pkgdir/opt/$package"; }
PKG
  (cd /home/fixturebuilder/lab; runuser -u fixturebuilder -- makepkg --nodeps --cleanbuild --force --noconfirm)
  cp "/home/fixturebuilder/lab/$package-$version-1-any.pkg.tar.zst" "$root/future/"
  (cd "$root/future"; gpg --batch -u "$key" --detach-sign "$package-$version-1-any.pkg.tar.zst"; repo-add -s -k "$key" future.db.tar.gz "$package-$version-1-any.pkg.tar.zst")
}
new lab-security 1 ''
new lab-consumer 1 "depends=('cachyos-packageinstaller>=2.1.0-1')"
sed -i '/^\[ayusos-testing\]$/i[future]\nSigLevel = PackageRequired DatabaseRequired TrustedOnly\nServer = file://'"$root"'/future\n' /etc/pacman.conf
pacman -Syu --noconfirm future/lab-security future/lab-consumer
new cachyos-packageinstaller 99.0.0 ''
new cachy-update 99.0.0 ''
new lab-security 2 ''
pacman -Syu --noconfirm
test "$(pacman -Q lab-security)" = 'lab-security 2-1'
test "$(pacman -Q ayusos-apps)" = 'ayusos-apps 2026.12.26.3-2.520218000490001'
if pacman -Qq | grep -Ex 'cachyos-packageinstaller|cachy-update'; then exit 1; fi
sha256sum -c "$root/binaries"
echo UPSTREAM_MAJOR_NOT_SELECTED_AND_ORDINARY_UPDATE_PASS
new lab-consumer 2 "depends=('cachyos-packageinstaller>=99' 'cachy-update>=99')"
new lab-security 3 ''
if pacman -Syu --noconfirm >"$root/blocked.log" 2>&1; then
  cat "$root/blocked.log"; echo UNEXPECTED_MAJOR_REPLACEMENT; exit 1
fi
cat "$root/blocked.log"
grep -Ei 'cachyos-packageinstaller|cachy-update' "$root/blocked.log"
grep -Ei 'conflicting dependencies|could not satisfy dependenc|are in conflict|unable to satisfy dependenc|breaks dependency' "$root/blocked.log"
test "$(pacman -Q lab-security)" = 'lab-security 2-1'
test "$(pacman -Q lab-consumer)" = 'lab-consumer 1-1'
test "$(pacman -Q ayusos-apps)" = 'ayusos-apps 2026.12.26.3-2.520218000490001'
if pacman -Qq | grep -Ex 'cachyos-packageinstaller|cachy-update'; then exit 1; fi
sha256sum -c "$root/binaries"
pacman -Dk
echo FUTURE_MAJOR_DENIED_WITHOUT_PARTIAL_UPGRADE
# Test the exact proposed pre-transaction guard separately from the already
# validated candidate packages, in a stronger synthetic replacement scenario.
install -d /usr/share/libalpm/hooks
curl -fsSL --retry 3 'https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Software/f0b458607a0f92209b80ec54aeb07c69aeac2fa0/packaging/00-ayusos-software.hook' -o "$root/upstream.hook"
printf '%s  %s\n' 5f1b0a1fb921d3b3637af9eff1e4ccb5614674d4200b4e5482011eb9b8e2e968 "$root/upstream.hook" | sha256sum -c -
install -m644 "$root/upstream.hook" /usr/share/libalpm/hooks/00-ayusos-software.hook
new cachyos-packageinstaller 99.1.0 "replaces=('ayusos-apps')"
# Even if a user mistakenly accepts the conflict dialogue in this disposable
# fixture, the pre-transaction guard must fail before removing AyusOS.
if printf 'y\ny\ny\n' | pacman -Syu >"$root/replacement.log" 2>&1; then
  cat "$root/replacement.log"; echo UNEXPECTED_REPLACEMENT; exit 1
fi
cat "$root/replacement.log"
grep -F 'Conflicto con AyusOS Software.' "$root/replacement.log"
grep -Ei 'transaction hooks|failed to commit transaction|failed to run transaction' "$root/replacement.log"
test "$(pacman -Q lab-security)" = 'lab-security 2-1'
test "$(pacman -Q lab-consumer)" = 'lab-consumer 1-1'
test "$(pacman -Q ayusos-apps)" = 'ayusos-apps 2026.12.26.3-2.520218000490001'
if pacman -Qq | grep -Ex 'cachyos-packageinstaller|cachy-update'; then exit 1; fi
sha256sum -c "$root/binaries"
pacman -Dk
echo PROPOSED_HOOK_BLOCKS_EXPLICIT_REPLACEMENT
