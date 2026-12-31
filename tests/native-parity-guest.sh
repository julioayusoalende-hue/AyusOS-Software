#!/bin/bash
set -Eeuo pipefail
finish(){
    rc=$?
    trap - EXIT
    echo "NATIVE_PARITY_EXIT $rc"
    for f in /tmp/parity/parity-* /tmp/parity/range-*.log; do
        [[ -f "$f" ]] || continue
        echo "NATIVE_EVIDENCE ${f##*/}"
        cat "$f" || true
    done
    sync
    exit "$rc"
}
trap finish EXIT
grep -qw ayus_parity_lab /proc/cmdline
test "$(hostname)" = ayus-native-parity
systemd-detect-virt --vm
[[ $(systemd-detect-virt) == kvm || $(systemd-detect-virt) == qemu ]]
test ! -e /.dockerenv
uname -a
cat /sys/kernel/security/lsm
grep -qw landlock /sys/kernel/security/lsm
cat >/tmp/landlock-check.c <<'C'
#include <stdio.h>
#include <unistd.h>
#include <sys/syscall.h>
#include <linux/landlock.h>
int main(void) {
    long v=syscall(SYS_landlock_create_ruleset, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION);
    printf("NATIVE_LANDLOCK_ABI %ld\n",v);
    return v>=1 ? 0 : 1;
}
C
cc /tmp/landlock-check.c -o /tmp/landlock-check
runuser -u ayus-test -- /tmp/landlock-check
getent passwd alpm
if pacman-conf | grep -E '^DisableSandbox'; then exit 1; fi
sha256sum /usr/lib/ayusos/software-commit
cd /root/lab
echo 'a3f0341ecda8e06d2dc58a78c6bc4e4be2cb5202ac70c426be3528e6e35e5f5f  tests/fixtures/ayusos-pacman-more-c0ea368.conf' | sha256sum -c -
bash tests/ayus_cli_parity_lab.sh /tmp/parity
echo NATIVE_PARITY_ALL_PASS
