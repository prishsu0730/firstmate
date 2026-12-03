#!/usr/bin/env bash
# Part 2 of the tests/fm-turnend-guard.test.sh cases; that file describes the subject.

# shellcheck source=tests/fm-turnend-guard-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-turnend-guard-helpers.sh"

# The same real hook, fired from a harness-named process that does NOT write
# state/.lock: whoever already holds that lock decides whether this firing is
# the owning session's or a competing one.
run_integrated_autoarm_unowned() {
  local dir=$1 home
  home=$(cd "$dir" && pwd)
  # shellcheck disable=SC2016 # the fake harness expands FM_HOME inside its child shell.
  printf '{"session_id":"sess-claude-mode","stop_hook_active":false}\n' \
    | FM_HOME="$home" "$dir/fake-claude" -c '"$FM_HOME/bin/fm-claude-stop-autoarm.sh"' 2>&1
}

# The generation model's ownership proof: a live open ledger claim (two-line
# entry, identity-matched owner, watcher still beating) owns recovery with no
# lock held at all.
test_hook_claude_mode_allows_on_open_generation_claim() {
  local dir out status pid identity
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-open-generation")
  : > "$dir/state/task1.meta"
  sleep 60 &
  pid=$!
  identity=$(fm_test_pid_identity "$pid") || fail "could not compute a claim pid-identity"
  printf 'epoch=464 owner_pid=%s outcome=arming updated_at=1\n%s\n' "$pid" "$identity" \
    > "$dir/state/.claude-autoarm-epoch"
  touch -t 202001010000 "$dir/state/.claude-autoarm-epoch"
  : > "$dir/state/.last-watcher-beat"
  [ ! -e "$dir/state/.claude-autoarm.lock" ] || fail "this case must start with no owner lock at all"
  out=$(run_hook_claude "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 0 "$status" "--claude mode must allow when a live open generation claim owns recovery"
  [ -z "$out" ] || fail "open-generation-claim allow produced output: $out"
  pass "fm-turnend-guard --claude: a live open generation claim owns recovery with no lock held"
}

# The same claim gone stuck (entry and beacon both past grace) stops counting
# as recovery even though its owner is alive and identity-matched.
test_hook_claude_mode_blocks_on_stuck_generation_claim() {
  local dir out status pid identity
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-stuck-generation")
  : > "$dir/state/task1.meta"
  : > "$dir/state/task2.meta"
  sleep 60 &
  pid=$!
  identity=$(fm_test_pid_identity "$pid") || fail "could not compute a claim pid-identity"
  printf 'epoch=464 owner_pid=%s outcome=arming updated_at=1\n%s\n' "$pid" "$identity" \
    > "$dir/state/.claude-autoarm-epoch"
  touch -t 202001010000 "$dir/state/.claude-autoarm-epoch"
  touch -t 202001010000 "$dir/state/.last-watcher-beat"
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=200 run_hook_claude "$dir" true); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 2 "$status" "a stuck generation claim must not pass for recovery under way"
  assert_contains "$out" "TURN WOULD END BLIND" "stuck-generation-claim block must carry the blind-turn banner"
  assert_contains "$out" "2 task(s) in flight" "stuck-generation-claim block must name the unsupervised work"
  pass "fm-turnend-guard --claude: a stuck generation claim no longer allows a blind stop"
}

# The same abandoned claim on the terminal path: stepping aside for it allowed the
# stop silently AND spent no attended alarm, so a genuinely broken automatic
# mechanism stayed invisible. The guard must clear the claim and finish instead.
test_hook_claude_mode_terminal_fail_open_clears_abandoned_claim() {
  local dir out status pid
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-abandoned-terminal")
  : > "$dir/state/task1.meta"
  : > "$dir/state/.claude-autoarm-failure-notified"
  seed_claude_budget "$dir" 4 3
  sleep 60 &
  pid=$!
  record_autoarm_owner "$dir" "$pid"
  printf 'epoch=3 owner_pid=%s outcome=failed-suppressed updated_at=1\n' "$pid" > "$dir/state/.claude-autoarm-epoch"
  touch -t 202001010000 "$dir/state/.claude-autoarm-epoch"
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=200 run_hook_claude "$dir" true); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 0 "$status" "the verified attended fail-open still ends the turn once it is spent"
  assert_contains "$out" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "an abandoned claim suppressed the episode's attended alarm"
  assert_present "$dir/state/.claude-autoarm-failure-alarmed" "abandoned-claim terminal path did not consume the one-time alarm"
  assert_absent "$dir/state/.claude-autoarm.lock" "abandoned-claim terminal path left the stale claim in place"
  assert_absent "$dir/state/.claude-autoarm.lock.steal" "abandoned-claim reclaim left its serialization mutex behind"
  pass "fm-turnend-guard --claude: the terminal path clears an abandoned claim instead of stepping aside silently"
}

test_hook_claude_mode_preserves_fresh_failed_progression() {
  local dir out status count
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-failed-epoch")
  : > "$dir/state/task1.meta"
  : > "$dir/state/.claude-autoarm-failure-notified"
  printf 'epoch=3 owner_pid=999 outcome=failed updated_at=%s\n' "$(date +%s)" > "$dir/state/.claude-autoarm-epoch"
  out=$(run_hook_claude "$dir" true); status=$?
  expect_code 0 "$status" "the first fresh failed epoch must count as its automatic continuation"
  [ -z "$out" ] || fail "fresh failed-epoch allow produced output: $out"
  assert_present "$dir/state/.turnend-claude-blocks" "fresh failed epoch did not preserve bounded progression"
  count=$(sed -n '2s/^count=//p' "$dir/state/.turnend-claude-blocks")
  [ "$count" = 0 ] || fail "the owned first failed epoch must not consume a blocked-stop count, got $count"
  printf 'epoch=4 owner_pid=999 outcome=failed-suppressed updated_at=%s\n' "$(date +%s)" > "$dir/state/.claude-autoarm-epoch"
  out=$(run_hook_claude "$dir" true); status=$?
  expect_code 2 "$status" "a later fresh failed epoch must consume the bounded progression"
  assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "fresh failure progression emitted the attended fail-open alarm too early"
  count=$(sed -n '2s/^count=//p' "$dir/state/.turnend-claude-blocks")
  [ "$count" = 1 ] || fail "the later failed epoch must advance the blocked-stop count, got $count"
  pass "fm-turnend-guard --claude: fresh failed epochs preserve and advance monotonic fail-open progression"
}

test_hook_claude_mode_integrated_monotonic_fail_open() {
  local dir out status guard_out guard_status i pid identity count
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-integrated-fail-open")
  : > "$dir/state/task1.meta"
  install_integrated_autoarm "$dir"
  write_integrated_failed_arm "$dir"

  out=$(run_integrated_autoarm "$dir"); status=$?
  expect_code 2 "$status" "the first exhausted auto-arm cycle must emit its one failure notice"
  assert_contains "$out" "automatic supervision mechanism is broken" "the first integrated failure notice is missing"
  guard_out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); guard_status=$?
  expect_code 0 "$guard_status" "the first failed epoch must own its Stop handoff"
  count=$(sed -n '2s/^count=//p' "$dir/state/.turnend-claude-blocks")
  [ "$count" = 0 ] || fail "the first owned failure epoch must preserve a zero blocked-stop count, got $count"

  for i in 1 2 3 4; do
    out=$(run_integrated_autoarm "$dir"); status=$?
    expect_code 2 "$status" "failed epoch $i must retain the automatic retry handoff"
    [ -z "$out" ] || fail "failed epoch $i repeated the operator notice: $out"
    guard_out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); guard_status=$?
    if [ "$i" -lt 4 ]; then
      expect_code 2 "$guard_status" "failed epoch $i must consume a bounded blind-stop block"
      assert_not_contains "$guard_out" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "fail-open fired before the bounded progression ended"
    else
      expect_code 0 "$guard_status" "the bounded failure progression must reach the attended fail-open"
      assert_contains "$guard_out" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "the integrated fail-open alarm is missing"
      assert_present "$dir/state/.claude-autoarm-failure-alarmed" "the integrated fail-open did not consume its episode alarm"
    fi
  done

  out=$(run_integrated_autoarm "$dir"); status=$?
  expect_code 0 "$status" "the auto-arm must not re-trigger continuation after the final fail-open"
  [ -z "$out" ] || fail "post-fail-open auto-arm produced continuation output: $out"
  guard_out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); guard_status=$?
  expect_code 2 "$guard_status" "a later unhealthy stop in the same episode must remain attended"
  assert_not_contains "$guard_out" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "the attended alarm repeated in the same episode"

  sleep 60 &
  pid=$!
  identity=$(watcher_identity "$dir" "$pid") || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify the positive recovery watcher"
  }
  record_watcher_lock "$dir" "$pid" "$identity"
  touch "$dir/state/.last-watcher-beat"
  out=$(run_integrated_autoarm "$dir"); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -rf "$dir/state/.watch.lock"
  expect_code 0 "$status" "positive watcher recovery must make the auto-arm silent"
  assert_absent "$dir/state/.claude-autoarm-failure-notified" "positive recovery left the failure notice marker"
  assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "positive recovery left the attended alarm marker"
  assert_absent "$dir/state/.turnend-claude-blocks" "positive recovery left the bounded block budget"
  guard_out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" false); guard_status=$?
  expect_code 2 "$guard_status" "a guard after one-shot recovery must start a fresh failure budget"
  count=$(sed -n '2s/^count=//p' "$dir/state/.turnend-claude-blocks")
  [ "$count" = 1 ] || fail "the independent post-recovery failure must start at count 1, got $count"

  out=$(run_integrated_autoarm "$dir"); status=$?
  expect_code 2 "$status" "a later failure after positive recovery must start a new episode"
  assert_contains "$out" "automatic supervision mechanism is broken" "the new failure episode notice was suppressed"
  pass "fm-turnend-guard --claude: integrated fresh failures reach one bounded fail-open, stop continuation, and reset on recovery"
}

# The auto-arm's ledger epoch advances only when the hook reaches its
# generation claim. An unowned hook with no session lock stays inert, so the
# ledger stays at the exhausted-failure epoch the hook wrote before it went
# quiet. The block budget used to advance only on an epoch change, so this
# shape re-blocked without limit and the attended fail-open never fired: the
# budget must count consecutive re-blocks against an unchanged epoch instead.
test_hook_claude_mode_frozen_epoch_reaches_bounded_fail_open() {
  local dir out status guard_out guard_status i pid identity count epoch_line
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-frozen-epoch")
  : > "$dir/state/task1.meta"
  install_integrated_autoarm "$dir"
  write_integrated_failed_arm "$dir"

  out=$(run_integrated_autoarm "$dir"); status=$?
  expect_code 2 "$status" "the exhausted auto-arm cycle must emit its one failure notice before going quiet"
  guard_out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); guard_status=$?
  expect_code 0 "$guard_status" "the first failed epoch must own its Stop handoff"
  epoch_line=$(sed -n '1p' "$dir/state/.claude-autoarm-epoch")

  # Remove the dead lock left by the fixture arm so this case isolates the
  # frozen-ledger accounting path rather than the live foreign-owner escape.
  rm -f "$dir/state/.lock"
  for i in 1 2 3 4; do
    out=$(run_integrated_autoarm_unowned "$dir"); status=$?
    expect_code 0 "$status" "an auto-arm outside the lock owner's ancestry must stay inert at stop $i"
    [ -z "$out" ] || fail "inert auto-arm produced output at stop $i: $out"
    [ "$(sed -n '1p' "$dir/state/.claude-autoarm-epoch")" = "$epoch_line" ] \
      || fail "the ledger epoch advanced at stop $i, so this case no longer drives a frozen epoch"
    guard_out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); guard_status=$?
    if [ "$i" -lt 4 ]; then
      expect_code 2 "$guard_status" "frozen-epoch stop $i must still re-block within the budget"
      assert_contains "$guard_out" "TURN WOULD END BLIND" "frozen-epoch re-block $i lost the blind-turn banner"
      assert_not_contains "$guard_out" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "fail-open fired before the frozen-epoch budget was spent"
      assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "frozen-epoch re-block $i consumed the attended alarm early"
    else
      expect_code 0 "$guard_status" "the frozen-epoch progression must reach the attended fail-open"
      assert_contains "$guard_out" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "the frozen-epoch fail-open alarm is missing"
      assert_present "$dir/state/.claude-autoarm-failure-alarmed" "the frozen-epoch fail-open did not consume its episode alarm"
    fi
  done

  guard_out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); guard_status=$?
  expect_code 2 "$guard_status" "a later unhealthy stop after the frozen-epoch alarm must remain attended"
  assert_not_contains "$guard_out" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "the attended alarm repeated against the frozen epoch"

  # The other direction: the bound must not outlive the failure. A verified
  # healthy watcher still lets the stop through and clears the whole episode.
  sleep 60 &
  pid=$!
  identity=$(watcher_identity "$dir" "$pid") || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify the frozen-epoch recovery watcher"
  }
  record_watcher_lock "$dir" "$pid" "$identity"
  touch "$dir/state/.last-watcher-beat"
  guard_out=$(run_hook_claude "$dir" true); guard_status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -rf "$dir/state/.watch.lock"
  expect_code 0 "$guard_status" "a healthy watcher must still allow the stop after a frozen-epoch alarm"
  [ -z "$guard_out" ] || fail "healthy allow after the frozen-epoch alarm produced output: $guard_out"
  assert_absent "$dir/state/.turnend-claude-blocks" "positive recovery left the frozen-epoch block budget"
  assert_absent "$dir/state/.claude-autoarm-failure-notified" "positive recovery left the failure notice"
  assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "positive recovery left the attended alarm"
  guard_out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); guard_status=$?
  expect_code 2 "$guard_status" "a later unhealthy stop must re-block from a fresh budget"
  count=$(sed -n '2s/^count=//p' "$dir/state/.turnend-claude-blocks")
  [ "$count" = 1 ] || fail "the post-recovery episode must restart its budget at 1, got $count"
  pass "fm-turnend-guard --claude: an inert auto-arm's frozen epoch reaches one bounded fail-open and resets on recovery"
}

# The same frozen ledger without a verified failure episode: the budget must
# still provably run out, and the verified-failure gate - not a stuck counter -
# is what keeps the stop blocking after that.
test_hook_claude_mode_frozen_epoch_without_verified_failure_spends_budget_and_keeps_blocking() {
  local dir out status i count
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-frozen-unverified")
  : > "$dir/state/task1.meta"
  printf 'epoch=7 owner_pid=999 outcome=clean updated_at=1\n' > "$dir/state/.claude-autoarm-epoch"
  touch -t 202001010000 "$dir/state/.claude-autoarm-epoch"
  for i in 1 2 3 4 5; do
    out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" false); status=$?
    expect_code 2 "$status" "frozen unverified stop $i must keep blocking"
    assert_not_contains "$out" 'systemMessage' "an unverified frozen epoch must never fail open"
    [ "$(sed -n '1p' "$dir/state/.claude-autoarm-epoch")" = 'epoch=7 owner_pid=999 outcome=clean updated_at=1' ] \
      || fail "the guard rewrote the frozen ledger at stop $i"
  done
  count=$(sed -n '2s/^count=//p' "$dir/state/.turnend-claude-blocks")
  [ "$count" -gt 3 ] 2>/dev/null || fail "the block budget must run out against a frozen epoch, but the recorded count is ${count:-absent}"
  assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "an unverified frozen epoch recorded an attended alarm"
  pass "fm-turnend-guard --claude: a frozen unverified epoch spends the budget yet still blocks"
}

test_hook_claude_mode_recovery_contention_is_not_ordinary_allow() {
  local dir pid identity holder out status
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-recovery-contention")
  : > "$dir/state/task1.meta"
  seed_claude_budget "$dir" 3
  : > "$dir/state/.claude-autoarm-failure-notified"
  : > "$dir/state/.claude-autoarm-failure-alarmed"
  sleep 60 &
  pid=$!
  identity=$(watcher_identity "$dir" "$pid") || fail "could not identify recovery-contention watcher"
  record_watcher_lock "$dir" "$pid" "$identity"
  touch "$dir/state/.last-watcher-beat"
  sleep 60 &
  holder=$!
  mkdir -p "$dir/state/.turnend-claude-blocks.lock"
  printf '%s\n' "$holder" > "$dir/state/.turnend-claude-blocks.lock/pid"
  out=$(run_hook_claude "$dir" false); status=$?
  expect_code 2 "$status" "a healthy guard must continue when the episode reset lock is busy"
  [ -z "$out" ] || fail "guard recovery contention produced output: $out"
  assert_present "$dir/state/.turnend-claude-blocks" "guard contention partially cleared the block budget"
  assert_present "$dir/state/.claude-autoarm-failure-notified" "guard contention partially cleared the failure notice"
  assert_present "$dir/state/.claude-autoarm-failure-alarmed" "guard contention partially cleared the attended alarm"
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  out=$(run_hook_claude "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 0 "$status" "the healthy guard must allow after completing the episode reset"
  assert_absent "$dir/state/.turnend-claude-blocks" "successful guard reset left the block budget"
  assert_absent "$dir/state/.claude-autoarm-failure-notified" "successful guard reset left the failure notice"
  assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "successful guard reset left the attended alarm"
  pass "fm-turnend-guard --claude: reset contention preserves all episode state until retry"
}

test_hook_claude_mode_concurrent_recovery_resets_are_idempotent() {
  local dir pid identity auto_pid guard_pid auto_status guard_status
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-concurrent-recovery")
  : > "$dir/state/task1.meta"
  install_integrated_autoarm "$dir"
  write_integrated_failed_arm "$dir"
  seed_claude_budget "$dir" 3
  : > "$dir/state/.claude-autoarm-failure-notified"
  : > "$dir/state/.claude-autoarm-failure-alarmed"
  sleep 60 &
  pid=$!
  identity=$(watcher_identity "$dir" "$pid") || fail "could not identify concurrent recovery watcher"
  record_watcher_lock "$dir" "$pid" "$identity"
  touch "$dir/state/.last-watcher-beat"
  (run_integrated_autoarm "$dir" > "$dir/auto.out"; printf '%s\n' "$?" > "$dir/auto.status") &
  auto_pid=$!
  (FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" false > "$dir/guard.out"; printf '%s\n' "$?" > "$dir/guard.status") &
  guard_pid=$!
  wait "$auto_pid"
  wait "$guard_pid"
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  auto_status=$(cat "$dir/auto.status")
  guard_status=$(cat "$dir/guard.status")
  case "$auto_status:$guard_status" in
    0:0|0:2|2:0) : ;;
    *) fail "concurrent reset callers returned unsafe statuses auto=$auto_status guard=$guard_status" ;;
  esac
  assert_absent "$dir/state/.turnend-claude-blocks" "concurrent recovery left the block budget"
  assert_absent "$dir/state/.claude-autoarm-failure-notified" "concurrent recovery left the failure notice"
  assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "concurrent recovery left the attended alarm"
  assert_absent "$dir/state/.claude-autoarm.lock" "concurrent recovery left the owner lock"
  assert_absent "$dir/state/.turnend-claude-blocks.lock" "concurrent recovery left the budget lock"
  pass "fm-turnend-guard --claude: concurrent auto-arm and guard resets are idempotent and deadlock-free"
}

test_hook_claude_mode_stale_rewake_epoch_blocks() {
  local dir out status
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-stale-epoch")
  : > "$dir/state/task1.meta"
  printf 'epoch=3 owner_pid=999 outcome=rewake updated_at=1\n' > "$dir/state/.claude-autoarm-epoch"
  touch -t 202001010000 "$dir/state/.claude-autoarm-epoch"
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=200 run_hook_claude "$dir" true); status=$?
  expect_code 2 "$status" "--claude mode must not treat an ancient rewake epoch as this event's recovery"
  pass "fm-turnend-guard --claude: stale rewake epoch does not allow a blind stop"
}

test_hook_claude_mode_budget_without_verified_failure_keeps_blocking() {
  local dir out status i
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-budget")
  : > "$dir/state/task1.meta"
  for i in 1 2 3 4; do
    out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" false); status=$?
    expect_code 2 "$status" "--claude block $i must exit 2 within the budget"
  done
  count=$(sed -n '2s/^count=//p' "$dir/state/.turnend-claude-blocks")
  [ "$count" -gt 3 ] 2>/dev/null || fail "four consecutive blocks must spend the budget, but the recorded count is ${count:-absent}"
  assert_not_contains "$out" 'systemMessage' "budget exhaustion without verified auto-arm failure must not fail open"
  assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "unverified budget exhaustion recorded an attended alarm"
  pass "fm-turnend-guard --claude: budget exhaustion alone cannot permit a blind stop"
}

test_hook_claude_mode_verified_failure_alarm_is_loud_and_once() {
  local dir out out2 status status2
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-verified-alarm")
  : > "$dir/state/task1.meta"
  seed_claude_failure "$dir"
  seed_claude_budget "$dir" 3
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); status=$?
  expect_code 0 "$status" "verified failure with exhausted budget must take the bounded attended fail-open"
  assert_contains "$out" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "bounded fail-open alarm was not unmistakable"
  assert_contains "$out" 'Keep this session attended' "bounded fail-open alarm omitted the attended-session action"
  assert_contains "$out" 'diagnose the automatic Stop-hook and watcher startup' "bounded fail-open alarm omitted automatic-mechanism diagnosis"
  assert_not_contains "$out" 'fm-watch-arm.sh' "bounded fail-open alarm assigned a manual watcher launch"
  assert_present "$dir/state/.claude-autoarm-failure-alarmed" "bounded fail-open did not consume the episode alarm"
  out2=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); status2=$?
  expect_code 2 "$status2" "a consumed attended alarm must make later unhealthy stops block again"
  assert_not_contains "$out2" 'FIRSTMATE SUPERVISION IS GENUINELY DOWN' "attended failure alarm repeated in one episode"
  pass "fm-turnend-guard --claude: verified fail-open is loud, bounded, attended, and non-repeating"
}

test_hook_claude_mode_fail_open_requires_notice_and_failure_epoch() {
  local no_notice notice_only out status
  no_notice=$(make_primary_dir "$TMP_ROOT/hook-claude-alarm-no-notice")
  : > "$no_notice/state/task1.meta"
  printf 'epoch=3 owner_pid=999 outcome=failed-suppressed updated_at=1\n' > "$no_notice/state/.claude-autoarm-epoch"
  touch -t 202001010000 "$no_notice/state/.claude-autoarm-epoch"
  seed_claude_budget "$no_notice" 3
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$no_notice" true); status=$?
  expect_code 2 "$status" "an exhausted failure epoch without the consumed notice must remain blocking"

  notice_only=$(make_primary_dir "$TMP_ROOT/hook-claude-alarm-no-epoch")
  : > "$notice_only/state/task1.meta"
  : > "$notice_only/state/.claude-autoarm-failure-notified"
  seed_claude_budget "$notice_only" 3
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$notice_only" true); status=$?
  expect_code 2 "$status" "a consumed notice without an exhausted failure epoch must remain blocking"
  pass "fm-turnend-guard --claude: fail-open requires both exhausted retries and consumed notice"
}

test_hook_claude_mode_away_mode_never_uses_stop_autoarm_fail_open() {
  local dir out status
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-alarm-afk")
  : > "$dir/state/task1.meta"
  : > "$dir/state/.afk"
  seed_claude_failure "$dir"
  seed_claude_budget "$dir" 3
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" true); status=$?
  expect_code 2 "$status" "away mode must not use a stale Stop-autoarm failure to fail open"
  assert_contains "$out" 'Away mode owns watcher supervision' "away-mode block lost its daemon ownership guidance"
  assert_absent "$dir/state/.claude-autoarm-failure-alarmed" "away mode consumed the Stop-autoarm attended alarm"
  pass "fm-turnend-guard --claude: away ownership excludes the Stop-autoarm fail-open"
}

test_hook_claude_mode_allow_resets_budget() {
  local dir pid identity out status
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-reset")
  : > "$dir/state/task1.meta"
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" false); status=$?
  expect_code 2 "$status" "first --claude block must exit 2"
  [ -f "$dir/state/.turnend-claude-blocks" ] || fail "--claude block must record the consecutive-block budget"
  : > "$dir/state/.claude-autoarm-failure-notified"
  : > "$dir/state/.claude-autoarm-failure-alarmed"
  sleep 60 &
  pid=$!
  identity=$(watcher_identity "$dir" "$pid") || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify live watcher holder"
  }
  record_watcher_lock "$dir" "$pid" "$identity"
  touch "$dir/state/.last-watcher-beat"
  out=$(run_hook_claude "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -rf "$dir/state/.watch.lock"
  expect_code 0 "$status" "--claude must allow once the watcher is healthy again"
  [ ! -f "$dir/state/.turnend-claude-blocks" ] || fail "--claude allow must reset the consecutive-block budget"
  [ ! -f "$dir/state/.claude-autoarm-failure-notified" ] || fail "positive watcher recovery must reset the failure notice"
  [ ! -f "$dir/state/.claude-autoarm-failure-alarmed" ] || fail "positive watcher recovery must reset the attended alarm"
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" false); status=$?
  expect_code 2 "$status" "a later unhealthy chain must re-block from a fresh budget"
  pass "fm-turnend-guard --claude: positive watcher recovery resets failure episode state"
}

test_hook_claude_mode_waits_for_late_claim() {
  local dir helper out status holder
  dir=$(make_primary_dir "$TMP_ROOT/hook-claude-wait")
  : > "$dir/state/task1.meta"
  (
    sleep 0.4
    sleep 60 &
    record_autoarm_owner "$dir" $!
    printf '%s\n' $! > "$dir/holder.pid"
    wait
  ) &
  helper=$!
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=3000 run_hook_claude "$dir" false); status=$?
  holder=$(cat "$dir/holder.pid" 2>/dev/null || true)
  kill "$holder" 2>/dev/null || true
  kill "$helper" 2>/dev/null || true
  wait "$helper" 2>/dev/null || true
  expect_code 0 "$status" "--claude must wait briefly for a late auto-arm claim instead of forcing a continuation"
  [ -z "$out" ] || fail "--claude late-claim wait produced output: $out"
  pass "fm-turnend-guard --claude: bounded claim wait avoids a token-consuming forced continuation"
}

test_hook_claude_mode_secondmate_reblocks_like_primary() {
  local dir pid out status
  dir=$(make_secondmate_dir "$TMP_ROOT/hook-claude-sm-reblock")
  : > "$dir/state/task1.meta"
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=200 run_hook_claude "$dir" true); status=$?
  expect_code 2 "$status" "--claude mode must re-block in a marked secondmate home exactly like the main primary"
  assert_contains "$out" "TURN WOULD END BLIND" "--claude secondmate re-block must carry the blind-turn banner"
  sleep 60 &
  pid=$!
  record_autoarm_owner "$dir" "$pid"
  out=$(run_hook_claude "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 0 "$status" "--claude mode must allow a claimed secondmate home"
  pass "fm-turnend-guard --claude: secondmate home re-blocks unclaimed and allows auto-arm-claimed stops"
}

# --- AWAY MODE: the daemon owns supervision ----------------------------------
#
# While state/.afk exists, bin/fm-supervise-daemon.sh owns supervision and runs
# bin/fm-watch.sh ONE-SHOT: the watcher exits on every wake and the daemon
# starts its replacement, so a turn boundary regularly lands in a hand-off with
# no watcher process holding the lock and nothing wrong. The guard must accept a
# live identity-matched daemon there, and must keep blocking on every genuine
# lapse - no daemon, a dead or pid-reused daemon, a stale beacon - and must not
# accept a daemon at all when away mode is off.

# Record a live away-mode daemon holding this home, the way the daemon does at
# startup: its singleton lock names the daemon pid plus the process identity it
# computed for itself (watcher_identity is that same fm_pid_identity read).
record_daemon_lock() {  # <dir> <pid> [identity]
  local dir=$1 pid=$2 identity=${3:-} lockdir
  if [ -z "$identity" ]; then
    identity=$(watcher_identity "$dir" "$pid") || return 1
  fi
  lockdir="$dir/state/.supervise-daemon.lock"
  mkdir -p "$lockdir"
  printf '%s\n' "$pid" > "$lockdir/pid"
  printf '%s\n' "$identity" > "$lockdir/pid-identity"
}

# An away-mode home mid-watcher-cycle: away flag, work in flight, a fresh beacon
# from the watcher that just exited, and NO watcher lock at all.
make_away_home_between_cycles() {  # <dir-path>
  local dir=$1
  dir=$(make_primary_dir "$dir")
  : > "$dir/state/task1.meta"
  : > "$dir/state/.afk"
  touch "$dir/state/.last-watcher-beat"
  printf '%s\n' "$dir"
}

test_hook_away_daemon_allows_between_watcher_cycles() {
  local dir pid out status
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-daemon-live")
  sleep 60 &
  pid=$!
  record_daemon_lock "$dir" "$pid" || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify live away-mode daemon holder"
  }
  out=$(run_hook "$dir" false); status=$?
  expect_code 0 "$status" "away mode with a live daemon must not block between watcher cycles"
  [ -z "$out" ] || fail "away-mode daemon ownership still produced a block banner: $out"
  out=$(FM_CLAUDE_AUTOARM_SYNC_WAIT_MS=100 run_hook_claude "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 0 "$status" "--claude away mode with a live daemon must not block between watcher cycles"
  [ -z "$out" ] || fail "--claude away-mode daemon ownership still produced a block banner: $out"
  pass "fm-turnend-guard: a live away-mode daemon satisfies supervision with no watcher holding the lock"
}

test_hook_away_daemon_allows_over_dead_watcher_lock() {
  local dir pid dead out status
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-daemon-dead-watcher")
  dead=$(nonexistent_pid)
  record_watcher_lock "$dir" "$dead" "dead watcher identity"
  sleep 60 &
  pid=$!
  record_daemon_lock "$dir" "$pid" || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify live away-mode daemon holder"
  }
  out=$(run_hook "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 0 "$status" "a live away-mode daemon must outweigh a watcher lock its exited child left behind"
  [ -z "$out" ] || fail "away-mode daemon ownership still produced a block banner: $out"
  pass "fm-turnend-guard: away-mode daemon ownership survives a leftover dead watcher lock"
}

test_hook_away_mode_blocks_without_any_supervisor() {
  local dir out status
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-no-supervisor")
  out=$(run_hook "$dir" false); status=$?
  expect_code 2 "$status" "away mode with no daemon and no watcher must still block"
  assert_contains "$out" "$AWAY_REQUIRED_REASON" "away-mode block must point at the daemon, not normal supervision"
  pass "fm-turnend-guard: away mode with no daemon and no watcher still blocks"
}

test_hook_away_mode_blocks_on_dead_daemon() {
  local dir dead out status
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-dead-daemon")
  dead=$(nonexistent_pid)
  record_daemon_lock "$dir" "$dead" "dead daemon identity"
  out=$(run_hook "$dir" false); status=$?
  expect_code 2 "$status" "a daemon lock left by a dead daemon must not satisfy supervision"
  assert_contains "$out" "$AWAY_REQUIRED_REASON" "away-mode block must point at the daemon, not normal supervision"
  pass "fm-turnend-guard: away mode blocks on a dead away-mode daemon"
}

test_hook_away_mode_blocks_on_pid_reused_daemon() {
  local dir pid out status
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-reused-daemon")
  sleep 60 &
  pid=$!
  # Same pid, an identity from some earlier process: exactly what a recycled pid
  # looks like, and the reason a bare kill -0 is not ownership evidence.
  record_daemon_lock "$dir" "$pid" "some other process identity"
  out=$(run_hook "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 2 "$status" "a live pid whose recorded identity does not match must not satisfy supervision"
  assert_contains "$out" "$AWAY_REQUIRED_REASON" "away-mode block must point at the daemon, not normal supervision"
  pass "fm-turnend-guard: away mode blocks on a pid-reused away-mode daemon lock"
}

test_hook_away_mode_blocks_on_stale_beacon() {
  local dir pid out status
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-stale-beacon")
  touch -t 202001010000 "$dir/state/.last-watcher-beat"
  sleep 60 &
  pid=$!
  record_daemon_lock "$dir" "$pid" || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify live away-mode daemon holder"
  }
  out=$(run_hook "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 2 "$status" "a live daemon that stopped restarting its watcher must block once the beacon goes stale"
  assert_contains "$out" "$AWAY_REQUIRED_REASON" "away-mode block must point at the daemon, not normal supervision"
  pass "fm-turnend-guard: away-mode daemon ownership never substitutes for a fresh beacon"
}

test_hook_daemon_lock_is_ignored_without_away_mode() {
  local dir pid out status
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-no-afk-daemon-lock")
  rm -f "$dir/state/.afk"
  sleep 60 &
  pid=$!
  record_daemon_lock "$dir" "$pid" || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify live daemon holder"
  }
  out=$(run_hook "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 2 "$status" "with away mode off the strict watcher predicate must be unchanged"
  assert_contains "$out" "$REQUIRED_REASON" "block reason must contain the exact required instruction"
  pass "fm-turnend-guard: a daemon lock proves nothing while away mode is off"
}

# --- AWAY MODE: beacon grace derives from the poll cadence -------------------
#
# The daemon starts a fresh one-shot watcher only after it finishes handling
# the previous wake, and that handling can legitimately outrun a flat 300s
# window under load (a slow registered check, a busy supervisor pane) with the
# daemon perfectly healthy throughout (fm-turnend-guard-afk-race). The guard
# must accept a live daemon there once FM_POLL justifies the wider window, but
# must still block a dead daemon or a beacon older than that wider grace.

test_hook_away_daemon_allows_beacon_within_poll_derived_grace() {
  local dir pid out status beat
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-poll-grace-healthy")
  sleep 60 &
  pid=$!
  record_daemon_lock "$dir" "$pid" || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify live away-mode daemon holder"
  }
  # 400s is stale under the flat 300s default, but not under the poll-derived
  # grace (max(300, FM_POLL + 60) = 660 at FM_POLL=600) - a live daemon that
  # simply has not finished restarting its watcher yet.
  beat=$(( $(date +%s) - 400 ))
  fm_touch_epoch "$beat" "$dir/state/.last-watcher-beat"
  out=$(FM_GUARD_GRACE='' FM_POLL=600 run_hook "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 0 "$status" "a live daemon with a beacon within the poll-derived grace must not block"
  [ -z "$out" ] || fail "away-mode daemon within poll-derived grace still produced a block banner: $out"
  pass "fm-turnend-guard: away-mode beacon freshness uses the poll-derived grace, not the flat default"
}

test_hook_away_daemon_blocks_dead_daemon_despite_poll_derived_grace() {
  local dir dead out status
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-poll-grace-dead-daemon")
  dead=$(nonexistent_pid)
  record_daemon_lock "$dir" "$dead" "dead daemon identity"
  out=$(FM_GUARD_GRACE='' FM_POLL=600 run_hook "$dir" false); status=$?
  expect_code 2 "$status" "a wider poll-derived grace must not paper over a dead daemon"
  assert_contains "$out" "$AWAY_REQUIRED_REASON" "away-mode block must point at the daemon, not normal supervision"
  pass "fm-turnend-guard: a dead away-mode daemon still blocks under the poll-derived grace"
}

test_hook_away_daemon_blocks_beacon_older_than_poll_derived_grace() {
  local dir pid out status beat
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-afk-poll-grace-stale")
  sleep 60 &
  pid=$!
  record_daemon_lock "$dir" "$pid" || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify live away-mode daemon holder"
  }
  # 700s exceeds even the wider poll-derived grace (660 at FM_POLL=600), so a
  # live daemon that has genuinely stopped restarting its watcher still blocks.
  beat=$(( $(date +%s) - 700 ))
  fm_touch_epoch "$beat" "$dir/state/.last-watcher-beat"
  out=$(FM_GUARD_GRACE='' FM_POLL=600 run_hook "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 2 "$status" "a beacon older than the poll-derived grace must still block"
  assert_contains "$out" "$AWAY_REQUIRED_REASON" "away-mode block must point at the daemon, not normal supervision"
  pass "fm-turnend-guard: the poll-derived grace is bounded, not unlimited"
}

test_hook_no_afk_ignores_poll_derived_grace() {
  local dir pid out status beat
  dir=$(make_away_home_between_cycles "$TMP_ROOT/hook-no-afk-poll-grace")
  rm -f "$dir/state/.afk"
  sleep 60 &
  pid=$!
  record_daemon_lock "$dir" "$pid" || {
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not identify live daemon holder"
  }
  # 400s would be within the poll-derived grace the away-mode branch would
  # accept, but away mode is off here, so the strict watcher predicate and its
  # flat default govern instead - old behavior, unaffected by FM_POLL.
  beat=$(( $(date +%s) - 400 ))
  fm_touch_epoch "$beat" "$dir/state/.last-watcher-beat"
  out=$(FM_GUARD_GRACE='' FM_POLL=600 run_hook "$dir" false); status=$?
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  expect_code 2 "$status" "without .afk, FM_POLL must not widen the strict watcher predicate's grace"
  assert_contains "$out" "$REQUIRED_REASON" "block reason must contain the exact required instruction"
  pass "fm-turnend-guard: with away mode off, the poll-derived grace never applies"
}
test_hook_claude_mode_allows_on_open_generation_claim
test_hook_claude_mode_blocks_on_stuck_generation_claim
test_hook_claude_mode_terminal_fail_open_clears_abandoned_claim
test_hook_claude_mode_preserves_fresh_failed_progression
test_hook_claude_mode_integrated_monotonic_fail_open
test_hook_claude_mode_frozen_epoch_reaches_bounded_fail_open
test_hook_claude_mode_frozen_epoch_without_verified_failure_spends_budget_and_keeps_blocking
test_hook_claude_mode_recovery_contention_is_not_ordinary_allow
test_hook_claude_mode_concurrent_recovery_resets_are_idempotent
test_hook_claude_mode_stale_rewake_epoch_blocks
test_hook_claude_mode_budget_without_verified_failure_keeps_blocking
test_hook_claude_mode_verified_failure_alarm_is_loud_and_once
test_hook_claude_mode_fail_open_requires_notice_and_failure_epoch
test_hook_claude_mode_away_mode_never_uses_stop_autoarm_fail_open
test_hook_claude_mode_allow_resets_budget
test_hook_claude_mode_waits_for_late_claim
test_hook_claude_mode_secondmate_reblocks_like_primary
test_hook_away_daemon_allows_between_watcher_cycles
test_hook_away_daemon_allows_over_dead_watcher_lock
test_hook_away_mode_blocks_without_any_supervisor
test_hook_away_mode_blocks_on_dead_daemon
test_hook_away_mode_blocks_on_pid_reused_daemon
test_hook_away_mode_blocks_on_stale_beacon
test_hook_daemon_lock_is_ignored_without_away_mode
test_hook_away_daemon_allows_beacon_within_poll_derived_grace
test_hook_away_daemon_blocks_dead_daemon_despite_poll_derived_grace
test_hook_away_daemon_blocks_beacon_older_than_poll_derived_grace
test_hook_no_afk_ignores_poll_derived_grace
