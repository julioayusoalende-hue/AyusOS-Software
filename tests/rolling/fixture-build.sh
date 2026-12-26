#!/bin/bash
set -euo pipefail
test -f /.dockerenv
cd /candidate
sed -i '/^\[options\]/a DisableSandboxNetwork' /etc/pacman.conf
pacman -Syu --noconfirm --needed base-devel cmake ninja git pkgconf python qt6-base qt6-declarative qt6-svg qt6-tools appstream-qt pacman pacman-contrib gnupg flatpak ostree elfutils vulkan-headers
git config --global --add safe.directory /candidate
test "$(git rev-parse HEAD)" = d53cd5fd754ec3cec3e7a5ce08939f8d80d418d9
test -z "$(git status --porcelain)"
# Only this throwaway client points at the guest's loopback RPC and Git.
# No DNS overrides, extra CAs or changes to the signed package.
test "$(grep -c '^constexpr auto AUR_HOST = "https://aur.archlinux.org"_L1;' src/aurclient.cpp)" = 1
sed -i '/^constexpr auto AUR_HOST = /s@https://aur.archlinux.org@http://127.0.0.1:18888@' src/aurclient.cpp
git diff > /fixture/client.patch
cat /fixture/client.patch
git diff --exit-code -- qml
cmake -S . -B /tmp/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF -DCMAKE_INSTALL_PREFIX:PATH=/usr -DCMAKE_INSTALL_LIBDIR:PATH=lib
cmake --build /tmp/build --parallel 3 --target cachyos-pi
install -m755 /tmp/build/cachyos-pi /fixture/cachyos-pi
cd /fixture
sha256sum cachyos-pi client.patch > SHA256SUMS
