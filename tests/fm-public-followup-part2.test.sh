#!/usr/bin/env bash
# Part 2 of the tests/fm-public-followup.test.sh cases; that file describes the subject.

# shellcheck source=tests/fm-public-followup-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-public-followup-helpers.sh"

# --- 0. the suite's seeding never reaches a real backlog ------------------------

# An operator shell exports TASKS_AXI_FILE at its live home's backlog, and
# tasks-axi resolves that env ahead of the fixture's .tasks.toml. This suite
# seeds obligations with bare `tasks-axi` from the fixture home, so before
# tests/lib.sh cleared the ambient overrides, every seed landed in the operator's
# real backlog while the consumer read the empty fixture. Re-enter the suite's
# seeding exactly as a test process begins (source tests/lib.sh, then seed from
# the fixture) under a decoy "live" backlog and a backend tasks-axi refuses: the
# decoy must stay byte-identical and the fixture must hold the obligation.
test_ambient_tasks_axi_env_never_reaches_a_real_backlog() {
  local home decoy_dir decoy fixture_state
  home=$(make_home ambient-env)
  decoy_dir="$TMP_ROOT/ambient-live/data"
  decoy="$decoy_dir/backlog.md"
  mkdir -p "$decoy_dir"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$decoy"
  cp "$decoy" "$decoy.expected"
  jq -n '{request_id:"req-amb", platform:"discord",
          context_binding:{version:"ctx1", value:"ctx1_req-amb"},
          public_safe_summary:"seeded under an ambient tasks-axi override",
          received_at:"2026-07-30T10:00:00Z",
          followup_expires_at:"2026-08-06T10:00:00Z",
          reservation_expires_at:"2026-08-06T10:00:00Z"}' > "$home/request.json"
  jq -n '{type:"pr-merged", project:"firstmate",
          required_deliverables:["pr_url"], completion_policy:"all-required"}' \
    > "$home/expected.json"

  TASKS_AXI_FILE="$decoy" TASKS_AXI_BACKEND=no-such-backend bash -c '
    set -u
    . "$1/tests/lib.sh"
    [ -z "${TASKS_AXI_FILE+x}" ] || { echo "TASKS_AXI_FILE survived tests/lib.sh"; exit 1; }
    [ -z "${TASKS_AXI_BACKEND+x}" ] || { echo "TASKS_AXI_BACKEND survived tests/lib.sh"; exit 1; }
    cd "$2" && tasks-axi public-followup add pf-ambient \
      --request-context-file "$2/request.json" --purpose promised-final \
      --expected-final-file "$2/expected.json" --expires-at 2026-10-01T00:00:00Z >/dev/null
  ' _ "$ROOT" "$home" \
    || fail "seeding under an ambient tasks-axi override did not reach the fixture backlog"

  cmp -s "$decoy" "$decoy.expected" \
    || fail "the suite's seeding wrote the ambient TASKS_AXI_FILE backlog instead of the fixture"
  [ "$(find "$decoy_dir" -mindepth 1 -maxdepth 1 -exec basename {} \; | LC_ALL=C sort | tr '\n' ' ')" = "backlog.md backlog.md.expected " ] \
    || fail "the suite's seeding left an artifact beside the ambient TASKS_AXI_FILE backlog: $(find "$decoy_dir" -mindepth 1 -maxdepth 1 -exec basename {} \; | LC_ALL=C sort | tr '\n' ' ')"
  fixture_state=$(task_state "$home" pf-ambient)
  [ "$fixture_state" != absent ] \
    || fail "the fixture backlog does not hold the obligation seeded under the ambient override"
  pass "the suite's seeding never reaches a backlog named by ambient TASKS_AXI_FILE/BACKEND"
}

# --- 0. bounded, single-line, character-safe outcome text -----------------------

# The outcome sentence becomes a public reply, so bounding it must not mangle
# non-ASCII characters, and control characters must never survive into the typed
# event or the thread.
test_outcome_text_is_bounded_without_corrupting_characters() {
  local home event text long
  home=$(make_home outcome-text)
  seed_commitment "$home" pf-text req-text discord main work-text

  "$EMIT" --home "$home" --obligation pf-text --relation rel-code \
    --source-home main --work-id work-text --generation 1 --outcome pr-merged \
    --deliverable pr_url=https://github.com/example/repo/pull/3 \
    --outcome-text "$(printf 'Shipped\tthe caf\xc3\xa9 fix \xe2\x80\x94 \xf0\x9f\x9a\xa2\nsecond line')" >/dev/null \
    || fail "emit failed for non-ASCII outcome text"
  event=$(find "$home/state/public-followup/events" -name '*.json' | head -1)
  text=$(jq -r '.public_safe_outcome' "$event") \
    || fail "the typed event must remain valid JSON with non-ASCII text"
  [ "$text" = 'Shipped the café fix — 🚢 second line' ] \
    || fail "non-ASCII outcome text was corrupted or not collapsed: '$text'"

  # A very long sentence is capped by codepoint, so the JSON stays valid.
  rm -f "$event"
  long=$(python3 -c 'print("é" * 5000, end="")')
  "$EMIT" --home "$home" --obligation pf-text --relation rel-code \
    --source-home main --work-id work-text --generation 1 --outcome pr-merged \
    --deliverable pr_url=https://github.com/example/repo/pull/4 \
    --outcome-text "$long" >/dev/null \
    || fail "emit failed for an over-long outcome text"
  event=$(find "$home/state/public-followup/events" -name '*.json' | head -1)
  text=$(jq -r '.public_safe_outcome' "$event") \
    || fail "an over-long outcome must still produce valid JSON"
  [ "${#text}" -le 600 ] || fail "the outcome text was not bounded, got ${#text} characters"
  case "$text" in
    *[!é]*) fail "codepoint bounding split a multi-byte character" ;;
  esac
  pass "outcome text is collapsed to one line, bounded by codepoint, and never corrupts characters"
}

# --- 1. the restart end-to-end -------------------------------------------------

# The whole reported failure, start to finish, with no conversation memory
# anywhere: a Discord request becomes a typed commitment, a secondmate child
# lands the work and reports a TYPED terminal result, the session ends, and a
# cold reconciliation from disk delivers exactly one final reply into the
# original thread and closes the obligation.
test_restart_e2e_delivers_exactly_once() {
  local home child log out posts receipt
  home=$(make_home restart-e2e)
  child=$(make_home restart-child relay-off)
  log="$home/curl.log"; : > "$log"
  printf '%s\n' fmdev > "$child/.fm-secondmate-home"
  fm_write_meta "$home/state/fmdev.meta" "kind=secondmate" "home=$child"
  seed_commitment "$home" pf-restart req-restart discord secondmate:fmdev work-code-q1
  fm_write_meta "$child/state/work-code-q1.meta" \
    "x_request=req-restart" "x_request_ts=1700000000" "x_followups=1"

  # The reported failure, reproduced: with the work bound but no reconciled
  # terminal result, the commitment is stranded at pending-work and nothing can
  # be delivered - which is exactly how a promised final reply went unsent.
  [ "$(delivery_state "$home" pf-restart)" = pending-work ] \
    || fail "a freshly bound commitment must sit at pending-work"
  FAKE_CURL_LOG="$log" expect_failure "a commitment still waiting on its work must not be deliverable" \
    run_pf "$home" deliver pf-restart
  assert_contains "$EXPECT_OUT" "still waiting on its bound work" \
    "the stranded state must be reported, not silently skipped"
  [ "$(followup_posts "$log")" -eq 0 ] || fail "the stranded state must post nothing"

  # The child home reports its terminal result as typed data. This is the step
  # whose absence left the obligation stranded at pending-work.
  emit_terminal "$home" "$home" pf-restart secondmate:fmdev work-code-q1 >/dev/null \
    || fail "the child could not report its typed terminal result"

  # Simulate compaction/restart: nothing but disk survives, and the drained inbox
  # is gone. The durable private request context is what keeps the thread binding
  # resolvable.
  rm -f "$home/state/x-inbox/req-restart.json"

  out=$(FAKE_CURL_LOG="$log" run_pf "$home" consume) \
    || fail "cold reconciliation failed"
  assert_contains "$out" "ready pf-restart req-restart discord" \
    "reconciliation must report the commitment as delivery-ready"
  [ "$(delivery_state "$home" pf-restart)" = ready ] \
    || fail "the typed terminal result must move the commitment to ready"
  [ "$(followup_posts "$log")" -eq 0 ] \
    || fail "reconciliation must not post anything by itself"

  out=$(FAKE_CURL_LOG="$log" run_pf "$home" deliver pf-restart) \
    || fail "delivery failed"
  assert_contains "$out" "delivered pf-restart request=req-restart platform=discord" \
    "delivery must report the original request binding"

  posts=$(followup_posts "$log")
  [ "$posts" -eq 1 ] || fail "expected exactly one public reply, got $posts"
  assert_grep 'connector/followup' "$log" "the reply must use the follow-up endpoint"
  assert_grep '"request_id":"req-restart"' "$log" \
    "the reply must target the ORIGINAL request binding"
  assert_grep 'workers now land in the launching workspace' "$log" \
    "the reply must reuse the accepted terminal outcome verbatim"

  receipt=$(tasks_in "$home" public-followup list --json \
    | jq -r '(.public_followups // [])
        | map(select(.id == "pf-restart")) | .[0].public_followup.delivery.receipt.state // "none"')
  [ "$receipt" = posted ] || fail "a validated posted receipt must be recorded, got '$receipt'"
  [ "$(task_state "$home" pf-restart)" = 'done' ] \
    || fail "the commitment must be Done only after the receipt"
  assert_no_grep '^x_request=' "$child/state/work-code-q1.meta" \
    "typed delivery must clear the secondmate's legacy X link"
  pass "restart end-to-end: typed result reconciles from disk and delivers one reply to the original thread"
}

# A promised-final expecting pr-merged whose bound work ends failed (the only
# typed outcome a failed or parked lane can report) must still become
# deliverable, so the owed public reply carries the honest outcome instead of
# stranding at pending-work with no delivery path. Needs tasks-axi 0.2.6.
test_failed_work_on_pr_merged_promise_delivers_honest_outcome() {
  local home log out posts
  home=$(make_home failed-deliver)
  log="$home/curl.log"; : > "$log"
  seed_commitment "$home" pf-failed req-failed discord main work-failed
  "$EMIT" --home "$home" --obligation pf-failed --relation rel-code --source-home main \
    --work-id work-failed --generation 1 --outcome failed --deliverable error_code=quota-exhausted \
    --outcome-text 'This one did not pan out: the worker ran out of quota before it could open a fix.' \
    >/dev/null || fail "the failed terminal result could not be reported"

  out=$(FAKE_CURL_LOG="$log" run_pf "$home" consume) || fail "reconciliation failed: $out"
  assert_contains "$out" "ready pf-failed req-failed discord" \
    "a failed outcome on a pr-merged promise must become delivery-ready"
  [ "$(delivery_state "$home" pf-failed)" = ready ] \
    || fail "the failed outcome must move the commitment to ready, got '$(delivery_state "$home" pf-failed)'"

  out=$(FAKE_CURL_LOG="$log" run_pf "$home" deliver pf-failed) || fail "delivery failed: $out"
  assert_contains "$out" "delivered pf-failed request=req-failed platform=discord" \
    "delivery must report the original request binding"
  posts=$(followup_posts "$log")
  [ "$posts" -eq 1 ] || fail "expected exactly one public reply, got $posts"
  assert_grep '"request_id":"req-failed"' "$log" "the reply must target the original request"
  assert_grep 'the worker ran out of quota before it could open a fix' "$log" \
    "the reply must carry the accepted failed outcome text verbatim"
  [ "$(task_state "$home" pf-failed)" = 'done' ] \
    || fail "the commitment must be Done after the posted receipt"
  pass "failed work on a pr-merged promise delivers its honest outcome exactly once"
}

# --- 2. idempotency ------------------------------------------------------------

test_duplicate_event_and_replay_are_noops() {
  local home log first second out posts
  home=$(make_home idempotent)
  log="$home/curl.log"; : > "$log"
  seed_commitment "$home" pf-dup req-dup discord main work-dup

  first=$(emit_terminal "$home" "$home" pf-dup main work-dup) || fail "first emit failed"
  second=$(emit_terminal "$home" "$home" pf-dup main work-dup) || fail "second emit failed"
  [ "$first" = "$second" ] \
    || fail "the same terminal result must derive the same event identity"
  [ "$(find "$home/state/public-followup/events" -name '*.json' | wc -l | tr -d ' ')" -eq 1 ] \
    || fail "a duplicate emit must not create a second event file"

  FAKE_CURL_LOG="$log" run_pf "$home" consume >/dev/null || fail "first consume failed"
  # Replay the identical event after the fact, exactly as a restarted child would.
  emit_terminal "$home" "$home" pf-dup main work-dup >/dev/null || fail "replay emit failed"
  out=$(FAKE_CURL_LOG="$log" run_pf "$home" consume) || fail "replay consume failed"
  [ -z "$out" ] || fail "replaying an accepted event must be silent, got: $out"
  [ "$(delivery_state "$home" pf-dup)" = ready ] \
    || fail "replay must not disturb the delivery state"

  FAKE_CURL_LOG="$log" run_pf "$home" deliver pf-dup >/dev/null || fail "delivery failed"
  out=$(FAKE_CURL_LOG="$log" run_pf "$home" deliver pf-dup) || fail "second deliver must succeed silently"
  assert_contains "$out" "already delivered" "a second delivery must report the existing receipt"
  posts=$(followup_posts "$log")
  [ "$posts" -eq 1 ] || fail "a repeated delivery must never double-post, got $posts posts"
  pass "duplicate terminal results, restart replay, and repeated delivery are all no-ops"
}

# --- 3. refusals ---------------------------------------------------------------

# Everything tasks-axi is the authority on - source home, work id, generation,
# schema, and permitted deliverables - must be refused rather than half-applied,
# and quarantined rather than retried forever.
test_invalid_events_are_refused_and_quarantined() {
  local home out events rejected
  home=$(make_home refusals)
  seed_commitment "$home" pf-refuse req-refuse discord main work-real

  # Wrong source home and wrong work id are caught at the edge by the emitter,
  # because the owning home's own registration disagrees.
  expect_failure "a wrong source home must be refused" \
    "$EMIT" --home "$home" --obligation pf-refuse --relation rel-code \
    --source-home secondmate:other --work-id work-real --generation 1 \
    --outcome pr-merged --deliverable pr_url=https://example.invalid/example/repo/pulls/1 \
    --outcome-text 'x'
  assert_contains "$EXPECT_OUT" "does not match this home's registration" \
    "the refusal must name the mismatch"

  expect_failure "a wrong work id must be refused" \
    "$EMIT" --home "$home" --obligation pf-refuse --relation rel-code \
    --source-home main --work-id work-other --generation 1 \
    --outcome pr-merged --deliverable pr_url=https://example.invalid/example/repo/pulls/1 \
    --outcome-text 'x'
  expect_failure "a stale generation must be refused" \
    "$EMIT" --home "$home" --obligation pf-refuse --relation rel-code \
    --source-home main --work-id work-real --generation 0 \
    --outcome pr-merged --deliverable pr_url=https://example.invalid/example/repo/pulls/1 \
    --outcome-text 'x'

  events="$home/state/public-followup/events"
  rejected="$home/state/public-followup/rejected"

  # A malformed event that bypassed the emitter entirely.
  printf 'not json at all\n' > "$events/deadbeef.json"
  out=$(run_pf "$home" consume) || fail "consume must survive a malformed event"
  assert_contains "$out" "rejected deadbeef" "a malformed event must be refused"
  assert_absent "$events/deadbeef.json" "a refused event must leave the pending inbox"
  assert_present "$rejected/deadbeef.reason" "a refusal must keep an inspectable reason"

  # A deliverable the expected-final type does not permit, from a producer that
  # skipped the emitter's own refusal: tasks-axi still refuses the semantics.
  publish_raw_event "$events" pf-refuse main work-real pr-merged \
    '{"report_path":"data/x/report.md"}' >/dev/null \
    || fail "could not publish the unsupported deliverable"
  out=$(run_pf "$home" consume) || fail "consume must survive an unsupported deliverable"
  assert_contains "$out" "rejected " "an unsupported deliverable must be refused by tasks-axi"
  [ "$(delivery_state "$home" pf-refuse)" = pending-work ] \
    || fail "a refused event must leave the commitment untouched"

  # A hand-edited event whose id no longer matches its own identity fields.
  jq -n '{schema_version:1, event_id:"forged", obligation_id:"pf-refuse",
          relation_id:"rel-code", work_id:"work-real", generation:1,
          source_home_id:"main", outcome_type:"pr-merged",
          deliverables:{pr_url:"https://example.invalid/9"},
          public_safe_outcome:"forged", occurred_at:"2026-07-30T12:00:00Z",
          successor:null}' > "$events/forged.json"
  out=$(run_pf "$home" consume) || fail "consume must survive a forged event"
  assert_contains "$out" "rejected forged" "a forged event identity must be refused"
  pass "wrong source, wrong work id, stale generation, malformed, unsupported deliverable, and forged identity are all refused"
}

# --- 4. transport failure and late receipt -------------------------------------

test_relay_failure_holds_without_false_completion() {
  local home log out posts
  home=$(make_home retryable)
  log="$home/curl.log"; : > "$log"
  seed_commitment "$home" pf-retry req-retry discord main work-retry
  emit_terminal "$home" "$home" pf-retry main work-retry >/dev/null || fail "emit failed"
  FAKE_CURL_LOG="$log" run_pf "$home" consume >/dev/null || fail "consume failed"

  FAKE_CURL_LOG="$log" FAKE_FOLLOWUP_CODE=500 \
    expect_failure "a failed relay post must not report success" \
    run_pf "$home" deliver pf-retry
  assert_contains "$EXPECT_OUT" "recorded as retryable" "the failure must be typed as retryable"
  [ "$(delivery_state "$home" pf-retry)" = retry-due ] \
    || fail "a failed post must leave a retryable state, got $(delivery_state "$home" pf-retry)"
  [ "$(task_state "$home" pf-retry)" != 'done' ] \
    || fail "a failed post must never close the commitment"

  # The retry succeeds and closes it, with exactly one successful post.
  : > "$log"
  FAKE_CURL_LOG="$log" run_pf "$home" deliver pf-retry >/dev/null || fail "the retry should deliver"
  posts=$(followup_posts "$log")
  [ "$posts" -eq 1 ] || fail "the retry must post exactly once, got $posts"
  [ "$(task_state "$home" pf-retry)" = 'done' ] || fail "a successful retry must close the commitment"
  pass "a relay transport failure is held as retryable with no false completion, and the retry posts once"
}

test_dry_run_does_not_close_commitment() {
  local home log out posts
  home=$(make_home dry-run)
  log="$home/curl.log"; : > "$log"
  seed_commitment "$home" pf-dry req-dry discord main work-dry
  emit_terminal "$home" "$home" pf-dry main work-dry >/dev/null || fail "emit failed"
  run_pf "$home" consume >/dev/null || fail "consume failed"

  FMX_DRY_RUN=1 FAKE_CURL_LOG="$log" expect_failure \
    "a dry-run must not close a public commitment" run_pf "$home" deliver pf-dry
  assert_contains "$EXPECT_OUT" "recorded as retryable" \
    "a dry-run must leave a retryable typed state"
  [ "$(delivery_state "$home" pf-dry)" = retry-due ] \
    || fail "a dry-run must leave the obligation retryable, got $(delivery_state "$home" pf-dry)"
  [ "$(task_state "$home" pf-dry)" != 'done' ] \
    || fail "a dry-run must never close the commitment"
  posts=$(followup_posts "$log")
  [ "$posts" -eq 0 ] || fail "a dry-run must not post to the relay, got $posts posts"
  pass "a dry-run records no public delivery and leaves the commitment retryable"
}

test_late_receipt_closes_the_exact_attempt_without_reposting() {
  local home log out posts attempt
  home=$(make_home late-receipt)
  log="$home/curl.log"; : > "$log"
  seed_commitment "$home" pf-late req-late x main work-late
  fm_write_meta "$home/state/work-late.meta" \
    "x_request=req-late" "x_request_ts=1700000000" "x_followups=1"
  emit_terminal "$home" "$home" pf-late main work-late >/dev/null || fail "emit failed"
  FAKE_CURL_LOG="$log" run_pf "$home" consume >/dev/null || fail "consume failed"

  FAKE_CURL_LOG="$log" FAKE_FOLLOWUP_CODE=503 run_pf "$home" deliver pf-late >/dev/null 2>&1 || true
  attempt=$(tasks_in "$home" public-followup list --json \
    | jq -r '(.public_followups // []) | map(select(.id == "pf-late"))
             | .[0].public_followup.delivery.attempt_count')
  [ "$attempt" = 1 ] || fail "the failed attempt must be recorded as attempt 1, got '$attempt'"

  expect_failure "a late receipt must include its exact message count" \
    run_pf "$home" record-posted pf-late --attempt 1
  assert_contains "$EXPECT_OUT" "--chunks <n> is required" \
    "a late receipt without a message count must be refused"

  # The post actually landed; its receipt was simply lost. Close the exact attempt
  # without sending anything else.
  : > "$log"
  out=$(FAKE_CURL_LOG="$log" run_pf "$home" record-posted pf-late --attempt 1 --chunks 1) \
    || fail "recording a late receipt for the exact attempt must succeed"
  assert_contains "$out" "recorded pf-late attempt=1" "the late receipt must name its attempt"
  posts=$(followup_posts "$log")
  [ "$posts" -eq 0 ] || fail "recording a late receipt must post nothing, got $posts posts"
  [ "$(task_state "$home" pf-late)" = 'done' ] || fail "a validated late receipt must close the commitment"
  assert_no_grep '^x_request=' "$home/state/work-late.meta" \
    "a late receipt must clear the legacy X link"

  FAKE_CURL_LOG="$log" expect_failure "a receipt for a different attempt must be refused" \
    run_pf "$home" record-posted pf-late --attempt 9 --chunks 1
  pass "a late success receipt closes the exact attempt with no second post, and a mismatched attempt is refused"
}

test_typed_terminal_clear_only_removes_legacy_link() {
  local home meta out
  home=$(make_home typed-clear)
  meta="$home/state/work-clear.meta"
  printf '%s\n' 'status=working' 'x_request=req-clear' 'x_request_ts=1700000000' \
    'x_followups=2' 'x_platform=discord' 'x_reply_max_chars=1900' > "$meta"

  out=$(PATH="$home/fakebin:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-x-followup.sh" --clear work-clear) \
    || fail "the typed terminal clear transition must succeed"
  [ "$out" = work-clear ] || fail "the clear-only transition must identify the task"
  assert_grep 'status=working' "$meta" "clear-only transition must preserve unrelated task metadata"
  assert_no_grep '^x_request=' "$meta" "clear-only transition must remove the request link"
  assert_no_grep '^x_followups=' "$meta" "clear-only transition must remove the follow-up counter"
  assert_no_grep '^x_platform=' "$meta" "clear-only transition must remove platform metadata"
  pass "typed terminal cleanup clears the legacy link without posting"
}

# --- remote secondmate work homes ---------------------------------------------
#
# A REMOTE secondmate route's home exists only on the other machine. Registration
# therefore stores an empty work_home_path, so every close that must first clear
# the bound legacy X link has to reach that home over the route's SSH transport,
# and a worker there cannot write into the owning home's typed terminal-result
# inbox either: the instructions it receives must name paths that exist WHERE IT
# RUNS, and the owning home must collect the staged result over that same route.
#
# The transport is faked at the FM_SSH_BIN process seam and then runs the REAL
# tracked remote entrypoint against a local "remote" checkout, so the work that
# has to happen actually happens: no live host, no network, and no assumption
# baked into a stub about what the far side would have done.

REMOTE_FIXTURE_ROOT=
REMOTE_FIXTURE_SSH=

# remote_fixture_prepare: build the shared remote checkout and fake ssh once.
# The remote root is a real git repo holding the real bin/, because both fm-on.sh
# and the entrypoint refuse anything that is not a genuine tracked executable.
remote_fixture_prepare() {
  local fakebin
  [ -z "$REMOTE_FIXTURE_ROOT" ] || return 0
  # TMPDIR on macOS carries a trailing slash, and the route validation rejects an
  # empty path component, so physicalize both fixture paths before registering.
  REMOTE_FIXTURE_ROOT="$TMP_ROOT/remote-root"
  mkdir -p "$REMOTE_FIXTURE_ROOT/bin/backends"
  REMOTE_FIXTURE_ROOT=$(cd "$REMOTE_FIXTURE_ROOT" && pwd -P)
  mkdir -p "$TMP_ROOT/remote-jobs"
  REMOTE_FIXTURE_JOBS=$(cd "$TMP_ROOT/remote-jobs" && pwd -P)
  cp "$ROOT"/bin/fm-*.sh "$REMOTE_FIXTURE_ROOT/bin/"
  cp "$ROOT"/bin/backends/*.sh "$REMOTE_FIXTURE_ROOT/bin/backends/"
  chmod +x "$REMOTE_FIXTURE_ROOT/bin"/*.sh
  printf 'fixture\n' > "$REMOTE_FIXTURE_ROOT/AGENTS.md"
  git -C "$REMOTE_FIXTURE_ROOT" init -q -b main
  git -C "$REMOTE_FIXTURE_ROOT" config user.email test@example.com
  git -C "$REMOTE_FIXTURE_ROOT" config user.name Test
  git -C "$REMOTE_FIXTURE_ROOT" add AGENTS.md bin
  git -C "$REMOTE_FIXTURE_ROOT" commit -qm 'tracked remote fixture'

  fakebin=$(fm_fakebin "$TMP_ROOT/remote-transport")
  cat > "$fakebin/fake-ssh" <<'SH'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) shift 2 ;;
    --) shift; break ;;
    *) exit 90 ;;
  esac
done
host=$1
entry=$2
shift 2
[ "$host" = remote-mac ] || exit 91
[ "$entry" = fm-remote-entrypoint.sh ] || exit 92
case "${FM_FAKE_SSH_MODE:-normal}" in
  unreachable) exit 255 ;;
  *) exec "$FM_FAKE_REMOTE_ENTRYPOINT" "$@" ;;
esac
SH
  chmod +x "$fakebin/fake-ssh"
  REMOTE_FIXTURE_SSH="$fakebin/fake-ssh"
}

# make_remote_route <home> <secondmate-id>: register a REMOTE secondmate route in
# <home> and echo the path standing in for that secondmate's home on the far
# machine. The parent-side task record carries the same route fm-spawn writes.
# Callers run remote_fixture_prepare first, because this one is used in command
# substitution and a subshell cannot publish the shared fixture globals.
make_remote_route() {  # <home> <secondmate-id>
  local home=$1 id=$2 remote_home
  remote_home="$TMP_ROOT/$(basename "$home")-remote-$id"
  mkdir -p "$remote_home/state" "$remote_home/data"
  remote_home=$(cd "$remote_home" && pwd -P)
  cat > "$home/data/secondmates.md" <<EOF
- $id - remote lane (host: remote-mac; root: $REMOTE_FIXTURE_ROOT; home: $remote_home; scope: relay work; projects: firstmate; added 2026-08-02)
EOF
  fm_write_meta "$home/state/$id.meta" "kind=secondmate" "home=$remote_home" \
    "remote_host=remote-mac" "remote_root=$REMOTE_FIXTURE_ROOT"
  printf '%s\n' "$remote_home"
}

run_pf_remote() {  # <home> <args...>
  local home=$1
  shift
  PATH="$home/fakebin:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FAKE_CURL_LOG="${FAKE_CURL_LOG:-}" \
    FAKE_FOLLOWUP_CODE="${FAKE_FOLLOWUP_CODE:-200}" \
    FMX_NOW_OVERRIDE="${FMX_NOW_OVERRIDE:-$PF_TEST_NOW}" \
    FM_SSH_BIN="$REMOTE_FIXTURE_SSH" \
    FM_FAKE_SSH_MODE="${FM_FAKE_SSH_MODE:-normal}" \
    FM_FAKE_REMOTE_ENTRYPOINT="$REMOTE_FIXTURE_ROOT/bin/fm-remote-entrypoint.sh" \
    FM_REMOTE_JOB_PLATFORM_OVERRIDE=Linux \
    FM_REMOTE_JOB_STATE_ROOT="$REMOTE_FIXTURE_JOBS" \
    "$PF" "$@"
}

run_pf_remote_timed() {  # <seconds> <home> <args...>
  local seconds=$1 home=$2
  shift 2
  fm_run_timed "$seconds" env \
    PATH="$home/fakebin:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FAKE_CURL_LOG="${FAKE_CURL_LOG:-}" \
    FAKE_FOLLOWUP_CODE="${FAKE_FOLLOWUP_CODE:-200}" \
    FMX_NOW_OVERRIDE="${FMX_NOW_OVERRIDE:-$PF_TEST_NOW}" \
    FM_SSH_BIN="$REMOTE_FIXTURE_SSH" \
    FM_FAKE_SSH_MODE="${FM_FAKE_SSH_MODE:-normal}" \
    FM_FAKE_REMOTE_ENTRYPOINT="$REMOTE_FIXTURE_ROOT/bin/fm-remote-entrypoint.sh" \
    FM_REMOTE_JOB_PLATFORM_OVERRIDE=Linux \
    FM_REMOTE_JOB_STATE_ROOT="$REMOTE_FIXTURE_JOBS" \
    "$PF" "$@"
}

# The reported failure: a public loop whose work lived in a REMOTE secondmate
# home could never be closed. Its registration carries no local path, so the
# legacy-link clear that every close runs first had nothing to act on and refused
# forever - leaving the promise permanently open and, on the delivery path,
# leaving a loop stuck at posted after the public reply had already landed.
test_remote_secondmate_loop_delivers_and_retires() {
  local home remote log
  remote_fixture_prepare
  home=$(make_home remote-retire)
  remote=$(make_remote_route "$home" mini-default)
  log="$home/curl.log"; : > "$log"
  seed_repro_commitment "$home" pf-remote-close req-remote-close secondmate:mini-default work-remote
  fm_write_meta "$remote/state/work-remote.meta" \
    "x_request=req-remote-close" "x_request_ts=1700000000" "x_followups=1"

  # The trap condition, pinned so this case can never go vacuous: a remote route
  # has no local home path to record, which is exactly what used to dead-end.
  [ -z "$(sed -n 's/^work_home_path=//p' "$home/state/public-followup/registry/pf-remote-close")" ] \
    || fail "a remote work home must register with no local path"

  "$EMIT" --home "$home" --obligation pf-remote-close --relation rel-code \
    --source-home secondmate:mini-default --work-id work-remote --generation 1 \
    --outcome report-ready --deliverable report_path=data/work-remote/report.md \
    --outcome-text 'The remote lane finished its investigation.' >/dev/null \
    || fail "emit failed"
  run_pf_remote "$home" consume >/dev/null || fail "consume failed"

  FAKE_CURL_LOG="$log" run_pf_remote "$home" deliver pf-remote-close >/dev/null \
    || fail "delivery must not strand a remote-home loop after the public reply lands"
  assert_no_grep 'x_request=' "$remote/state/work-remote.meta" \
    "delivery must clear the legacy X link inside the remote home"
  [ "$(delivery_state "$home" pf-remote-close)" = posted ] \
    || fail "a delivered remote-home loop must reach posted"

  run_pf_remote "$home" retire pf-remote-close --reason "handed on by hand" >/dev/null \
    || fail "retire must be able to close a delivered remote-home loop"
  assert_present "$home/state/public-followup/retired/pf-remote-close" \
    "retiring a remote-home loop must record its receipt"
  assert_absent "$home/state/public-followup/registry/pf-remote-close" \
    "retiring a remote-home loop must drop its registration"
  pass "a public loop bound to a remote secondmate home delivers and retires"
}

test_delivered_remote_registration_skips_offline_route() {
  local home remote log out registry
  remote_fixture_prepare
  home=$(make_home remote-delivered-skip)
  remote=$(make_remote_route "$home" mini-default)
  log="$home/curl.log"; : > "$log"
  seed_repro_commitment "$home" pf-remote-delivered req-remote-delivered secondmate:mini-default work-delivered
  fm_write_meta "$remote/state/work-delivered.meta" \
    "x_request=req-remote-delivered" "x_request_ts=1700000000" "x_followups=1"

  "$EMIT" --home "$home" --obligation pf-remote-delivered --relation rel-code \
    --source-home secondmate:mini-default --work-id work-delivered --generation 1 \
    --outcome report-ready --deliverable report_path=data/work-delivered/report.md \
    --outcome-text 'The remote lane completed its work.' >/dev/null \
    || fail "emit failed"
  run_pf_remote "$home" consume >/dev/null || fail "consume failed"
  FAKE_CURL_LOG="$log" run_pf_remote "$home" deliver pf-remote-delivered >/dev/null \
    || fail "delivery failed"
  registry="$home/state/public-followup/registry/pf-remote-delivered"
  assert_grep 'state=delivered' "$registry" \
    "delivery must retain a delivered registration"
  grep -v '^relation_id=' "$registry" > "$registry.tmp"
  mv "$registry.tmp" "$registry"
  chmod 600 "$registry"

  out=$(FM_FAKE_SSH_MODE=unreachable run_pf_remote "$home" consume) \
    || fail "a delivered registration must not require its remote route: $out"
  [ -z "$out" ] || fail "a delivered registration must not report an unreached result: $out"
  pass "delivered remote registrations skip offline collection routes"
}

# --force governs the unresolved-obligation refusal and nothing else. It never
# covered the legacy-link clear before this fix and must not start to now: a link
# still verifiably in place keeps the loop open on either setting.
test_remote_retire_force_semantics_unchanged() {
  local home remote
  remote_fixture_prepare
  home=$(make_home remote-force)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-remote-open req-remote-open secondmate:mini-default work-open
  seed_repro_commitment "$home" pf-remote-forced req-remote-forced secondmate:mini-default work-forced
  fm_write_meta "$remote/state/work-open.meta" \
    "x_request=req-remote-open" "x_request_ts=1700000000" "x_followups=1"
  fm_write_meta "$remote/state/work-forced.meta" \
    "x_request=req-remote-forced" "x_request_ts=1700000000" "x_followups=1"

  expect_failure "an unresolved remote loop must still refuse a plain retire" \
    run_pf_remote "$home" retire pf-remote-open --reason "not done yet"
  assert_contains "$EXPECT_OUT" "hide an open public promise" \
    "the refusal must still be the unresolved-obligation one"
  assert_present "$home/state/public-followup/registry/pf-remote-open" \
    "a refused retire must keep the registration"
  assert_grep 'x_request=req-remote-open' "$remote/state/work-open.meta" \
    "a refused retire must not touch the remote home's link"

  run_pf_remote "$home" retire pf-remote-forced --reason "discarded" --force >/dev/null \
    || fail "--force must still discard an unresolved remote-home loop"
  assert_present "$home/state/public-followup/retired/pf-remote-forced" \
    "a forced retire must record its receipt"
  assert_no_grep 'x_request=' "$remote/state/work-forced.meta" \
    "a forced retire must still clear the remote home's link"
  pass "--force still covers only the unresolved obligation, not the link clear"
}

test_remote_retire_refuses_reassigned_route() {
  local home original replacement log
  remote_fixture_prepare
  home=$(make_home remote-reassigned)
  original=$(make_remote_route "$home" mate)
  log="$home/curl.log"; : > "$log"
  seed_repro_commitment "$home" pf-remote-reassigned req-remote-original secondmate:mate work-reused
  fm_write_meta "$original/state/work-reused.meta" \
    "x_request=req-remote-original" "x_request_ts=1700000000" "x_followups=1"
  "$EMIT" --home "$home" --obligation pf-remote-reassigned --relation rel-code \
    --source-home secondmate:mate --work-id work-reused --generation 1 \
    --outcome report-ready --deliverable report_path=data/work-reused/report.md \
    --outcome-text 'The original remote route finished its work.' >/dev/null || fail "emit failed"
  run_pf_remote "$home" consume >/dev/null || fail "consume failed"
  FAKE_CURL_LOG="$log" run_pf_remote "$home" deliver pf-remote-reassigned >/dev/null \
    || fail "delivery through the original remote route must succeed"

  replacement="$TMP_ROOT/remote-replacement-mate"
  mkdir -p "$replacement/state" "$replacement/data"
  replacement=$(cd "$replacement" && pwd -P)
  cat > "$home/data/secondmates.md" <<EOF
- mate - replacement lane (host: remote-mac; root: $REMOTE_FIXTURE_ROOT; home: $replacement; scope: relay work; projects: firstmate; added 2026-08-03)
EOF
  fm_write_meta "$home/state/mate.meta" "kind=secondmate" "home=$replacement" \
    "remote_host=remote-mac" "remote_root=$REMOTE_FIXTURE_ROOT"
  fm_write_meta "$replacement/state/work-reused.meta" \
    "status=working" "x_request=req-remote-replacement" "x_request_ts=1700000000" "x_followups=1"

  expect_failure "retire must not clear a reassigned remote route" \
    run_pf_remote "$home" retire pf-remote-reassigned --reason "original route retired"
  assert_contains "$EXPECT_OUT" "could not clear the legacy X link" \
    "a mismatched remote identity must use the retained reconciliation refusal"
  assert_present "$home/state/public-followup/registry/pf-remote-reassigned" \
    "a mismatched remote identity must retain the registration"
  assert_absent "$home/state/public-followup/retired/pf-remote-reassigned" \
    "a mismatched remote identity must not write a retirement receipt"
  assert_grep 'x_request=req-remote-replacement' "$replacement/state/work-reused.meta" \
    "a mismatched remote identity must leave the replacement link untouched"
  pass "retire fails closed when a remote route is reassigned"
}

test_remote_retire_refuses_unreadable_state() {
  local home remote meta rc
  remote_fixture_prepare
  home=$(make_home remote-unreadable)
  remote=$(make_remote_route "$home" mate)
  seed_repro_commitment "$home" pf-remote-unreadable req-remote-unreadable secondmate:mate work-unreadable
  meta="$remote/state/work-unreadable.meta"
  fm_write_meta "$meta" \
    "status=working" "x_request=req-remote-unreadable" "x_request_ts=1700000000" "x_followups=1"
  chmod 700 "$remote/state"
  chmod 000 "$remote/state"

  rc=0
  EXPECT_OUT=$(run_pf_remote "$home" retire pf-remote-unreadable --reason "cannot verify" --force 2>&1) || rc=$?
  chmod 700 "$remote/state"
  [ "$rc" -ne 0 ] || fail "retire must refuse an unreadable remote state (unexpectedly succeeded)"
  assert_contains "$EXPECT_OUT" "could not clear the legacy X link" \
    "an unreadable remote state must use the retained reconciliation refusal"
  assert_present "$home/state/public-followup/registry/pf-remote-unreadable" \
    "an unreadable remote state must retain the registration"
  assert_absent "$home/state/public-followup/retired/pf-remote-unreadable" \
    "an unreadable remote state must not write a retirement receipt"
  assert_grep 'x_request=req-remote-unreadable' "$meta" \
    "an unreadable remote state must leave the link untouched"
  pass "retire fails closed when remote state is unreadable"
}

test_remote_retire_refuses_nonwritable_state() {
  local home remote meta rc
  remote_fixture_prepare
  home=$(make_home remote-nonwritable)
  remote=$(make_remote_route "$home" mate)
  seed_repro_commitment "$home" pf-remote-nonwritable req-remote-nonwritable secondmate:mate work-nonwritable
  meta="$remote/state/work-nonwritable.meta"
  fm_write_meta "$meta" \
    "status=working" "x_request=req-remote-nonwritable" "x_request_ts=1700000000" "x_followups=1"
  chmod 500 "$remote/state"

  rc=0
  EXPECT_OUT=$(run_pf_remote "$home" retire pf-remote-nonwritable --reason "cannot mutate" --force 2>&1) || rc=$?
  chmod 700 "$remote/state"
  [ "$rc" -ne 0 ] || fail "retire must refuse a non-writable remote state (unexpectedly succeeded)"
  assert_contains "$EXPECT_OUT" "could not clear the legacy X link" \
    "a non-writable remote state must use the retained reconciliation refusal"
  assert_present "$home/state/public-followup/registry/pf-remote-nonwritable" \
    "a non-writable remote state must retain the registration"
  assert_absent "$home/state/public-followup/retired/pf-remote-nonwritable" \
    "a non-writable remote state must not write a retirement receipt"
  assert_grep 'x_request=req-remote-nonwritable' "$meta" \
    "a non-writable remote state must leave the link untouched"
  pass "retire fails closed when remote state is non-writable"
}

test_remote_retire_accepts_nonwritable_absence() {
  local home remote rc
  remote_fixture_prepare
  home=$(make_home remote-no-link)
  remote=$(make_remote_route "$home" mate)
  seed_repro_commitment "$home" pf-remote-no-link req-remote-no-link secondmate:mate work-no-link
  fm_write_meta "$remote/state/work-no-link.meta" "status=done"
  chmod 555 "$remote/state"

  rc=0
  run_pf_remote "$home" retire pf-remote-no-link --reason "already cleared" --force >/dev/null 2>&1 || rc=$?
  chmod 700 "$remote/state"
  [ "$rc" -eq 0 ] || fail "retire must accept an absent link without requiring write access"
  assert_present "$home/state/public-followup/retired/pf-remote-no-link" \
    "an absent link must permit a retirement receipt"
  assert_absent "$home/state/public-followup/registry/pf-remote-no-link" \
    "an absent link must close the registration"
  assert_no_grep 'x_request=' "$remote/state/work-no-link.meta" \
    "an already-cleared remote task must remain unlinked"
  pass "retire accepts link absence in non-writable remote state"
}

# The guarded clear runs unattended over the transport, so it must REFUSE rather
# than wedge when it cannot take the metadata lock. The writability precondition
# narrows that window but cannot close it: the parent can turn non-writable
# between that check and lock creation, and a lock held by a live holder is
# indistinguishable from it at the acquire. The ordinary wait retries forever, so
# before the bounded acquire this path hung instead of returning the
# reconciliation refusal, leaving deliver or retire stuck with nothing reported.
#
# The state directory is deliberately left WRITABLE here, so a refusal can only
# come from the bounded lock wait and never from the writability precondition.
test_remote_retire_refuses_unacquirable_lock_without_hanging() {
  local home remote meta lock holder rc started elapsed
  remote_fixture_prepare
  home=$(make_home remote-lock-bound)
  remote=$(make_remote_route "$home" mate)
  seed_repro_commitment "$home" pf-remote-lock req-remote-lock secondmate:mate work-lock
  meta="$remote/state/work-lock.meta"
  fm_write_meta "$meta" \
    "status=working" "x_request=req-remote-lock" "x_request_ts=1700000000" "x_followups=1"

  # A lock held by a genuinely live process: it cannot be reclaimed as stale, so
  # the acquire can never succeed and only a bound can end the wait.
  sleep 300 &
  holder=$!
  PF_TEST_LOCK_HOLDER=$holder
  lock="$remote/state/.meta-work-lock.lock"
  mkdir -p "$lock"
  printf '%s\n' "$holder" > "$lock/pid"

  started=$(date +%s)
  rc=0
  EXPECT_OUT=$(run_pf_remote_timed 30 "$home" retire pf-remote-lock --reason "lock held" --force 2>&1) || rc=$?
  elapsed=$(( $(date +%s) - started ))
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  PF_TEST_LOCK_HOLDER=
  rm -rf "$lock"

  [ "$rc" -ne 124 ] \
    || fail "the guarded clear exceeded the test harness deadline"
  [ "$rc" -ne 0 ] || fail "retire must refuse when the metadata lock cannot be acquired"
  # The bound is what this case exists to prove. An unbounded wait reaches the
  # independent harness deadline instead of this observable refusal.
  [ "$elapsed" -lt 30 ] \
    || fail "the guarded clear did not return promptly; it waited ${elapsed}s for an unacquirable lock"
  assert_contains "$EXPECT_OUT" "could not clear the legacy X link" \
    "an unacquirable lock must use the retained reconciliation refusal"
  assert_present "$home/state/public-followup/registry/pf-remote-lock" \
    "an unacquirable lock must retain the registration"
  assert_absent "$home/state/public-followup/retired/pf-remote-lock" \
    "an unacquirable lock must not write a retirement receipt"
  assert_grep 'x_request=req-remote-lock' "$meta" \
    "an unacquirable lock must leave the remote link untouched"
  pass "the guarded remote clear refuses a lock it cannot acquire instead of hanging"
}

# fm-on.sh passes ssh's status through, so 255 is unknown remote completion, not
# proof the clear failed. The close must refuse and retain rather than either
# claiming the link is gone or reporting a definite failure, so reconciliation
# lands on the host that actually owns the answer.
test_remote_unconfirmed_clear_is_unknown_completion() {
  local home remote
  remote_fixture_prepare
  home=$(make_home remote-unknown)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-remote-unknown req-remote-unknown secondmate:mini-default work-unknown
  fm_write_meta "$remote/state/work-unknown.meta" \
    "x_request=req-remote-unknown" "x_request_ts=1700000000" "x_followups=1"

  FM_FAKE_SSH_MODE=unreachable \
    expect_failure "an unconfirmed remote clear must not close the loop" \
    run_pf_remote "$home" retire pf-remote-unknown --reason "closing" --force
  assert_contains "$EXPECT_OUT" "could not clear the legacy X link" \
    "an unconfirmed remote clear must still report the link as unresolved"
  assert_contains "$EXPECT_OUT" "never confirmed the clear" \
    "unknown remote completion must be named, not reported as a definite failure"
  assert_present "$home/state/public-followup/registry/pf-remote-unknown" \
    "unknown remote completion must retain the registration"
  assert_absent "$home/state/public-followup/retired/pf-remote-unknown" \
    "unknown remote completion must not record a retirement receipt"
  assert_grep 'x_request=req-remote-unknown' "$remote/state/work-unknown.meta" \
    "an unreachable host must leave the remote link exactly as it was"
  pass "an unconfirmed remote clear is unknown completion, never a silent close"
}

# brief_emit_command <brief-output>: the exact runnable command block the brief
# tells the bound worker to run, with its placeholders filled in.
brief_emit_command() {  # <brief-output>
  printf '%s\n' "$1" | awk '
    index($0, "/bin/fm-public-followup-emit.sh") { capture=1 }
    capture { if ($0 == "") exit; print }
  '
}

# The reported failure: a public loop whose work lives in a REMOTE secondmate
# home never received its typed terminal result. The instructions named the
# owning home's own absolute path, which does not exist on the worker's machine,
# so the worker's emit could not land anything the owning home would ever read -
# and consume kept finding nothing while the promise stayed open.
test_remote_work_home_emit_reaches_owning_home() {
  local home remote out command staged
  remote_fixture_prepare
  home=$(make_home remote-emit)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-remote-emit req-remote-emit secondmate:mini-default work-remote

  out=$(run_pf "$home" brief pf-remote-emit) || fail "brief failed: $out"
  command=$(brief_emit_command "$out")
  [ -n "$command" ] || fail "the brief must print a runnable emit command"

  # The trap condition, pinned so this case can never go vacuous: instructions for
  # a worker on another machine must name that machine's own paths, never the
  # owning home and never this checkout - both exist only here.
  assert_contains "$command" "--stage-in $remote" \
    "instructions for a remote work home must name that home's own path"
  case "$command" in
    *" --home "*) fail "instructions for a remote work home must not point at a home on this machine" ;;
  esac
  case "$command" in
    *"$ROOT/bin/fm-public-followup-emit.sh"*)
      fail "instructions for a remote work home must not name this checkout's own script path" ;;
  esac
  assert_contains "$out" "is on another machine" \
    "a remote worker must be told where its result waits"
  case "$out" in
    *"the home above owns the reply"*)
      fail "a remote worker must not be told the home named above owns the public reply" ;;
  esac

  # Run exactly what the worker on the far machine was told to run. The fixture
  # checkout really exists at the route's remote root, so the printed command is
  # literally executable there.
  command=${command//<one bounded public-safe sentence>/The remote lane finished its investigation.}
  printf 'mini-default\n' > "$remote/.fm-secondmate-home"
  bash -c "$command" >/dev/null || fail "the worker's own instructions must run in its home"

  staged=$(run_pf_remote "$home" consume) || fail "consume failed: $staged"
  assert_contains "$staged" "ready pf-remote-emit" \
    "the owning home must collect a remote worker's typed result and report the loop ready"
  [ "$(delivery_state "$home" pf-remote-emit)" = ready ] \
    || fail "the collected result must move the promise off waiting-on-its-bound-work"

  # Outward delivery from here is the retire/clear side of the same remote-home
  # gap and is fixed separately; what this case owns is that the typed result
  # crossed the machine boundary at all.
  [ -z "$(ls -A "$remote/state/public-followup/outbox" 2>/dev/null)" ] \
    || fail "a collected result must be retired from the work home's staging outbox"
  pass "a typed terminal result emitted in a remote work home reaches the owning home"
}

# Not every promise owes a deliverable: an explicit-answer final is kept by the
# answer itself, so its required list is empty. That promise must still be
# briefable, and the command the remote worker is handed must really report the
# result - the worker has no other way to reach the owning home.
test_remote_promise_without_deliverables_is_briefable() {
  local home remote out command staged
  remote_fixture_prepare
  home=$(make_home remote-explicit)
  remote=$(make_remote_route "$home" mini-default)
  seed_typed_commitment "$home" pf-remote-explicit req-remote-explicit explicit-answer '[]' \
    secondmate:mini-default work-explicit

  out=$(run_pf "$home" brief pf-remote-explicit) || fail "brief failed: $out"
  command=$(brief_emit_command "$out")
  [ -n "$command" ] || fail "a promise that requires no deliverable must still print an emit command"
  assert_contains "$command" "--stage-in $remote" \
    "the remote worker must be told to stage its result in its own home"
  assert_not_contains "$command" "--deliverable" \
    "a promise that requires no deliverable must not ask the worker to invent one"

  command=${command//<one bounded public-safe sentence>/The question is answered on main.}
  printf 'mini-default\n' > "$remote/.fm-secondmate-home"
  bash -c "$command" >/dev/null || fail "the worker's own instructions must run in its home"

  staged=$(run_pf_remote "$home" consume) || fail "consume failed: $staged"
  assert_contains "$staged" "ready pf-remote-explicit" \
    "the answer alone must keep a promise that requires no deliverable"
  pass "a promise that requires no deliverable is briefable and reportable"
}

# A duplicate report from the other machine must stay a no-op: the staged copy is
# collected again after a failed retirement, and a replayed emit derives the same
# event id, so neither can produce a second public reply.
test_remote_collection_is_idempotent() {
  local home remote out command staged
  remote_fixture_prepare
  home=$(make_home remote-emit-twice)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-remote-twice req-remote-twice secondmate:mini-default work-twice

  out=$(run_pf "$home" brief pf-remote-twice) || fail "brief failed: $out"
  command=$(brief_emit_command "$out")
  command=${command//<one bounded public-safe sentence>/The remote lane finished its investigation.}
  printf 'mini-default\n' > "$remote/.fm-secondmate-home"
  bash -c "$command" >/dev/null || fail "the worker's own instructions must run in its home"
  staged=$(run_pf_remote "$home" consume) || fail "consume failed: $staged"
  assert_contains "$staged" "ready pf-remote-twice" "the first collection must report the loop ready"

  # The worker reports the same terminal result again, and the owning home
  # collects again: both must settle to nothing new.
  bash -c "$command" >/dev/null || fail "a duplicate report must not fail on the worker"
  staged=$(run_pf_remote "$home" consume) || fail "second consume failed: $staged"
  case "$staged" in
    *"ready pf-remote-twice"*) fail "a duplicate remote report must not re-announce the loop as newly ready" ;;
  esac
  [ "$(delivery_state "$home" pf-remote-twice)" = ready ] \
    || fail "a duplicate remote report must leave the promise exactly where it was"
  pass "a duplicate report from a remote work home stays a no-op"
}

# The two home flags answer different questions, so mixing them is refused rather
# than resolved by argument order, and a staging path that is not a firstmate
# home is refused rather than swallowing the result.
test_stage_in_refuses_ambiguous_or_unusable_homes() {
  local home unrelated
  home=$(make_home stage-in-refusals)
  seed_repro_commitment "$home" pf-stage-refuse req-stage-refuse main work-stage

  expect_failure "the two home flags must not be combined" \
    "$EMIT" --home "$home" --stage-in "$home" --obligation pf-stage-refuse \
    --relation rel-code --source-home main --work-id work-stage --generation 1 \
    --outcome report-ready --deliverable report_path=data/work-stage/report.md \
    --outcome-text 'Ambiguous destination.'
  assert_contains "$EXPECT_OUT" "mutually exclusive" \
    "the refusal must say the two home flags cannot be combined"

  unrelated="$home/not-a-home"
  mkdir -p "$unrelated/state"
  expect_failure "an ordinary directory with state must not pass as a staging home" \
    "$EMIT" --stage-in "$unrelated" --obligation pf-stage-refuse \
    --relation rel-code --source-home secondmate:mate --work-id work-stage --generation 1 \
    --outcome report-ready --deliverable report_path=data/work-stage/report.md \
    --outcome-text 'Nowhere to be collected from.'
  assert_contains "$EXPECT_OUT" "firstmate home" \
    "the refusal must name what --stage-in has to point at"
  assert_absent "$unrelated/state/public-followup" \
    "a refused staging path must gain no outbox"

  printf 'someone-else\n' > "$unrelated/.fm-secondmate-home"
  expect_failure "a staging home's identity must match --source-home" \
    "$EMIT" --stage-in "$unrelated" --obligation pf-stage-refuse \
    --relation rel-code --source-home secondmate:mate --work-id work-stage --generation 1 \
    --outcome report-ready --deliverable report_path=data/work-stage/report.md \
    --outcome-text 'Wrong home.'
  assert_absent "$unrelated/state/public-followup" \
    "an identity mismatch must gain no outbox"
  pass "staging requires the matching secondmate firstmate home"
}

# The owning home must never quietly report "nothing waiting" when it simply
# could not reach the work home: the promise stays open and the operator is told
# which route failed.
test_remote_collection_transport_failure_is_loud() {
  local home remote
  remote_fixture_prepare
  home=$(make_home remote-emit-down)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-remote-down req-remote-down secondmate:mini-default work-down

  FM_FAKE_SSH_MODE=unreachable expect_failure \
    "an unreachable work home must not pass as an empty inbox" \
    run_pf_remote "$home" consume
  assert_contains "$EXPECT_OUT" "mini-default" \
    "the refusal must name the route that could not be reached"
  assert_contains "$EXPECT_OUT" "retained" \
    "the refusal must say the result is retained for reconciliation"
  [ "$(delivery_state "$home" pf-remote-down)" != posted ] \
    || fail "an unreachable work home must never advance the public loop"
  pass "an unreachable remote work home fails loudly instead of reporting an empty inbox"
}

test_remote_collection_refuses_unreadable_outbox() {
  local home remote out command rc=0
  remote_fixture_prepare
  home=$(make_home remote-outbox-unreadable)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-outbox-unreadable req-outbox-unreadable secondmate:mini-default work-unreadable

  out=$(run_pf "$home" brief pf-outbox-unreadable) || fail "brief failed: $out"
  command=$(brief_emit_command "$out")
  command=${command//<one bounded public-safe sentence>/The result remains staged while its outbox is unreadable.}
  printf 'mini-default\n' > "$remote/.fm-secondmate-home"
  bash -c "$command" >/dev/null || fail "the worker must stage its terminal result"

  chmod 000 "$remote/state/public-followup/outbox"
  out=$(run_pf_remote "$home" consume 2>&1) || rc=$?
  chmod 700 "$remote/state/public-followup/outbox"
  [ "$rc" -ne 0 ] || fail "an unreadable remote outbox must make consume fail"
  assert_contains "$out" "pf-outbox-unreadable" \
    "consume must name the obligation whose outbox is unreadable"
  assert_contains "$out" "mini-default" \
    "consume must name the route whose outbox is unreadable"
  assert_contains "$out" "retained" \
    "consume must report the staged result as retained"
  [ -n "$(ls -A "$remote/state/public-followup/outbox")" ] \
    || fail "an unreadable outbox failure must retain the staged result"
  pass "an unreadable remote outbox fails collection without losing its result"
}

test_invalid_registration_fails_remote_collection() {
  local home remote out command registry
  remote_fixture_prepare
  home=$(make_home remote-invalid-registration)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-invalid-registration req-invalid-registration secondmate:mini-default work-invalid

  out=$(run_pf "$home" brief pf-invalid-registration) || fail "brief failed: $out"
  command=$(brief_emit_command "$out")
  command=${command//<one bounded public-safe sentence>/The remote lane finished before registration damage.}
  printf 'mini-default\n' > "$remote/.fm-secondmate-home"
  bash -c "$command" >/dev/null || fail "the remote route must stage its terminal result"

  registry="$home/state/public-followup/registry/pf-invalid-registration"
  grep -v '^work_home=' "$registry" > "$registry.tmp"
  mv "$registry.tmp" "$registry"
  chmod 600 "$registry"

  expect_failure "consume must refuse an invalid route-bearing registration" \
    run_pf_remote "$home" consume
  assert_contains "$EXPECT_OUT" "unreached pf-invalid-registration" \
    "consume must name the obligation with invalid registration state"
  assert_contains "$EXPECT_OUT" "work home route unknown" \
    "consume must identify the unresolved route field"
  assert_contains "$EXPECT_OUT" "stays retained for reconciliation" \
    "consume must report the remote result as retained"
  [ -n "$(ls -A "$remote/state/public-followup/outbox" 2>/dev/null)" ] \
    || fail "invalid registration state must not remove the staged result"
  [ "$(delivery_state "$home" pf-invalid-registration)" = pending-work ] \
    || fail "invalid registration state must leave the promise open"
  pass "invalid registration fails collection without dropping the staged result"
}

test_unsafe_registration_entry_fails_remote_collection() {
  local home remote out command registry backup
  remote_fixture_prepare
  home=$(make_home remote-unsafe-registration)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-unsafe-registration req-unsafe-registration secondmate:mini-default work-unsafe

  out=$(run_pf "$home" brief pf-unsafe-registration) || fail "brief failed: $out"
  command=$(brief_emit_command "$out")
  command=${command//<one bounded public-safe sentence>/The remote lane finished before registration replacement.}
  printf 'mini-default\n' > "$remote/.fm-secondmate-home"
  bash -c "$command" >/dev/null || fail "the remote route must stage its terminal result"

  registry="$home/state/public-followup/registry/pf-unsafe-registration"
  backup="$home/state/pf-unsafe-registration.backup"
  mv "$registry" "$backup"
  ln -s "$backup" "$registry"

  expect_failure "consume must refuse a symlinked route-bearing registration" \
    run_pf_remote "$home" consume
  assert_contains "$EXPECT_OUT" "unreached pf-unsafe-registration" \
    "consume must name the obligation with an unsafe registration entry"
  assert_contains "$EXPECT_OUT" "safe regular record" \
    "consume must identify the unsafe registration entry"
  assert_contains "$EXPECT_OUT" "stays retained for reconciliation" \
    "consume must report the remote result as retained"
  [ -n "$(ls -A "$remote/state/public-followup/outbox" 2>/dev/null)" ] \
    || fail "an unsafe registration entry must not remove the staged result"
  [ "$(delivery_state "$home" pf-unsafe-registration)" = pending-work ] \
    || fail "an unsafe registration entry must leave the promise open"
  pass "unsafe registration entries fail collection without dropping staged results"
}

test_remote_route_loss_fails_brief_and_collection() {
  local home remote out command
  remote_fixture_prepare
  home=$(make_home remote-route-lost)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-route-lost req-route-lost secondmate:mini-default work-lost

  out=$(run_pf "$home" brief pf-route-lost) || fail "brief failed before route loss: $out"
  command=$(brief_emit_command "$out")
  command=${command//<one bounded public-safe sentence>/The remote lane finished before its route record was lost.}
  printf 'mini-default\n' > "$remote/.fm-secondmate-home"
  bash -c "$command" >/dev/null || fail "the staged result must exist before route loss"
  rm -f "$home/data/secondmates.md"

  expect_failure "brief must refuse an unresolved remote registration" \
    run_pf "$home" brief pf-route-lost
  assert_contains "$EXPECT_OUT" "data/secondmates.md" \
    "brief must point at the route record that needs repair"

  expect_failure "consume must refuse an unresolved remote registration" \
    run_pf_remote "$home" consume
  assert_contains "$EXPECT_OUT" "pf-route-lost" \
    "consume must name the obligation whose route was lost"
  assert_contains "$EXPECT_OUT" "mini-default" \
    "consume must name the unresolved route"
  assert_contains "$EXPECT_OUT" "retained for reconciliation" \
    "consume must say the staged result remains reconcilable"
  [ -n "$(ls -A "$remote/state/public-followup/outbox" 2>/dev/null)" ] \
    || fail "route loss must leave the staged result in its remote outbox"
  pass "route loss fails brief and consume without dropping the staged result"
}

test_empty_remote_collection_is_healthy() {
  local home remote out
  remote_fixture_prepare
  home=$(make_home remote-empty-collection)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-empty-collection req-empty-collection secondmate:mini-default work-pending

  out=$(run_pf_remote "$home" consume) || fail "an empty reachable route must collect cleanly: $out"
  [ -z "$out" ] || fail "an empty reachable route must remain silent, got: $out"
  [ "$(delivery_state "$home" pf-empty-collection)" = pending-work ] \
    || fail "empty collection must leave unfinished remote work pending"
  pass "empty reachable remote collection remains a healthy no-op"
}

test_remote_brief_rejects_traversal_route_paths() {
  local home remote
  remote_fixture_prepare
  home=$(make_home remote-route-paths)
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-route-paths req-route-paths secondmate:mini-default work-paths

  cat > "$home/data/secondmates.md" <<EOF
- mini-default - remote lane (host: remote-mac; root: $REMOTE_FIXTURE_ROOT/../remote-root; home: $remote; scope: relay work; projects: firstmate; added 2026-08-02)
EOF
  expect_failure "brief must reject a traversal component in the remote root" \
    run_pf "$home" brief pf-route-paths
  assert_contains "$EXPECT_OUT" "no usable code root and home" \
    "a traversal route must use the route-record refusal"

  cat > "$home/data/secondmates.md" <<EOF
- mini-default - remote lane (host: remote-mac; root: $REMOTE_FIXTURE_ROOT; home: //$remote; scope: relay work; projects: firstmate; added 2026-08-02)
EOF
  expect_failure "brief must reject an empty component in the remote home" \
    run_pf "$home" brief pf-route-paths
  pass "remote brief rejects traversal and empty route path components"
}

# A local work home is on this machine, so nothing about its instructions or its
# emit changes: the command still names this home and the event still lands
# directly in this home's typed terminal-result inbox.
test_local_work_home_emit_path_is_unchanged() {
  local home out command
  home=$(make_home local-emit-unchanged)
  seed_repro_commitment "$home" pf-local-emit req-local-emit main work-local

  out=$(run_pf "$home" brief pf-local-emit) || fail "brief failed: $out"
  command=$(brief_emit_command "$out")
  assert_contains "$command" "--home $home" \
    "a local work home must still be told to emit straight into this home"
  assert_contains "$command" "$ROOT/bin/fm-public-followup-emit.sh" \
    "a local work home must still run this checkout's emit script"
  assert_contains "$out" "the home above owns the reply" \
    "a local work home's instructions must still close on the home named above"

  command=${command//<one bounded public-safe sentence>/The local lane finished its investigation.}
  bash -c "$command" >/dev/null || fail "the local emit command must run as printed"
  [ -n "$(ls -A "$home/state/public-followup/events" 2>/dev/null)" ] \
    || fail "a local emit must still publish into this home's typed terminal-result inbox"
  [ -z "$(ls -A "$home/state/public-followup/outbox" 2>/dev/null)" ] \
    || fail "a local emit must never stage anything for collection"
  out=$(run_pf "$home" consume) || fail "consume failed: $out"
  assert_contains "$out" "ready pf-local-emit" \
    "a local emit must still reconcile the loop to ready"
  pass "a local work home's emit path is unchanged"
}

# --- deliverable format: brief, emit, and rejection wake ----------------------

# seed_typed_commitment <home> <obligation> <request> <expected-type> <keys-json> <work-home> <work-id>
# A promised-final commitment of any expected-final type, so a deliverable rule
# can be pinned against the real tasks-axi consumer for every key it checks.
seed_typed_commitment() {
  local home=$1 obligation=$2 request=$3 expected=$4 keys=$5 work_home=$6 work_id=$7
  jq -n --arg r "$request" \
    '{request_id:$r, platform:"discord",
      context_binding:{version:"ctx1", value:("ctx1_" + $r)},
      public_safe_summary:"pin a deliverable rule",
      received_at:"2026-08-21T01:12:00Z",
      followup_expires_at:"2026-08-28T01:12:00Z",
      reservation_expires_at:"2026-08-28T01:12:00Z"}' > "$home/request.json"
  jq -n --arg t "$expected" --argjson k "$keys" \
    '{type:$t, project:"firstmate", required_deliverables:$k, completion_policy:"all-required"}' \
    > "$home/expected.json"
  jq -n --arg h "$work_home" --arg w "$work_id" \
    '{relation_id:"rel-code", work_ref:{home_id:$h, task_id:$w},
      role:"fulfills", required:true, generation:1}' > "$home/relation.json"
  tasks_in "$home" public-followup add "$obligation" --request-context-file "$home/request.json" \
    --purpose promised-final --expected-final-file "$home/expected.json" \
    --expires-at 2026-10-01T00:00:00Z >/dev/null || fail "add failed for $obligation"
  tasks_in "$home" public-followup bind-work "$obligation" --relation-file "$home/relation.json" >/dev/null \
    || fail "bind-work failed for $obligation"
  FM_HOME="$home" FMX_NOW_OVERRIDE="$PF_TEST_NOW" bash -c \
    ". '$ROOT/bin/fm-x-lib.sh'; fmx_context_registry_set '$home/state' '$request' discord 2000" \
    || fail "context retain failed for $obligation"
  run_pf "$home" register "$obligation" --relation rel-code --work-home "$work_home" \
    --work-id "$work_id" --generation 1 >/dev/null || fail "register failed for $obligation"
}

# publish_raw_event <dir> <obligation> <work-home> <work-id> <outcome> <deliverables-json>
# Publish a well-formed terminal event WITHOUT the emitter's deliverable checks:
# what an emitter from before those checks, or any other producer, would write.
# The identity is derived exactly as the emitter derives it, so the only thing
# under test downstream is the deliverable value. Prints the event id.
publish_raw_event() {
  FM_PF_TEST_DIR=$1 FM_PF_TEST_OBL=$2 FM_PF_TEST_HOME_ID=$3 FM_PF_TEST_WORK=$4 \
    FM_PF_TEST_OUTCOME=$5 FM_PF_TEST_DELIV=$6 bash -c '
      . "$1/bin/fm-public-followup-lib.sh"
      d=$(printf "%s" "$FM_PF_TEST_DELIV" | jq -Sc .) || exit 1
      id=$(fm_pf_event_id "$FM_PF_TEST_OBL" rel-code "$FM_PF_TEST_HOME_ID" \
        "$FM_PF_TEST_WORK" 1 "$FM_PF_TEST_OUTCOME" "$d") || exit 1
      jq -Sc -n --arg id "$id" --arg o "$FM_PF_TEST_OBL" --arg h "$FM_PF_TEST_HOME_ID" \
        --arg w "$FM_PF_TEST_WORK" --arg t "$FM_PF_TEST_OUTCOME" --argjson d "$d" \
        "{schema_version:1, event_id:\$id, obligation_id:\$o, relation_id:\"rel-code\",
          work_id:\$w, generation:1, source_home_id:\$h, outcome_type:\$t,
          deliverables:\$d, public_safe_outcome:\"The work finished.\",
          occurred_at:\"2026-08-21T02:00:00Z\", successor:null}" \
        | fmx_private_artifact_publish_stdin_once "$FM_PF_TEST_DIR" "$id.json" 600 || exit 1
      printf "%s\n" "$id"
    ' _ "$ROOT"
}

run_poll() {  # <home>
  PATH="$1/fakebin:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$1" \
    FM_STATE_OVERRIDE="$1/state" "$POLL" 2>&1
}

# The reported failure, first part: the instructions a bound worker received
# printed a bare "<value>" for report_path, so the worker guessed an absolute
# path. The brief knows the only report path tasks-axi accepts for its own work
# id, and must state the format of anything it cannot know.
test_brief_prefills_known_deliverables_and_states_formats() {
  local home out command
  home=$(make_home brief-format)
  seed_repro_commitment "$home" pf-brief-report req-brief-report main work-report

  out=$(run_pf "$home" brief pf-brief-report) || fail "brief failed: $out"
  assert_not_contains "$out" "<value>" "a brief must never print a bare value placeholder"
  command=$(brief_emit_command "$out")
  assert_contains "$command" "--deliverable report_path=data/work-report/report.md" \
    "a report-ready brief must pre-fill the report path tasks-axi accepts for its work id"

  # Writing only the outcome sentence makes the printed command complete, and
  # its result satisfies tasks-axi.
  command=${command//<one bounded public-safe sentence>/The investigation report is ready.}
  bash -c "$command" >/dev/null || fail "the pre-filled emit command must run as printed"
  out=$(run_pf "$home" consume) || fail "consume failed: $out"
  assert_contains "$out" "ready pf-brief-report" "the pre-filled report path must satisfy tasks-axi"

  # A value the brief cannot know keeps a named placeholder plus its format.
  seed_typed_commitment "$home" pf-brief-pr req-brief-pr pr-merged '["pr_url"]' main work-pr
  out=$(run_pf "$home" brief pf-brief-pr) || fail "brief failed: $out"
  assert_not_contains "$out" "<value>" "a pr-merged brief must not print a bare value placeholder"
  assert_contains "$out" "--deliverable pr_url=<pr_url>" \
    "a value the brief cannot know keeps a named placeholder"
  assert_contains "$out" "https://github.com/<owner>/<repo>/pull/<n>" \
    "the brief must state the GitHub pull request URL shape tasks-axi accepts"
  assert_contains "$out" "https://<host>/<owner>/<repo>/pulls/<n>" \
    "the brief must state the Forgejo pull request URL shape tasks-axi accepts"
  pass "brief pre-fills the report path and states the format of every value it cannot know"
}

# The reported failure, second part: an absolute report_path left the worker's
# home unchallenged and was refused only later, in another home. The emitter
# must refuse it at the edge, naming the key, the bad value, and the format, for
# both the direct and the staged destination.
test_emit_refuses_a_deliverable_tasks_axi_would_reject() {
  local home staging
  home=$(make_home emit-format)
  seed_repro_commitment "$home" pf-emit-format req-emit-format main work-format

  expect_failure "an absolute report path must be refused at emit" \
    "$EMIT" --home "$home" --obligation pf-emit-format --relation rel-code \
    --source-home main --work-id work-format --generation 1 --outcome report-ready \
    --deliverable report_path=/Users/someone/fm-home/data/work-format/report.md \
    --outcome-text 'The report is ready.'
  assert_contains "$EXPECT_OUT" "report_path" "the refusal must name the key"
  assert_contains "$EXPECT_OUT" "/Users/someone/fm-home/data/work-format/report.md" \
    "the refusal must show the bad value"
  assert_contains "$EXPECT_OUT" "data/<task-id>/report.md" \
    "the refusal must state the expected format"
  [ -z "$(ls -A "$home/state/public-followup/events" 2>/dev/null)" ] \
    || fail "a refused deliverable must publish nothing"

  staging="$TMP_ROOT/emit-format-staging"
  mkdir -p "$staging/state"
  printf 'axi-a1\n' > "$staging/.fm-secondmate-home"
  expect_failure "a staged emit must apply the same deliverable rules" \
    "$EMIT" --stage-in "$staging" --obligation pf-emit-format --relation rel-code \
    --source-home secondmate:axi-a1 --work-id work-format --generation 1 --outcome report-ready \
    --deliverable report_path=/abs/data/work-format/report.md \
    --outcome-text 'The report is ready.'
  assert_contains "$EXPECT_OUT" "data/<task-id>/report.md" \
    "a staged refusal must state the expected format"
  assert_absent "$staging/state/public-followup" "a refused staged deliverable must stage nothing"

  expect_failure "a deliverable key this promise never carries must be refused at emit" \
    "$EMIT" --home "$home" --obligation pf-emit-format --relation rel-code \
    --source-home main --work-id work-format --generation 1 --outcome report-ready \
    --deliverable pr_url=https://github.com/example/repo/pull/12 \
    --deliverable report_path=data/work-format/report.md \
    --outcome-text 'Wrong key for a report.'
  assert_contains "$EXPECT_OUT" "report-ready" "the refusal must name the outcome"
  assert_contains "$EXPECT_OUT" "report_path" "the refusal must name the key this promise carries"
  pass "the emitter refuses a deliverable tasks-axi would reject, naming key, value, and format"
}

# A repeated --deliverable key would serialize only its last value, so which
# value was meant is ambiguous; the emitter refuses it by name in both modes
# rather than judging or publishing either value.
test_emit_refuses_a_repeated_deliverable_key() {
  local home staging
  home=$(make_home emit-repeat)
  seed_repro_commitment "$home" pf-emit-repeat req-emit-repeat main work-repeat

  expect_failure "a repeated deliverable key must be refused at emit" \
    "$EMIT" --home "$home" --obligation pf-emit-repeat --relation rel-code \
    --source-home main --work-id work-repeat --generation 1 --outcome report-ready \
    --deliverable report_path=/abs/data/work-repeat/report.md \
    --deliverable report_path=data/work-repeat/report.md \
    --outcome-text 'The report is ready.'
  assert_contains "$EXPECT_OUT" "'report_path' is repeated" \
    "the refusal must name the repeated key"
  assert_not_contains "$EXPECT_OUT" "data/<task-id>/report.md" \
    "a repeated key must be refused before any value is judged"
  [ -z "$(ls -A "$home/state/public-followup/events" 2>/dev/null)" ] \
    || fail "a repeated deliverable key must publish nothing"

  staging="$TMP_ROOT/emit-repeat-staging"
  mkdir -p "$staging/state"
  printf 'axi-a1\n' > "$staging/.fm-secondmate-home"
  expect_failure "a staged emit must refuse a repeated deliverable key" \
    "$EMIT" --stage-in "$staging" --obligation pf-emit-repeat --relation rel-code \
    --source-home secondmate:axi-a1 --work-id work-repeat --generation 1 --outcome report-ready \
    --deliverable report_path=data/work-repeat/report.md \
    --deliverable report_path=data/work-repeat/report.md \
    --outcome-text 'The report is ready.'
  assert_contains "$EXPECT_OUT" "'report_path' is repeated" \
    "a staged refusal must name the repeated key"
  assert_absent "$staging/state/public-followup" "a repeated deliverable key must stage nothing"
  pass "the emitter refuses a repeated deliverable key by name in both destinations"
}

# The same mistake with the value left out entirely: an event that never carries
# the key its obligation requires can only ever be quarantined by the owning
# home, so the emitter must refuse it before it travels, in both destinations.
test_emit_refuses_a_missing_required_deliverable() {
  local home remote out command n=0 expected key format
  home=$(make_home emit-missing)

  # Writing straight into the owning home: that home's own registration records
  # what its promise cannot be kept without.
  while IFS='|' read -r expected key format; do
    [ -n "$expected" ] || continue
    n=$((n + 1))
    seed_typed_commitment "$home" "pf-missing-$n" "req-missing-$n" "$expected" \
      "[\"$key\"]" main "work-missing-$n"
    expect_failure "a $expected event carrying no deliverable at all must be refused at emit" \
      "$EMIT" --home "$home" --obligation "pf-missing-$n" --relation rel-code \
      --source-home main --work-id "work-missing-$n" --generation 1 \
      --outcome "$expected" --outcome-text 'The work finished.'
    assert_contains "$EXPECT_OUT" "$key" "the refusal must name the missing key"
    assert_contains "$EXPECT_OUT" "$format" "the refusal must state the expected format"
    [ -z "$(ls -A "$home/state/public-followup/events" 2>/dev/null)" ] \
      || fail "an event missing $key must publish nothing"
  done <<'CASES'
report-ready|report_path|data/<task-id>/report.md
pr-merged|pr_url|/pull/<n>
local-main|commit_sha|lowercase hex commit SHA
CASES
  [ "$n" -eq 3 ] || fail "the missing-deliverable table ran only $n cases"

  # A failure report is a different terminal outcome that never carries the
  # promised key, so requiring that key must not block reporting one.
  "$EMIT" --home "$home" --obligation pf-missing-1 --relation rel-code \
    --source-home main --work-id work-missing-1 --generation 1 --outcome failed \
    --deliverable error_code=ci-red --outcome-text 'The work could not finish.' >/dev/null \
    || fail "a failed outcome must not be held to the promised deliverable key"
  rm -f "$home"/state/public-followup/events/*.json

  # Staging for a home on another machine: no registration is readable there, so
  # the requirement travels in the command `brief` prints. Run exactly that
  # command with its deliverable line dropped, which is the mistake itself.
  remote_fixture_prepare
  remote=$(make_remote_route "$home" mini-default)
  seed_repro_commitment "$home" pf-missing-remote req-missing-remote \
    secondmate:mini-default work-missing-remote
  printf 'mini-default\n' > "$remote/.fm-secondmate-home"
  out=$(run_pf "$home" brief pf-missing-remote) || fail "brief failed: $out"
  command=$(brief_emit_command "$out")
  assert_contains "$command" "--require-deliverable report_path" \
    "a staged brief must carry the obligation's required keys into the emit command"
  command=${command//<one bounded public-safe sentence>/The remote lane finished its investigation.}
  command=$(printf '%s\n' "$command" | grep -v '^[[:space:]]*--deliverable ')
  expect_failure "a staged emit that drops a required deliverable must be refused" \
    bash -c "$command"
  assert_contains "$EXPECT_OUT" "report_path" "the staged refusal must name the missing key"
  assert_contains "$EXPECT_OUT" "data/<task-id>/report.md" \
    "the staged refusal must state the expected format"
  [ -z "$(ls -A "$remote/state/public-followup/outbox" 2>/dev/null)" ] \
    || fail "a staged event missing a required deliverable must stage nothing"
  pass "the emitter refuses an event missing a required deliverable in both destinations"
}

# The emitter mirrors tasks-axi's work-event rules because tasks-axi exposes no
# validation-only command. Pin the two together across the whole contract:
# every expected final against every outcome, then missing, extra, and
# malformed deliverables. Each case runs through the real emitter AND, bypassing
# it, through the real tasks-axi consumer against a really registered
# obligation, and both must reach the table's verdict, so neither side can drift
# from the other silently. A stage-in case is briefed exactly as `brief` briefs
# a remote worker - one --require-deliverable per key the obligation requires -
# because that side of a machine boundary knows only what it was told.
# pad_run <n>: n repeats of 'x', so a length-boundary case can be written as a
# short marker in the table below instead of a 500-character line.
pad_run() {
  local n=$1 out=''
  while [ "${#out}" -lt "$n" ]; do out="${out}xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"; done
  printf '%s' "${out:0:$n}"
}

test_emit_rules_agree_with_tasks_axi() {
  local home n=0 expected required outcome deliverables verdict mode
  local emit_verdict axi_verdict obligation out pair key pad staging registry
  local -a emit_args emit_destination
  home=$(make_home emit-agreement)
  # A work home on the far side of a machine boundary, which is the only place
  # --stage-in is ever used from: it cannot read the obligation record at all.
  staging="$home/staged-work-home"
  mkdir -p "$staging/state"
  printf 'agree\n' > "$staging/.fm-secondmate-home"
  while IFS='|' read -r expected required outcome deliverables verdict mode; do
    [ -n "$expected" ] || continue
    n=$((n + 1))
    obligation="pf-agree-$n"
    while :; do
      case "$deliverables" in
        *'<pad:'*) ;;
        *) break ;;
      esac
      pad=${deliverables#*<pad:}
      pad=${pad%%>*}
      deliverables=${deliverables/"<pad:$pad>"/$(pad_run "$pad")}
    done
    seed_typed_commitment "$home" "$obligation" "req-agree-$n" "$expected" "$required" \
      main "work-agree-$n"
    # A registration written before this home recorded anything about the
    # promise: the contract has to come from tasks-axi for it to be enforced.
    if [ "$mode" = legacy ]; then
      registry="$home/state/public-followup/registry/$obligation"
      grep -v '^expected_final=' "$registry" | grep -v '^required_deliverables=' > "$registry.strip" \
        || fail "could not rewrite the registration for case $n"
      mv "$registry.strip" "$registry"
    fi

    emit_destination=(--home "$home" --source-home main)
    [ "$mode" != stage-in ] \
      || emit_destination=(--stage-in "$staging" --source-home secondmate:agree)
    emit_args=()
    if [ "$mode" = stage-in ]; then
      while IFS= read -r key; do
        [ -n "$key" ] || continue
        emit_args+=(--require-deliverable "$key")
      done <<EOF
$(printf '%s' "$required" | jq -r '.[]')
EOF
    fi
    while IFS= read -r pair; do
      [ -n "$pair" ] || continue
      emit_args+=(--deliverable "$pair")
    done <<EOF
$(printf '%s' "$deliverables" | jq -r 'to_entries[] | "\(.key)=\(.value)"')
EOF

    if "$EMIT" "${emit_destination[@]}" --obligation "$obligation" --relation rel-code \
        --work-id "work-agree-$n" --generation 1 --outcome "$outcome" \
        ${emit_args[@]+"${emit_args[@]}"} --outcome-text 'The work finished.' >/dev/null 2>&1; then
      emit_verdict=accept
      rm -f "$home/state/public-followup/events"/*.json
      rm -f "$staging/state/public-followup/outbox"/*.json
    else
      emit_verdict=reject
    fi

    publish_raw_event "$home/state/public-followup/events" "$obligation" main "work-agree-$n" \
      "$outcome" "$deliverables" >/dev/null || fail "could not publish the raw case $n"
    out=$(run_pf "$home" consume 2>&1) || true
    case "$out" in
      *"rejected "*) axi_verdict=reject ;;
      *) axi_verdict=accept ;;
    esac

    [ "$axi_verdict" = "$verdict" ] \
      || fail "case $n ($expected final, $outcome outcome, $deliverables): tasks-axi says $axi_verdict, the table says $verdict - re-pin the mirrored rule"
    [ "$emit_verdict" = "$axi_verdict" ] \
      || fail "case $n ($expected final, $outcome outcome, $deliverables, ${mode:-direct} emit): the emitter says $emit_verdict but tasks-axi says $axi_verdict"
  done <<'CASES'
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12"}|accept
pr-merged|["pr_url"]|report-ready|{"report_path":"data/work-a/report.md"}|reject
pr-merged|["pr_url"]|local-main|{"commit_sha":"0123abc"}|reject
pr-merged|["pr_url"]|failed|{"error_code":"ci-red"}|accept
pr-merged|["pr_url"]|superseded|{}|reject
report-ready|["report_path"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12"}|reject
report-ready|["report_path"]|report-ready|{"report_path":"data/work-a/report.md"}|accept
report-ready|["report_path"]|local-main|{"commit_sha":"0123abc"}|reject
report-ready|["report_path"]|failed|{"error_code":"ci-red"}|accept
report-ready|["report_path"]|superseded|{}|reject
local-main|["commit_sha"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12"}|reject
local-main|["commit_sha"]|report-ready|{"report_path":"data/work-a/report.md"}|reject
local-main|["commit_sha"]|local-main|{"commit_sha":"0123abc"}|accept
local-main|["commit_sha"]|failed|{"error_code":"ci-red"}|accept
local-main|["commit_sha"]|superseded|{}|reject
failure-outcome|["error_code"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12"}|reject
failure-outcome|["error_code"]|report-ready|{"report_path":"data/work-a/report.md"}|reject
failure-outcome|["error_code"]|local-main|{"commit_sha":"0123abc"}|reject
failure-outcome|["error_code"]|failed|{"error_code":"ci-red"}|accept
failure-outcome|["error_code"]|superseded|{}|reject
explicit-answer|[]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12"}|reject
explicit-answer|[]|report-ready|{"report_path":"data/work-a/report.md"}|reject
explicit-answer|[]|local-main|{"commit_sha":"0123abc"}|reject
explicit-answer|[]|failed|{"error_code":"ci-red"}|accept
explicit-answer|[]|superseded|{}|reject
pr-merged|["pr_url"]|pr-merged|{}|reject
report-ready|["report_path"]|report-ready|{}|reject
local-main|["commit_sha"]|local-main|{}|reject
failure-outcome|["error_code"]|failed|{}|reject
explicit-answer|[]|local-main|{}|accept
pr-merged|["pr_url"]|failed|{}|accept
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12","report_path":"data/work-a/report.md"}|reject
pr-merged|["pr_url"]|failed|{"error_code":"ci-red","report_path":"data/work-a/report.md"}|reject
pr-merged|["pr_url"]|failed|{"pr_url":"https://github.com/example/repo/pull/12"}|reject
failure-outcome|["error_code"]|failed|{"error_code":"ci-red","report_path":"data/work-a/report.md"}|reject
report-ready|["report_path"]|report-ready|{"report_path":"/Users/x/home/data/work-a/report.md"}|reject
report-ready|["report_path"]|report-ready|{"report_path":"data/work-a/notes.md"}|reject
report-ready|["report_path"]|report-ready|{"report_path":"./data/work-a/report.md"}|reject
report-ready|["report_path"]|report-ready|{"report_path":"data/.hidden/report.md"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12?x=1"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"http://github.com/example/repo/pull/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://user@github.com/example/repo/pull/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12/files"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"github.com/example/repo/pull/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://git.example.com/acme/repo/pulls/12"}|accept
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://git.example.com/acme/repo/pull/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/repo/pulls/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/01"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://GitHub.com/example/repo/pull/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/repo/pull/12/"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/org/example/repo/pull/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://git.example.com/../repo/pulls/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://git.example.com:8443/acme/repo/pulls/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"report_path":"data/work-a/report.md"}|reject
local-main|["commit_sha"]|local-main|{"commit_sha":"0123ABC"}|reject
local-main|["commit_sha"]|local-main|{"commit_sha":"012"}|reject
pr-merged|["pr_url"]|failed|{"error_code":"CI red"}|reject
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/<pad:465>/pull/12"}|accept
pr-merged|["pr_url"]|pr-merged|{"pr_url":"https://github.com/example/<pad:466>/pull/12"}|reject
report-ready|["report_path"]|report-ready|{"report_path":"data/<pad:485>/report.md"}|accept
report-ready|["report_path"]|report-ready|{"report_path":"data/<pad:486>/report.md"}|reject
pr-merged|["pr_url"]|pr-merged|{"9bad":"https://github.com/example/repo/pull/12"}|reject
pr-merged|["pr_url"]|pr-merged|{"a<pad:64>":"https://github.com/example/repo/pull/12"}|reject
report-ready|["report_path"]|report-ready|{}|reject|legacy
report-ready|["report_path"]|report-ready|{}|reject|stage-in
pr-merged|["pr_url"]|pr-merged|{}|reject|stage-in
report-ready|["report_path"]|report-ready|{"report_path":"data/work-a/report.md"}|accept|stage-in
pr-merged|["pr_url"]|failed|{}|accept|stage-in
report-ready|[]|report-ready|{}|accept
pr-merged|[]|pr-merged|{}|accept
explicit-answer|[]|local-main|{}|accept|stage-in
report-ready|[]|report-ready|{}|accept|stage-in
report-ready|["report_path"]|report-ready|{"report_path":"/abs/data/work-a/report.md"}|reject|stage-in
failure-outcome|["error_code"]|failed|{}|reject|stage-in
CASES
  [ "$n" -ge 74 ] || fail "the agreement table ran only $n cases"
  pass "the emitter's work-event rules agree with the real tasks-axi consumer on $n cases"
}

# The reported failure, third part: consume quarantined the event with only
# tasks-axi's generic sentence, and nothing woke the owning home. A rejection
# must record the specific reason and raise one wake through the relay poll.
test_rejected_event_wakes_owning_home_with_specific_reason() {
  local home event_id out first second reason
  home=$(make_home reject-wake)
  seed_repro_commitment "$home" pf-reject-wake req-reject-wake main work-wake

  event_id=$(publish_raw_event "$home/state/public-followup/events" pf-reject-wake main work-wake \
    report-ready '{"report_path":"/Users/someone/home/data/work-wake/report.md"}') \
    || fail "could not publish the raw event"
  run_poll "$home" >/dev/null   # the arrival wake, owned by the existing path
  out=$(run_pf "$home" consume) || true
  assert_contains "$out" "rejected $event_id" "consume must refuse the absolute report path"
  assert_contains "$out" "report_path" "the consume refusal must name the deliverable key"
  reason=$(cat "$home/state/public-followup/rejected/$event_id.reason")
  assert_contains "$reason" "report_path" "the recorded reason must name the deliverable key"
  assert_contains "$reason" "data/<task-id>/report.md" "the recorded reason must state the expected format"

  first=$(run_poll "$home")
  assert_contains "$first" "public-followup rejected $event_id" \
    "a rejected event must wake the owning home through the relay poll"
  assert_contains "$first" "pf-reject-wake" "the wake must name the obligation"
  assert_contains "$first" "report_path" "the wake must carry the specific reason"
  second=$(run_poll "$home")
  assert_not_contains "$second" "rejected" "a rejection must wake the owning home once, not every cycle"
  pass "a rejected event records a specific reason and wakes the owning home once"
}

# The incident's exact shape: the bad value came from a REMOTE secondmate and
# was quarantined in the owning main home after collection. The owning home is
# the one that must be woken.
test_remote_rejected_event_wakes_owning_home() {
  local home remote event_id out wake
  remote_fixture_prepare
  home=$(make_home remote-reject-wake)
  remote=$(make_remote_route "$home" axi-a1)
  seed_repro_commitment "$home" pf-remote-reject req-remote-reject secondmate:axi-a1 work-remote-reject
  printf 'axi-a1\n' > "$remote/.fm-secondmate-home"
  event_id=$(publish_raw_event "$remote/state/public-followup/outbox" pf-remote-reject \
    secondmate:axi-a1 work-remote-reject report-ready \
    '{"report_path":"/home/axi/fm-home/data/work-remote-reject/report.md"}') \
    || fail "could not stage the raw event"

  out=$(run_pf_remote "$home" consume) || true
  assert_contains "$out" "rejected $event_id" "the owning home must refuse the collected event"
  wake=$(run_poll "$home")
  assert_contains "$wake" "public-followup rejected $event_id" \
    "the owning home must be woken for a rejection it collected from a remote secondmate"
  assert_contains "$wake" "report_path" "the wake must carry the specific reason"
  [ -z "$(ls -A "$remote/state/public-followup/rejected" 2>/dev/null)" ] \
    || fail "the rejection belongs to the owning home, not the remote work home"
  pass "a rejection collected from a remote secondmate wakes the owning home"
}

# A promise names the value its public reply needs, so switching to another
# successful outcome cannot be the way to drop that value. Only failed and
# superseded are exempt: those two report that the promise could not be kept as
# promised, and carry nothing it promised.
test_emit_requires_promised_deliverable_under_any_successful_outcome() {
  local home staging
  home=$(make_home emit-outcome-swap)
  seed_typed_commitment "$home" pf-outcome-swap req-outcome-swap pr-merged '["pr_url"]' \
    main work-swap
  staging="$TMP_ROOT/outcome-swap-staging"
  mkdir -p "$staging/state"
  printf 'axi-a1\n' > "$staging/.fm-secondmate-home"

  expect_failure "a pr-merged promise cannot be answered with a report-ready result" \
    "$EMIT" --home "$home" --obligation pf-outcome-swap --relation rel-code \
    --source-home main --work-id work-swap --generation 1 --outcome report-ready \
    --deliverable report_path=data/work-swap/report.md \
    --outcome-text 'The report is ready.'
  assert_contains "$EXPECT_OUT" "pr-merged" "the refusal must name the outcome this promise expects"
  assert_contains "$EXPECT_OUT" "report-ready" "the refusal must name the outcome that cannot satisfy it"
  [ -z "$(ls -A "$home/state/public-followup/events" 2>/dev/null)" ] \
    || fail "an outcome swap that drops the promised key must publish nothing"

  expect_failure "a staged outcome swap must be refused by the same rule" \
    "$EMIT" --stage-in "$staging" --obligation pf-outcome-swap --relation rel-code \
    --source-home secondmate:axi-a1 --work-id work-swap --generation 1 \
    --outcome report-ready --require-deliverable pr_url \
    --deliverable report_path=data/work-swap/report.md \
    --outcome-text 'The report is ready.'
  assert_contains "$EXPECT_OUT" "pr_url" "the staged refusal must name the promised key"
  assert_absent "$staging/state/public-followup" \
    "a refused staged outcome swap must stage nothing"

  "$EMIT" --home "$home" --obligation pf-outcome-swap --relation rel-code \
    --source-home main --work-id work-swap --generation 1 --outcome failed \
    --deliverable error_code=ci-red --outcome-text 'The work could not finish.' >/dev/null \
    || fail "a failed outcome must stay reportable without the promised key"
  expect_failure "a superseded outcome cannot be reported from here at all" \
    "$EMIT" --home "$home" --obligation pf-outcome-swap --relation rel-code \
    --source-home main --work-id work-swap --generation 1 --outcome superseded \
    --outcome-text 'This work was superseded.'
  assert_contains "$EXPECT_OUT" "successor" \
    "the refusal must say what tasks-axi needs for a superseded event"
  "$EMIT" --stage-in "$staging" --obligation pf-outcome-swap --relation rel-code \
    --source-home secondmate:axi-a1 --work-id work-swap --generation 1 --outcome failed \
    --require-deliverable pr_url --deliverable error_code=ci-red \
    --outcome-text 'The work could not finish.' >/dev/null \
    || fail "a staged failed outcome must stay reportable without the promised key"
  pass "only a failed result may answer a promise without the deliverable it promised"
}

# The narrow edge of that exemption: when the promise's expected final IS the
# failure, its error_code is not a deliverable some other outcome would have
# carried - it is the one the failure itself owes.
test_emit_requires_error_code_on_a_failure_promise() {
  local home staging out
  home=$(make_home emit-failure-promise)
  seed_typed_commitment "$home" pf-failure-promise req-failure-promise failure-outcome \
    '["error_code"]' main work-failure
  staging="$TMP_ROOT/failure-promise-staging"
  mkdir -p "$staging/state"
  printf 'axi-a1\n' > "$staging/.fm-secondmate-home"

  expect_failure "a failure promise reported without its error_code must be refused" \
    "$EMIT" --home "$home" --obligation pf-failure-promise --relation rel-code \
    --source-home main --work-id work-failure --generation 1 --outcome failed \
    --outcome-text 'The work could not finish.'
  assert_contains "$EXPECT_OUT" "error_code" "the refusal must name the missing key"
  [ -z "$(ls -A "$home/state/public-followup/events" 2>/dev/null)" ] \
    || fail "a failure promise missing its error_code must publish nothing"

  expect_failure "a staged failure promise must apply the same rule" \
    "$EMIT" --stage-in "$staging" --obligation pf-failure-promise --relation rel-code \
    --source-home secondmate:axi-a1 --work-id work-failure --generation 1 --outcome failed \
    --require-deliverable error_code --outcome-text 'The work could not finish.'
  assert_contains "$EXPECT_OUT" "error_code" "the staged refusal must name the missing key"
  assert_absent "$staging/state/public-followup" \
    "a staged failure promise missing its error_code must stage nothing"

  "$EMIT" --home "$home" --obligation pf-failure-promise --relation rel-code \
    --source-home main --work-id work-failure --generation 1 --outcome failed \
    --deliverable error_code=ci-red --outcome-text 'The work could not finish.' >/dev/null \
    || fail "the failure promise must be reportable once it carries its error_code"
  out=$(run_pf "$home" consume) || fail "consume failed: $out"
  assert_contains "$out" "ready pf-failure-promise" \
    "the error_code the emitter required must be the one tasks-axi accepts"
  pass "a failure promise keeps needing its own error_code"
}

# The pending event is the only thing that brings consume back to a refusal, so
# it must outlive every step that can still fail. While the wake cannot be
# recorded, nothing is dropped and the next consume repeats the whole rejection.
test_rejection_is_retried_until_its_wake_is_recorded() {
  local home event_id out rc=0 wakes
  home=$(make_home reject-wake-durable)
  seed_repro_commitment "$home" pf-wake-durable req-wake-durable main work-wake-durable
  event_id=$(publish_raw_event "$home/state/public-followup/events" pf-wake-durable main \
    work-wake-durable report-ready '{"report_path":"/abs/data/work-wake-durable/report.md"}') \
    || fail "could not publish the raw event"

  # A plain file where the wake directory belongs: the refusal is recordable,
  # its wake is not.
  wakes="$home/state/public-followup/rejection-wakes"
  printf 'not a directory\n' > "$wakes"
  out=$(run_pf "$home" consume) || rc=$?
  [ "$rc" -ne 0 ] || fail "consume must fail while a refusal's wake cannot be recorded"
  assert_contains "$out" "wake could not be recorded" \
    "consume must say the wake is what could not be recorded"
  assert_present "$home/state/public-followup/events/$event_id.json" \
    "the refused event must stay pending while its wake cannot be recorded"
  assert_not_contains "$(run_poll "$home")" "rejected" \
    "no rejection wake may be raised before one is recorded"

  rm -f "$wakes"
  out=$(run_pf "$home" consume) || fail "consume must succeed once the wake can be recorded: $out"
  assert_contains "$out" "rejected $event_id" "the retried consume must quarantine the event"
  assert_absent "$home/state/public-followup/events/$event_id.json" \
    "the retried quarantine must drain the pending event"
  assert_contains "$(run_poll "$home")" "public-followup rejected $event_id" \
    "the retried rejection must still wake the owning home"
  pass "a rejection whose wake cannot be recorded is retried rather than lost"
}

# The poll's stdout IS the wake, so a poll that could not write its line has
# woken nobody. The queued wake is this home's only remaining copy of the
# refusal and must survive that cycle.
test_rejection_wake_survives_a_poll_that_cannot_write() {
  local home event_id out
  home=$(make_home reject-wake-write)
  seed_repro_commitment "$home" pf-wake-write req-wake-write main work-wake-write
  event_id=$(publish_raw_event "$home/state/public-followup/events" pf-wake-write main \
    work-wake-write report-ready '{"report_path":"/abs/data/work-wake-write/report.md"}') \
    || fail "could not publish the raw event"
  out=$(run_pf "$home" consume) || true
  assert_contains "$out" "rejected $event_id" "consume must refuse the absolute report path"
  assert_present "$home/state/public-followup/rejection-wakes/$event_id" \
    "a refusal must queue a wake"

  PATH="$home/fakebin:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" "$POLL" >&- 2>/dev/null || true
  assert_present "$home/state/public-followup/rejection-wakes/$event_id" \
    "a wake whose line could not be written must stay queued"
  assert_contains "$(run_poll "$home")" "public-followup rejected $event_id" \
    "the retained wake must reach the owning home on the next poll"
  assert_not_contains "$(run_poll "$home")" "rejected" \
    "a wake already written must not be raised again"
  pass "a rejection wake survives a poll that could not write its line"
}

# The write is not the only boundary that can silently swallow a wake: a poll
# that could not READ the queued line has raised nothing either, so the file
# must survive to be raised once it becomes readable again.
test_rejection_wake_survives_a_poll_that_cannot_read() {
  local home event_id out wake
  home=$(make_home reject-wake-read)
  seed_repro_commitment "$home" pf-wake-read req-wake-read main work-wake-read
  event_id=$(publish_raw_event "$home/state/public-followup/events" pf-wake-read main \
    work-wake-read report-ready '{"report_path":"/abs/data/work-wake-read/report.md"}') \
    || fail "could not publish the raw event"
  out=$(run_pf "$home" consume) || true
  assert_contains "$out" "rejected $event_id" "consume must refuse the absolute report path"
  wake="$home/state/public-followup/rejection-wakes/$event_id"
  assert_present "$wake" "a refusal must queue a wake"

  chmod 000 "$wake"
  out=$(run_poll "$home")
  chmod 600 "$wake"
  assert_not_contains "$out" "rejected" "a wake that could not be read must raise nothing"
  assert_present "$wake" "a wake that could not be read must stay queued"

  assert_contains "$(run_poll "$home")" "public-followup rejected $event_id" \
    "the retained wake must reach the owning home once its line can be read"
  assert_not_contains "$(run_poll "$home")" "rejected" \
    "a raised wake must not be raised again"
  pass "a rejection wake survives a poll that could not read its line"
}

# The wake is at-least-once, not exactly-once: dropping a raised line is
# best-effort, so a wake directory that cannot be written raises the same
# refusal again. A repeat must be recognizable as the refusal already taken up -
# same event id, same reason - and must leave the quarantine as it found it, so
# acknowledging it without re-acting is safe.
test_an_undroppable_wake_repeats_the_same_refusal() {
  local home event_id out wakes reason first second
  home=$(make_home reject-wake-repeat)
  seed_repro_commitment "$home" pf-wake-repeat req-wake-repeat main work-wake-repeat
  event_id=$(publish_raw_event "$home/state/public-followup/events" pf-wake-repeat main \
    work-wake-repeat report-ready '{"report_path":"/abs/data/work-wake-repeat/report.md"}') \
    || fail "could not publish the raw event"
  out=$(run_pf "$home" consume) || true
  assert_contains "$out" "rejected $event_id" "consume must refuse the absolute report path"
  reason=$(cat "$home/state/public-followup/rejected/$event_id.reason")

  wakes="$home/state/public-followup/rejection-wakes"
  chmod 500 "$wakes"
  first=$(run_poll "$home" | grep '^public-followup rejected' || true)
  second=$(run_poll "$home" | grep '^public-followup rejected' || true)
  chmod 700 "$wakes"
  assert_contains "$first" "public-followup rejected $event_id" \
    "a refusal must wake the owning home"
  [ "$second" = "$first" ] \
    || fail "a wake raised again must repeat the same refusal, not announce a new one"
  [ "$(cat "$home/state/public-followup/rejected/$event_id.reason")" = "$reason" ] \
    || fail "a repeated wake must leave the quarantined reason unchanged"
  assert_absent "$home/state/public-followup/consumed/$event_id" \
    "a repeated wake must not accept the refused event"

  assert_contains "$(run_poll "$home")" "public-followup rejected $event_id" \
    "the wake stays queued until it can be dropped"
  assert_not_contains "$(run_poll "$home")" "rejected" \
    "a dropped wake stops repeating"
  pass "a wake that cannot be dropped repeats the same refusal"
}

# The other repeat path: a refusal whose event could not be drained is
# quarantined again by the next consume, which re-queues a wake the poll may
# already have raised. That repeat must also be the same refusal, and must not
# disturb anything the first quarantine recorded.
test_a_retained_refusal_repeats_its_wake_rather_than_a_new_one() {
  local home event_id out rc=0 events reason first second
  home=$(make_home reject-wake-retained)
  seed_repro_commitment "$home" pf-wake-retained req-wake-retained main work-wake-retained
  event_id=$(publish_raw_event "$home/state/public-followup/events" pf-wake-retained main \
    work-wake-retained report-ready '{"report_path":"/abs/data/work-wake-retained/report.md"}') \
    || fail "could not publish the raw event"

  events="$home/state/public-followup/events"
  chmod 500 "$events"
  out=$(run_pf "$home" consume) || rc=$?
  chmod 700 "$events"
  [ "$rc" -ne 0 ] || fail "consume must report a quarantine it could not finish"
  assert_contains "$out" "cleanup failed" "consume must say the refused event was retained"
  assert_present "$events/$event_id.json" "the refused event must stay pending"
  reason=$(cat "$home/state/public-followup/rejected/$event_id.reason")

  first=$(run_poll "$home" | grep '^public-followup rejected' || true)
  assert_contains "$first" "public-followup rejected $event_id" \
    "the refusal must wake the owning home"
  assert_not_contains "$(run_poll "$home")" "rejected" "the raised wake must be dropped"

  out=$(run_pf "$home" consume) \
    || fail "consume must finish the quarantine once the event can be drained: $out"
  assert_absent "$events/$event_id.json" "the retried quarantine must drain the refused event"
  second=$(run_poll "$home" | grep '^public-followup rejected' || true)
  [ "$second" = "$first" ] \
    || fail "a re-queued wake must repeat the same refusal, not announce a new one"
  [ "$(cat "$home/state/public-followup/rejected/$event_id.reason")" = "$reason" ] \
    || fail "the retried quarantine must leave the recorded reason unchanged"
  pass "a refusal whose event was retained repeats its wake instead of a new one"
}

test_ambient_tasks_axi_env_never_reaches_a_real_backlog
test_outcome_text_is_bounded_without_corrupting_characters
test_restart_e2e_delivers_exactly_once
test_failed_work_on_pr_merged_promise_delivers_honest_outcome
test_duplicate_event_and_replay_are_noops
test_invalid_events_are_refused_and_quarantined
test_relay_failure_holds_without_false_completion
test_dry_run_does_not_close_commitment
test_late_receipt_closes_the_exact_attempt_without_reposting
test_typed_terminal_clear_only_removes_legacy_link
test_remote_secondmate_loop_delivers_and_retires
test_delivered_remote_registration_skips_offline_route
test_remote_retire_force_semantics_unchanged
test_remote_retire_refuses_reassigned_route
test_remote_retire_refuses_unreadable_state
test_remote_retire_refuses_nonwritable_state
test_remote_retire_accepts_nonwritable_absence
test_remote_retire_refuses_unacquirable_lock_without_hanging
test_remote_unconfirmed_clear_is_unknown_completion
test_remote_work_home_emit_reaches_owning_home
test_remote_promise_without_deliverables_is_briefable
test_remote_collection_transport_failure_is_loud
test_remote_collection_refuses_unreadable_outbox
test_invalid_registration_fails_remote_collection
test_unsafe_registration_entry_fails_remote_collection
test_remote_route_loss_fails_brief_and_collection
test_empty_remote_collection_is_healthy
test_remote_brief_rejects_traversal_route_paths
test_local_work_home_emit_path_is_unchanged
test_remote_collection_is_idempotent
test_stage_in_refuses_ambiguous_or_unusable_homes
test_brief_prefills_known_deliverables_and_states_formats
test_emit_refuses_a_deliverable_tasks_axi_would_reject
test_emit_refuses_a_repeated_deliverable_key
test_emit_refuses_a_missing_required_deliverable
test_emit_rules_agree_with_tasks_axi
test_rejected_event_wakes_owning_home_with_specific_reason
test_remote_rejected_event_wakes_owning_home
test_emit_requires_promised_deliverable_under_any_successful_outcome
test_emit_requires_error_code_on_a_failure_promise
test_rejection_is_retried_until_its_wake_is_recorded
test_rejection_wake_survives_a_poll_that_cannot_write
test_rejection_wake_survives_a_poll_that_cannot_read
test_an_undroppable_wake_repeats_the_same_refusal
test_a_retained_refusal_repeats_its_wake_rather_than_a_new_one
