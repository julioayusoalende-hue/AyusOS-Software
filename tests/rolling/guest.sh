#!/bin/bash
set -Eeuo pipefail
fs=$(findmnt -no FSTYPE --target /)
grep -q "labfs=$fs" /proc/cmdline
test -d /sys/firmware/efi
test "$(cat /proc/1/comm)" = systemd
trap 'echo "LAB_ERROR $LINENO"; tail -20 /var/log/pacman.log' ERR
if [[ -f /root/boot-next ]]; then
    test "$(cat /root/boot-next)" != "$(cat /proc/sys/kernel/random/boot_id)"
    test ! -e /var/lib/pacman/db.lck
    test ! -e /run/reboot-required
    test "$(cat /opt/ayusos-test/value)" = 3
    if [[ $fs == btrfs ]]; then
        test "$(findmnt -no FSROOT /)" = /@restored
        test "$(cat /etc/lab-sentinel)" = before
        test ! -e /etc/lab-after
        snapper -c root list
        echo SNAPPER_RESTORE_BOOT_PASS
    fi
    pacman -Dk
    test -f /usr/lib/ayusos/software-commit
    grep -q ' verificado$' /home/tester/.local/state/arch-update/historial
    runuser -u tester -- bash -ec 'cd "$HOME"; sha256sum -c /var/tmp/lab-preferences'
    # In this disposable machine only, roll the lab package back to the
    # signed distro package with a full synchronization. No restore claims.
    sed -i '/^\[migration\]$/,+3d' /etc/pacman.conf
    pacman -Syu --noconfirm ayusos/ayusos-apps
    pacman -Dk
    test ! -e /usr/lib/ayusos/software-commit
    sha256sum -c /root/previous-software
    runuser -u tester -- bash -ec 'cd "$HOME"; sha256sum -c /var/tmp/lab-preferences'
    echo "ROLLING_PASS $fs"
    echo 'BOOT_COMPLETE 2'
    exit 0
fi
echo "LAB_BOOT $fs"
findmnt /
pacman -Q ayusos-apps ayusos-control-center ayusos-branding linux snapper
if [[ $fs == btrfs ]]; then
    snapper -c root list-configs
    [[ -f /etc/snapper/configs/root ]] || snapper -c root create-config /
    snapper -c root create -d 'Before software lab'
    snapper -c root list
else
    test ! -e /.snapshots
fi
for attempt in {1..25}; do
    if getent hosts raw.githubusercontent.com; then break; fi
    sleep 1
done
pacman -Syu --noconfirm
pacman -Dk
mkdir -p /run/lab/stage
tar -xzf /dev/vdb -C /run/lab/stage
sha256sum /usr/bin/cachyos-pi >/root/previous-software
bash /root/migrate.sh
ldd /usr/bin/cachyos-pi | tee /tmp/linked
if grep -q 'not found' /tmp/linked; then exit 1; fi
as_user() { runuser -u tester -- env HOME=/home/tester "$@"; }
as_user mkdir -p /home/tester/.local/state/arch-update
as_user env HOME=/home/tester python3 -I /usr/lib/ayusos/software-review.py /home/tester/.local/state/arch-update
as_user /usr/bin/python3 -I /usr/lib/ayusos/software-update-status.py
as_user env QT_QUICK_BACKEND=software xvfb-run -a bash -ec '
  /usr/bin/cachyos-pi --updates &
  pid=$!
  sleep 10
  kill -0 "$pid"
  kill "$pid"
'
as_user /usr/bin/python3 -I /usr/lib/ayusos/software-postflight.py
as_user bash -ec 'cd "$HOME"; cp -r /opt/lab-center center; cd center; bash build.sh'
bash /root/lock.sh
bash /root/probe.sh
as_user /usr/bin/python3 -I /usr/lib/ayusos/software-preflight.py > /tmp/report
python - <<'PY'
import json
r=json.load(open('/tmp/report'))
print({k:(v.get('state'),v.get('message')) for k,v in r.items() if isinstance(v,dict)})
assert all(r[k]['state']=='clear' for k in ['doctor','cache','repository_plan','flatpak_plan'])
PY
test ! -e /var/lib/pacman/db.lck
bash /root/system-flatpak.sh
test ! -e /run/reboot-required
touch /run/reboot-required
as_user /usr/bin/python3 -I /usr/lib/ayusos/software-postflight.py >/tmp/reboot-check
python -c 'import json; assert json.load(open("/tmp/reboot-check"))["reboot"]["recommended"] is True'
as_user bash -ec 'cd "$HOME"; sha256sum Documents/user-file .config/arch-update/arch-update.conf .local/state/arch-update/historial' >/var/tmp/lab-preferences
cat /proc/sys/kernel/random/boot_id >/root/boot-next
if [[ $fs == btrfs ]]; then
    echo before >/etc/lab-sentinel
    id=$(snapper -c root create -p -d 'Recovery boot fixture')
    [[ $id =~ ^[0-9]+$ ]]
    echo after >/etc/lab-sentinel
    touch /etc/lab-after
    mount -o subvolid=5 /dev/vda2 /mnt
    btrfs subvolume snapshot "/.snapshots/$id/snapshot" /mnt/@restored
    sed -i 's/subvol=@,/subvol=@restored,/' /mnt/@restored/etc/fstab
    mkdir -p /mnt/@restored/.snapshots
    echo "UUID=$(blkid -s UUID -o value /dev/vda2) /.snapshots btrfs subvol=@/.snapshots 0 0" >>/mnt/@restored/etc/fstab
    sed -i 's/rootflags=subvol=@/rootflags=subvol=@restored/' /boot/limine.conf
    grep -F rootflags=subvol=@restored /boot/limine.conf
    umount /mnt
fi
echo 'BOOT_COMPLETE 1'
