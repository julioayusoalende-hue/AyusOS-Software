#!/bin/bash
# Only the two generated recipes below. No network recipe or source downloads.
set -Eeuo pipefail
test "$(id -un)" = tester
test "$(cat /etc/hostname)" = ayus-lab
grep -q labfs= /proc/cmdline
agent_pid=$1
helper=$(pacman -Qlq ayusos-apps | grep '/cachyos-pi-helper$')
test -x "$helper"
mkdir "$HOME/local-recipes"
cd "$HOME/local-recipes"
for name in lab-lib lab-app; do
    mkdir "$name"
    (
        cd "$name"
        cat >PKGBUILD <<PKG
pkgname=$name
pkgver=1
pkgrel=1
arch=(any)
license=(MIT)
package() {
    install -d "\$pkgdir/opt/recipes"
    echo "$name" >"\$pkgdir/opt/recipes/$name"
}
PKG
        if [[ $name = lab-app ]]; then echo "depends=('lab-lib=1-1')" >>PKGBUILD; fi
        makepkg --printsrcinfo >.SRCINFO
        git init -q
        git add PKGBUILD .SRCINFO
        git -c user.name=Fixture -c user.email=test@example.invalid commit -qm reviewed
        git rev-parse HEAD
    )
done
sha256sum lab-{lib,app}/{PKGBUILD,.SRCINFO} >reviewed
echo '# modified' >>lab-app/PKGBUILD
if sha256sum --status -c reviewed; then exit 1; fi
git -C lab-app restore PKGBUILD
sha256sum -c reviewed
timeout 90s paru -B -i --noconfirm --nosudoloop --sudo pkexec --sudoflags "$helper" --mode=pkgbuilds \
    --aururl http://127.0.0.1:1 --aurrpcurl http://127.0.0.1:1/rpc "$PWD/lab-lib" "$PWD/lab-app" >build.log 2>&1 &
pid=$!
trap 'tail -45 build.log' EXIT
submitted=0
while kill -0 "$pid" 2>/dev/null; do
    sleep 1
    auth=$(xdotool search --onlyvisible --all --pid "$agent_pid" --name 'Authenticate|Authentication' | head -1 || true)
    [[ -n $auth ]] || continue
    if ((submitted)); then continue; fi
    test "$(xdotool getwindowpid "$auth")" = "$agent_pid"
    xdotool windowfocus --sync "$auth"
    sleep 1
    test "$(xdotool getwindowfocus)" = "$auth"
    xdotool type --file /run/flat-test/credential
    xdotool key Return
    submitted=1
done
wait "$pid"
for name in lab-lib lab-app; do
    test "$(pacman -Q "$name")" = "$name 1-1"
    test "$(cat /opt/recipes/"$name")" = "$name"
done
echo "PARU_DEPENDENCY_PASS prompts=$submitted"
