#!/bin/bash
set -euxo pipefail
[[ $GITHUB_ACTIONS == true && -f /.dockerenv && $PWD == /lab ]]
fs=$1
case $fs in ext4) loader=grub;; btrfs) loader=limine;; *) exit 2;; esac
# Keep mirror timeouts enabled only while assembling the disposable disk.
cp /etc/pacman.conf /tmp/original.conf
sed -i "/^DisableDownloadTimeout/d" /etc/pacman.conf
pacman -Syu --noconfirm --needed arch-install-scripts btrfs-progs dosfstools e2fsprogs parted
key=6CE1E4751A400903E43BE89C57F5D9D9BB75A13D
curl -fsSL --retry 3 https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Linux/df6f5766361cd996b71cffb9112d888bc09e4db4/branding/packages/ayusos.asc > key.asc
test "$(gpg --batch --with-colons --show-keys key.asc | awk -F: '$1=="fpr"&&!n++{print $10}')" = "$key"
pacman-key --add key.asc
pacman-key --lsign-key "$key"
cat >>/etc/pacman.conf <<'CONF'

[ayusos]
SigLevel = PackageRequired DatabaseRequired TrustedOnly
Server = https://raw.githubusercontent.com/julioayusoalende-hue/AyusOS-Rolling/pacman-repo/$arch
CONF
truncate -s 18G system.raw
parted -s system.raw mklabel gpt mkpart ESP fat32 1MiB 1025MiB set 1 esp on mkpart root 1025MiB 100%
loop=$(losetup -fP --show system.raw)
root=/mnt/rolling
mkdir -p "$root"
trap 'umount -R "$root" || true; losetup -d "$loop"' EXIT
for d in "${loop}p"{1,2}; do
    if [[ ! -b $d ]]; then
        IFS=: read -r major minor < "/sys/class/block/${d##*/}/dev"
        mknod "$d" b "$major" "$minor"
    fi
done
mkfs.vfat -F32 "${loop}p1"
mkfs."$fs" "${loop}p2"
mount "${loop}p2" "$root"
flags=
if [[ $fs == btrfs ]]; then
    btrfs subvolume create "$root/@"
    umount "$root"
    mount -o subvol=@,compress=zstd "${loop}p2" "$root"
    flags=rootflags=subvol=@
fi
mkdir "$root/boot"
mount "${loop}p1" "$root/boot"
pacstrap -C /etc/pacman.conf "$root" base base-devel linux mkinitcpio btrfs-progs e2fsprogs sudo snapper snap-pac \
    ayusos-branding ayusos-control-center ayusos-apps cachyos-keyring "$loader" \
    plasma-desktop plasma-workspace kwin mesa xorg-xwayland archlinux-contrib git paru ostree xdotool imagemagick tesseract tesseract-data-eng polkit-gnome qt6-base qt6-declarative qt6-svg appstream-qt flatpak pacman-contrib xorg-server-xvfb xorg-xauth ttf-dejavu
# The builder has no udev database for loop partitions. Read the on-disk
# UUIDs directly and never copy host device names into an installed guest.
esp_uuid=$(blkid -p -s UUID -o value "${loop}p1")
root_uuid=$(blkid -p -s UUID -o value "${loop}p2")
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
cp -r branding/control-center "$root/opt/lab-center"
cp guest.sh "$root/root/"
cp probe.sh migrate.sh lock.sh system-flatpak.sh aur.sh gui.sh "$root/root/"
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
ExecStopPost=/usr/bin/systemctl --no-block poweroff
StandardOutput=journal+console
StandardError=journal+console
TimeoutStartSec=7min
[Install]
WantedBy=multi-user.target
UNIT
arch-chroot "$root" bash -e <<'CHROOT'
useradd -m -s /bin/bash tester
systemctl enable systemd-networkd systemd-resolved lab.service
mkdir -p /etc/mkinitcpio.conf.d
echo 'MODULES+=(virtio_pci virtio_blk virtio_net btrfs ext4 vfat nls_cp437 nls_ascii)' >/etc/mkinitcpio.conf.d/lab.conf
mkinitcpio -p linux
CHROOT
ln -sf /run/systemd/resolve/stub-resolv.conf "$root/etc/resolv.conf"
args="rw root=UUID=$(blkid -s UUID -o value "${loop}p2") rootfstype=$fs $flags console=ttyS0,115200n8 earlyprintk=serial,ttyS0,115200 systemd.show_status=yes panic=10 labfs=$fs"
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
