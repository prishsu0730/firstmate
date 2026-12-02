#!/usr/bin/env bash
# Part 2 of the tests/fm-daemon.test.sh cases; that file describes the subject.

# shellcheck source=tests/fm-daemon-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-daemon-helpers.sh"

# The reported bug in away mode: the captain is away, a worker reports something
# the captain must hear, then keeps appending routine progress. Classifying only
# the last line self-handles the wake and the work stalls silently until the
# captain returns.
test_classify_signal_skips_turn_end_markers() {
  local dir state reader turn status out
  dir=$(make_supercase signal-turn-end); state="$dir/state"
  reader="$dir/identity-reader"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$reader"; chmod +x "$reader"
  turn="$state/task.turn-ended"; : > "$turn"
  out=$(FM_STATUS_IDENTITY_READER="$reader" classify_signal "$turn" "$state")
  case "$out" in self\|routine\ signal:*) ;;
    *) fail "an empty turn-end marker was not routine under unavailable identity: $out" ;;
  esac
  status="$state/task.status"
  printf 'blocked: release approval required\nworking: preparing notes\n' > "$status"
  out=$(classify_signal "$turn $status" "$state")
  case "$out" in escalate\|*"blocked: release approval required"*) ;;
    *) fail "a mixed turn-end and actionable status batch did not name the status event: $out" ;;
  esac
  pass "turn-end markers stay routine while mixed actionable status batches escalate"
}

test_classify_signal_survives_a_later_routine_append() {
  local dir state out
  dir=$(make_supercase classify-masked)
  state="$dir/state"

  printf 'working: setup\nblocked [key=release]: cannot reach the release host\nfailed: release verification broke\nworking: retrying the upload\n' \
    > "$state/mask-b1.status"
  out=$(FM_STATE_OVERRIDE="$state" classify_signal "$state/mask-b1.status" "$state")
  case "$out" in
    escalate\|*) ;;
    *) fail "a blocker hidden behind a later working: line was self-handled: $out" ;;
  esac
  case "$out" in
    *"blocked [key=release]: cannot reach the release host"*"failed: release verification broke"*) ;;
    *) fail "the escalation did not report every actionable event before its endpoint: $out" ;;
  esac

  # The captain-reported shape: a finished release/install followed by routine
  # cleanup chatter must still reach an away captain.
  printf 'working: publishing\ndone: release 1.4.0 published and installed\nworking: cleaning the build dir\n' \
    > "$state/mask-r1.status"
  out=$(FM_STATE_OVERRIDE="$state" classify_signal "$state/mask-r1.status" "$state")
  case "$out" in
    escalate\|*) ;;
    *) fail "a release/install completion hidden behind later routine appends was self-handled: $out" ;;
  esac
  case "$out" in
    *"done: release 1.4.0 published and installed"*) ;;
    *) fail "the escalation named the routine line instead of the completion: $out" ;;
  esac

  # Once escalated through the end of the log, a further routine append is
  # routine again: the fix must not turn every later signal into a re-escalation.
  seen_through "$state" "mask-b1"
  printf 'working: still retrying\n' >> "$state/mask-b1.status"
  out=$(FM_STATE_OVERRIDE="$state" classify_signal "$state/mask-b1.status" "$state")
  case "$out" in
    self\|*) ;;
    *) fail "a routine append after the blocker was escalated re-escalated it: $out" ;;
  esac
  pass "an actionable event is escalated to an away captain despite later routine appends"
}

# The away-mode backstop must reach the same event when the per-wake path never
# ran, which is exactly what it exists for.
test_classification_commits_its_captured_endpoint() {
  local dir state capture out captured
  dir=$(make_supercase captured-endpoint); state="$dir/state"
  capture="$dir/endpoints"
  printf 'done: first release complete\n' > "$state/race-r1.status"
  out=$(FM_STATUS_SPAN_ENDPOINT_FILE="$capture" \
    classify_signal "$state/race-r1.status" "$state")
  case "$out" in escalate\|*) ;; *) fail "the first event did not classify actionable: $out" ;; esac
  captured=$(log_size "$state/race-r1.status")
  printf 'failed: second release verification failed\n' >> "$state/race-r1.status"
  mark_escalated_seen "$state" "$capture"
  [ "$(status_seen_offset "$state" race-r1)" = "$captured" ] \
    || fail "the daemon advanced past bytes appended after classification"
  out=$(classify_signal "$state/race-r1.status" "$state")
  case "$out" in
    escalate\|*"failed: second release verification failed"*) ;;
    *) fail "an event appended between classification and commit was lost: $out" ;;
  esac
  pass "the daemon commits exactly the endpoint captured by classification"
}

test_stale_masked_event_escalates_at_captured_endpoint() {
  local dir state key out
  dir=$(make_supercase stale-masked); state="$dir/state"
  printf 'blocked: release host unavailable\nworking: retrying upload\n' > "$state/stale-r2.status"
  FM_ESCALATE_BATCH_SECS=999 handle_wake "stale: sess:fm-stale-r2" "$state"
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"blocked: release host unavailable"*) ;; *) fail "a stale wake hid the blocker behind routine progress: $out" ;; esac
  key=$(printf '%s' stale-r2 | tr ':/.' '___')
  [ "$(status_seen_offset "$state" stale-r2)" = "$(log_size "$state/stale-r2.status")" ] \
    || fail "the stale escalation did not commit its captured endpoint"
  pass "a stale wake escalates a blocker hidden by later progress"
}

test_stale_read_failure_surfaces_without_advancing_seen() {
  local dir state key out
  dir=$(make_supercase stale-unreadable); state="$dir/state"
  printf 'working: retrying upload\n' > "$state/stale-r3.status"
  key=$(printf '%s' stale-r3 | tr ':/.' '___')
  printf '3@%s' "$(_fm_open_decisions_file_ident "$state/stale-r3.status")" \
    > "$state/.subsuper-seen-status-$key"
  (
    # shellcheck disable=SC2329 # Invoked indirectly by the function under test.
    _fm_status_read_span() { return 1; }
    FM_ESCALATE_BATCH_SECS=999 handle_wake "stale: sess:fm-stale-r3" "$state"
  )
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"unreadable status span"*) ;; *) fail "a stale span read failure was silently absorbed" ;; esac
  [ "$(status_seen_offset "$state" stale-r3)" = 3 ] \
    || fail "a stale span read failure advanced the daemon seen marker"
  pass "a stale span read failure surfaces without advancing its marker"
}

test_recreated_status_rejects_captured_identity() {
  local dir state reader record rest endpoint ident out
  dir=$(make_supercase recreated-identity); state="$dir/state"
  reader="$dir/identity-reader"
  cat > "$reader" <<EOF
#!/usr/bin/env bash
cat "$dir/identity-value"
EOF
  chmod +x "$reader"
  printf '1:2:old-birth' > "$dir/identity-value"
  printf 'done: old task complete\n' > "$state/reused-r4.status"
  record=$(FM_STATUS_IDENTITY_READER="$reader" \
    status_span_first_actionable_record "$state/reused-r4.status" 0)
  endpoint=${record%%$'\t'*}; rest=${record#*$'\t'}; ident=${rest%%$'\t'*}
  rm -f "$state/reused-r4.status"
  printf 'blocked: replacement task needs captain\nworking: routine padding after replacement\n' \
    > "$state/reused-r4.status"
  printf '1:2:new-birth' > "$dir/identity-value"
  FM_STATUS_IDENTITY_READER="$reader" mark_status_seen "$state" reused-r4 "$endpoint" "$ident"
  [ ! -e "$state/.subsuper-seen-status-reused-r4" ] \
    || fail "a stale captured identity advanced the replacement task marker"
  out=$(FM_STATUS_IDENTITY_READER="$reader" classify_signal "$state/reused-r4.status" "$state")
  case "$out" in escalate\|*"blocked: replacement task needs captain"*) ;;
    *) fail "the replacement task blocker did not surface after identity rejection: $out" ;;
  esac
  pass "a recreated status rejects the old captured identity"
}

test_unverifiable_identity_surfaces_without_marker() {
  local dir state reader key out
  dir=$(make_supercase unverifiable-identity); state="$dir/state"
  reader="$dir/identity-reader"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$reader"; chmod +x "$reader"
  printf 'working: routine progress\n' > "$state/unknown-r5.status"
  key=$(printf '%s' unknown-r5 | tr ':/.' '___')
  (
    FM_STATUS_IDENTITY_READER="$reader" FM_ESCALATE_BATCH_SECS=999 \
      handle_wake "signal: $state/unknown-r5.status" "$state"
  )
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"unreadable status span"*) ;; *) fail "an unverifiable identity was silently absorbed" ;; esac
  [ "$(status_seen_offset "$state" unknown-r5)" = 0 ] \
    || fail "an unverifiable identity advanced the daemon classification position"
  pass "an unverifiable status identity surfaces without advancing markers"
}

test_status_read_failure_surfaces_without_advancing_seen() {
  local dir state key out
  dir=$(make_supercase unreadable-span); state="$dir/state"
  printf 'done: release complete\n' > "$state/read-r1.status"
  key=$(printf '%s' read-r1 | tr ':/.' '___')
  printf '3@%s' "$(_fm_open_decisions_file_ident "$state/read-r1.status")" \
    > "$state/.subsuper-seen-status-$key"
  (
    # shellcheck disable=SC2329 # Invoked indirectly by the function under test.
    last_status_line() { return 0; }
    # shellcheck disable=SC2329 # Invoked indirectly by the function under test.
    _fm_status_read_span() { return 1; }
    FM_ESCALATE_BATCH_SECS=999 handle_wake "signal: $state/read-r1.status" "$state"
  )
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"unreadable status span"*) ;; *) fail "a status span read failure was silently absorbed" ;; esac
  [ "$(status_seen_offset "$state" read-r1)" = 3 ] \
    || fail "a status span read failure advanced the daemon seen marker"
  pass "a status read failure surfaces without advancing the daemon suppressor"
}

test_catchall_advances_routine_then_surfaces_append() {
  local dir state out
  dir=$(make_supercase catchall-routine); state="$dir/state"
  printf 'working: routine history\nworking: still routine\n' > "$state/routine-r6.status"
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  [ "$(status_seen_offset "$state" routine-r6)" = "$(log_size "$state/routine-r6.status")" ] \
    || fail "routine catch-all classification did not advance its captured endpoint"
  printf 'blocked: appended after routine endpoint\n' >> "$state/routine-r6.status"
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"blocked: appended after routine endpoint"*) ;;
    *) fail "an actionable append after the routine endpoint did not surface: $out" ;;
  esac
  pass "catch-all routine scans advance before later actionable appends"
}

test_escalation_buffer_failure_retains_wake_and_position() {
  local dir state fakebin buffer out
  dir=$(make_supercase escalation-write-failure); state="$dir/state"; fakebin="$dir/daemon-bin"
  buffer="$state/.subsuper-escalations"
  printf 'blocked: release approval required\nworking: preparing notes\n' > "$state/write-r1.status"
  mkdir -p "$fakebin" "$buffer"
  cat > "$fakebin/fm-wake-drain.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = --ack-through ]; then printf '%s\n' ack >> "$dir/acked"; exit 0; fi
printf '1\t1\tsignal\twrite-r1.status\tsignal: $state/write-r1.status\n'
printf 'WAKE_ACK_REQUIRED: retry --ack-through 1 --recovery-generation gen\n' >&2
EOF
  chmod +x "$fakebin/fm-wake-drain.sh"

  ! FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" 2>/dev/null \
    || fail "an unwritable escalation buffer acknowledged the wake"
  [ ! -e "$dir/acked" ] || fail "a wake was acknowledged before its escalation was buffered"
  [ "$(status_seen_offset "$state" write-r1)" = 0 ] \
    || fail "a failed escalation append advanced the classification position"

  rmdir "$buffer"
  FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" \
    || fail "the wake did not recover after the escalation buffer became writable"
  out=$(cat "$buffer" 2>/dev/null || true)
  case "$out" in *"blocked: release approval required"*) ;;
    *) fail "the recovered wake did not buffer its actionable event: $out" ;;
  esac
  [ "$(status_seen_offset "$state" write-r1)" = "$(log_size "$state/write-r1.status")" ] \
    || fail "successful buffering did not advance the classification position"
  [ "$(wc -l < "$dir/acked" | tr -d ' ')" = 1 ] \
    || fail "the recovered durable wake was not acknowledged exactly once"
  pass "failed escalation writes retain durable wakes and classification positions"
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

test_busy_inbox_dispatch_preserves_other_stale_reasons() {
  local dir state detail
  dir=$(make_supercase inbox-dispatch-scope); state="$dir/state"
  printf 'working: processing instructions\n' > "$state/ordinary.status"
  for detail in \
    '' \
    'busy for 4000s without a turn boundary' \
    "unread firstmate instruction: $state/ordinary.inbox/001.msg still unhandled after 3 doorbell delivery attempts with an idle pane; inspect the worker" \
    'steering-inbox ladder bookkeeping unwritable: .ring-state cannot be written' \
    'steering-inbox retry mark unremovable: .retry-ring cannot be removed'; do
    FM_ESCALATE_BATCH_SECS=999999 handle_wake "stale: sess:fm-ordinary${detail:+ ($detail)}" "$state" \
      || fail "ordinary stale handling failed"
    [ ! -s "$state/.subsuper-escalations" ] || fail "inbox dispatch changed another stale reason: $detail"
    [ -e "$state/.subsuper-stale-ordinary" ] || fail "inbox dispatch bypassed ordinary stale recovery"
  done
  pass "inbox dispatch preserves ordinary stale, busy-turn, and other doorbell routing"
}

test_catchall_buffer_failure_preserves_position() {
  local dir state buffer out
  dir=$(make_supercase catchall-write-failure); state="$dir/state"
  buffer="$state/.subsuper-escalations"
  printf 'failed: release verification broke\nworking: collecting logs\n' > "$state/catch-write-r2.status"
  mkdir "$buffer"
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state" 2>/dev/null || true
  [ "$(status_seen_offset "$state" catch-write-r2)" = 0 ] \
    || fail "a failed catch-all append advanced the classification position"

  rmdir "$buffer"
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  out=$(cat "$buffer" 2>/dev/null || true)
  case "$out" in *"failed: release verification broke"*) ;;
    *) fail "the catch-all did not retry its actionable event after recovery: $out" ;;
  esac
  [ "$(status_seen_offset "$state" catch-write-r2)" = "$(log_size "$state/catch-write-r2.status")" ] \
    || fail "the recovered catch-all did not advance its classification position"
  pass "catch-all markers advance only after escalation buffering succeeds"
}

test_durable_wake_failure_retains_entire_batch() {
  local dir state fakebin attempts
  dir=$(make_supercase durable-failure); state="$dir/state"; fakebin="$dir/daemon-bin"; attempts="$dir/attempts"
  mkdir -p "$fakebin"
  cat > "$fakebin/fm-wake-drain.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = --ack-through ]; then printf ack > "$dir/acked"; exit 0; fi
printf '1\t1\tsignal\ttask.status\tsignal: first\n1\t2\theartbeat\theartbeat\theartbeat\n'
printf 'WAKE_ACK_REQUIRED: retry --ack-through 2 --recovery-generation gen\n' >&2
EOF
  chmod +x "$fakebin/fm-wake-drain.sh"
  (
    FM_DAEMON_DIR="$fakebin"
    handle_wake() { printf '%s\n' "$1" >> "$attempts"; [ "$1" != 'signal: first' ]; }
    ! handle_durable_wakes fallback "$state"
  ) || fail "a failed wake classification was acknowledged"
  [ "$(wc -l < "$attempts" | tr -d ' ')" = 2 ] \
    || fail "a failed wake prevented later batch entries from being accounted"
  [ ! -e "$dir/acked" ] || fail "a partially handled durable batch was acknowledged"
  pass "classification failure retains the complete durable wake batch"
}

test_missing_status_stale_is_acknowledged_without_diagnostic() {
  local dir state fakebin
  dir=$(make_supercase durable-no-status); state="$dir/state"; fakebin="$dir/daemon-bin"
  mkdir -p "$fakebin"
  cat > "$fakebin/fm-wake-drain.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = --ack-through ]; then printf '%s\n' ack >> "$dir/acked"; exit 0; fi
printf '1\t1\tstale\tmissing-r8\tstale: sess:fm-missing-r8\n'
printf 'WAKE_ACK_REQUIRED: ordinary --ack-through 1 --recovery-generation gen\n' >&2
EOF
  chmod +x "$fakebin/fm-wake-drain.sh"
  FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" \
    || fail "a stale wake without a status file was retained for retry"
  FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" \
    || fail "repeated missing-status handling became a classification failure"
  [ "$(wc -l < "$dir/acked" | tr -d ' ')" = 2 ] \
    || fail "a missing-status stale wake was not acknowledged"
  [ ! -s "$state/.subsuper-escalations" ] \
    || fail "a missing status file produced an unreadable-span escalation"
  pass "missing-status stale wakes remain ordinary and acknowledgeable"
}

test_transient_unreadable_signal_recovers_without_advancing() {
  local dir state fakebin out key
  dir=$(make_supercase durable-unreadable); state="$dir/state"; fakebin="$dir/daemon-bin"
  printf 'blocked: status cannot be classified\n' > "$state/unreadable-r7.status"
  mkdir -p "$fakebin"
  cat > "$fakebin/fm-wake-drain.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = --ack-through ]; then printf '%s\n' ack >> "$dir/acked"; exit 0; fi
printf '1\t1\tsignal\tunreadable-r7.status\tsignal: $state/unreadable-r7.status\n'
printf 'WAKE_ACK_REQUIRED: retry --ack-through 1 --recovery-generation gen\n' >&2
EOF
  chmod +x "$fakebin/fm-wake-drain.sh"
  (
    FM_DAEMON_DIR="$fakebin"
    # shellcheck disable=SC2329 # Invoked indirectly by the function under test.
    _fm_status_read_span() { return 1; }
    handle_durable_wakes fallback "$state"
  ) || fail "an unreadable signal did not acknowledge its wake after reporting"
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"unreadable status span"*) ;;
    *) fail "an unreadable durable signal did not surface its diagnostic: $out" ;;
  esac
  key=$(printf '%s' unreadable-r7 | tr ':/.' '___')
  [ "$(status_seen_offset "$state" unreadable-r7)" = 0 ] \
    || fail "an unreadable signal advanced its classification position"
  FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" \
    || fail "a readable status did not recover after a transient failure"
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"blocked: status cannot be classified"*) ;;
    *) fail "the recovered status was not classified from its original position: $out" ;;
  esac
  pass "transient unreadable signals recover without advancing their position"
}

test_permission_recovery_reclassifies_catchall_status() {
  local dir state status before_ident after_ident out
  dir=$(make_supercase catchall-permission-recovery); state="$dir/state"
  status="$state/permission-r8.status"
  printf 'blocked: release approval required\nworking: preserving context\n' > "$status"
  before_ident=$(_fm_open_decisions_file_ident "$status")
  chmod 000 "$status"
  if [ -r "$status" ]; then
    chmod 600 "$status"
    pass "daemon permission recovery skipped because permissions cannot deny reads"
    return
  fi

  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  [ "$(status_seen_offset "$state" permission-r8)" = 0 ] \
    || { chmod 600 "$status"; fail "an unreadable catch-all status advanced its classification position"; }
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  [ "$(grep -c 'unreadable status span' "$state/.subsuper-escalations")" = 1 ] \
    || { chmod 600 "$status"; fail "an unchanged unreadable catch-all status reported repeatedly"; }

  chmod 600 "$status"
  after_ident=$(_fm_open_decisions_file_ident "$status")
  [ "$after_ident" = "$before_ident" ] || fail "permission recovery changed the catch-all file identity"
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"blocked: release approval required"*) ;;
    *) fail "the catch-all did not surface preserved content after readability recovery: $out" ;;
  esac
  [ "$(status_seen_offset "$state" permission-r8)" = "$(log_size "$status")" ] \
    || fail "the catch-all did not classify from the unadvanced position"
  pass "daemon catch-all reclassifies permission-recovered status content"
}

# A permanently unclassifiable status must not wedge supervision. The accepted
# contract is deliberately simple: report it, acknowledge the wake so an unchanged
# permanent failure cannot re-alarm on every pass, and never advance the
# classification position, so the log is classified from where it stopped once it
# becomes readable. The residual risk - no guaranteed automatic retry inside a
# crash-mid-read window - is accepted and covered by the locked startup replay.
test_permanent_classification_failure_is_reported_and_acknowledged() {
  local dir state fakebin out
  dir=$(make_supercase durable-symlink); state="$dir/state"; fakebin="$dir/daemon-bin"
  printf 'blocked: first target\n' > "$dir/target-one"
  ln -s "$dir/target-one" "$state/symlink-r9.status"
  mkdir -p "$fakebin"
  cat > "$fakebin/fm-wake-drain.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = --ack-through ]; then printf '%s\n' ack >> "$dir/acked"; exit 0; fi
printf '1\t1\tsignal\tsymlink-r9.status\tsignal: $state/symlink-r9.status\n'
printf 'WAKE_ACK_REQUIRED: bounded --ack-through 1 --recovery-generation gen\n' >&2
EOF
  chmod +x "$fakebin/fm-wake-drain.sh"

  FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" \
    || fail "a permanent classification failure left its wake unacknowledged"
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"unreadable status span"*) ;;
    *) fail "a permanent classification failure did not surface its diagnostic: $out" ;;
  esac
  [ "$(status_seen_offset "$state" symlink-r9)" = 0 ] \
    || fail "a classification failure advanced its position"

  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" \
    || fail "a repeated permanent failure retained its wake"
  [ "$(grep -c 'unreadable status span' "$state/.subsuper-escalations")" = 1 ] \
    || fail "an unchanged failure was reported more than once across daemon paths"
  [ "$(status_seen_offset "$state" symlink-r9)" = 0 ] \
    || fail "a repeated classification failure advanced its position"

  printf 'blocked: changed target state with a longer path\n' > "$dir/target-two-longer"
  ln -snf "$dir/target-two-longer" "$state/symlink-r9.status"
  FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" \
    || fail "a changed permanent failure retained its wake"
  [ "$(grep -c 'unreadable status span' "$state/.subsuper-escalations")" = 2 ] \
    || fail "a changed failure state did not report again exactly once"
  [ "$(status_seen_offset "$state" symlink-r9)" = 0 ] \
    || fail "a changed classification failure advanced its position"

  # Once the log is readable, its content is classified from the position that
  # was never advanced, so nothing written before the failure is lost.
  rm -f "$state/symlink-r9.status"
  printf 'blocked: readable replacement\nworking: cleanup\n' > "$state/symlink-r9.status"
  : > "$state/.subsuper-escalations"
  FM_DAEMON_DIR="$fakebin" handle_durable_wakes fallback "$state" \
    || fail "a readable replacement did not classify normally"
  out=$(cat "$state/.subsuper-escalations" 2>/dev/null || true)
  case "$out" in *"blocked: readable replacement"*) ;;
    *) fail "the readable replacement was not classified from the unadvanced position: $out" ;;
  esac
  [ "$(status_seen_offset "$state" symlink-r9)" = "$(log_size "$state/symlink-r9.status")" ] \
    || fail "successful recovery did not advance through the readable replacement"
  [ "$(wc -l < "$dir/acked" | tr -d ' ')" = 4 ] \
    || fail "every durable wake should be acknowledged, including the failures"
  pass "a permanent classification failure is reported, acknowledged, and never advances its position"
}

test_catchall_scan_surfaces_a_masked_event() {
  local dir state
  dir=$(make_supercase catchall-masked)
  state="$dir/state"
  printf 'working: setup\nneeds-decision [key=release]: pick A or B\nfailed: release build broke\nworking: tidying the branch\n' \
    > "$state/catch-m1.status"
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  [ -s "$state/.subsuper-escalations" ] \
    || fail "the catch-all scan missed a decision hidden behind a later working: line"
  grep -F "needs-decision [key=release]: pick A or B" "$state/.subsuper-escalations" >/dev/null \
    || fail "the catch-all scan omitted the decision it found"
  grep -F "failed: release build broke" "$state/.subsuper-escalations" >/dev/null \
    || fail "the catch-all scan committed past a failure it did not report"
  # And it records progress, so the next scan does not re-fire the same event.
  : > "$state/.subsuper-escalations"
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  [ ! -s "$state/.subsuper-escalations" ] \
    || fail "the catch-all scan re-fired an event it had already escalated"
  pass "the away-mode catch-all scan surfaces a masked event once"
}

test_escalate_marker_preserving_primary_types_envelope() {
  local dir state fakebin sent capture
  dir=$(make_supercase batch-typed-envelope)
  state="$dir/state"
  fakebin="$dir/fakebin"
  sent="$dir/sent.log"; : > "$sent"
  capture="$dir/pane.txt"; printf '\342\235\257 \n' > "$capture"
  escalate_add "$state" "event C: done: PR 3"
  afk_enter "$state"
  PATH="$fakebin:$PATH" FM_FAKE_TMUX_PANE_ALIVE=1 FM_FAKE_TMUX_SENT="$sent" \
    FM_FAKE_TMUX_CAPTURE="$capture" FM_ESCALATE_BATCH_SECS=0 FM_DAEMON_PRIMARY_HARNESS=codex \
    escalate_flush "$state" || fail "escalate_flush failed for a marker-preserving primary"
  grep -F "${FM_OPERATIONAL_PREFIX}v1 away-supervisor: " "$sent" >/dev/null \
    || fail "a marker-preserving primary lost the typed away-supervisor envelope"
  grep -F 'event C: done: PR 3' "$sent" >/dev/null || fail "typed digest missing event C"
  grep -F 'Firstmate operational input waiting' "$sent" >/dev/null \
    && fail "a marker-preserving primary was sent a record-backed doorbell"
  [ ! -e "$state/operational-inbox" ] || fail "a marker-preserving primary published an operational record"
  pass "a marker-preserving primary still receives the typed U+2063 away-supervisor envelope and no record"
}

test_record_doorbell_detection() {
  local dir state other doorbell stray missing
  dir=$(make_supercase doorbell-detect)
  state="$dir/state"
  other="$dir/other-state"
  mkdir -p "$other"
  afk_enter "$state"
  fm_operational_record_write "$state" away-supervisor "Supervisor escalate: done" doorbell \
    || fail "could not publish an away-supervisor record"
  message_is_injection "$doorbell" "$state" \
    || fail "a doorbell for this home's own record was not detected as an injection"
  should_exit_afk "$state" "$doorbell" \
    && fail "a doorbell for this home's own record exited afk"
  fm_operational_record_write "$other" away-supervisor "Supervisor escalate: done" stray \
    || fail "could not publish another home's record"
  should_exit_afk "$state" "$stray" \
    || fail "a doorbell naming another home's record kept afk"
  missing=${doorbell%.msg\'*}-gone.msg${doorbell##*.msg}
  should_exit_afk "$state" "$missing" \
    || fail "a doorbell naming no record kept afk"
  should_exit_afk "$state" "FIRSTMATE_OP: v1 away-supervisor: Supervisor escalate: done" \
    || fail "a typed ASCII FIRSTMATE_OP label kept afk"
  rm -f "$state"/operational-inbox/*.msg
  should_exit_afk "$state" "$doorbell" \
    || fail "a doorbell whose record was pruned kept afk"
  pass "record-backed doorbell: only a doorbell naming this home's own record stays afk; a bare ASCII label, a missing record, and another home's record exit"
}

test_signal_escalate_marks_seen_no_catchall_refire() {
  local dir state key
  dir=$(make_supercase signal-seen)
  state="$dir/state"
  printf 'done: PR https://x/y/pull/8\n' > "$state/sig-t8.status"
  FM_STATE_OVERRIDE="$state" handle_wake "signal: $state/sig-t8.status" "$state"
  [ -s "$state/.subsuper-escalations" ] || fail "captain signal was not escalated"
  key=$(printf '%s' "sig-t8" | tr ':/.' '___')
  [ "$(status_seen_offset "$state" sig-t8)" = "$(log_size "$state/sig-t8.status")" ] \
    || fail "captain signal escalate did not record the escalated-through offset"
  : > "$state/.subsuper-escalations"
  rm -f "$state/.subsuper-last-scan"
  FM_STATE_OVERRIDE="$state" housekeeping "$state"
  [ ! -s "$state/.subsuper-escalations" ] || fail "catch-all scan re-fired an already-escalated signal"
  pass "captain signal escalate marks seen so the catch-all scan does not re-fire"
}

test_collapse_newlines_pure() {
  local out
  out=$(_collapse_newlines $'line one\nline two\nline three')
  [ "$out" = "line one - line two - line three" ] || fail "collapse failed: '$out'"
  out=$(_collapse_newlines "no newlines here")
  [ "$out" = "no newlines here" ] || fail "collapse changed no-newline text"
  out=$(_collapse_newlines $'a\nb')
  [ "$out" = "a - b" ] || fail "collapse two lines failed: '$out'"
  pass "_collapse_newlines replaces newlines with literal separator"
}

test_afk_absent_daemon_does_not_inject() {
  local dir state fakebin sent capture
  dir=$(make_supercase afk-off)
  state="$dir/state"
  fakebin="$dir/fakebin"
  sent="$dir/sent.log"; : > "$sent"
  capture="$dir/pane.txt"; printf '\342\235\257 \n' > "$capture"  # a proven-empty bare claude composer: STRICT injection needs positive proof
  escalate_add "$state" "done: PR 1"
  # afk flag deliberately NOT set
  if PATH="$fakebin:$PATH" FM_FAKE_TMUX_PANE_ALIVE=1 FM_FAKE_TMUX_SENT="$sent" \
    FM_FAKE_TMUX_CAPTURE="$capture" FM_ESCALATE_BATCH_SECS=0 escalate_flush "$state"; then
    fail "escalate_flush succeeded while afk inactive"
  fi
  [ -s "$sent" ] && fail "daemon injected while afk inactive"
  [ -s "$state/.subsuper-escalations" ] || fail "buffer not preserved when afk inactive"
  pass "afk flag absent: daemon does not inject, buffer preserved"
}

test_busy_guard_defers_when_supervisor_busy() {
  local dir state fakebin sent capture
  dir=$(make_supercase busy-guard)
  state="$dir/state"
  fakebin="$dir/fakebin"
  sent="$dir/sent.log"; : > "$sent"
  capture="$dir/pane.txt"
  printf 'esc to interrupt\n' > "$capture"
  escalate_add "$state" "done: PR 1"
  afk_enter "$state"
  if PATH="$fakebin:$PATH" FM_FAKE_TMUX_PANE_ALIVE=1 FM_FAKE_TMUX_SENT="$sent" \
    FM_FAKE_TMUX_CAPTURE="$capture" FM_ESCALATE_BATCH_SECS=0 escalate_flush "$state"; then
    fail "escalate_flush should defer when supervisor pane busy"
  fi
  [ -s "$sent" ] && fail "daemon injected into a busy pane"
  [ -s "$state/.subsuper-escalations" ] || fail "buffer not preserved when deferred"
  pass "busy-guard defers injection when supervisor pane is busy"
}

test_marker_detection() {
  local marker_hex
  marker_hex=$(printf '%s' "$FM_INJECT_MARK" | od -An -tx1 | tr -d ' \n')
  [ "$marker_hex" = e281a3 ] \
    || fail "FM_INJECT_MARK must use terminal-safe U+2063 bytes, got $marker_hex"
  [ "$FM_OPERATIONAL_PREFIX" = "${FM_INJECT_MARK}FIRSTMATE_OP: " ] \
    || fail "away-mode operational prefix drifted from the shared captain-boundary marker"
  # message_is_injection: marker present -> injection; absent -> real message
  message_is_injection "${FM_OPERATIONAL_PREFIX}Supervisor escalate: done" \
    || fail "operationally-prefixed message not detected as injection"
  message_is_injection "${FM_INJECT_MARK}Supervisor escalate: done" \
    || fail "legacy marker-prefixed message not detected as injection"
  message_is_injection "how's it going?" \
    && fail "plain message misdetected as injection"
  message_is_injection "" && fail "empty message misdetected as injection"
  # should_exit_afk: the full afk-exit contract
  local dir state
  dir=$(make_supercase marker-detect)
  state="$dir/state"
  afk_enter "$state"
  should_exit_afk "$state" "${FM_INJECT_MARK}escalate" \
    && fail "marker message should not exit afk (internal escalation)"
  should_exit_afk "$state" "status update please" \
    || fail "plain message should exit afk (captain is back)"
  pass "marker detection: marker -> stay afk, no marker -> exit afk"
}

test_afk_turn_exemption() {
  local dir state
  dir=$(make_supercase afk-exempt)
  state="$dir/state"
  afk_enter "$state"
  # /afk while already away must NOT self-cancel (re-entering/extending)
  should_exit_afk "$state" "/afk" \
    && fail "bare /afk should not exit afk"
  should_exit_afk "$state" "/afk back in an hour" \
    && fail "/afk with args should not exit afk"
  # a non-/afk skill invocation DOES exit (the captain is actively working)
  should_exit_afk "$state" "/no-mistakes" \
    || fail "non-afk skill should exit afk"
  pass "/afk invocation is exempt from afk exit (no self-cancel)"
}

test_should_exit_afk_when_afk_inactive() {
  local dir state
  dir=$(make_supercase no-afk)
  state="$dir/state"
  # afk flag absent: should never signal exit (nothing to exit)
  should_exit_afk "$state" "hello" \
    && fail "should_exit_afk true when afk inactive"
  should_exit_afk "$state" "${FM_INJECT_MARK}test" \
    && fail "should_exit_afk true when afk inactive (marker)"
  pass "should_exit_afk returns false when afk is not active"
}

test_strip_injection_marker() {
  local encoded stripped
  fm_operational_input_encode away-supervisor "Supervisor escalate: done" encoded \
    || fail "could not encode current away fixture"
  stripped=$(strip_injection_marker "$encoded")
  [ "$stripped" = "Supervisor escalate: done" ] \
    || fail "current typed operational envelope not stripped: '$stripped'"
  stripped=$(strip_injection_marker "${FM_OPERATIONAL_PREFIX}Supervisor escalate: done")
  [ "$stripped" = "Supervisor escalate: done" ] \
    || fail "landed untyped operational prefix not stripped: '$stripped'"
  stripped=$(strip_injection_marker "${FM_INJECT_MARK}Supervisor escalate: done")
  [ "$stripped" = "Supervisor escalate: done" ] \
    || fail "legacy marker not stripped: '$stripped'"
  # No marker → unchanged.
  stripped=$(strip_injection_marker "no marker here")
  [ "$stripped" = "no marker here" ] \
    || fail "non-marker text changed: '$stripped'"
  # Empty → empty.
  stripped=$(strip_injection_marker "")
  [ "$stripped" = "" ] || fail "empty text changed: '$stripped'"
  # Only marker → empty.
  stripped=$(strip_injection_marker "$FM_INJECT_MARK")
  [ "$stripped" = "" ] || fail "bare marker not stripped: '$stripped'"
  pass "strip_injection_marker removes the sentinel marker cleanly"
}

test_pane_input_pending_detects_partial_input() {
  local dir state fakebin capture
  dir=$(make_supercase pending-input)
  state="$dir/state"
  fakebin="$dir/fakebin"
  capture="$dir/pane.txt"
  # Line 3 (cursor_y=2) has human's partial text (no Enter) → pending.
  printf 'line one\nline two\nhuman draft text\n' > "$capture"
  PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=2 \
    pane_input_pending "fakepane" \
    || fail "pane_input_pending should detect non-empty composer (human text)"
  pass "pane_input_pending detects partial input on the cursor line"
}

test_pane_input_pending_blank_defers_strict() {
  # THE STRICT BLANK-ROW RULE (captain decision blank-row-injection-posture,
  # 2026-08-09): a blank cursor row with no positive container proof is
  # `unknown` and the injector DEFERS. The permissive rule this replaced read
  # the same row as `empty` and injected - into whatever the blank row really
  # was (a modal dialog, a dead shell between stale transcript rules, a
  # mid-redraw pane). This assertion IS the posture divergence: if it ever
  # reads not-pending again, the permissive rule has silently returned.
  local dir state fakebin capture
  dir=$(make_supercase pending-blank)
  state="$dir/state"
  fakebin="$dir/fakebin"
  capture="$dir/pane.txt"
  printf 'some output\nmore output\n\n' > "$capture"
  PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=2 \
    pane_input_pending "fakepane" \
    || fail "a blank unidentified cursor row must defer under the strict rule, not read empty"
  pass "pane_input_pending: a blank unidentified cursor row defers (strict container-proof rule)"
}

test_pane_input_pending_requires_proven_empty_prompt() {
  local dir state fakebin capture prompt
  dir=$(make_supercase pending-prompt)
  state="$dir/state"
  fakebin="$dir/fakebin"
  capture="$dir/pane.txt"
  for prompt in '$' '>'; do
    printf 'output\noutput\n%s \n' "$prompt" > "$capture"
    PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=2 \
      pane_input_pending "fakepane" \
      || fail "bare shell prompt '$prompt' should defer as unknown"
  done
  for prompt in '❯' '›'; do
    printf 'output\noutput\n%s \n' "$prompt" > "$capture"
    if PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=2 \
      pane_input_pending "fakepane"; then
      fail "proven empty agent prompt '$prompt' should not defer"
    fi
  done
  pass "pane_input_pending: only proven empty agent prompts pass"
}

# The safety fix at the tmux classifier (task fm-composer-shellglyph-safety): a
# bare, unbordered shell prompt is a dead shell (the agent exited to its login
# shell), NOT an empty agent composer. It must read `unknown` (unsafe target),
# never `empty`. Before this fix a dead-shell pane read `empty` and the away-mode
# injector could type (and a shell could execute) an escalation there.
test_tmux_composer_state_bare_shell_is_unknown() {
  local dir fakebin capture g out
  dir=$(make_supercase composer-bare-shell)
  fakebin="$dir/fakebin"; capture="$dir/pane.txt"
  for g in '$' '%' '#' '>'; do
    printf 'output\noutput\n%s \n' "$g" > "$capture"
    out=$(PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=2 \
      fm_tmux_composer_state "fakepane")
    [ "$out" = unknown ] \
      || fail "bare shell prompt '$g' must classify unknown (dead shell, unsafe), got '$out'"
  done
  pass "fm_tmux_composer_state: a bare shell prompt (\$/%/#/>) reads unknown, never empty (dead-shell injection safety)"
}

# The other side of the fix: a bordered composer box (the harness draws its own
# prompt glyph inside it) and a bare AGENT prompt glyph (claude ❯, codex ›) are
# genuine empty agent composers and must still read `empty`.
test_tmux_composer_state_bordered_and_agent_rows_are_empty() {
  local dir fakebin capture out
  dir=$(make_supercase composer-empty-agent)
  fakebin="$dir/fakebin"; capture="$dir/pane.txt"
  printf '╭────────────────────────╮\n│ >                      │\n╰────────────────────────╯\n' > "$capture"
  out=$(PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=1 \
    fm_tmux_composer_state "fakepane")
  [ "$out" = empty ] || fail "a bordered '│ > │' composer should read empty, got '$out'"
  printf '%s\n' "❯ " > "$capture"
  out=$(PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=0 \
    fm_tmux_composer_state "fakepane")
  [ "$out" = empty ] || fail "a bare claude '❯' composer should read empty, got '$out'"
  printf '%s\n' "› " > "$capture"
  out=$(PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=0 \
    fm_tmux_composer_state "fakepane")
  [ "$out" = empty ] || fail "a bare codex '›' composer should read empty, got '$out'"
  pass "fm_tmux_composer_state: a bordered composer box and bare agent glyphs (❯/›) still read empty"
}

test_tmux_composer_state_requires_matching_box_borders() {
  local dir fakebin capture line out
  dir=$(make_supercase composer-decorated-shell)
  fakebin="$dir/fakebin"; capture="$dir/pane.txt"
  for line in '| $ ' '$ |' '│ % ' '# ┃'; do
    printf '%s\n' "$line" > "$capture"
    out=$(PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=0 \
      fm_tmux_composer_state "fakepane")
    [ "$out" != empty ] \
      || fail "a decorated shell prompt '$line' must not read as an empty composer"
  done
  pass "fm_tmux_composer_state: only matching edge borders form a composer box"
}

test_pane_input_pending_preserves_bright_placeholder_like_draft() {
  local dir fakebin capture
  dir=$(make_supercase pending-custom-idle)
  fakebin="$dir/fakebin"
  capture="$dir/pane.txt"
  printf '╭────────────────╮\n│ custom idle>   │\n╰────────────────╯\n' > "$capture"
  PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=1 \
    FM_COMPOSER_IDLE_RE='^custom idle>$' pane_input_pending "fakepane" \
    || fail "bright placeholder-like input must remain pending in a styled capture"
  pass "pane_input_pending preserves bright placeholder-like drafts in styled captures"
}

test_classify_signal_dedup_against_scan() {
  # If the catch-all scan already escalated a status (seen marker matches),
  # classify_signal must self-handle to avoid a duplicate in the digest.
  local dir state key out
  dir=$(make_supercase signal-dedup)
  state="$dir/state"
  printf 'done: PR https://x/y/pull/9\n' > "$state/dup-s9.status"
  # Simulate the catch-all scan having already escalated this status.
  key=$(printf '%s' "dup-s9" | tr ':/.' '___')
  seen_through "$state" "dup-s9"
  out=$(FM_STATE_OVERRIDE="$state" classify_signal "$state/dup-s9.status" "$state")
  case "$out" in self\|*) ;; *) fail "signal not deduped against scan: $out" ;; esac
  # Without the seen marker, it should escalate.
  rm -f "$state/.subsuper-seen-status-$key"
  out=$(FM_STATE_OVERRIDE="$state" classify_signal "$state/dup-s9.status" "$state")
  case "$out" in escalate\|*) ;; *) fail "signal should escalate when not seen: $out" ;; esac
  pass "classify_signal dedupes against the catch-all scan seen marker"
}

test_classify_stale_dedup_against_signal() {
  # If the signal path already escalated a status (seen marker matches),
  # classify_stale must self-handle to avoid a duplicate in the digest.
  local dir state key out
  dir=$(make_supercase stale-dedup)
  state="$dir/state"
  printf 'done: PR https://x/y/pull/10\n' > "$state/dup-s10.status"
  key=$(printf '%s' "dup-s10" | tr ':/.' '___')
  seen_through "$state" "dup-s10"
  out=$(FM_STATE_OVERRIDE="$state" classify_stale "sess:fm-dup-s10" "$state")
  case "$out" in self\|*) ;; *) fail "stale not deduped against signal: $out" ;; esac
  # Without the seen marker, it should escalate.
  rm -f "$state/.subsuper-seen-status-$key"
  out=$(FM_STATE_OVERRIDE="$state" classify_stale "sess:fm-dup-s10" "$state")
  case "$out" in escalate\|*) ;; *) fail "stale should escalate when not seen: $out" ;; esac
  pass "classify_stale dedupes against the signal path seen marker"
}

# AFK incident regression: a nonterminal working: line that was already surfaced
# (seen marker matches, including free-text "merged") must keep possible-wedge
# aging. handle_wake must record the stale marker; housekeeping re-escalates
# once at the configured bound.
test_afk_nonterminal_working_merged_keeps_wedge_aging() {
  local dir state key out win pane incident fakebin
  dir=$(make_supercase afk-working-merged-wedge)
  state="$dir/state"
  fakebin="$dir/fakebin"
  win="sess:fm-wishlist-w1"
  pane="$dir/pane.txt"
  incident='working: stage 2 setup complete on PR #74 exact source branch rebased onto merged #76; task dates preserved'
  printf '%s\n' "$incident" > "$state/wishlist-w1.status"
  printf 'idle prompt $\n' > "$pane"
  key=$(printf '%s' "wishlist-w1" | tr ':/.' '___')
  # Simulate an earlier false-positive escalate that wrote the seen marker.
  seen_through "$state" "wishlist-w1"
  out=$(FM_STATE_OVERRIDE="$state" classify_stale "$win" "$state")
  case "$out" in
    self\|*transient*) ;;
    escalate\|*) fail "nonterminal working: escalated as terminal stale: $out" ;;
    *)
      case "$out" in
        *already\ escalated*) fail "nonterminal working: treated as already-escalated terminal: $out" ;;
        *) fail "nonterminal working: unexpected classify_stale: $out" ;;
      esac
      ;;
  esac
  FM_STATE_OVERRIDE="$state" handle_wake "stale: $win" "$state"
  [ -e "$state/.subsuper-stale-$key" ] \
    || fail "wedge stale marker was not recorded for already-seen nonterminal working:"
  [ ! -s "$state/.subsuper-escalations" ] \
    || fail "nonterminal working: stale incorrectly escalated immediately"
  # Age the marker past the escalate bound (marker stores first-seen epoch).
  echo $(( $(date +%s) - 500 )) > "$state/.subsuper-stale-$key"
  PATH="$fakebin:$PATH" FM_FAKE_TMUX_WINDOW="$win" FM_FAKE_TMUX_CAPTURE="$pane" \
    FM_STATE_OVERRIDE="$state" FM_STALE_ESCALATE_SECS=240 housekeeping "$state"
  [ -s "$state/.subsuper-escalations" ] \
    || fail "housekeeping did not re-escalate aged nonterminal working: wedge"
  grep -q 'possible wedge' "$state/.subsuper-escalations" \
    || fail "housekeeping escalate was not a possible-wedge: $(cat "$state/.subsuper-escalations")"
  pass "AFK nonterminal working:+merged keeps wedge aging and re-escalates at bound"
}

test_afk_genuine_done_still_terminal_stale() {
  local dir state out
  dir=$(make_supercase afk-genuine-done-stale)
  state="$dir/state"
  printf 'done: PR https://example.com/pull/76 checks green; stage 1 of 4 ready for firstmate merge\n' \
    > "$state/stage1-w2.status"
  out=$(FM_STATE_OVERRIDE="$state" classify_stale "sess:fm-stage1-w2" "$state")
  case "$out" in escalate\|*) ;; *) fail "genuine done: stale did not escalate: $out" ;; esac
  out=$(classify_check "check: /s/t.check.sh: merged")
  case "$out" in escalate\|*) ;; *) fail "validated merge-check did not escalate: $out" ;; esac
  pass "genuine done: and merge-check events still escalate"
}

test_pane_input_pending_bordered_idle_not_pending() {
  # THE regression: an idle claude composer is a bordered box ("│ > … │"). The
  # old idle regex only matched a BARE prompt, so every idle claude pane read as
  # pending and the away-mode daemon deferred 100% of escalations for 9.5h.
  local dir state fakebin capture line
  dir=$(make_supercase pending-bordered-idle)
  state="$dir/state"; fakebin="$dir/fakebin"; capture="$dir/pane.txt"
  for line in '>' '❯' ''; do
    case "$line" in
      '>') printf '╭────────────╮\n│ >          │\n╰────────────╯\n' > "$capture" ;;
      '❯') printf '╭────────────╮\n│ ❯          │\n╰────────────╯\n' > "$capture" ;;
      '') printf '╭────────────╮\n│            │\n╰────────────╯\n' > "$capture" ;;
    esac
    if PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=1 \
      pane_input_pending "fakepane"; then
      fail "bordered idle composer falsely detected as pending: <$line>"
    fi
  done
  pass "pane_input_pending: an idle bordered composer is NOT pending (afk-invx-i5)"
}

test_pane_input_pending_bordered_with_text_is_pending() {
  # Guard against over-broadening: real unsubmitted text inside the box must
  # still read as pending so the daemon defers (and the captain-return race is
  # still protected).
  local dir state fakebin capture
  dir=$(make_supercase pending-bordered-text)
  state="$dir/state"; fakebin="$dir/fakebin"; capture="$dir/pane.txt"
  printf '╭────────────────────────────────────────────────╮\n│ > fix findings 1 and 3, skip 2                 │\n╰────────────────────────────────────────────────╯\n' > "$capture"
  PATH="$fakebin:$PATH" FM_FAKE_TMUX_CAPTURE="$capture" FM_FAKE_TMUX_CURSOR_Y=1 \
    pane_input_pending "fakepane" \
    || fail "real text inside a bordered composer was not detected as pending"
  pass "pane_input_pending: text inside a bordered composer is still pending"
}

test_submit_ack_confirms_on_bordered_empty_composer() {
  # RC2: the submit acknowledgement must recognize a bordered-EMPTY composer as
  # "submitted." The old ACK reused the broken check, so on claude it could never
  # confirm and always reported a false "Enter swallowed."
  local dir fakebin sent verdict
  dir=$(make_bordered_case ack-bordered)
  fakebin="$dir/fakebin"; sent="$dir/sent.log"; : > "$sent"
  verdict=$(PATH="$fakebin:$PATH" FM_FAKE_COMPOSER="$dir/composer" FM_FAKE_SENT="$sent" \
    fm_tmux_submit_core "win" "the digest" 3 0.05 0.05)
  [ "$verdict" = empty ] || fail "submit-ACK did not confirm on a bordered-empty composer: $verdict"
  [ "$(grep -cv '\[ENTER\]' "$sent")" -eq 1 ] || fail "digest typed more than once (retype)"
  [ "$(grep -c '\[ENTER\]' "$sent")" -eq 1 ] || fail "expected exactly one submitted Enter"
  pass "submit-ACK confirms a submit when the composer returns to a bordered-empty box"
}
test_signal_escalate_marks_seen_no_catchall_refire
test_collapse_newlines_pure
test_afk_absent_daemon_does_not_inject
test_busy_guard_defers_when_supervisor_busy
test_marker_detection
test_afk_turn_exemption
test_should_exit_afk_when_afk_inactive
test_strip_injection_marker
test_escalate_marker_preserving_primary_types_envelope
test_record_doorbell_detection
test_pane_input_pending_detects_partial_input
test_pane_input_pending_blank_defers_strict
test_pane_input_pending_requires_proven_empty_prompt
test_tmux_composer_state_bare_shell_is_unknown
test_tmux_composer_state_bordered_and_agent_rows_are_empty
test_tmux_composer_state_requires_matching_box_borders
test_pane_input_pending_preserves_bright_placeholder_like_draft
test_classify_signal_dedup_against_scan
test_classify_signal_skips_turn_end_markers
test_classify_signal_survives_a_later_routine_append
test_classification_commits_its_captured_endpoint
test_stale_masked_event_escalates_at_captured_endpoint
test_stale_read_failure_surfaces_without_advancing_seen
test_recreated_status_rejects_captured_identity
test_unverifiable_identity_surfaces_without_marker
test_status_read_failure_surfaces_without_advancing_seen
test_catchall_advances_routine_then_surfaces_append
test_escalation_buffer_failure_retains_wake_and_position
test_busy_inbox_escalation_reaches_supervision stuck away
test_busy_inbox_escalation_reaches_supervision stuck quiet
test_busy_inbox_escalation_reaches_supervision write away
test_busy_inbox_escalation_reaches_supervision write quiet
test_busy_inbox_escalation_reaches_supervision reset away
test_busy_inbox_escalation_reaches_supervision reset quiet
test_busy_inbox_dispatch_preserves_other_stale_reasons
test_catchall_buffer_failure_preserves_position
test_durable_wake_failure_retains_entire_batch
test_missing_status_stale_is_acknowledged_without_diagnostic
test_transient_unreadable_signal_recovers_without_advancing
test_permission_recovery_reclassifies_catchall_status
test_permanent_classification_failure_is_reported_and_acknowledged
test_catchall_scan_surfaces_a_masked_event
test_classify_stale_dedup_against_signal
test_afk_nonterminal_working_merged_keeps_wedge_aging
test_afk_genuine_done_still_terminal_stale
test_pane_input_pending_bordered_idle_not_pending
test_pane_input_pending_bordered_with_text_is_pending
test_submit_ack_confirms_on_bordered_empty_composer
