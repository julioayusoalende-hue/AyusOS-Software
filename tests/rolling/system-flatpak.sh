#!/bin/bash
# Only a disposable, unprivileged console login. Do not change Polkit policy.
set -Eeuo pipefail
test "$(cat /etc/hostname)" = ayus-lab
grep -q 'labfs=' /proc/cmdline
systemd-detect-virt --vm
root=/probe
export GNUPGHOME=/root/.gnupg
fingerprint=$(gpg --batch --with-colons --list-secret-keys test@example.invalid | awk -F: '$1=="fpr"&&!n++{print $10}')
mkdir -p "$root/runtime/files" "$root/runtime/usr/share/ayusos-plan" "$root/app/files/bin" "$root/app/export"
printf 'fixture\n' > "$root/runtime/usr/share/ayusos-plan/value"
cat > "$root/runtime/metadata" <<'META'
[Runtime]
name=org.ayusos.PlanRuntime
runtime=org.ayusos.PlanRuntime/x86_64/stable
sdk=org.ayusos.PlanRuntime/x86_64/stable
META
flatpak build-export --runtime --arch=x86_64 --gpg-sign="$fingerprint" \
    --gpg-homedir="$GNUPGHOME" "$root/repo" "$root/runtime" stable
build_app() {
    local version=$1 permissions=$2
    printf '#!/bin/sh\n# test fixture %s\nexit 0\n' "$version" > "$root/app/files/bin/fixture"
    chmod 755 "$root/app/files/bin/fixture"
    cat > "$root/app/metadata" <<META
[Application]
name=org.ayusos.PlanApp
runtime=org.ayusos.PlanRuntime/x86_64/stable
sdk=org.ayusos.PlanRuntime/x86_64/stable
command=fixture
[Context]
sockets=wayland;
filesystems=$permissions;
META
    flatpak build-export --arch=x86_64 --gpg-sign="$fingerprint" \
      --gpg-homedir="$GNUPGHOME" "$root/repo" "$root/app" stable
    flatpak build-update-repo --gpg-sign="$fingerprint" --gpg-homedir="$GNUPGHOME" "$root/repo"
}
build_app 1 home
flatpak --system remote-add --gpg-import="$root/public.gpg" ayus-lab "file://$root/repo"
flatpak --system install --noninteractive ayus-lab runtime/org.ayusos.PlanRuntime/x86_64/stable app/org.ayusos.PlanApp/x86_64/stable
before=$(flatpak --system info --show-commit org.ayusos.PlanApp)
build_app 2 home
chmod -R a+rX "$root/repo"
expected=$(flatpak --system remote-info --show-commit ayus-lab org.ayusos.PlanApp)
[[ $expected =~ ^[0-9a-f]{64}$ && $expected != "$before" ]]
# Exercise the ordinary user's system helper through a real logind session.
install -d -o tester -g tester /run/flat-test
# Throwaway administrative account in this disconnected-from-production
# test guest. The password is random and never enters job output.
usermod -aG wheel tester
install -m600 -o tester /dev/null /run/flat-test/credential
openssl rand -hex 18 | tr -d '\n' >/run/flat-test/credential
{ printf 'tester:'; cat /run/flat-test/credential; echo; } | chpasswd
install -m755 /root/gui.sh /run/flat-test/gui.sh
install -m755 /root/aur.sh /run/flat-test/aur.sh
cat > /home/tester/.bash_profile <<'LOGIN'
if [[ $(tty) == /dev/tty1 ]]; then
    exec >/run/flat-test/output 2>&1
    set -ex
    trap 'touch /run/flat-test/done' EXIT
    loginctl session-status --no-pager
    /usr/bin/ayusos-flatpak-plan >/run/flat-test/plan || { cat /run/flat-test/plan; exit 1; }
    token=$(python - <<'PY'
import json
r=json.load(open('/run/flat-test/plan'))
s,=[s for s in r['scopes'] if s['scope']=='system:default']
assert len(s['plan'][3])==1 and not s['needs_attention'],s
print(s['id'])
PY
)
    /usr/bin/ayusos-flatpak-plan --apply-system-plan "$token"
    echo SYSTEM_FLATPAK_CONFIRMED
    set +x
    xvfb-run -a -s '-screen 0 1280x900x24' /run/flat-test/gui.sh
    exit
fi
LOGIN
mkdir -p /run/systemd/system/getty@tty1.service.d
cat >/run/systemd/system/getty@tty1.service.d/test.conf <<'UNIT'
[Service]
ExecStart=
ExecStart=-/usr/bin/agetty --autologin tester --noclear %I linux
Restart=no
UNIT
systemctl daemon-reload
systemctl restart getty@tty1.service
for i in {1..225}; do [[ -e /run/flat-test/done ]] && break; sleep 1; done
journalctl -b -u flatpak-system-helper -u getty@tty1 --no-pager | tail -24
cat /run/flat-test/output
grep -Fxq GRAPHICAL_PACMAN_AUTH_PASS /run/flat-test/output
grep -q "^PARU_DEPENDENCY_PASS" /run/flat-test/output
grep -Fxq SYSTEM_FLATPAK_CONFIRMED /run/flat-test/output
test "$(flatpak --system info --show-commit org.ayusos.PlanApp)" = "$expected"
echo "SYSTEM_FLATPAK_SIGNED_PASS $expected"
