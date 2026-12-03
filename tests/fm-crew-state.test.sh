#!/usr/bin/env bash
# Behavior tests for bin/fm-crew-state.sh - the deterministic crew-current-state
# helper.
#
# The status file (state/<id>.status) is a best-effort append-only EVENT LOG, so
# `tail -1` of it reports the last event, not the current state. fm-crew-state
# reads the AUTHORITATIVE source (a matching no-mistakes run-step, else the
# semantic busy-state contract) and reconciles the possibly-stale log against it. These
# cases pin every branch of that logic, hermetically, over real throwaway git
# repos with a fake `no-mistakes` (run-step source) and a fake `tmux` (pane
# source):
#   (a) active run-step is authoritative                          -> run-step
#   (b) needs-decision/blocked log + resumed run = SUPERSEDED     -> run-step
#   (b2) blocked log claiming the daemon/timeout while the run is fixing with
#       fresh activity = superseded BECAUSE THE RUN IS ALIVE; the same claim
#       a genuine socket-refusal claim over a stale or terminal run record
#       remains blocked, and an ordinary blocked log over a live run keeps the generic
#       superseded reading
#   (c) genuine parked run + needs-decision log = NOT superseded  -> run-step
#   (d) terminal run-step (passed/failed) is authoritative        -> run-step
#   (d2) terminal failed run whose only failure is an orphaned ci monitor
#       after checks read green                                   -> done
#   (d3) cancelled green deliveries retain done, skipped rebase is allowed;
#       other cancellations read unknown without a false fleet contradiction
#   (e) cross-branch attribution: this branch's own run found via list lookup
#   (e2) multiple runs: creation order preserves newer failures, replacement
#        gates retain their run identity, and competing live runs read unknown
#   (e3) an older live sibling with an unfetched head cannot hide a newer failure
#   (f) no run + semantic busy                                    -> pane
#   (g) no run + semantic idle falls to the status-log verb       -> status-log
#   (h) dead pane: no run -> unknown/none; with a run -> run-step (not the shell)
#   (i) kind=scout skips the run lookup                           -> pane/status-log
#   (j) torn-down worktree / missing meta                         -> unknown/none
#   (k) crew_is_provably_working end-to-end over the REAL helper (not a canned
#       fake fm-crew-state.sh verdict): cross-branch attribution via the runs
#       list -> absorbed; genuinely no run anywhere + idle pane -> surfaced.
#       This is the direct regression pair for the 2026-07-02 herdr incident,
#       proving the watcher's own absorb-only-when-provably-working predicate
#       benefits from the fix in both directions.
#   (l) coarse runs-ledger fallback: a terminal failed record with the daemon
#       provably down (explicit daemon-status probe fails) reads unknown -
#       "unverified", never failed; the same record with the daemon up stays
#       failed.

# shellcheck source=tests/fm-crew-state-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-crew-state-helpers.sh"

# Recovered delivery cases, varying only the terminal route and the optional
# rebase step. The already-fixed passed-run case remains a control.
test_cancelled_delivery_and_skipped_rebase() {
  local scenario failures=0
  for scenario in cancelled-outcome cancelled-status skipped-rebase cancelled-skipped-rebase passed; do
    (
      reset_fakes
      local d out
      d=$(new_case "delivery-$scenario")
      make_repo_on_branch "$d/wt" fm/delivery
      make_fakebin "$d" >/dev/null
      fm_write_meta "$d/state/delivery.meta" "window=fm:fm-delivery" "worktree=$d/wt" "kind=ship"
      FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan fm/delivery)"
      case "$scenario" in
        cancelled*) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled} ;;
      esac
      case "$scenario" in
        *skipped-rebase) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/rebase,completed/rebase,skipped} ;;
        cancelled-status) FM_FAKE_AXI_STATUS=$(printf '%s\n' "$FM_FAKE_AXI_STATUS" | sed '/^outcome:/d') ;;
        passed) FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/delivery https://github.com/o/r/pull/203)" ;;
      esac
      FM_FAKE_PR_STATE=OPEN
      FM_FAKE_PR_MERGED=false
      FM_FAKE_PR_STATE_AXI=open
      FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
      out=$(FM_HOME="$d" run_crew_state "$d" delivery)
      assert_contains "$out" "state: done" "$scenario: delivered work remains done: $out"
      assert_not_contains "$out" "PR merged" "$scenario: terminal record cannot prove a merge"
      if [ "$scenario" != passed ]; then
        assert_contains "$out" "https://github.com/o/r/pull/203" "$scenario: delivery identity retained"
        assert_contains "$out" "checks green" "$scenario: retain positive CI evidence"
        assert_contains "$out" "held for merge" "$scenario: delivery awaits merge"
      fi
      pass "$scenario: terminal delivery reports only observed evidence"
    ) || failures=$((failures + 1))
  done
  [ "$failures" -eq 0 ] || fail "$failures cancelled delivery regressions"
}

test_terminal_green_delivery_disposition() {
  local route provider disposition failures=0
  for route in failed-outcome failed-status cancelled-outcome cancelled-status; do
    for provider in github gitlab gerrit; do
      for disposition in open merged closed unreadable skipped no-identity; do
        (
          reset_fakes
          local d out url expected
          d=$(new_case "disposition-$route-$provider-$disposition")
          make_repo_on_branch "$d/wt" fm/disposition
          make_fakebin "$d" >/dev/null
          fm_write_meta "$d/state/delivery.meta" "window=fm:fm-delivery" "worktree=$d/wt" "kind=ship"
          FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan fm/disposition)"
          case "$route" in
            cancelled-*) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled} ;;
          esac
          case "$route" in
            *-status) FM_FAKE_AXI_STATUS=$(printf '%s\n' "$FM_FAKE_AXI_STATUS" | sed '/^outcome:/d') ;;
          esac
          case "$provider" in
            github) url=https://github.com/o/r/pull/203 ;;
            gitlab) url=https://gitlab.com/o/r/-/merge_requests/203 ;;
            gerrit) url=https://review.example.com/c/r/+/203 ;;
          esac
          FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//https:\/\/github.com\/o\/r\/pull\/203/$url}
          FM_FAKE_PR_STATE=OPEN
          FM_FAKE_PR_MERGED=false
          FM_FAKE_PR_STATE_AXI=open
          FM_FAKE_GLAB_STATE=opened
          FM_FAKE_GERRIT_STATUS=NEW
          case "$disposition" in
            no-identity) FM_FAKE_AXI_STATUS=$(printf '%s\n' "$FM_FAKE_AXI_STATUS" | sed '/^[[:space:]]*pr:/d') ;;
            merged)
              FM_FAKE_PR_STATE=MERGED
              FM_FAKE_PR_MERGED=true
              FM_FAKE_PR_STATE_AXI=merged
              FM_FAKE_GLAB_STATE=merged
              FM_FAKE_GERRIT_STATUS=MERGED ;;
            closed)
              FM_FAKE_PR_STATE=CLOSED
              FM_FAKE_PR_STATE_AXI=closed
              FM_FAKE_GLAB_STATE=closed
              FM_FAKE_GERRIT_STATUS=ABANDONED ;;
            unreadable)
              FM_FAKE_PR_READ_FAIL=1
              FM_FAKE_GLAB_READ_FAIL=1
              FM_FAKE_GERRIT_READ_FAIL=1 ;;
          esac
          FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
          if [ "$disposition" = skipped ]; then
            out=$(FM_CREW_STATE_NO_FORGE=1 FM_HOME="$d" run_crew_state "$d" delivery)
          else
            out=$(FM_HOME="$d" run_crew_state "$d" delivery)
          fi
          case "$disposition" in
            open|merged)
              assert_contains "$out" "state: done" "$route/$provider/$disposition: delivered work: $out"
              if [ "$disposition" = open ]; then
                assert_contains "$out" "held for merge" "open delivery awaits merge"
              else
                assert_contains "$out" "PR merged" "merged delivery has current evidence"
                assert_not_contains "$out" "held for merge" "merged delivery is no longer held"
              fi ;;
            *)
              expected=failed
              case "$route" in
                cancelled-*) expected=unknown
                  assert_contains "$out" "run cancelled: no verdict" "cancellation retains no verdict" ;;
              esac
              assert_contains "$out" "state: $expected" "$route/$provider/$disposition: no unsupported delivery: $out"
              assert_not_contains "$out" "held for merge" "unproven open delivery cannot await merge"
              assert_not_contains "$out" "PR merged" "unproven merge cannot be claimed" ;;
          esac
          pass "$route/$provider/$disposition: terminal delivery uses current disposition"
        ) || failures=$((failures + 1))
      done
    done
  done
  [ "$failures" -eq 0 ] || fail "$failures terminal delivery disposition regressions"
}

# Cancellation carries no verdict without the positive delivery safeguard.
# Exercise both detailed routes, selected-run attribution, and the coarse ledger.
test_cancelled_without_delivery_has_no_verdict() {
  local scenario failures=0
  for scenario in outcome status selected coarse no-ci-log red-ci cancelled-test skipped-test; do
    (
      reset_fakes
      local d out
      d=$(new_case "no-verdict-$scenario")
      make_repo_on_branch "$d/wt" fm/cancelled
      make_fakebin "$d" >/dev/null
      fm_write_meta "$d/state/cancelled.meta" "window=fm:fm-cancelled" "worktree=$d/wt" "kind=ship"
      FM_FAKE_AXI_STATUS="$(run_failed fm/cancelled)"
      FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled}
      FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/status: completed/status: cancelled}
      case "$scenario" in
        status) FM_FAKE_AXI_STATUS=$(printf '%s\n' "$FM_FAKE_AXI_STATUS" | sed '/^outcome:/d') ;;
        selected)
          FM_FAKE_AXI_STATUS_RUN=$FM_FAKE_AXI_STATUS
          FM_FAKE_AXI_HOME="count: 1 of 1 total
runs[1]{id,branch,status,head,pr}:
  01RUN,fm/cancelled,cancelled,$FM_FAKE_RUN_HEAD,\"\""
          ;;
        coarse)
          FM_FAKE_AXI_STATUS="$(run_running fm/another)"
          FM_FAKE_RUNS_LIST="  cancelled  fm/cancelled $FM_FAKE_RUN_HEAD  2026-09-26 17:00"
          ;;
        no-ci-log|red-ci|cancelled-test|skipped-test)
          FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan fm/cancelled)"
          FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled}
          FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
          case "$scenario" in
            no-ci-log) FM_FAKE_CI_LOGS= ;;
            red-ci) FM_FAKE_CI_LOGS="$FM_FAKE_CI_LOGS
checks failed: 1 of 2 checks red" ;;
            cancelled-test) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/test,completed/test,cancelled} ;;
            skipped-test) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/test,completed/test,skipped} ;;
          esac
          ;;
      esac
      out=$(FM_HOME="$d" run_crew_state "$d" cancelled)
      assert_contains "$out" "state: unknown" "$scenario: cancellation alone has no verdict: $out"
      assert_contains "$out" "run cancelled: no verdict" "$scenario: explicit reason"
      assert_contains "$out" "source: run-step" "$scenario: keep attribution"
      assert_not_contains "$out" "held for merge" "$scenario: no unsupported delivery claim"
      pass "$scenario: cancellation without delivery carries no verdict"
    ) || failures=$((failures + 1))
  done
  [ "$failures" -eq 0 ] || fail "$failures cancellation verdict regressions"
}

# The real inventory consumer must not confuse a cancellation with a failed
# child contradicting an In flight row. Unknown remains explicitly partial.
test_cancelled_fleet_inventory_is_unverified_not_contradictory() {
  reset_fakes
  local d out summary backlog_before status_before scenario=${1:-synthetic}
  d=$(new_case "cancelled-inventory-$scenario")
  make_repo_on_branch "$d/wt" fm/cancelled
  make_fakebin "$d" >/dev/null
  mkdir -p "$d/data" "$d/config" "$d/projects"
  fm_write_meta "$d/state/cancelled.meta" "window=fm:fm-cancelled" "worktree=$d/wt" \
    "project=sample" "harness=claude" "kind=ship" "mode=no-mistakes"
  cat > "$d/data/backlog.md" <<'EOF'
## In flight
- [ ] cancelled - Validation in progress (repo: sample) (kind: ship) (since 2026-09-26)

## Queued

## Done
EOF
  printf 'failed: historical cancellation projection\n' > "$d/state/cancelled.status"
  backlog_before=$(cat "$d/data/backlog.md")
  status_before=$(cat "$d/state/cancelled.status")
  FM_FAKE_AXI_STATUS="$(run_running fm/cancelled)"
  out=$(FM_HOME="$d" run_crew_state "$d" cancelled)
  assert_contains "$out" 'state: working' 'fixture begins with active validation'
  # Deliberately transition the external instrument fixture to cancelled.
  # This executes Firstmate end to end; it does not cancel a real daemon run.
  FM_FAKE_AXI_STATUS="$(run_failed fm/cancelled)"
  FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled}
  FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/status: completed/status: cancelled}
  if [ "$scenario" = captured ]; then
    # Real record supplied read-only from axi status --run
    # 01M2SXM5NDEWK2KY5TG8DDYJMV; only branch/head are rebound for attribution.
    # Skipped rebase and cancelled CI monitoring remain synthetic cases above.
    FM_FAKE_AXI_STATUS="$(cat <<EOF
current_branch: fm/fm-abort-autorise-nest-pas-un-echec
other_branch_run:
id: "01M2SXM5NDEWK2KY5TG8DDYJMV"
branch: fm/cancelled
status: cancelled
head: ${FM_FAKE_RUN_HEAD:0:8}
head_sha: $FM_FAKE_RUN_HEAD
pr: "https://github.com/kunchenguid/firstmate/pull/4818"
findings: 2 awaiting
steps[9]{step,status,findings,duration_ms}:
intent,completed,0,32
rebase,completed,0,1137
review,failed,2,652115
test,pending,0,0
document,pending,0,0
lint,pending,0,0
push,pending,0,0
pr,pending,0,0
ci,pending,0,0
outcome: cancelled
error: "cancelled: aborted by user"
EOF
)"
  fi
  out=$(FM_HOME="$d" run_crew_state "$d" cancelled)
  assert_contains "$out" 'state: unknown' "$scenario cancellation has no verdict: $out"
  assert_contains "$out" 'source: run-step' "$scenario retains run attribution"
  assert_contains "$out" 'run cancelled: no verdict' "$scenario cancellation outweighs interrupted steps"
  assert_not_contains "$out" 'state: failed' "$scenario cancellation is not a failure"
  assert_not_contains "$out" 'held for merge' "$scenario has no positive delivery evidence"
  summary=$(PATH="$d/fakebin:$PATH" FM_HOME="$d" FM_ROOT_OVERRIDE="$d/fixture-root" \
    "$ROOT/bin/fm-fleet-snapshot.sh" --secondmate-home-summary)
  printf '%s' "$summary" | jq -e '
    .state == "unknown" and .valid == false
    and .invalidity == {kind:"child_current_unavailable",ids:["cancelled"]}
    and .reason == "child current state unavailable: cancelled"
  ' >/dev/null || fail "cancellation must not report a terminal/backlog contradiction: $summary"
  assert_equals "$backlog_before" "$(cat "$d/data/backlog.md")" 'correct backlog is unchanged'
  assert_equals "$status_before" "$(cat "$d/state/cancelled.status")" 'historical event is unchanged'
  pass "$scenario cancelled run leaves fleet inventory unverified without a failure contradiction"
}

# Replay the recorded producer output through both public consumers, without
# starting or aborting a daemon run or claiming live cancellation evidence.
test_captured_cancelled_review_has_no_verdict() {
  test_cancelled_fleet_inventory_is_unverified_not_contradictory captured
}
cancellation_failures=0
for cancellation_test in test_captured_cancelled_review_has_no_verdict \
  test_terminal_green_delivery_disposition \
  test_cancelled_without_delivery_has_no_verdict \
  test_cancelled_fleet_inventory_is_unverified_not_contradictory \
  test_cancelled_delivery_and_skipped_rebase; do
  ("$cancellation_test") || cancellation_failures=$((cancellation_failures + 1))
done
[ "$cancellation_failures" -eq 0 ] || fail "$cancellation_failures cancellation test groups failed"

echo "all fm-crew-state tests passed"
