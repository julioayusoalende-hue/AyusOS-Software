#!/bin/bash
exec >/dev/ttyS1 2>&1
set -x
echo LIVE_BOOTSTRAP_STARTED
set -Eeuo pipefail
trap 'echo "LIVE_ERROR $LINENO"; systemctl --no-block poweroff' ERR
grep -qw ayus_iso_lab /proc/cmdline
test "$(systemd-detect-virt)" = kvm || test "$(systemd-detect-virt)" = qemu
test -d /run/archiso/bootmnt
test "$(cat /sys/block/vda/size)" = 50331648
echo ISO_LIVE_BOOT
mkdir /lab
cd /lab
tar xf /dev/vdc
systemctl start NetworkManager
for i in {1..45}; do getent hosts raw.githubusercontent.com && break; sleep 1; done
curl -fsSL --retry 3 https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Linux/df6f5766361cd996b71cffb9112d888bc09e4db4/branding/packages/ayusos.asc >key.asc
test "$(gpg --batch --with-colons --show-keys key.asc | awk -F: '$1=="fpr"&&!n++{print $10}')" = 6CE1E4751A400903E43BE89C57F5D9D9BB75A13D
timeout -k 5 90 systemctl start pacman-init.service || { journalctl -u pacman-init.service --no-pager | tail -30; false; }
systemctl is-active pacman-init.service
echo LIVE_KEYRING_READY
timeout 35 pacman-key --add key.asc
timeout 35 pacman-key --lsign-key 6CE1E4751A400903E43BE89C57F5D9D9BB75A13D
printf 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch\n' >/etc/pacman.d/mirrorlist
printf 'Server = https://mirror.cachyos.org/repo/$arch/$repo\n' >/etc/pacman.d/cachyos-mirrorlist
cat >/tmp/original.conf <<'CONF'
[options]
Architecture = auto
SigLevel = Required DatabaseOptional TrustedOnly
LocalFileSigLevel = Required TrustedOnly
ParallelDownloads = 5
[ayusos-testing]
SigLevel = PackageRequired DatabaseRequired TrustedOnly
Server = https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Rolling/b99b5aa77ec118379e7b40af91f58c89c949ea85/$arch
[cachyos]
Include = /etc/pacman.d/cachyos-mirrorlist
[core]
Include = /etc/pacman.d/mirrorlist
[extra]
Include = /etc/pacman.d/mirrorlist
CONF
cp /tmp/original.conf /etc/pacman.conf
cat >>/etc/pacman.conf <<'CONF'
[ayusos]
SigLevel = PackageRequired DatabaseRequired TrustedOnly
Server = https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Rolling/910ca02ade84789579da90ae65d36c302a6de2f4/$arch
CONF
parted -s /dev/vda mklabel gpt mkpart ESP fat32 1MiB 1025MiB set 1 esp on mkpart root 1025MiB 100%
udevadm settle
loop=/dev/vda
root=/mnt/rolling
fs=btrfs
loader=limine
flags=
mkdir -p "$root"
mkfs.vfat -F32 "${loop}1"
mkfs."$fs" "${loop}2"
mount "${loop}2" "$root"
flags=
if [[ $fs == btrfs ]]; then
    btrfs subvolume create "$root/@"
    umount "$root"
    mount -o subvol=@,compress=zstd "${loop}2" "$root"
    flags=rootflags=subvol=@
fi
mkdir "$root/boot"
mount "${loop}1" "$root/boot"
echo PACSTRAP_START
# Raw GitHub occasionally returns HTTP 503. Retry only transient retrieval failures
# in this throwaway VM; never ignore package errors or change signature policy.
for attempt in 1 2 3; do
    if pacstrap -C /etc/pacman.conf "$root" base base-devel linux mkinitcpio btrfs-progs e2fsprogs sudo snapper snap-pac \
    ayusos-branding ayusos/ayusos-control-center ayusos/ayusos-apps limine-editor ayusos-testing/limine-snapper-sync cachyos-keyring "$loader" \
    ydotool polkit-kde-agent python-gobject at-spi2-core cups plasma-desktop plasma-workspace kwin mesa xorg-xwayland archlinux-contrib git paru ostree xdotool imagemagick tesseract tesseract-data-eng polkit-gnome qt6-base qt6-declarative qt6-svg appstream-qt flatpak pacman-contrib xorg-server-xvfb xorg-xauth ttf-dejavu 2>&1 | tee /tmp/pacstrap-log; then
        break
    fi
    if [[ $attempt == 3 ]] || ! grep -Eq 'failed retrieving file.*(503|502|504|timed out|Could not resolve)' /tmp/pacstrap-log; then
        false
    fi
    echo "PACSTRAP_TRANSIENT_RETRY $attempt"
    sleep $((attempt * 15))
done
# The builder has no udev database for loop partitions. Read the on-disk
# UUIDs directly and never copy host device names into an installed guest.
esp_uuid=$(blkid -p -s UUID -o value "${loop}1")
root_uuid=$(blkid -p -s UUID -o value "${loop}2")
[[ -n $esp_uuid && -n $root_uuid ]]
opts=defaults
if [[ $fs == btrfs ]]; then opts=subvol=@,compress=zstd; fi
printf 'UUID=%s / %s %s 0 0\nUUID=%s /boot vfat umask=0077 0 2\n' "$root_uuid" "$fs" "$opts" "$esp_uuid" > "$root/etc/fstab"
cat "$root/etc/fstab"
# Doctor verifies both the official keyring and resolved repository settings.
gpg --batch --dearmor <key.asc > /tmp/ayusos.gpg
cmp /tmp/ayusos.gpg "$root/usr/lib/ayusos-control-center/key.gpg"
install -Dm644 /tmp/ayusos.gpg "$root/usr/share/pacman/keyrings/ayusos.gpg"
install -Dm644 "$root/usr/lib/ayusos-control-center/ayusos.conf" "$root/etc/pacman.d/ayusos.conf"
cp /tmp/original.conf "$root/etc/pacman.conf"
echo 'Include = /etc/pacman.d/ayusos.conf' >> "$root/etc/pacman.conf"
cp /etc/pacman.d/{mirrorlist,cachyos-mirrorlist} "$root/etc/pacman.d/"
cp iso-guest.sh "$root/root/guest.sh"
cp center.py wayland.sh fixture.sh future.sh "$root/root/"
echo 'ayus-lab' > "$root/etc/hostname"

cat > "$root/etc/systemd/network/10-lab.network" <<'NET'
[Match]
Name=en* eth*
[Network]
DHCP=ipv4
NET
cat > "$root/etc/systemd/system/lab.service" <<'UNIT'
[Unit]
After=network-online.target systemd-resolved.service
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/bin/bash /root/guest.sh
ExecStopPost=/bin/bash -c 'if ! systemctl is-system-running | grep -q stopping; then systemctl --no-block poweroff; fi'
StandardOutput=journal+console
StandardError=journal+console
TimeoutStartSec=15min
[Install]
WantedBy=multi-user.target
UNIT
arch-chroot "$root" bash -e <<'CHROOT'
useradd -m -G wheel -s /bin/bash tester
sed -i "s/^#es_ES.UTF-8 UTF-8/es_ES.UTF-8 UTF-8/" /etc/locale.gen
locale-gen
systemctl enable systemd-networkd systemd-resolved lab.service
mkdir -p /etc/mkinitcpio.conf.d
echo 'MODULES+=(virtio_pci virtio_blk virtio_net virtio_gpu btrfs ext4 vfat nls_cp437 nls_ascii)' >/etc/mkinitcpio.conf.d/lab.conf
mkinitcpio -p linux
CHROOT
ln -sf /run/systemd/resolve/stub-resolv.conf "$root/etc/resolv.conf"
args="rw root=UUID=$(blkid -s UUID -o value "${loop}2") rootfstype=$fs $flags console=ttyS0,115200n8 earlyprintk=serial,ttyS0,115200 systemd.show_status=yes panic=10 labfs=$fs"
if [[ $loader == grub ]]; then
    arch-chroot "$root" grub-install --target=x86_64-efi --removable --efi-directory=/boot --no-nvram
    cat > "$root/boot/grub/grub.cfg" <<CFG
set timeout=0
menuentry Rolling {
 linux /vmlinuz-linux $args
 initrd /initramfs-linux.img
}
CFG
else
    install -Dm644 "$root/usr/share/limine/BOOTX64.EFI" "$root/boot/EFI/BOOT/BOOTX64.EFI"
    cat > "$root/boot/limine.conf" <<CFG
timeout: 0
/Rolling
    protocol: linux
    path: boot():/vmlinuz-linux
    module_path: boot():/initramfs-linux.img
    cmdline: $args
CFG
fi
sync
umount -R "$root"
echo ISO_DISK_INSTALLED
systemctl --no-block poweroff
exit 0
