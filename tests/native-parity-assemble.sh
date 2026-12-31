#!/bin/bash
set -Eeuo pipefail
test -e /.dockerenv
test -r /src/stage/software-stage.tar.gz
# Only assembly in the disposable container needs this workaround; the
# native guest test removes it and requires Landlock and the alpm user.
sed -i '/^\[options\]/a DisableSandboxNetwork' /etc/pacman.conf
for repo in $(pacman-conf --repo-list); do
    echo "ASSEMBLY_SIGNATURE_POLICY $repo"
    policy=$(pacman-conf --repo "$repo" SigLevel)
    printf '%s\n' "$policy"
    grep -Fxq PackageRequired <<<"$policy"
    if grep -Eq 'Package(Optional|TrustAll|UnknownOK|MarginalOK)' <<<"$policy"; then exit 1; fi
done
pacman -Syu --noconfirm --needed base base-devel linux-cachyos mkinitcpio systemd git python qt6-base qt6-declarative qt6-svg qt6-tools appstream-qt pacman pacman-contrib gnupg flatpak ostree elfutils
pacman -Q linux-cachyos pacman
getent passwd alpm
(cd /src/stage && sha256sum -c software-stage.sha256)
tar -xzf /src/stage/software-stage.tar.gz -C /
sha256sum /usr/lib/ayusos/software-commit
libraries=$(ldd /usr/lib/ayusos/software-commit)
printf '%s\n' "$libraries"
if grep -q 'not found' <<<"$libraries"; then exit 1; fi
useradd --create-home ayus-test
install -d -o ayus-test -g ayus-test /tmp/parity
install -d /root/lab/tests/fixtures
install -m755 /src/tests/ayus_cli_parity_lab.sh /root/lab/tests/ayus_cli_parity_lab.sh
install -m644 /src/tests/fixtures/ayusos-pacman-more-c0ea368.conf /root/lab/tests/fixtures/
install -m755 /src/tests/native-parity-guest.sh /root/native-parity-guest.sh
echo ayus-native-parity >/etc/hostname
# Remove all container-only sandbox overrides before the actual guest boots.
sed -i -E '/^[[:space:]]*DisableSandbox(Network|Filesystem|Syscalls)?[[:space:]]*$/d' /etc/pacman.conf
if pacman-conf | grep -E '^DisableSandbox'; then exit 1; fi
rm -f /.dockerenv
install -d /etc/mkinitcpio.conf.d
echo 'MODULES+=(virtio_pci virtio_blk virtio_net ext4)' >/etc/mkinitcpio.conf.d/10-ayus-parity.conf
mkinitcpio -p linux-cachyos
test -s /boot/vmlinuz-linux-cachyos
test -s /boot/initramfs-linux-cachyos.img
cat >/etc/systemd/system/ayus-native-parity.service <<'UNIT'
[Unit]
Description=Disposable native AyusOS parity validation
ConditionKernelCommandLine=ayus_parity_lab
After=local-fs.target
[Service]
Type=oneshot
ExecStart=/root/native-parity-guest.sh
ExecStopPost=/usr/bin/systemctl --no-block poweroff
StandardOutput=journal+console
StandardError=journal+console
TimeoutStartSec=15min
[Install]
WantedBy=multi-user.target
UNIT
systemctl enable ayus-native-parity.service
printf '/dev/vda / ext4 defaults 0 1\n' >/etc/fstab
echo ASSEMBLY_COMPLETE
