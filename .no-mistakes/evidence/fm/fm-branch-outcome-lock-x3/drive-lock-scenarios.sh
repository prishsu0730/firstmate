#!/usr/bin/env bash
# Drives bin/fm-branch-outcome.sh from repo root $1 against a throwaway FM_HOME.
set -u
ROOT=$1
W=$(mktemp -d "${TMPDIR:-/tmp}/fm-outcome-lock.XXXXXX")
H="$W/home"; S="$H/state"; L="$S/.branch-outcomes.lock"; mkdir -p "$S" "$W/fakebin"
O="$ROOT/bin/fm-branch-outcome.sh"
lockstate() { if [ -e "$L" ] || [ -L "$L" ]; then echo "LOCK LEFT BEHIND"; else echo "lock released"; fi; }
run() { local rc=0; out=$(FM_HOME="$H" "$O" "$@" 2>&1) || rc=$?; printf '$ fm-branch-outcome.sh %s -> exit %s | %s\n' "$*" "$rc" "$(lockstate)"; [ -n "$out" ] && printf '    %s\n' "$out" | head -4; }
echo "== S1 happy path: append, unread, present, mark-read, unprocessed, mark-processed"
run append --task task-1 --verdict captain --summary 'needs a look'
run append --task task-1 --verdict routine --summary 'merged fine'
run unread
run present
run mark-read --through 2
run unprocessed
run mark-processed --through 1
run unprocessed
run list
echo "== S2 malformed cursor: unprocessed / unread / startup-replay fail mid-command"
printf 'garbage\n' > "$S/.branch-outcomes-cursor"
for c in unprocessed unread startup-replay; do run "$c"; done
echo "== S3 mark-processed whose final marker write (mv) fails"
printf '2\n' > "$S/.branch-outcomes-cursor"; printf '0\n' > "$S/.branch-outcomes-processed"
printf '#!/bin/sh\nexit 1\n' > "$W/fakebin/mv"; chmod +x "$W/fakebin/mv"
rc=0; PATH="$W/fakebin:$PATH" FM_HOME="$H" "$O" mark-processed --through 1 >/dev/null 2>&1 || rc=$?
echo "\$ mark-processed --through 1 (mv broken) -> exit $rc | $(lockstate)"
echo "== S4 after failures, next command runs at once (no wait on a leftover lock)"
start=$SECONDS; run unprocessed; echo "    took $((SECONDS-start))s"
echo "== S5 --held-lock child fails: parent's lock must stay"
printf 'garbage\n' > "$S/.branch-outcomes-cursor"
FM_HOME="$H" bash -c '. "$1/bin/fm-wake-lib.sh"; fm_lock_acquire_wait "$2"
 rc=0; "$1/bin/fm-branch-outcome.sh" processed-init --held-lock >/dev/null 2>&1 || rc=$?
 if [ -e "$2" ] || [ -L "$2" ]; then echo "child exit $rc | parent lock still held (correct)"; else echo "child exit $rc | PARENT LOCK REMOVED"; fi
 fm_lock_release "$2"' _ "$ROOT" "$L"
echo "    after parent release: $(lockstate)"
echo "WORKDIR $W"
