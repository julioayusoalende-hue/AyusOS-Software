#!/bin/bash
set -Eeuo pipefail
[[ ${GITHUB_ACTIONS:-} == true ]]
trap 'echo "ERROR line $LINENO"; df -h .' ERR
df -h .
free -h
nproc
test -c /dev/kvm
test "$(df -B1 --output=avail . | tail -1)" -ge 12000000000
test "$(awk '/MemTotal/{print $2}' /proc/meminfo)" -ge 7000000
base=https://github.com/julioayusoalende-hue/AyusOS-Rolling/releases/download/v2.0/ayusos-rolling-2.0-x86_64.iso
digest=7402a1871b25e1d73f919cbca8e776e765fc8f2fb4d43059b7cf2262eaaa9754
verify() {
    stat -c '%n %s bytes' "$1" && [[ $(stat -c %s "$1") == "$2" ]] &&
        printf '%s  %s\n' "$3" "$1" | sha256sum -c -
}
if [[ -f official.iso ]] && verify official.iso 3766517760 "$digest"; then
    echo VERIFIED_CACHE
    exit 0
fi
tmp=$(mktemp -d ./iso.XXXXXXXX)
fetch() {
    echo "Downloading $base.part-$1"
    curl -fsSL --proto '=https' --retry 2 --retry-all-errors --connect-timeout 20 --max-time 300 \
        "$base.part-$1" -o "$tmp/$1"
    verify "$tmp/$1" "$2" "$3"
}
fetch 01 1992294400 d07e856a3d84ca5b71c832d6759c41322c24d51db1a21407ccc2f85d33ab2bbe
fetch 02 1774223360 c1ba6274069a6aaeac9aed18c9c6aad6148a194c61ede2c72a18eac5ef53c09f
cat "$tmp/01" "$tmp/02" >"$tmp/full"
verify "$tmp/full" 3766517760 "$digest"
mv -T "$tmp/full" official.iso
unlink "$tmp/01"
unlink "$tmp/02"
rmdir "$tmp"
df -h .
echo VERIFIED_OFFICIAL_ISO
