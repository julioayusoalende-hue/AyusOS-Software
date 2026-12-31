#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Disposable native CachyOS KVM guest only. Validate the actual read-only plan
# exporter against a locally signed repository, not a mock of libalpm.
set -euo pipefail
[[ $(id -u) == 0 && $(hostname) == ayus-native-parity ]]
grep -qw ayus_parity_lab /proc/cmdline
[[ $(systemd-detect-virt) == kvm || $(systemd-detect-virt) == qemu ]]
test ! -e /.dockerenv
grep -qw landlock /sys/kernel/security/lsm
out=$(realpath -- "${1:?Indica dónde guardar resultados de prueba}")
test -x /usr/bin/ayusos-software-plan
test -d /home/ayus-test
root=$(mktemp -d /tmp/ayusos-plan-fixture.XXXXXX)
chmod 755 "$root"
cp -a /etc/pacman.conf "$root/pacman.conf.original"
lock=/var/lib/pacman/db.lck
owned_lock=false
cleanup() {
    if [[ $owned_lock == true ]]; then rm -f -- "$lock"; fi
    cp -a "$root/pacman.conf.original" /etc/pacman.conf
    rm -rf -- "$root"
}
trap cleanup EXIT
mkdir -p "$root/repo"
install -d -o ayus-test -g ayus-test "$root/build"
export GNUPGHOME="$root/gnupg"
install -d -m 700 "$GNUPGHOME"
gpg --batch --passphrase '' --quick-generate-key 'AyusOS disposable plan test' ed25519 sign 0
fingerprint=$(gpg --batch --with-colons --list-secret-keys | awk -F: '$1=="fpr" {print $10;exit}')
[[ $fingerprint =~ ^[0-9A-F]{40}$ ]]
gpg --batch --armor --export "$fingerprint" > "$root/lab-key.asc"
pacman-key --init
pacman-key --add "$root/lab-key.asc"
pacman-key --lsign-key "$fingerprint"

cat > /etc/pacman.conf <<CONF
[options]
Architecture = auto
SigLevel = Required DatabaseRequired
[ayus-plan-lab]
Server = file://$root/repo
CONF
build() {
    local version=$1
    rm -rf -- "$root/build/src" "$root/build/pkg"
    cat > "$root/build/PKGBUILD" <<PKG
pkgname=ayus-plan-test-fixture
pkgver=$version
pkgrel=1
pkgdesc='Disposable repository-plan test'
arch=('any')
license=('GPL-3.0-or-later')
package() {
    install -d "\$pkgdir/usr/share/ayus-plan-test-fixture"
    printf '%s\\n' '$version' > "\$pkgdir/usr/share/ayus-plan-test-fixture/value"
}
PKG
    chown ayus-test:ayus-test "$root/build/PKGBUILD"
    (cd "$root/build" && runuser -u ayus-test -- env HOME=/home/ayus-test makepkg --noconfirm --cleanbuild)
    local file="$root/build/ayus-plan-test-fixture-$version-1-any.pkg.tar.zst"
    test -f "$file"
    install -m644 "$file" "$root/repo/"
    gpg --batch --local-user "$fingerprint" --detach-sign "$root/repo/${file##*/}"
    repo-add -s -k "$fingerprint" "$root/repo/ayus-plan-lab.db.tar.gz" "$root/repo/${file##*/}"
}
build 1.0
pacman -Syy --noconfirm ayus-plan-test-fixture
test "$(pacman -Q ayus-plan-test-fixture)" == 'ayus-plan-test-fixture 1.0-1'
build 2.0
hash=$(sha256sum "$root/repo/ayus-plan-test-fixture-2.0-1-any.pkg.tar.zst" | awk '{print $1}')
# Reproduce the actual freshly repaired mirror: the system sync index for
# this disposable repo is missing, but the installed local DB is intact.
# Only checkupdates' private signed index may refresh during this preview.
pacman -Q > "$root/before"
rm -f -- /var/lib/pacman/sync/ayus-plan-lab.db /var/lib/pacman/sync/ayus-plan-lab.db.sig
runuser -u ayus-test -- env HOME=/home/ayus-test LC_ALL=C /usr/bin/pacman -Q > "$root/old-query" 2> "$root/old-query.err"
grep -Fx "warning: database file for 'ayus-plan-lab' does not exist (use '-Sy' to download)" "$root/old-query.err"
cmp "$root/before" "$root/old-query"
runuser -u ayus-test -- env HOME=/home/ayus-test LC_ALL=C /usr/bin/pacman --config /dev/null --root / --dbpath /var/lib/pacman/ --logfile /dev/null -Q > "$root/local-query" 2> "$root/local-query.err"
test ! -s "$root/local-query.err"
cmp "$root/before" "$root/local-query"
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-plan.json"
cat "$out/repo-plan.json"
test ! -e /var/lib/pacman/sync/ayus-plan-lab.db && test ! -e /var/lib/pacman/sync/ayus-plan-lab.db.sig
printf 'AYUSOS_MISSING_SYSTEM_SYNC_DB_FRESH_SIGNED_PREVIEW_PASS\n'
python - "$out/repo-plan.json" "$hash" <<'PY'
import json,sys
report=json.load(open(sys.argv[1]))
assert report["state"] == "ready", report
assert report["needs_attention"] is False, report
assert len(report["id"]) == 64
assert report["plan"][3] == [["ayus-plan-test-fixture","1.0-1","2.0-1","ayus-plan-lab","any",sys.argv[2]]], report
assert report["plan"][4] == [], report
PY
pacman -Q > "$root/after"
cmp "$root/before" "$root/after"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" == '1.0'
[[ ! -e "$lock" && ! -L "$lock" ]]
# Resolved custom DBPath must be queried rather than silently falling back to
# the default inventory. Still read-only: the privileged engine refuses a
# nonstandard DB for installation. A genuinely unreadable local DB fails.
cp -a /etc/pacman.conf "$root/lab-normal.conf"
install -d -m755 "$root/custom-db" "$root/custom-db/sync"
cp -a /var/lib/pacman/local "$root/custom-db/local"
sed -i "/^Architecture/a DBPath = $root/custom-db/" /etc/pacman.conf
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-plan-custom-db.json"
python - "$out/repo-plan-custom-db.json" "$out/repo-plan.json" <<'PYLOCAL'
import json,sys
custom,default=(json.load(open(p)) for p in sys.argv[1:])
assert custom["state"]=="ready" and custom["plan"][2:]==default["plan"][2:], custom
assert custom["plan"][1]!=default["plan"][1] and custom["id"]!=default["id"], custom
PYLOCAL
test ! -e "$root/custom-db/sync/ayus-plan-lab.db"
# A missing or unreadable local DB must not turn into a ready empty snapshot.
mv "$root/custom-db/local/ALPM_DB_VERSION" "$root/custom-version"
rc=0
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-plan-custom-missing.json" || rc=$?
test "$rc" = 5
cat "$out/repo-plan-custom-missing.json"
grep -F '"reason":"cannot-read-system"' "$out/repo-plan-custom-missing.json"
test ! -e "$root/custom-db/local/ALPM_DB_VERSION"
mv "$root/custom-version" "$root/custom-db/local/ALPM_DB_VERSION"
chmod 000 "$root/custom-db/local/ayus-plan-test-fixture-1.0-1/desc"
runuser -u ayus-test -- test ! -r "$root/custom-db/local/ayus-plan-test-fixture-1.0-1/desc"
# Current pacman can return a partial local inventory with exit 0; the
# later libalpm plan still rejects the incomplete database. Record which
# stage actually rejected this deliberately unreadable fixture.
query_rc=0
runuser -u ayus-test -- env LC_ALL=C /usr/bin/pacman --config /dev/null --root / --dbpath "$root/custom-db/" --logfile /dev/null -Q >"$out/custom-unreadable-local-query" 2>"$out/custom-unreadable-local-query.err" || query_rc=$?
echo "CUSTOM_UNREADABLE_LOCAL_QUERY_EXIT $query_rc"
cat "$out/custom-unreadable-local-query" "$out/custom-unreadable-local-query.err"
rc=0
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-plan-custom-unreadable.json" || rc=$?
test "$rc" = 5
cat "$out/repo-plan-custom-unreadable.json"
python - "$out/repo-plan-custom-unreadable.json" "$query_rc" "$out/custom-unreadable-local-query.err" <<'PYUNREADABLE'
import json,sys,pathlib
r=json.load(open(sys.argv[1]))
assert r["state"]=="unconfirmed" and "plan" not in r and "id" not in r,r
if int(sys.argv[2]) or pathlib.Path(sys.argv[3]).read_text().strip():
    assert r["reason"]=="cannot-read-system",r
else:
    assert r["reason"] in ("cannot-read-system","cannot-plan-upgrade"),r
PYUNREADABLE
pacman --config /dev/null --root / --dbpath /var/lib/pacman/ --logfile /dev/null -Q | cmp - "$root/before"
test ! -e "$lock"
cp -a "$root/lab-normal.conf" /etc/pacman.conf
echo AYUSOS_RESOLVED_CUSTOM_DB_AND_LOCAL_READ_FAILURE_PASS
# A live database lock means stop, never clear it or present stale results.
( set -o noclobber; printf 'ayus-plan-lab\n' > "$lock" )
owned_lock=true
set +e
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-plan-locked.json"
rc=$?
set -e
test "$rc" -eq 5
grep -Fq '"reason":"system-unavailable"' "$out/repo-plan-locked.json"
grep -Fxq 'ayus-plan-lab' "$lock"
rm -f -- "$lock"
owned_lock=false
printf 'AYUSOS_REAL_SIGNED_REPO_PLAN_NO_MUTATIONS_PASS\n'

# The production engine runs as root in a disposable container. Only the two
# external network/Doctor probes are fixtures; no test switch in the helper.
helper=/usr/lib/ayusos/software-commit
doctor=/usr/lib/ayusos-control-center/doctor.py
news=/usr/lib/ayusos/software-preflight.py
[[ ! -e "$doctor" && ! -L "$doctor" && -x "$helper" ]]
cp -a "$news" "$root/news"
restore_lab() {
    if [[ ${owned_parity_pacnew:-false} == true ]]; then rm -f /etc/pacman.conf.pacnew; fi
    if [[ -f "$root/range-http.log" ]]; then cp "$root/range-http.log" "$out/range-http.log"; fi
    if [[ -n ${archive:-} && "$archive" == ayus-plan-test-fixture-* ]]; then
        stat -c "%n %F %s %a %u %i" /var/cache/pacman/pkg/"$archive"* >"$out/range-final-cache.log" 2>&1 || true
    fi
    if [[ -n ${mirror_server_pid:-} ]]; then kill "$mirror_server_pid" 2>/dev/null || true; wait "$mirror_server_pid" 2>/dev/null || true; fi
    if [[ -n ${hook_owned:-} ]]; then rm -f -- "$hook"; fi
    cp -a "$root/news" "$news"
    unlink "$doctor"
    cleanup
}
trap restore_lab EXIT
mkdir -p "$(dirname "$doctor")"
printf '#!/bin/sh\ntest "$1" = check && echo checked\n' >"$doctor"
chmod 755 "$doctor"
printf 'import sys\nassert sys.argv[1:] == ["--verify-news", "a"*64]\nprint("verified")\n' >"$news"
id=$(python -c 'import json,sys;print(json.load(open(sys.argv[1]))["id"])' "$out/repo-plan.json")
digest=$(printf 'a%.0s' {1..64})
reject() {
    local rc=0
    "$helper" "$1" "$digest" || rc=$?
    test "$rc" = 5
    test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 1.0
}
reject "$digest"
( set -o noclobber; printf 'another-owner\n' > "$lock" )
owned_lock=true
reject "$id"
grep -Fxq another-owner "$lock"
unlink "$lock"
owned_lock=false
sed -i '/^Architecture/a NoExtract = usr/share/ayus-plan-test-fixture/value' /etc/pacman.conf
reject "$id"
sed -i '/^NoExtract/d' /etc/pacman.conf
# Corrupt only the disposable database signature, force a newer timestamp,
# and require libalpm to reject it without changing the installed version.
db="$root/repo/ayus-plan-lab.db"
cp -L "$db.sig" "$root/good.sig"
sleep 1
printf 'invalid-signature' >"$db.sig"
touch "$db"
reject "$id"
test ! -e "$lock"
sleep 1
cat "$root/good.sig" >"$db.sig"
touch "$db"
printf 'AYUSOS_DATABASE_BAD_SIGNATURE_REJECTED\n'
mkdir -p /etc/pacman.d/hooks
hook=/etc/pacman.d/hooks/ayus-fixture.hook
test ! -e "$hook"
hook_owned=true
cat >"$hook" <<HOOK
[Trigger]
Operation = Upgrade
Type = Package
Target = ayus-plan-test-fixture
[Action]
Description = Verify ALPM lock
When = PreTransaction
Exec = /usr/bin/test -f /var/lib/pacman/db.lck
AbortOnFail
HOOK
"$helper" "$id" "$digest" | tee "$out/repo-applied.json"
unlink "$hook"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 2.0
test ! -e "$lock"
printf 'AYUSOS_SIGNED_COMMIT_AND_LOCK_PASS\n'

# A failing PostTransaction hook does not undo the installed files.
# Report partial failure even if libalpm returns zero.
build 3.0
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-next.json"
id=$(python -c 'import json,sys;print(json.load(open(sys.argv[1]))["id"])' "$out/repo-next.json")
cat >"$hook" <<HOOK
[Trigger]
Operation = Upgrade
Type = Package
Target = ayus-plan-test-fixture
[Action]
Description = Intentional test failure
When = PostTransaction
Exec = /usr/bin/false
HOOK
rc=0
"$helper" "$id" "$digest" > "$out/hook-result" || rc=$?
test "$rc" = 5
test ! -s "$out/hook-result"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 3.0
test ! -e "$lock"
echo AYUSOS_POST_HOOK_PARTIAL_REPORTED

# Exercise the real approved-plan executor through a disposable HTTP mirror.
# The primary serves a fresh signed index but intentionally lacks the package.
# The secondary serves the exact same package (no refresh, downgrade, or second
# commit). Unit tests separately verify the fixed vendor fallback URL policy.
rm -f -- "$hook"
hook_owned=
build 4.0
mkdir -p "$root/http/primary" "$root/http/secondary"
cp -L "$root/repo/ayus-plan-lab.db" "$root/repo/ayus-plan-lab.db.sig" "$root/http/primary/"
cp -L "$root/repo/"ayus-plan-lab.db* "$root/http/secondary/"
cp "$root/repo/"ayus-plan-test-fixture-4.0-1-any.pkg.tar.zst* "$root/http/secondary/"
# Bind a kernel-assigned port; no external interfaces.
python -u - "$root/http" >"$root/http.log" 2>&1 <<'PYHTTP' &
import functools, http.server, sys
handler=functools.partial(http.server.SimpleHTTPRequestHandler,directory=sys.argv[1])
with http.server.ThreadingHTTPServer(("127.0.0.1",0),handler) as server:
    print("PORT",server.server_address[1],flush=True)
    server.serve_forever()
PYHTTP
mirror_server_pid=$!
for _ in {1..100}; do
    port=$(awk '/^PORT /{print $2;exit}' "$root/http.log")
    [[ "$port" =~ ^[0-9]+$ ]] && break
    sleep 0.1
done
[[ "$port" =~ ^[0-9]+$ ]]
sed -i "/^Server = /c\Server = http://127.0.0.1:$port/primary" /etc/pacman.conf
printf 'Server = http://127.0.0.1:%s/secondary\n' "$port" >> /etc/pacman.conf
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-mirror-plan.json"
id=$(python -c 'import json,sys;print(json.load(open(sys.argv[1]))["id"])' "$out/repo-mirror-plan.json")
"$helper" "$id" "$digest" > "$out/repo-mirror-applied.json" 2> "$out/repo-mirror-retrieval.log"
python - "$out/repo-mirror-applied.json" "$id" <<'PYRESULT'
import json,sys
report=json.load(open(sys.argv[1]))
assert report["state"]=="applied" and report["id"]==sys.argv[2], report
PYRESULT
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 4.0
grep -F '/primary/ayus-plan-test-fixture-4.0-1-any.pkg.tar.zst HTTP/1.1" 404' "$root/http.log"
grep -F '/secondary/ayus-plan-test-fixture-4.0-1-any.pkg.tar.zst HTTP/1.1" 200' "$root/http.log"
test ! -e "$lock"
echo AYUSOS_SAME_SIGNED_PLAN_MIRROR_RECOVERY_PASS

# Exhaust all sources without ever starting installation. The local package
# inventory stays unchanged and next action requires a newly reviewed plan.
sleep 1
build 5.0
cp -L "$root/repo/ayus-plan-lab.db" "$root/repo/ayus-plan-lab.db.sig" "$root/http/primary/"
cp -L "$root/repo/ayus-plan-lab.db" "$root/repo/ayus-plan-lab.db.sig" "$root/http/secondary/"
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-mirror-exhausted-plan.json"
id=$(python -c 'import json,sys;print(json.load(open(sys.argv[1]))["id"])' "$out/repo-mirror-exhausted-plan.json")
pacman -Q > "$root/pre-exhausted"
rc=0
"$helper" "$id" "$digest" > "$out/repo-mirror-exhausted-result" 2> "$out/repo-mirror-exhausted.log" || rc=$?
test "$rc" = 6
test ! -s "$out/repo-mirror-exhausted-result"
grep -F 'fallo de descarga antes de instalar paquetes' "$out/repo-mirror-exhausted.log"
pacman -Q > "$root/post-exhausted"
cmp "$root/pre-exhausted" "$root/post-exhausted"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 4.0
test ! -e "$lock"
echo AYUSOS_MIRRORS_EXHAUSTED_PRETRANSACTION_REPORTED

# HTTP range handling: same signed plan fails only while resuming a partial.
# Test server prints only path/method/range on loopback; a range request
# gets 416 and a fresh request returns exact signed payload.
cp "$root/repo/"ayus-plan-test-fixture-5.0-1-any.pkg.tar.zst* "$root/http/secondary/"
export range_test_archive=ayus-plan-test-fixture-5.0-1-any.pkg.tar.zst
kill "$mirror_server_pid"; wait "$mirror_server_pid" || true
python -u - "$root/http" >"$root/range-http.log" 2>&1 <<'PYRANGE' &
import functools, http.server, os, sys
class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if '.pkg.tar.' in self.path and not self.path.endswith('.sig'):
            name=self.path.rsplit('/',1)[-1]
            print("PACKAGE",name,"RANGE",self.headers.get("Range","NONE"),flush=True)
            mode_file=os.path.join(sys.argv[1],"mode")
            mode=open(mode_file).read().strip() if os.path.isfile(mode_file) else "range"
            if mode=="always" or (mode=="range" and self.headers.get("Range")):
                self.send_response(416); self.send_header("Content-Length","0"); self.end_headers(); return
            if mode=="ignore" and self.headers.get("Range"):
                # Deliberately send 200 and entire body; curl must not append it.
                return super().do_GET()
        return super().do_GET()
handler=functools.partial(Handler,directory=sys.argv[1])
with http.server.ThreadingHTTPServer(("127.0.0.1",0),handler) as server:
    print("PORT",server.server_address[1],flush=True);server.serve_forever()
PYRANGE
mirror_server_pid=$!
for _ in {1..100}; do
  port=$(awk '/^PORT /{print $2;exit}' "$root/range-http.log")
  [[ "$port" =~ ^[0-9]+$ ]] && break; sleep .1
done
[[ "$port" =~ ^[0-9]+$ ]]
sed -i "/^Server = /d" /etc/pacman.conf
printf 'Server = http://127.0.0.1:%s/secondary\n' "$port" >"$root/range-servers.conf"
chmod 644 "$root/range-servers.conf"
printf 'Include = %s\n' "$root/range-servers.conf" >>/etc/pacman.conf
# Preserve the historical settings actually used by AyusOS Rolling (10
# parallel downloads, sandbox user alpm, default cache). Only the URL is
# the signed isolated fixture; do not activate any external repository.
getent passwd alpm >/dev/null
sed -i "/^Architecture/a ParallelDownloads = 10\nDownloadUser = alpm" /etc/pacman.conf
pacman-conf --repo ayus-plan-lab Server | grep -Fx "http://127.0.0.1:$port/secondary"
pacman-conf DownloadUser | grep -Fx alpm
pacman-conf ParallelDownloads | grep -Fx 10
if pacman-conf | grep -E '^DisableSandbox'; then exit 1; fi
echo NATIVE_FULL_PACMAN_SANDBOX_CONFIG_PASS
# A historical known pending configuration is never executed or merged by
# the transaction. Preserve any pre-existing real pacnew in the container.
if [[ ! -e /etc/pacman.conf.pacnew ]]; then
    install -m644 tests/fixtures/ayusos-pacman-more-c0ea368.conf /etc/pacman.conf.pacnew
    owned_parity_pacnew=true
fi
sha256sum /etc/pacman.conf /etc/pacman.conf.pacnew "$root/range-servers.conf" >"$root/parity-config.sha"
prepare_range_plan(){
  runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan >"$out/range-plan.json"
  id=$(python -c 'import json,sys;print(json.load(open(sys.argv[1]))["id"])' "$out/range-plan.json")
}
cache=/var/cache/pacman/pkg
archive="$range_test_archive"
test ! -e "$cache/$archive"
# Actual bytes from the intended signed package; server deliberately refuses
# resume even though the partial length itself is valid.
head -c 100 "$root/repo/$archive" >"$cache/$archive.part"
chmod 644 "$cache/$archive.part"
printf 'unrelated sentinel' >"$cache/ayusos-unrelated-sentinel.pkg.tar.zst.part"
sha256sum "$cache/ayusos-unrelated-sentinel.pkg.tar.zst.part" >"$root/unrelated.sha"
prepare_range_plan
# Compare the official interactive backend's actual ALPM path in precisely
# this disposable fixture. Test-only --noconfirm on a controlled signed
# package; the product never invokes this command or blindly accepts answers.
approved="$id"
cp "$out/range-plan.json" "$out/parity-original-plan.json"
pacman -Q >"$root/parity-before"
sha256sum "$root/http/secondary/ayus-plan-lab.db"* "$root/http/secondary/$archive"* >"$root/parity-remote.sha"
cli_rc=0
pacman -Syu --noconfirm --noprogressbar >"$out/parity-cli-first.log" 2>&1 || cli_rc=$?
echo "PARITY_CLI_FIRST_EXIT $cli_rc"
cat "$out/parity-cli-first.log"
if [[ $cli_rc != 0 ]]; then
    grep -F '416' "$out/parity-cli-first.log"
    pacman -Q | cmp - "$root/parity-before"
    test ! -e "$lock"
    stat -c '%F %s %a %u %i' "$cache/$archive.part" >"$out/parity-cli-part-after-failure" 2>&1 || true
    pacman -Syu --noconfirm --noprogressbar >"$out/parity-cli-second.log" 2>&1
    echo PARITY_CLI_SECOND_FRESH_PASS
else
    echo PARITY_CLI_ONE_ATTEMPT_PASS
fi
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 5.0
sha256sum -c "$root/parity-config.sha"
sha256sum -c "$root/parity-remote.sha"
pacman -Q >"$root/parity-cli-after"
# Restore the *signed synthetic* baseline in the same disposable test
# container, with the same package hashes, repos and config, then re-seed
# exactly the same partial. Not a real system downgrade or product action.
previous="$root/repo/ayus-plan-test-fixture-4.0-1-any.pkg.tar.zst"
gpg --batch --verify "$previous.sig" "$previous"
pacman -U --noconfirm --noprogressbar "$previous" >"$out/parity-restore-fixture.log" 2>&1
pacman -Q | cmp - "$root/parity-before"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 4.0
test ! -e "$lock"
rm -f -- "$cache/$archive" "$cache/$archive.sig" "$cache/$archive.part"
head -c 100 "$root/repo/$archive" >"$cache/$archive.part"
chmod 644 "$cache/$archive.part"
prepare_range_plan
test "$id" = "$approved"
sha256sum -c "$root/parity-config.sha"
sha256sum -c "$root/parity-remote.sha"
echo PARITY_SAME_APPROVED_SIGNED_PLAN_PASS
stat -c "%n %F %s %a %u %i" "$cache/$archive.part" >"$out/range-initial-cache.log"
rc=0
"$helper" "$id" "$digest" >"$out/range-applied.json" 2>"$out/range-applied.log" || rc=$?
cat "$out/range-applied.log"
cat "$root/range-http.log"
test "$rc" = 0
grep -F 'HTTP 416' "$out/range-applied.log"
grep -F 'descarga parcial incompatible' "$out/range-applied.log"
test "$(grep -Fc 'descarga parcial incompatible' "$out/range-applied.log")" = 1
grep -F "PACKAGE $archive RANGE bytes=100-" "$root/range-http.log"
grep -F "PACKAGE $archive RANGE NONE" "$root/range-http.log"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 5.0
sha256sum -c "$root/unrelated.sha"
test ! -e "$lock"
pacman -Q | cmp - "$root/parity-cli-after"
sha256sum -c "$root/parity-config.sha"
sha256sum -c "$root/parity-remote.sha"
echo PARITY_CLI_AND_HELPER_SIGNED_FINAL_STATE_PASS
echo AYUSOS_HTTP416_EXACT_SIGNED_PLAN_RECOVERY_PASS
# Next signed version on the same isolated checked repository.
sleep 1
build 6.0
archive=ayus-plan-test-fixture-6.0-1-any.pkg.tar.zst
cp -L "$root/repo/ayus-plan-lab.db" "$root/repo/ayus-plan-lab.db.sig" "$root/http/secondary/"
cp "$root/repo/$archive"* "$root/http/secondary/"
prepare_range_plan
printf always >"$root/http/mode"
pacman -Q >"$root/range-before"
# No partial: not a resume error, never start an automatic second transaction.
rc=0
"$helper" "$id" "$digest" >"$out/range-no-part.json" 2>"$out/range-no-part.log" || rc=$?
test "$rc" = 6
if grep -F 'descarga parcial incompatible' "$out/range-no-part.log"; then exit 1; fi
test ! -s "$out/range-no-part.json"
pacman -Q | cmp - "$root/range-before"
test ! -e "$lock"
echo AYUSOS_HTTP416_NO_PART_NO_RETRY_PASS
# All servers still fail after the one permitted fresh download.
head -c 100 "$root/repo/$archive" >"$cache/$archive.part"
chmod 644 "$cache/$archive.part"
rc=0
"$helper" "$id" "$digest" >"$out/range-exhausted.json" 2>"$out/range-exhausted.log" || rc=$?
test "$rc" = 6
test "$(grep -Fc 'descarga parcial incompatible' "$out/range-exhausted.log")" = 1
test ! -s "$out/range-exhausted.json"
pacman -Q | cmp - "$root/range-before"
test ! -e "$lock"
sha256sum -c "$root/unrelated.sha"
echo AYUSOS_HTTP416_EXHAUSTED_ONE_RETRY_PASS
# A custom cache may hold a partial, but recovery must not move it.
install -d -m755 "$root/custom-cache"
head -c 100 "$root/repo/$archive" >"$root/custom-cache/$archive.part"
chmod 644 "$root/custom-cache/$archive.part"
sha256sum "$root/custom-cache/$archive.part" >"$root/custom-part.sha"
cp -a /etc/pacman.conf "$root/range-default.conf"
sed -i "/^Architecture/a CacheDir = $root/custom-cache/" /etc/pacman.conf
prepare_range_plan
rc=0
"$helper" "$id" "$digest" >"$out/range-custom.json" 2>"$out/range-custom.log" || rc=$?
test "$rc" = 6
if grep -F 'descarga parcial incompatible' "$out/range-custom.log"; then exit 1; fi
if [[ -e "$root/custom-cache/$archive.part" ]]; then sha256sum -c "$root/custom-part.sha"; else echo CUSTOM_PART_DISCARDED_BY_ALPM; fi
# The helper must never quarantine or rewrite anything in this custom cache.
if find "$root/custom-cache" -maxdepth 1 -name ".ayusos-range-*" | grep -q .; then exit 1; fi
pacman -Q | cmp - "$root/range-before"
cp -a "$root/range-default.conf" /etc/pacman.conf
prepare_range_plan
echo AYUSOS_HTTP416_CUSTOM_CACHE_NO_RETRY_PASS
# Re-seed a partial and serve corrupt bytes on the fresh retrieval only:
# real ALPM package SHA/signature rejection must not yield success.
printf range >"$root/http/mode"
head -c 100 "$root/repo/$archive" >"$cache/$archive.part"
chmod 644 "$cache/$archive.part"
cp "$root/http/secondary/$archive" "$root/original-archive"
python - "$root/http/secondary/$archive" <<'PYBAD'
from pathlib import Path
import sys
p=Path(sys.argv[1]);b=bytearray(p.read_bytes());b[len(b)//2]^=1;p.write_bytes(b)
PYBAD
rc=0
"$helper" "$id" "$digest" >"$out/range-bad.json" 2>"$out/range-bad.log" || rc=$?
test "$rc" = 5
test "$(grep -Fc 'descarga parcial incompatible' "$out/range-bad.log")" = 1
test ! -s "$out/range-bad.json"
pacman -Q | cmp - "$root/range-before"
test ! -e "$lock"
echo AYUSOS_HTTP416_BAD_HASH_REJECTED_PASS
# The test mirror ignores Range (returns full HTTP200). Actual curl/ALPM
# must either safely retry itself or use our once-only recovery, never
# append a full package to a partial and bypass SHA/signature validation.
rm -f -- "$cache/$archive" "$cache/$archive.sig" "$cache/$archive.part"
cp "$root/original-archive" "$root/http/secondary/$archive"
printf ignore >"$root/http/mode"
range_log_start=$(wc -l <"$root/range-http.log")
head -c 100 "$root/repo/$archive" >"$cache/$archive.part"
chmod 644 "$cache/$archive.part"
"$helper" "$id" "$digest" >"$out/range-ignored.json" 2>"$out/range-ignored.log"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 6.0
tail -n +"$((range_log_start+1))" "$root/range-http.log" >"$out/range-ignored-http.log"
grep -F "PACKAGE $archive RANGE bytes=100-" "$out/range-ignored-http.log"
grep -F "PACKAGE $archive RANGE NONE" "$out/range-ignored-http.log"
test "$(grep -Fc 'descarga parcial incompatible' "$out/range-ignored.log" || true)" -le 1
sha256sum -c "$root/unrelated.sha"
test ! -e "$lock"
echo AYUSOS_IGNORED_RANGE_SIGNED_INSTALL_PASS
rm -f -- "$cache/ayusos-unrelated-sentinel.pkg.tar.zst.part"
# Keep the separate index-unavailable test on a still-pending signed proposal.
sleep 1
build 7.0
cp -L "$root/repo/ayus-plan-lab.db" "$root/repo/ayus-plan-lab.db.sig" "$root/http/secondary/"
prepare_range_plan
# An approved signed plan exists, but neither configured server can now serve
# its repository index. A refresh failure is distinct from a package download
# or a hook failure and must never lead to a retry of the old approval.
sleep 1
rm -f "$root/http/primary/ayus-plan-lab.db" "$root/http/secondary/ayus-plan-lab.db"
pacman -Q >"$root/pre-index-failure"
rc=0
runuser -u ayus-test -- env HOME=/home/ayus-test /usr/bin/ayusos-software-plan > "$out/repo-index-unavailable-plan.json" || rc=$?
test "$rc" = 5
cat "$out/repo-index-unavailable-plan.json"
grep -F '"reason":"repository-index-download"' "$out/repo-index-unavailable-plan.json"
install -d -o ayus-test -g ayus-test "$root/failure-state" "$root/failure-settings/arch-update"
printf 'NoAUR\nNoFlatpak\n' > "$root/failure-settings/arch-update/arch-update.conf"
rc=0
runuser -u ayus-test -- env HOME=/home/ayus-test XDG_STATE_HOME="$root/failure-state" XDG_CONFIG_HOME="$root/failure-settings" /usr/bin/python3 -I /usr/lib/ayusos/software-check.py || rc=$?
test "$rc" = 19
grep -F 'repository-index-download' "$root/failure-state/arch-update/last_updates_failure"
echo AYUSOS_REAL_CHECKER_INDEX_DIAGNOSTIC_PASS
# Remove only the disposable local sync index to force remote retrieval rather
# than an If-Modified-Since cache response. No installed-package state changes.
rm -f /var/lib/pacman/sync/ayus-plan-lab.db /var/lib/pacman/sync/ayus-plan-lab.db.sig
rc=0
"$helper" "$id" "$digest" > "$out/repo-index-unavailable-result" 2> "$out/repo-index-unavailable.log" || rc=$?
cat "$out/repo-index-unavailable.log"
echo "Index refresh helper exit=$rc"
test "$rc" = 7
test ! -s "$out/repo-index-unavailable-result"
grep -F 'No se inició la instalación' "$out/repo-index-unavailable.log"
pacman -Q >"$root/post-index-failure"
cmp "$root/pre-index-failure" "$root/post-index-failure"
test "$(cat /usr/share/ayus-plan-test-fixture/value)" = 6.0
test ! -e "$lock"
echo AYUSOS_REPOSITORY_INDEX_DOWNLOAD_PRETRANSACTION_REPORTED
