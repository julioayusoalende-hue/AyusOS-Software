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
chmod -R a+rX "$root/repo"
as_tester() { runuser -u tester -- env -u GNUPGHOME HOME=/home/tester dbus-run-session -- flatpak --user "$@"; }
as_tester remote-add --gpg-import="$root/public.gpg" ayus-lab "file://$root/repo"
as_tester install --noninteractive ayus-lab runtime/org.ayusos.PlanRuntime/x86_64/stable app/org.ayusos.PlanApp/x86_64/stable
test "$(as_tester info --show-commit org.ayusos.PlanApp)" = "$before"
build_app 2 home
chmod -R a+rX "$root/repo"
expected=$(flatpak --system remote-info --show-commit ayus-lab org.ayusos.PlanApp)
[[ $expected =~ ^[0-9a-f]{64}$ && $expected != "$before" ]]
echo "$expected" > /probe/expected
echo "FLATPAK_TARGET $before -> $expected"
