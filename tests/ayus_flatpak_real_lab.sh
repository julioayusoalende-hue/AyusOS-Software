#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Disposable CI container only; local signed Flatpak fixtures are never run.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && $(id -u) == 0 ]]
out=$(realpath -- "${1:?Indica dónde guardar resultados de prueba}")
test -x /usr/bin/ayusos-flatpak-plan
test -d /home/ayus-test
# Fresh installation without a configured remote must also be verifiable.
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-flatpak-plan > "$out/empty-flatpak.json"
python - "$out/empty-flatpak.json" <<'CHECK'
import sys,json
data=json.load(open(sys.argv[1]))
assert data['state']=='ready'
assert {row['scope'] for row in data['scopes']}=={'user','system:default'}
assert all(not row['plan'][3] for row in data['scopes'])
CHECK
root=$(mktemp -d /tmp/ayus-flatpak-fixture.XXXXXX)
chmod 755 "$root"
cleanup() {
    if [[ -f "$root/preflight.original" ]]; then cp -a "$root/preflight.original" /usr/lib/ayusos/software-preflight.py; fi
    if [[ -n ${server_pid:-} ]]; then kill "$server_pid" 2>/dev/null || true; fi
    rm -rf -- "$root"
}
trap cleanup EXIT
export GNUPGHOME="$root/gnupg"
install -d -m700 "$GNUPGHOME"
gpg --batch --passphrase '' --quick-generate-key 'AyusOS disposable flatpak test' ed25519 sign 0
fingerprint=$(gpg --batch --with-colons --list-secret-keys | awk -F: '$1=="fpr" {print $10;exit}')
[[ $fingerprint =~ ^[0-9A-F]{40}$ ]]
gpg --batch --export "$fingerprint" > "$root/lab-key.gpg"
chmod 644 "$root/lab-key.gpg"
for name in data config cache runtime; do
    install -d -m700 -o ayus-test -g ayus-test "$root/user-$name"
done
testuser() {
    runuser -u ayus-test -- env HOME=/home/ayus-test XDG_DATA_HOME="$root/user-data" \
      XDG_CONFIG_HOME="$root/user-config" XDG_CACHE_HOME="$root/user-cache" \
      XDG_RUNTIME_DIR="$root/user-runtime" "$@"
}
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
chmod -R a+rX "$root/repo"
testuser flatpak --user remote-add --gpg-import="$root/lab-key.gpg" ayus-lab "file://$root/repo"
# Establish an empty, readable system scope in the disposable container too.
flatpak --system remote-add --gpg-import="$root/lab-key.gpg" ayus-lab "file://$root/repo"
testuser flatpak --user install --noninteractive ayus-lab runtime/org.ayusos.PlanRuntime/x86_64/stable app/org.ayusos.PlanApp/x86_64/stable
old=$(testuser flatpak --user info --show-commit org.ayusos.PlanApp)
[[ $old =~ ^[0-9a-f]{64}$ ]]
build_app 2 home
chmod -R a+rX "$root/repo"
if ! testuser /usr/bin/ayusos-flatpak-plan > "$out/flatpak-plan-normal.json"; then
    cat "$out/flatpak-plan-normal.json"
    exit 5
fi
expected=$(ostree --repo="$root/repo" rev-parse app/org.ayusos.PlanApp/x86_64/stable)
python - "$out/flatpak-plan-normal.json" "$old" "$expected" <<'PY'
import json,sys
report=json.load(open(sys.argv[1]))
assert report["state"] == "ready" and not report["needs_attention"], report
user=next(i for i in report["scopes"] if i["scope"]=="user")
op=next(i for i in user["plan"][3] if i[1]=="app/org.ayusos.PlanApp/x86_64/stable")
assert op[4:6] == sys.argv[2:4], op
assert op[11] is True and op[12] is False and op[13] is False, op
PY
test "$(testuser flatpak --user info --show-commit org.ayusos.PlanApp)" == "$old"
plan_id=$(python - "$out/flatpak-plan-normal.json" <<'PY2'
import json,sys
report=json.load(open(sys.argv[1]))
print(next(i["id"] for i in report["scopes"] if i["scope"]=="user"))
PY2
)
# A different plan must not launch even an otherwise ordinary update.
set +e
testuser /usr/bin/ayusos-flatpak-plan --apply-user-plan "$(printf '%064d' 0)" > "$out/flatpak-reject-wrong-plan.json"
rc=$?
set -e
test "$rc" -eq 5
test "$(testuser flatpak --user info --show-commit org.ayusos.PlanApp)" == "$old"
# Execute the actual, exact user-scope plan through libflatpak.
testuser /usr/bin/ayusos-flatpak-plan --apply-user-plan "$plan_id" > "$out/flatpak-applied.json"
grep -Fq '"state":"applied"' "$out/flatpak-applied.json"
test "$(testuser flatpak --user info --show-commit org.ayusos.PlanApp)" == "$expected"
old="$expected"
build_app 3 host
chmod -R a+rX "$root/repo"
if ! testuser /usr/bin/ayusos-flatpak-plan > "$out/flatpak-plan-permissions.json"; then
    cat "$out/flatpak-plan-permissions.json"
    exit 5
fi
python - "$out/flatpak-plan-permissions.json" "$old" <<'PY'
import json,sys
report=json.load(open(sys.argv[1]))
assert report["state"] == "ready" and report["needs_attention"], report
user=next(i for i in report["scopes"] if i["scope"]=="user")
op=next(i for i in user["plan"][3] if i[1]=="app/org.ayusos.PlanApp/x86_64/stable")
assert op[4]==sys.argv[2] and op[12] is True and op[13] is True,op
PY
test "$(testuser flatpak --user info --show-commit org.ayusos.PlanApp)" == "$old"
attention_id=$(python - "$out/flatpak-plan-permissions.json" <<'PY2'
import json,sys
report=json.load(open(sys.argv[1]))
print(next(i["id"] for i in report["scopes"] if i["scope"]=="user"))
PY2
)
set +e
testuser /usr/bin/ayusos-flatpak-plan --apply-user-plan "$attention_id" > "$out/flatpak-reject-permissions.json"
rc=$?
set -e
test "$rc" -eq 5
test "$(testuser flatpak --user info --show-commit org.ayusos.PlanApp)" == "$old"
printf 'AYUSOS_REAL_FLATPAK_EXACT_APPLY_AND_PERMISSIONS_GUARD_PASS\n'

# GUI integration test with real Flatpak commits and intentionally mocked
# *other* preflight sources (not an installed AyusOS). This is safe in the
# disposable runner and proves the real confirmation/Transaction wiring.
build_app 4 home
chmod -R a+rX "$root/repo"
expected=$(ostree --repo="$root/repo" rev-parse app/org.ayusos.PlanApp/x86_64/stable)
testuser /usr/bin/ayusos-flatpak-plan > "$out/flatpak-gui-native-plan.json"
cp -a /usr/lib/ayusos/software-preflight.py "$root/preflight.original"
python - "$out/flatpak-gui-native-plan.json" /usr/lib/ayusos/software-preflight.py <<'PY2'
import json,sys
report=json.load(open(sys.argv[1]))
assert report["state"]=="ready" and not report["needs_attention"],report
ops=sum(len(s["plan"][3]) for s in report["scopes"])
assert ops==1,report
fixture={"protocol":1,"doctor":{"state":"clear"},"cache":{"state":"clear"},
"arch_news":{"state":"clear"},"repository_plan":{"state":"clear","additions":0,"removals":0},
"flatpak_plan":{"state":"clear","scopes":report["scopes"],"operations":ops}}
with open(sys.argv[2],"w") as f:
    f.write("#!/usr/bin/env python3\nprint("+repr(json.dumps(fixture))+")\n")
PY2
mkdir -p "$root/http"
printf "No notice found" > "$root/http/no-notice"
python -m http.server 18765 --bind 127.0.0.1 --directory "$root/http" >"$out/flatpak-gui-notice.log" 2>&1 &
server_pid=$!
install -d -m700 -o ayus-test -g ayus-test "$root/user-state"
testuser env XDG_STATE_HOME="$root/user-state" CACHYOS_PI_UPDATE_NOTICE_URL=http://127.0.0.1:18765/no-notice   xvfb-run -a -s '-screen 0 1280x900x24' bash tests/ayus_gui_flatpak_apply.sh "$out" "$expected"
test "$(testuser flatpak --user info --show-commit org.ayusos.PlanApp)" == "$expected"
