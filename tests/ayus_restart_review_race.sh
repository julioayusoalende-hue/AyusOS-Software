#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Actual desktop restart review entry point. The real helper takes the real
# operation/consulta flocks; only systemd/database observations are simulated
# in this disposable Xvfb container. No real restart command is allowed.
set -euo pipefail
out=${1:?Evidence directory}
export XDG_STATE_HOME="$out/state" XDG_RUNTIME_DIR="$out/runtime" QT_QPA_PLATFORM=xcb LC_ALL=C.UTF-8
mkdir -p "$XDG_STATE_HOME/arch-update" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
state="$XDG_STATE_HOME/arch-update"
touch "$state/consulta.lock" "$state/operation.lock"
log="$XDG_STATE_HOME/review.log"
mode="$XDG_STATE_HOME/mode"
pid= lock_pid=
cleanup() {
  [[ -z "$pid" ]] || kill "$pid" 2>/dev/null || :
  [[ -z "$lock_pid" ]] || kill "$lock_pid" 2>/dev/null || :
}
trap cleanup EXIT
wait_for() {
  for _ in {1..100}; do if "$@"; then return 0; fi; sleep .1; done
  echo "Timed out: $*" >&2; cat "$log" >&2 || :; return 1
}
visible() { xdotool search --onlyvisible --name "$1" | head -1; }
no_window() { ! xdotool search --onlyvisible --name '^AyusOS Software' >/dev/null 2>&1; }
logged() { grep -Fxq "$1" "$log"; }
hold() {
  rm -f "$XDG_STATE_HOME/locked" "$XDG_STATE_HOME/unlock"
  flock -x "$state/$1" bash -c 'touch "$XDG_STATE_HOME/locked"; while [[ ! -e "$XDG_STATE_HOME/unlock" ]]; do sleep .1; done' &
  lock_pid=$!
  wait_for test -f "$XDG_STATE_HOME/locked"
}
release() { touch "$XDG_STATE_HOME/unlock"; wait "$lock_pid"; lock_pid=; }
launch() { "$@" >"$out/review-output.log" 2>&1 & pid=$!; }
exit_with() {
  local expected=$1 rc=0
  wait_for bash -c '[[ ! -e /proc/$1/stat ]] || [[ $(awk "{print \$3}" /proc/$1/stat) == Z ]]' _ "$pid"
  wait "$pid" || rc=$?
  test "$rc" = "$expected"
  pid=
}
close_dialog() { local wid; wid=$(visible "$1"); xdotool windowfocus --sync "$wid"; xdotool key Return; }
# Negative control: identical old entrypoint shows false warning while the
# post-update checker holds consulta.lock. Dismiss, then release.
echo recommended >"$mode"; : >"$log"; hold consulta.lock
launch /tmp/ayusos-software-tray-before --after-update
wait_for logged 'pending=17'
wait_for visible '^AyusOS Software$'
magick import -window "$(visible '^AyusOS Software$')" "$out/before-busy-warning.png"
close_dialog '^AyusOS Software$'
exit_with 1
release
echo BEFORE_BUSY_FALSE_WARNING_REPRODUCED_PASS
# Candidate: same exact entry point and real lock, no warning; wait through
# acquisition, preserve reboot recommendation, dismiss without any action.
for lock in consulta.lock operation.lock; do
  : >"$log"; hold "$lock"
  launch /usr/bin/ayusos-software-tray --after-update
  wait_for logged 'pending=17'
  sleep .5
  no_window
  release
  wait_for visible '^AyusOS Software · Reinicios pendientes$'
  magick import -window "$(visible '^AyusOS Software · Reinicios pendientes$')" "$out/after-${lock}.png"
  close_dialog '^AyusOS Software · Reinicios pendientes$'
  exit_with 0
  logged 'pending=0'
  ! grep -v '^pending=' "$log"
done
echo AFTER_BUSY_RECOMMENDATION_RETAINED_CANCEL_PASS
# Check completed, recommendation became empty: no dialog or operation.
echo empty >"$mode"; : >"$log"; hold consulta.lock
launch /usr/bin/ayusos-software-tray --after-update
wait_for logged 'pending=17'; no_window; release
exit_with 0; logged 'pending=0'; no_window
echo AFTER_BUSY_NO_RECOMMENDATION_QUIET_PASS
# Manual review while busy is clearly informational and does not retry.
: >"$log"; hold consulta.lock
launch /usr/bin/ayusos-software-tray --review
wait_for logged 'pending=17'
wait_for visible '^AyusOS Software · Reinicios pendientes$'
close_dialog '^AyusOS Software · Reinicios pendientes$'
exit_with 17; test "$(wc -l <"$log")" = 1; release
echo MANUAL_BUSY_NOT_FAILURE_PASS
# Diagnostic failures still warn and cannot launch an action or retry.
for failure in error malformed; do
    echo "$failure" >"$mode"; : >"$log"
    launch /usr/bin/ayusos-software-tray --after-update
    wait_for visible '^AyusOS Software$'
    close_dialog '^AyusOS Software$'; exit_with 1
    test "$(wc -l <"$log")" = 1
done
echo REAL_DIAGNOSTIC_AND_MALFORMED_STILL_WARN_PASS
