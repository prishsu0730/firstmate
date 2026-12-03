#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables here are read by the files that source this one.
# Shared setup and helpers for tests/fm-daemon.test.sh and its -partN siblings.
# Sourced, never executed.

set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

DAEMON="$ROOT/bin/fm-supervise-daemon.sh"
AFK_START="$ROOT/bin/fm-afk-start.sh"
# Source the daemon's pure functions once. Its main loop is skipped under sourcing
# via a BASH_SOURCE guard, so only classify_*/housekeeping/escalate_*/afk_* and the
# pane/submit helpers become defined.
if [ -z "${FM_TEST_DAEMON_SOURCED:-}" ]; then
  export FM_TEST_DAEMON_SOURCED=1
  # shellcheck source=bin/fm-supervise-daemon.sh
  . "$DAEMON"
fi

TMP_ROOT=$(fm_test_tmproot fm-daemon-tests)
FM_DAEMON_PRIMARY_HARNESS=claude
export FM_DAEMON_PRIMARY_HARNESS

# What the pinned claude primary received: each typed line, with every
# record-backed doorbell followed by the envelope its record holds.
delivered_digest() {  # <sent-log>
  local line record
  while IFS= read -r line; do
    printf '%s\n' "$line"
    fm_operational_doorbell_path "$line" record || continue
    cat "$record" 2>/dev/null
    printf '\n'
  done <"$1"
}

# Byte size of a status log: the daemon records escalation progress as a
# position in the append-only stream, so a fixture that means "already escalated
# through here" writes that position.
log_size() { LC_ALL=C wc -c < "$1" | tr -d '[:space:]'; }

seen_through() {  # <state> <task>
  local state=$1 task=$2 key ident
  key=$(printf '%s' "$task" | tr ':/.' '___')
  ident=$(_fm_open_decisions_file_ident "$state/$task.status")
  printf '%s@%s' "$(log_size "$state/$task.status")" "$ident" > "$state/.subsuper-seen-status-$key"
}

test_busy_inbox_escalation_reaches_supervision() {
  local variant=$1 mode=$2 dir state task=busy-inbox win gen pane reason detail buffer sent drain
  dir=$(make_supercase "busy-inbox-$variant-$mode"); state="$dir/state"
  win="sess:fm-$task"; pane="$dir/pane.txt"; sent="$dir/sent.log"
  buffer="$state/.subsuper-escalations"; drain="$dir/daemon-bin"
  printf '%s\n' "$mode" > "$state/.afk"
  printf 'working: processing instructions\n' > "$state/$task.status"
  fm_write_meta "$state/$task.meta" "window=$win" "backend=tmux" "harness=claude"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" "$task")
  "$ROOT/bin/fm-busy-event.sh" apply "$state" "$task" busy --gen "$gen" \
    --source claude-hook --event UserPromptSubmit
  printf 'Question awaiting an answer\n' > "$pane"
  PATH="$dir/fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$pane" \
    stale_window_is_busy "$win" "$state" || fail "inbox consumer fixture is not busy"
  case "$variant" in
    stuck)
      detail="unread firstmate instruction: stuck-busy after 2 consecutive busy-deferred due doorbells; $state/$task.inbox/001.msg stays unhandled and no doorbell was typed; inspect the worker"
      ;;
    write)
      detail="steering-inbox busy bookkeeping unwritable: $state/$task.inbox/.busy-state cannot be written while $state/$task.inbox/001.msg stays unhandled; inspect the inbox directory"
      ;;
    reset)
      detail="steering-inbox busy bookkeeping unwritable: $state/$task.inbox/.busy-state cannot be reset after a non-busy check; inspect the inbox directory"
      ;;
  esac
  reason="stale: $win ($detail)"
  mkdir "$drain"
  cat > "$drain/fm-wake-drain.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = --ack-through ]; then printf '%s\n' ack >> "$dir/acked"; exit 0; fi
if [ "\${FM_TEST_WAKE_FALLBACK:-0}" != 1 ]; then
  printf '1\t1\tstale\t$win\t%s\n' "$reason"
fi
printf 'WAKE_ACK_REQUIRED: inbox --ack-through 1 --recovery-generation gen\n' >&2
EOF
  chmod +x "$drain/fm-wake-drain.sh"
  FM_DAEMON_DIR="$drain" FM_ESCALATE_BATCH_SECS=999999 handle_durable_wakes "$reason" "$state" \
    || fail "$variant $mode inbox wake was not handled"
  [ "$(cat "$buffer" 2>/dev/null)" = "${reason#stale: }" ] \
    || fail "$variant $mode inbox escalation was absorbed before supervision"
  [ "$(cat "$dir/acked")" = ack ] || fail "buffered inbox wake was not acknowledged once"
  [ "$(status_seen_offset "$state" "$task")" = 0 ] || fail "inbox escalation consumed worker status"
  [ ! -e "$state/.subsuper-stale-$task" ] || fail "inbox escalation entered transient stale recovery"
  PATH="$dir/fakebin:$PATH" FM_FAKE_TMUX_WINDOW="$win" FM_FAKE_TMUX_CAPTURE="$pane" \
    FM_STATE_OVERRIDE="$state" FM_STALE_ESCALATE_SECS=0 FM_ESCALATE_BATCH_SECS=999999 housekeeping "$state"
  [ "$(cat "$buffer")" = "${reason#stale: }" ] || fail "busy housekeeping lost the inbox escalation"
  printf '❯ \n' > "$pane"
  PATH="$dir/fakebin:$PATH" FM_FAKE_TMUX_SENT="$sent" FM_FAKE_TMUX_CAPTURE="$pane" \
    FM_SUPERVISOR_BACKEND=tmux FM_SUPERVISOR_TARGET=sess:supervisor escalate_flush "$state" \
    || fail "$variant $mode inbox escalation did not reach the supervisor"
  assert_contains "$(delivered_digest "$sent")" "${reason#stale: }" "supervisor digest lost the inbox reason"
  [ ! -s "$buffer" ] || fail "delivered inbox escalation stayed buffered"

  rm "$buffer" "$dir/acked"
  mkdir "$buffer"
  ! FM_DAEMON_DIR="$drain" FM_ESCALATE_BATCH_SECS=999999 handle_durable_wakes "$reason" "$state" 2>/dev/null \
    || fail "unwritable inbox escalation buffer acknowledged its wake"
  [ ! -e "$dir/acked" ] || fail "failed inbox buffering acknowledged the wake"
  rmdir "$buffer"
  FM_DAEMON_DIR="$drain" FM_ESCALATE_BATCH_SECS=999999 FM_TEST_WAKE_FALLBACK=1 \
    handle_durable_wakes "$reason" "$state" || fail "inbox fallback reason did not recover"
  [ "$(cat "$buffer")" = "${reason#stale: }" ] || fail "fallback lost the inbox escalation"
  [ "$(cat "$dir/acked")" = ack ] || fail "recovered inbox buffering did not acknowledge the wake"
  pass "$variant inbox escalation reaches supervision in $mode mode and survives buffering failure"
}
