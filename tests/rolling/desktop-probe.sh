#!/bin/bash
# Install version 1 of the signed test package and offer version 2 to QML.
set -Eeuo pipefail
grep -qw labfs=btrfs /proc/cmdline
test "$(cat /etc/hostname)" = ayus-lab
grep -q '^test "$(cat /opt/ayusos-test/value)" = 1$' /root/probe.sh
sed '/^test "$(cat \/opt\/ayusos-test\/value)" = 1$/q' /root/probe.sh >/run/fixture.sh
bash /run/fixture.sh
test "$(cat /opt/ayusos-test/value)" = 1
