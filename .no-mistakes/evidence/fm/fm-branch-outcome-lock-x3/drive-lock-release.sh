#!/usr/bin/env bash
# Drives bin/fm-branch-outcome.sh (target worktree, and base commit copy) against a
# disposable FM_HOME and reports whether the outcome store lock survives a failed command.
set -u
ROOT=$1; BASEROOT=$2
run_set() {
  local label=$1 root=$2 home lock st cmd
  home=$(mktemp -d "${TMPDIR:-/tmp}/fm-outlock.XXXXXX"); mkdir -p "$home/state"
  lock="$home/state/.branch-outcomes.lock"
  echo "== $label =="
  FM_HOME="$home" "$root/bin/fm-branch-outcome.sh" append --task task-1 --verdict captain --summary 'needs a look' >/dev/null; echo "append exit=$?"
  FM_HOME="$home" "$root/bin/fm-branch-outcome.sh" unread >/dev/null; echo "healthy unread exit=$? lock_left=$([ -e "$lock" ] && echo yes || echo no)"
  printf 'garbage\n' > "$home/state/.branch-outcomes-cursor"
  for cmd in unprocessed unread startup-replay; do
    st=0; err=$(FM_HOME="$home" "$root/bin/fm-branch-outcome.sh" "$cmd" 2>&1 >/dev/null) || st=$?
    echo "$cmd (malformed cursor) exit=$st lock_left=$([ -e "$lock" ] || [ -L "$lock" ] && echo yes || echo no) stderr='$(printf %s "$err" | head -1)'"
    trash "$lock" 2>/dev/null || true
  done
  printf '1\n' > "$home/state/.branch-outcomes-cursor"
  fb=$(mktemp -d); printf '#!/bin/sh\nexit 1\n' > "$fb/mv"; chmod +x "$fb/mv"
  st=0; PATH="$fb:$PATH" FM_HOME="$home" "$root/bin/fm-branch-outcome.sh" mark-processed --through 1 >/dev/null 2>&1 || st=$?
  echo "mark-processed (mv fails) exit=$st lock_left=$([ -e "$lock" ] || [ -L "$lock" ] && echo yes || echo no)"
  trash "$lock" "$fb" 2>/dev/null || true
  # held-lock child must not drop the parent's lock
  printf 'garbage\n' > "$home/state/.branch-outcomes-cursor"
  FM_HOME="$home" bash -c '. "$1/bin/fm-wake-lib.sh"; fm_lock_acquire_wait "$2"; "$1/bin/fm-branch-outcome.sh" processed-init --held-lock >/dev/null 2>&1; echo "processed-init --held-lock child exit=$? parent_lock_still_held=$([ -e "$2" ] || [ -L "$2" ] && echo yes || echo no)"; fm_lock_release "$2"' _ "$root" "$lock"
  # healthy path after failures: a fresh append still works and leaves no lock
  printf '1\n' > "$home/state/.branch-outcomes-cursor"
  FM_HOME="$home" "$root/bin/fm-branch-outcome.sh" append --task task-2 --verdict captain --summary 'second' >/dev/null; echo "follow-up append exit=$? lock_left=$([ -e "$lock" ] && echo yes || echo no)"
  FM_HOME="$home" "$root/bin/fm-branch-outcome.sh" unread | jq -c '{seq,task}'
  trash "$home"
}
run_set "BASE ed4e60c0 (before fix)" "$BASEROOT"
run_set "TARGET 0a174e2b (after fix)" "$ROOT"
