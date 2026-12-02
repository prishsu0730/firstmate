#!/usr/bin/env bash
# Part 2 of the tests/fm-crew-state.test.sh cases; that file describes the subject.

# shellcheck source=tests/fm-crew-state-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-crew-state-helpers.sh"

# Same shape but with no outcome line: only top-level status reads failed.
run_failed_ci_orphan_status_only() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: failed
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: "https://github.com/o/r/pull/203"
  findings: none
steps[9]{step,status,findings,duration_ms}:
  intent,completed,0,0
  rebase,completed,0,0
  review,completed,0,0
  test,completed,0,0
  document,completed,0,0
  lint,completed,0,0
  push,completed,0,0
  pr,completed,0,0
  ci,failed,0,76127890
EOF
}

# A second failed step (lint) disqualifies the orphaned-monitor reclassification.
run_failed_ci_orphan_second_failure() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: failed
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: "https://github.com/o/r/pull/203"
  findings: none
steps[9]{step,status,findings,duration_ms}:
  intent,completed,0,0
  rebase,completed,0,0
  review,completed,0,0
  test,completed,0,0
  document,completed,0,0
  lint,failed,0,0
  push,completed,0,0
  pr,completed,0,0
  ci,failed,0,76127890
EOF
}

test_terminal_passed_no_forge_switch_skips_read_but_keeps_receipt() {
  reset_fakes
  local d url read_log out
  d=$(new_case passed-no-forge-switch)
  url=https://github.com/o/r/pull/1
  make_repo_on_branch "$d/wt" fm/feat-dnoforge
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dnoforge.meta" "window=fm:fm-feat-dnoforge" \
    "worktree=$d/wt" "kind=ship" "pr=$url"
  read_log="$d/pr-read.log"
  : > "$read_log"
  FM_FAKE_PR_READ_LOG=$read_log
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dnoforge "$url")"

  out=$(FM_CREW_STATE_NO_FORGE=1 run_crew_state "$d" feat-dnoforge)
  assert_contains "$out" "run passed: PR state unknown (forge read skipped)" "no-forge mode reports skipped read"
  assert_not_contains "$out" "PR merged" "no-forge mode without a receipt must not report merged"
  [ ! -s "$read_log" ] || fail "no-forge mode invoked a forge read"

  seed_retired_pr_receipt "$d/state" feat-dnoforge "$url"
  out=$(FM_CREW_STATE_NO_FORGE=1 run_crew_state "$d" feat-dnoforge)
  assert_contains "$out" "run passed: PR merged" "no-forge mode still trusts a matching retirement receipt"
  [ ! -s "$read_log" ] || fail "no-forge mode with a receipt invoked a forge read"
  pass "terminal passed no-forge mode preserves local receipt evidence"
}

test_terminal_passed_with_open_pr_does_not_claim_merged() {
  reset_fakes
  local d; d=$(new_case passed-open-pr)
  make_repo_on_branch "$d/wt" fm/feat-dopen
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dopen.meta" "window=fm:fm-feat-dopen" \
    "worktree=$d/wt" "kind=ship" "pr=https://github.com/o/r/pull/1"
  FM_FAKE_PR_STATE=OPEN
  FM_FAKE_PR_MERGED=false
  FM_FAKE_AXI_STATUS="$(run_passed fm/feat-dopen)"
  local out; out=$(run_crew_state "$d" feat-dopen)
  assert_contains "$out" "state: done" "passed run with open PR -> done"
  assert_contains "$out" "run passed: PR open" "open PR state is named"
  assert_not_contains "$out" "merged/closed" "open PR must not get the old merged/closed label"
  assert_not_contains "$out" "PR merged" "open PR must not be reported merged"
  pass "terminal passed run with open PR does not claim merged"
}

test_terminal_passed_run_pr_overrides_stale_metadata() {
  reset_fakes
  local d; d=$(new_case passed-stale-meta)
  make_repo_on_branch "$d/wt" fm/feat-dstale
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dstale.meta" "window=fm:fm-feat-dstale" \
    "worktree=$d/wt" "kind=ship" "pr=https://github.com/o/r/pull/47"
  FM_FAKE_PR_47_STATE=MERGED
  FM_FAKE_PR_47_MERGED=true
  FM_FAKE_PR_48_STATE=OPEN
  FM_FAKE_PR_48_MERGED=false
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dstale https://github.com/o/r/pull/48)"
  local out; out=$(run_crew_state "$d" feat-dstale)
  assert_contains "$out" "state: done" "passed run with stale task metadata -> done"
  assert_contains "$out" "run passed: PR open" "run PR identity outranks stale task metadata"
  assert_not_contains "$out" "PR merged" "stale merged metadata must not report merged"
  pass "terminal passed run PR overrides stale task metadata"
}

test_terminal_passed_without_readable_pr_identity_reports_unknown() {
  reset_fakes
  local d; d=$(new_case passed-no-pr)
  make_repo_on_branch "$d/wt" fm/feat-dnopr
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dnopr.meta" "window=fm:fm-feat-dnopr" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_passed_no_pr fm/feat-dnopr)"
  local out; out=$(run_crew_state "$d" feat-dnopr)
  assert_contains "$out" "state: done" "passed run without PR identity -> done"
  assert_contains "$out" "run passed: PR state unknown (no PR identity)" "missing PR identity is honest unknown"
  assert_not_contains "$out" "merged/closed" "unknown PR state must not get the old merged/closed label"
  assert_not_contains "$out" "PR merged" "unknown PR state must not be reported merged"
  pass "terminal passed run without readable PR identity reports unknown"
}

test_terminal_passed_with_open_gitlab_mr_does_not_claim_merged() {
  reset_fakes
  local d read_log out
  d=$(new_case passed-open-gitlab-mr)
  make_repo_on_branch "$d/wt" fm/feat-dgitlabopen
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dgitlabopen.meta" "window=fm:fm-feat-dgitlabopen" \
    "worktree=$d/wt" "kind=ship" "pr=https://git.example.com/group/subgroup/repo/-/merge_requests/9"
  read_log="$d/glab-read.log"
  : > "$read_log"
  FM_FAKE_GLAB_READ_LOG=$read_log
  FM_FAKE_GLAB_STATE=opened
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dgitlabopen https://git.example.com/group/subgroup/repo/-/merge_requests/9)"
  out=$(run_crew_state "$d" feat-dgitlabopen)
  assert_contains "$out" "run passed: PR open" "open GitLab MR state is named"
  assert_not_contains "$out" "PR merged" "open GitLab MR must not be reported merged"
  assert_grep 'git.example.com|mr view 9 -R https://git.example.com/group/subgroup/repo -F json' "$read_log" \
    "GitLab MR read uses the parsed host and project URL"
  pass "terminal passed run reads open GitLab MR state"
}

test_terminal_passed_with_merged_gitlab_mr_reports_merged() {
  reset_fakes
  local d out
  d=$(new_case passed-merged-gitlab-mr)
  make_repo_on_branch "$d/wt" fm/feat-dgitlabmerged
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dgitlabmerged.meta" "window=fm:fm-feat-dgitlabmerged" \
    "worktree=$d/wt" "kind=ship" "pr=https://gitlab.com/group/repo/-/merge_requests/10"
  FM_FAKE_GLAB_STATE=merged
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dgitlabmerged https://gitlab.com/group/repo/-/merge_requests/10)"
  out=$(run_crew_state "$d" feat-dgitlabmerged)
  assert_contains "$out" "run passed: PR merged" "merged GitLab MR is reported merged"
  pass "terminal passed run reads merged GitLab MR state"
}

test_terminal_passed_with_failed_gitlab_read_reports_unknown() {
  reset_fakes
  local d out
  d=$(new_case passed-unreadable-gitlab-mr)
  make_repo_on_branch "$d/wt" fm/feat-dgitlabunknown
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dgitlabunknown.meta" "window=fm:fm-feat-dgitlabunknown" \
    "worktree=$d/wt" "kind=ship" "pr=https://gitlab.com/group/repo/-/merge_requests/11"
  FM_FAKE_GLAB_READ_FAIL=1
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dgitlabunknown https://gitlab.com/group/repo/-/merge_requests/11)"
  out=$(run_crew_state "$d" feat-dgitlabunknown)
  assert_contains "$out" "run passed: PR state unknown (unreadable)" "failed GitLab read is honest unknown"
  assert_not_contains "$out" "PR merged" "failed GitLab read must not be reported merged"
  pass "terminal passed run handles failed GitLab read"
}

test_terminal_passed_with_open_gerrit_change_does_not_claim_merged() {
  reset_fakes
  local d url read_log out
  d=$(new_case passed-open-gerrit-change)
  url=https://review.internal/c/group/apps/console/+/4201
  make_repo_on_branch "$d/wt" fm/feat-dgerritopen
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dgerritopen.meta" "window=fm:fm-feat-dgerritopen" \
    "worktree=$d/wt" "kind=ship" "pr=$url"
  read_log="$d/gerrit-read.log"
  : > "$read_log"
  FM_FAKE_GERRIT_READ_LOG=$read_log
  FM_FAKE_GERRIT_STATUS=NEW
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dgerritopen "$url")"
  out=$(run_crew_state "$d" feat-dgerritopen)
  assert_contains "$out" "run passed: PR open" "open Gerrit change state is named"
  assert_not_contains "$out" "PR merged" "open Gerrit change must not be reported merged"
  assert_grep 'show 4201 --host review.internal --json' "$read_log" \
    "Gerrit read addresses the change by number and explicit host"
  pass "terminal passed run reads open Gerrit change state"
}

test_terminal_passed_with_merged_gerrit_change_reports_merged() {
  reset_fakes
  local d url out
  d=$(new_case passed-merged-gerrit-change)
  url=https://review.internal/c/group/apps/console/+/4200
  make_repo_on_branch "$d/wt" fm/feat-dgerritmerged
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dgerritmerged.meta" "window=fm:fm-feat-dgerritmerged" \
    "worktree=$d/wt" "kind=ship" "pr=$url"
  FM_FAKE_GERRIT_STATUS=MERGED
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dgerritmerged "$url")"
  out=$(run_crew_state "$d" feat-dgerritmerged)
  # The fixture record carries a null url, the shape a server with no
  # gerrit.canonicalWebUrl returns, so the merge is reported off the change
  # number the read was addressed by rather than off a URL the server may
  # never compose.
  assert_contains "$out" "run passed: PR merged" "merged Gerrit change is reported merged"

  # An abandoned change is this report's closed, and is never merged.
  FM_FAKE_GERRIT_STATUS=ABANDONED
  out=$(run_crew_state "$d" feat-dgerritmerged)
  assert_contains "$out" "run passed: PR closed" "abandoned Gerrit change is reported closed"
  assert_not_contains "$out" "PR merged" "abandoned Gerrit change must not be reported merged"
  pass "terminal passed run reads merged and abandoned Gerrit change state"
}

test_terminal_passed_with_unreadable_gerrit_change_reports_unknown() {
  reset_fakes
  local d url out
  d=$(new_case passed-unreadable-gerrit-change)
  url=https://review.internal/c/group/apps/console/+/4202
  make_repo_on_branch "$d/wt" fm/feat-dgerritunknown
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dgerritunknown.meta" "window=fm:fm-feat-dgerritunknown" \
    "worktree=$d/wt" "kind=ship" "pr=$url"
  FM_FAKE_GERRIT_READ_FAIL=1
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dgerritunknown "$url")"
  out=$(run_crew_state "$d" feat-dgerritunknown)
  assert_contains "$out" "run passed: PR state unknown (unreadable)" "failed Gerrit read is honest unknown"
  assert_not_contains "$out" "PR merged" "failed Gerrit read must not be reported merged"

  # A record naming another change can never answer for this one, however the
  # server came to return it. The change number is the whole identity of the
  # match, so a wrong one is an unreadable record rather than a merge.
  reset_fakes
  FM_FAKE_GERRIT_STATUS=MERGED
  FM_FAKE_GERRIT_CHANGE=4203
  FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/feat-dgerritunknown "$url")"
  out=$(run_crew_state "$d" feat-dgerritunknown)
  assert_contains "$out" "run passed: PR state unknown (unreadable)" "mismatched Gerrit record is honest unknown"
  assert_not_contains "$out" "PR merged" "another change's merged record must not report merged"
  pass "terminal passed run handles an unreadable or mismatched Gerrit read"
}

test_terminal_failed() {
  reset_fakes
  local d; d=$(new_case failed)
  make_repo_on_branch "$d/wt" fm/feat-e
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-e.meta" "window=fm:fm-feat-e" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_failed fm/feat-e)"
  FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/status: completed/status: failed}
  local out; out=$(run_crew_state "$d" feat-e)
  assert_contains "$out" "state: failed" "failed run -> failed"
  assert_contains "$out" "source: run-step" "failed -> run-step source"
  pass "terminal failed run is authoritative"
}

test_terminal_failed_ci_orphan_after_green_reads_done() {
  reset_fakes
  local d; d=$(new_case failed-ci-orphan)
  make_repo_on_branch "$d/wt" fm/feat-ci-orphan
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ci-orphan.meta" "window=fm:fm-feat-ci-orphan" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan fm/feat-ci-orphan)"
  FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed
daemon shutting down"
  local out; out=$(run_crew_state "$d" feat-ci-orphan)
  assert_contains "$out" "state: done" "orphaned ci monitor after green must read done, not failed"
  assert_contains "$out" "source: run-step" "reclassified held run stays run-step sourced"
  assert_contains "$out" "https://github.com/o/r/pull/203" "PR URL surfaced from the run"
  assert_not_contains "$out" "state: failed" "monitor death must not read as a failed run"
  pass "orphaned ci monitor after green reads as held-for-merge done"
}

test_terminal_failed_ci_orphan_status_only_reads_done() {
  reset_fakes
  local d; d=$(new_case failed-ci-orphan-status-only)
  make_repo_on_branch "$d/wt" fm/feat-ci-orphan2
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ci-orphan2.meta" "window=fm:fm-feat-ci-orphan2" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan_status_only fm/feat-ci-orphan2)"
  FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed
daemon shutting down"
  local out; out=$(run_crew_state "$d" feat-ci-orphan2)
  assert_contains "$out" "state: done" "status-only failed orphaned monitor after green reads done"
  assert_contains "$out" "https://github.com/o/r/pull/203" "PR URL surfaced from the run"
  pass "status-only failed orphaned ci monitor after green reads done"
}

test_terminal_failed_ci_genuine_red_stays_failed() {
  reset_fakes
  local d; d=$(new_case failed-ci-genuine-red)
  make_repo_on_branch "$d/wt" fm/feat-ci-red
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ci-red.meta" "window=fm:fm-feat-ci-red" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan fm/feat-ci-red)"
  FM_FAKE_CI_LOGS="CI checks running
checks failed: 1 of 2 checks red
daemon shutting down"
  local out; out=$(run_crew_state "$d" feat-ci-red)
  assert_contains "$out" "state: failed" "a genuinely red check keeps the run failed"
  assert_not_contains "$out" "state: done" "genuine CI failure must not reclassify to done"
  pass "genuinely failing CI keeps the failed verdict"
}

test_terminal_failed_ci_orphan_second_failed_step_stays_failed() {
  reset_fakes
  local d; d=$(new_case failed-ci-second-failure)
  make_repo_on_branch "$d/wt" fm/feat-ci-2fail
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ci-2fail.meta" "window=fm:fm-feat-ci-2fail" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan_second_failure fm/feat-ci-2fail)"
  FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed
daemon shutting down"
  local out; out=$(run_crew_state "$d" feat-ci-2fail)
  assert_contains "$out" "state: failed" "a second failed step keeps the run failed"
  assert_not_contains "$out" "state: done" "a second failed step must not reclassify to done"
  pass "a second failed step disqualifies the orphaned-monitor reclassification"
}

# (e) cross-branch attribution: `axi status` returns ANOTHER branch's run (the
# routine case once more than one crew validates the same underlying repo
# concurrently - they share ONE no-mistakes repo registration), so the helper
# falls back to the real top-level `no-mistakes runs` listing to learn whether
# THIS branch has an active run of its own. Regression coverage for the
# 2026-07-02 herdr incident: the old fallback shelled out to `no-mistakes axi`
# (bare) expecting a `runs[N]{...}:` TOON table that the real CLI never emits
# (verified against the installed v1.32.2 - the `axi` surface has no
# runs-listing subcommand at all), so attribution silently failed every time
# the repo-wide answer was not this crew's own branch.
test_cross_branch_attribution_via_runs_list() {
  reset_fakes
  local d short; d=$(new_case crossbranch)
  make_repo_on_branch "$d/wt" fm/feat-f
  short=$(git -C "$d/wt" rev-parse --short=7 HEAD)
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-f.meta" "window=fm:fm-feat-f" "worktree=$d/wt" "kind=ship"
  # The repo-wide active/most-recent run belongs to a different crew's branch.
  FM_FAKE_AXI_STATUS="$(run_running fm/other-crew)"
  # Real `no-mistakes runs` shape: plain text, newest-first, no run id, no
  # quoting - "<status> <branch> <short-sha> <date> [<pr-url>]".
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  running    fm/other-crew aaaaaaa  2026-07-02 22:10
  running    fm/feat-f ${short}  2026-07-02 22:05
EOF
)"
  local out; out=$(run_crew_state "$d" feat-f)
  assert_contains "$out" "state: working" "this branch's own run attributed via the runs list"
  assert_contains "$out" "source: run-step" "runs-list-resolved run -> run-step source"
  pass "cross-branch run is attributed via the real runs list"
}

# The runs list is newest-first; a branch with an OLDER completed run must not
# shadow its own newer active one - the first (topmost) matching row wins.
test_coarse_socket_refusal_reports_blocked() {
  reset_fakes
  local d short; d=$(new_case coarse-socket-refused)
  make_repo_on_branch "$d/wt" fm/feat-coarse-down
  short=$(git -C "$d/wt" rev-parse --short=7 HEAD)
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-coarse-down.meta" "window=fm:fm-feat-coarse-down" "worktree=$d/wt" "kind=ship"
  printf 'blocked: no-mistakes daemon connection refused\n' > "$d/state/feat-coarse-down.status"
  FM_FAKE_AXI_STATUS="$(run_running fm/other-crew)"
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  running    fm/other-crew aaaaaaa  2026-07-02 22:10
  running    fm/feat-coarse-down ${short}  2026-07-02 22:05
EOF
)"
  local out; out=$(run_crew_state "$d" feat-coarse-down)
  assert_contains "$out" "state: blocked" "socket refusal outranks a coarse active record"
  assert_contains "$out" "source: status-log" "coarse socket refusal remains status-log evidence"
  assert_not_contains "$out" "state: working" "coarse active record cannot suppress socket refusal"
  pass "socket refusal over a coarse active run reports blocked"
}

# The coarse fallback has no steps table and no ci log, so the 2026-09-05
# orphaned-monitor shape (every substantive step completed, only the ci
# monitor failed after the daemon restarted under its merge poll) cannot be
# recognized there. With the daemon provably down, that terminal failed
# record is unverified evidence from a dead instrument and must read unknown,
# never failed - the fleet rule from #3785. The fallback is reached while the
# daemon is answering for another branch, so the probe proves the daemon
# went down after that answer (a flapping daemon under incident load) - the
# two calls are separate socket connections. With the daemon up, the same
# record keeps its failure verdict.
test_coarse_failed_ledger_with_daemon_down_reports_unknown() {
  reset_fakes
  local d short; d=$(new_case coarse-daemon-down-failed)
  make_repo_on_branch "$d/wt" fm/feat-coarsedown
  short=$(git -C "$d/wt" rev-parse --short=7 HEAD)
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-coarsedown.meta" "window=fm:fm-feat-coarsedown" "worktree=$d/wt" "kind=ship"
  # The primary `axi status` call answers (another crew's run - the shared
  # daemon serves the whole repo), so attribution falls to the coarse runs
  # ledger, whose newest row for this branch is terminal failed at this
  # worktree's own head.
  FM_FAKE_AXI_STATUS="$(run_running fm/other-crew)"
  FM_FAKE_RUNS_LIST="  failed     fm/feat-coarsedown ${short}  2026-09-05 21:00"
  FM_FAKE_DAEMON_DOWN=1
  local out; out=$(run_crew_state "$d" feat-coarsedown)
  assert_contains "$out" "state: unknown" "daemon down + failed ledger record -> unknown"
  assert_contains "$out" "no-mistakes daemon unreachable; last ledger record failed - unverified" \
    "the unverified detail names the dead instrument"
  assert_not_contains "$out" "state: failed" "an instrument failure never reads as work failure"
  assert_contains "$out" "source: run-step" "the ledger row is still this branch's attributed run"

  # Daemon provably up again: the same row stays a failure.
  FM_FAKE_DAEMON_DOWN=0
  out=$(run_crew_state "$d" feat-coarsedown)
  assert_contains "$out" "state: failed" "daemon up keeps the failed verdict over the failed record"
  assert_not_contains "$out" "unverified" "no unverified qualifier while the daemon answers"
  pass "failed ledger record reads unknown only when the daemon is provably down"
}

test_cross_branch_attribution_picks_most_recent_row() {
  reset_fakes
  local d short; d=$(new_case crossbranch-mostrecent)
  make_repo_on_branch "$d/wt" fm/feat-fq
  short=$(git -C "$d/wt" rev-parse --short=7 HEAD)
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-fq.meta" "window=fm:fm-feat-fq" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_running fm/other-crew)"
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  running    fm/other-crew aaaaaaa  2026-07-02 22:10
  running    fm/feat-fq ${short}  2026-07-02 21:50
  completed  fm/feat-fq bbbbbbb  2026-07-02 20:00  https://github.com/o/r/pull/1
EOF
)"
  local out; out=$(run_crew_state "$d" feat-fq)
  assert_contains "$out" "state: working" "most recent (running) row wins over an older completed row"
  assert_contains "$out" "source: run-step" "most-recent-row resolution -> run-step source"
  pass "cross-branch attribution picks the branch's most recent row"
}

# The plain ledger is ordered by creation time, not the time a status changed.
# A newer failure must not be hidden by an older live run, even when both heads
# bind to the worktree. These legacy CLI cases lack the AXI identity table.
test_terminal_run_keeps_newer_failure_over_live_sibling() {
  reset_fakes
  local d base_head live_head short_base short_live out
  d=$(new_case live-beats-corpse)
  make_repo_on_branch "$d/wt" fm/feat-corpse
  base_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" commit -q --allow-empty -m 'live run advanced the tip'
  live_head=$(git -C "$d/wt" rev-parse HEAD)
  # Worktree stays at the commit the dead run recorded; the live run is ahead.
  git -C "$d/wt" reset -q --hard "$base_head"
  short_base=$(git -C "$d/wt" rev-parse --short=7 "$base_head")
  short_live=$(git -C "$d/wt" rev-parse --short=7 "$live_head")
  [ "$short_base" != "$short_live" ] || fail "live run head did not advance past the worktree"
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/corpse.meta" "window=fm:fm-corpse" "worktree=$d/wt" "kind=ship"
  # The newest run failed at this worktree's own commit.
  FM_FAKE_RUN_HEAD="$base_head"
  FM_FAKE_AXI_STATUS="$(run_failed fm/feat-corpse)"
  # The older live run may have advanced its tip, but it did not replace this run.
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  failed     fm/feat-corpse ${short_base}  2026-08-05 11:20
  running    fm/feat-corpse ${short_live}  2026-08-05 10:05
EOF
)"
  out=$(run_crew_state "$d" corpse)
  assert_contains "$out" "state: failed" "the newer failure remains authoritative beside an older live run"
  assert_contains "$out" "source: run-step" "the newer failure keeps its run-step verdict"
  pass "a newer failure is not hidden by a live sibling"
}

# The same creation-order rule on the runs-list path itself: `axi status` answers for
# another crew's branch, and this branch's newest row is terminal while an older
# row is still live.
test_runs_list_newer_failure_outranks_older_live_row() {
  reset_fakes
  local d base_head live_head short_base short_live out
  d=$(new_case live-row-beats-terminal-row)
  make_repo_on_branch "$d/wt" fm/feat-liverow
  base_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" commit -q --allow-empty -m 'live run advanced the tip'
  live_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" reset -q --hard "$base_head"
  short_base=$(git -C "$d/wt" rev-parse --short=7 "$base_head")
  short_live=$(git -C "$d/wt" rev-parse --short=7 "$live_head")
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/liverow.meta" "window=fm:fm-liverow" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_running fm/other-crew)"
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  running    fm/other-crew aaaaaaa  2026-08-05 11:30
  failed     fm/feat-liverow ${short_base}  2026-08-05 11:20
  running    fm/feat-liverow ${short_live}  2026-08-05 10:05
EOF
)"
  out=$(run_crew_state "$d" liverow)
  assert_contains "$out" "state: failed" "the newest terminal row must not lose to an older live row"
  pass "runs-list selection keeps the newer failure over an older live row"
}

# An unfetched head on the older live row does not change creation order.
# Exact-head compatibility of the newer terminal row is not supersession proof.
test_unfetched_older_live_sibling_does_not_hide_failure() {
  reset_fakes
  local d base_head short_base unfetched out
  d=$(new_case unfetched-live-sibling)
  make_repo_on_branch "$d/wt" fm/feat-unfetched
  base_head=$(git -C "$d/wt" rev-parse HEAD)
  short_base=$(git -C "$d/wt" rev-parse --short=7 "$base_head")
  unfetched=0123abc
  git -C "$d/wt" rev-parse --verify --quiet "${unfetched}^{commit}" >/dev/null 2>&1 \
    && fail "the unfetched head must not resolve in the task copy"
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/unfetched.meta" "window=fm:fm-unfetched" "worktree=$d/wt" "kind=ship"
  FM_FAKE_RUN_HEAD="$base_head"
  FM_FAKE_AXI_STATUS="$(run_failed fm/feat-unfetched)"
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  failed     fm/feat-unfetched ${short_base}  2026-08-05 11:20
  running    fm/feat-unfetched ${unfetched}  2026-08-05 10:05
EOF
)"
  out=$(run_crew_state "$d" unfetched)
  assert_contains "$out" "state: failed" "an older unfetched live head must not hide the newer failure"
  pass "an older unfetched live sibling does not hide a newer failure"
}

# The preference must not widen: candidates of the SAME liveness class keep the
# listing's existing newest-first precedence, so two terminal rows still resolve
# to the newer one rather than to whichever the scan happens to reach last.
test_only_terminal_rows_keep_newest_first_precedence() {
  reset_fakes
  local d base_head older_head short_base short_older out
  d=$(new_case only-terminal-rows)
  make_repo_on_branch "$d/wt" fm/feat-allterminal
  base_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" commit -q --allow-empty -m 'an earlier terminal run advanced the tip'
  older_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" reset -q --hard "$base_head"
  short_base=$(git -C "$d/wt" rev-parse --short=7 "$base_head")
  short_older=$(git -C "$d/wt" rev-parse --short=7 "$older_head")
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/allterminal.meta" "window=fm:fm-allterminal" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_running fm/other-crew)"
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  running    fm/other-crew aaaaaaa  2026-08-05 11:30
  cancelled  fm/feat-allterminal ${short_base}  2026-08-05 11:20
  completed  fm/feat-allterminal ${short_older}  2026-08-05 10:05
EOF
)"
  out=$(run_crew_state "$d" allterminal)
  assert_contains "$out" "state: unknown" "the newest cancelled row wins without inventing a verdict"
  assert_contains "$out" "run cancelled" "the newer cancelled row, not the older completed one"
  pass "two terminal rows keep the existing newest-first precedence"
}

# An unclassifiable status word keeps the ledger's own newest-first precedence:
# the creation-order preference must preserve a status whose liveness is
# unknown, so an unexpected newest row is answered as-is instead of being
# displaced by an older running row and reported as working.
test_unknown_status_row_keeps_newest_first_precedence() {
  reset_fakes
  local d base_head live_head short_base short_live out
  d=$(new_case unknown-status-row)
  make_repo_on_branch "$d/wt" fm/feat-unknownrow
  base_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" commit -q --allow-empty -m 'an older run advanced the tip'
  live_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" reset -q --hard "$base_head"
  short_base=$(git -C "$d/wt" rev-parse --short=7 "$base_head")
  short_live=$(git -C "$d/wt" rev-parse --short=7 "$live_head")
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/unknownrow.meta" "window=fm:fm-unknownrow" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_running fm/other-crew)"
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  running    fm/other-crew aaaaaaa  2026-08-05 11:30
  quarantined fm/feat-unknownrow ${short_base}  2026-08-05 11:20
  running    fm/feat-unknownrow ${short_live}  2026-08-05 10:05
EOF
)"
  out=$(run_crew_state "$d" unknownrow)
  assert_contains "$out" "runs list status: quarantined" "the newest row's unclassifiable status is answered as-is"
  assert_not_contains "$out" "state: working" "an older live row must not displace an unclassifiable newer row"
  pass "an unclassifiable status row keeps the ledger's newest-first precedence"
}

# The other half of the no-widening criterion: a terminal `axi status` run with
# no live sibling on this worktree keeps reporting its own terminal outcome, in
# full run-step detail rather than degraded to the coarse listing.
test_terminal_run_without_live_sibling_is_unchanged() {
  reset_fakes
  local d base_head other_head short_base short_other out
  d=$(new_case terminal-no-live-sibling)
  make_repo_on_branch "$d/wt" fm/feat-nosibling
  base_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" commit -q --allow-empty -m 'a second terminal run advanced the tip'
  other_head=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" reset -q --hard "$base_head"
  short_base=$(git -C "$d/wt" rev-parse --short=7 "$base_head")
  short_other=$(git -C "$d/wt" rev-parse --short=7 "$other_head")
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/nosibling.meta" "window=fm:fm-nosibling" "worktree=$d/wt" "kind=ship"
  FM_FAKE_RUN_HEAD="$base_head"
  FM_FAKE_AXI_STATUS="$(run_failed fm/feat-nosibling)"
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  failed     fm/feat-nosibling ${short_base}  2026-08-05 11:20
  completed  fm/feat-nosibling ${short_other}  2026-08-05 10:05
EOF
)"
  out=$(run_crew_state "$d" nosibling)
  assert_contains "$out" "state: failed" "a terminal run with no live sibling still reports its outcome"
  assert_contains "$out" "source: run-step" "terminal outcome stays an attributed run-step verdict"
  assert_contains "$out" "run failed" "the full axi-status detail is kept, not degraded to the listing"
  pass "a terminal run with no live sibling is unchanged"
}

test_coarse_run_does_not_probe_other_branch_ci_log_for_ready_status() {
  reset_fakes
  local d short; d=$(new_case coarse-ready-other-log)
  make_repo_on_branch "$d/wt" fm/feat-coarseready
  short=$(git -C "$d/wt" rev-parse --short=7 HEAD)
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-coarseready.meta" "window=fm:fm-feat-coarseready" "worktree=$d/wt" "kind=ship"
  printf 'done: PR https://github.com/o/r/pull/4 checks green\n' > "$d/state/feat-coarseready.status"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/other-crew)"
  FM_FAKE_RUNS_LIST="$(cat <<EOF
  running    fm/other-crew aaaaaaa  2026-07-02 22:10
  running    fm/feat-coarseready ${short}  2026-07-02 22:05
EOF
)"
  FM_FAKE_CI_LOGS="CI checks running, waiting for results..."
  local out; out=$(run_crew_state "$d" feat-coarseready)
  assert_contains "$out" "state: done" "coarse ready status -> done"
  assert_contains "$out" "source: status-log" "coarse ready status remains status-log sourced"
  assert_not_contains "$out" "state: working" "coarse ready status must not be suppressed by another branch log"
  pass "coarse run does not probe another branch's ci log"
}

# A different-branch run with NO matching runs-list row must NOT be
# misattributed, and must not be treated as a false "working" verdict either.
test_other_branch_run_ignored() {
  reset_fakes
  local d; d=$(new_case otherbranch)
  make_repo_on_branch "$d/wt" fm/feat-g
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-g.meta" "window=fm:fm-feat-g" "worktree=$d/wt" "kind=ship" "mode=direct-PR" "harness=claude"
  printf 'done: PR https://example.test/o/r/pull/1 implemented\n' > "$d/state/feat-g.status"
  FM_FAKE_AXI_STATUS="$(run_running fm/some-other)"
  FM_FAKE_RUNS_LIST="$(cat <<'EOF'
  running    fm/some-other aaaaaaa  2026-07-02 22:10
EOF
)"
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" feat-g
  local out; out=$(run_crew_state "$d" feat-g)
  assert_not_contains "$out" "source: run-step" "another branch's run not misattributed"
  assert_contains "$out" "source: status-log" "no own run -> falls back to status-log"
  assert_contains "$out" "state: done" "falls back to the log verb"
  pass "another branch's run is ignored, falls back"
}

# A ship done: whose named head lives only in the disposable copy is not
# current-state done (issue 4768). The worker's claim stays a blocked
# preservation failure rather than finished-and-safe.
test_unpushed_ship_done_is_blocked() {
  reset_fakes
  local d sha out
  d=$(new_case unpushed-done)
  make_repo_on_branch "$d/wt" fm/unpushed
  git -C "$d/wt" commit -q --allow-empty -m 'fix only in the worktree'
  sha=$(git -C "$d/wt" rev-parse HEAD)
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/unpushed.meta" \
    "window=fm:fm-unpushed" "worktree=$d/wt" "project=$d/wt" \
    "kind=ship" "mode=no-mistakes" "harness=claude"
  printf 'done: PR https://example.test/o/r/pull/9 checks green\n' \
    > "$d/state/unpushed.status"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" unpushed
  out=$(run_crew_state "$d" unpushed)
  assert_contains "$out" "state: blocked" "unpushed ship done: must not read as done"
  assert_contains "$out" "source: status-log" "preservation refusal stays status-log sourced"
  assert_contains "$out" "named head $sha is unreachable outside the worker copy" \
    "refusal must name the unpushed head"
  assert_not_contains "$out" "state: done" "unpushed ship done: must not remain done"
  local gen
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" unpushed)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" unpushed busy --gen "$gen" \
    --source claude-hook --event user-prompt-submit
  printf 'done [at=%s]: PR https://example.test/o/r/pull/9 checks green\n' \
    "$(($(date +%s) + 30))" > "$d/state/unpushed.status"
  out=$(run_crew_state "$d" unpushed)
  assert_contains "$out" "state: blocked" "a newer done claim cannot bypass preservation over a busy hook"
  assert_contains "$out" "named head $sha is unreachable outside the worker copy" "busy reconciliation names the unpublished head"
  git -C "$d/wt" update-ref refs/remotes/origin/fm/unpushed "$sha"
  out=$(run_crew_state "$d" unpushed)
  assert_contains "$out" "state: done" "a preserved head can finish over an older busy hook"
  assert_contains "$out" "busy hook older than status" "accepted completion retains ordering evidence"
  pass "unpushed ship done: is current-state blocked"
}

# Fleet snapshot hands crew-state a captured meta copy outside state/. The
# poll's merge marker stays in the live state dir, so a squash-merged PR whose
# branch fleet sync pruned still reads done there.
test_merged_pr_reads_done_under_captured_meta() {
  reset_fakes
  local d out
  d=$(new_case merged-captured)
  make_repo_on_branch "$d/wt" fm/merged
  git -C "$d/wt" commit -q --allow-empty -m 'squash-merged fix, branch pruned'
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/merged.meta" \
    "window=fm:fm-merged" "worktree=$d/wt" "project=$d/wt" \
    "kind=ship" "mode=direct-PR" "harness=claude" "pr=https://github.com/o/r/pull/7"
  printf '%s\n' fm-pr-poll-merge-notified-v1 github github.com o/r 7 \
    > "$d/state/merged.pr-poll-merge-notified"
  chmod 600 "$d/state/merged.pr-poll-merge-notified"
  printf 'done: PR https://github.com/o/r/pull/7\n' > "$d/state/merged.status"
  mkdir -p "$d/captured"
  cp "$d/state/merged.meta" "$d/captured/merged.meta"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" merged
  out=$(FM_CREW_STATE_META_OVERRIDE="$d/captured/merged.meta" run_crew_state "$d" merged)
  assert_contains "$out" "state: done" "recorded merged PR must read done under a captured meta"
  assert_not_contains "$out" "state: blocked" "merge marker must be read from the live state dir"
  pass "recorded merged PR reads done under the fleet snapshot's captured meta"
}

test_no_mistakes_done_without_pr_url_reads_blocked() {
  reset_fakes
  local d out
  d=$(new_case preval-done)
  make_repo_on_branch "$d/wt" fm/preval
  git -C "$d/wt" commit -q --allow-empty -m 'fix only in the worktree'
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/preval.meta" \
    "window=fm:fm-preval" "worktree=$d/wt" "project=$d/wt" \
    "kind=ship" "mode=no-mistakes" "harness=claude"
  printf 'done: implementation complete\n' > "$d/state/preval.status"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" preval
  out=$(run_crew_state "$d" preval)
  assert_contains "$out" "state: blocked" "no-mistakes done: without a PR URL reads blocked"
  assert_contains "$out" "no PR link yet" "the refusal says the PR link is missing"
  pass "no-mistakes done: without a PR URL reads current-state blocked"
}

test_moved_remote_branch_without_named_head_is_blocked() {
  reset_fakes
  local d main_sha fix_sha out
  d=$(new_case moved-branch)
  make_repo_on_branch "$d/wt" fm/moved
  main_sha=$(git -C "$d/wt" rev-parse refs/remotes/origin/main)
  git -C "$d/wt" commit -q --allow-empty -m 'the actual fix'
  fix_sha=$(git -C "$d/wt" rev-parse HEAD)
  git -C "$d/wt" update-ref refs/remotes/origin/fm/moved "$main_sha"
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/moved.meta" \
    "window=fm:fm-moved" "worktree=$d/wt" "project=$d/wt" \
    "kind=ship" "mode=direct-PR" "harness=claude"
  printf 'done: PR https://example.test/o/r/pull/8\n' > "$d/state/moved.status"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" moved
  out=$(run_crew_state "$d" moved)
  assert_contains "$out" "state: blocked" "a moved remote branch must not count as preserved"
  assert_contains "$out" "named head $fix_sha is unreachable outside the worker copy" \
    "refusal must name the missing fix, not the moved branch"
  pass "moved remote branch without the named head is current-state blocked"
}

# (f2) an open permission dialog recorded by the Claude hook -> a named blocker
test_permission_prompt_reads_as_named_blocker() {
  reset_fakes
  local d; d=$(new_case permprompt)
  make_repo_on_branch "$d/wt" fm/feat-p
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-p.meta" "window=fm:fm-feat-p" "worktree=$d/wt" "kind=ship" "harness=claude"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=1
  local gen; gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" feat-p)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" feat-p busy --gen "$gen" \
    --source claude-hook --event user-prompt-submit
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" feat-p unknown --gen "$gen" \
    --source claude-hook --event permission-prompt
  local out; out=$(run_crew_state "$d" feat-p)
  assert_contains "$out" "state: blocked" "an open permission dialog is a blocker, not unknown"
  assert_contains "$out" "stopped at a permission prompt since" "the blocker names the dialog and when it opened"
  assert_contains "$out" "still open, or denied and waiting for instructions" \
    "the blocker covers a denied dialog, which fires no hook"
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" feat-p busy --gen "$gen" \
    --source claude-hook --event post-tool-use --only-if-event permission-prompt
  out=$(run_crew_state "$d" feat-p)
  assert_contains "$out" "state: working" "an answered dialog returns to working"
  pass "an open permission dialog reads as a named blocker and clears once answered"
}

# (f) no run for this crew + a busy pane -> working via pane
test_no_run_busy_pane() {
  reset_fakes
  local d; d=$(new_case busy)
  make_repo_on_branch "$d/wt" fm/feat-h
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-h.meta" "window=fm:fm-feat-h" "worktree=$d/wt" "kind=ship" "harness=claude"
  # No matching run anywhere. The busy verdict comes from the crew's own
  # semantic lifecycle record (bin/fm-busy-lib.sh), not from rendered text.
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=1
  local gen; gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" feat-h)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" feat-h busy --gen "$gen" \
    --source claude-hook --event user-prompt-submit
  local out; out=$(run_crew_state "$d" feat-h)
  assert_contains "$out" "state: working" "busy record -> working"
  assert_contains "$out" "source: pane" "busy record -> pane source"
  assert_contains "$out" "claude-hook" "the working verdict names its semantic source"
  pass "no run + a busy semantic record reads working, attributed to its source"
}

# A launch pinned at the fm-spawn seed (no hook has posted yet) whose pane
# renders a recognized interactive prompt must read unknown, never working -
# this is the load-bearing link the launch-prompt backstop depends on:
# fm-watch.sh's pause_state_class absorbs a stale pane as "provably working"
# whenever THIS script reports `state: working · source: pane`, so if this
# authoritative read still said working, the watcher would silently swallow
# the wake even though bin/fm-busy-lib.sh's own classifier had already flipped
# to unknown launch-prompt. crew_busy_verdict must therefore capture a real
# tail for every harness, not only grok, so the backstop's own tail-based
# check ever runs here at all.
test_no_run_launch_prompt_parked_is_not_working() {
  reset_fakes
  local d; d=$(new_case launch-prompt)
  make_repo_on_branch "$d/wt" fm/feat-lp
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-lp.meta" "window=fm:fm-feat-lp" "worktree=$d/wt" "kind=ship" "harness=claude"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=1
  FM_FAKE_BUSY_TEXT='Quick safety check: Is this a project you created or one you trust? ...
> No, exit
  Yes, I trust this folder
Enter to confirm . Esc to cancel'
  export FM_FAKE_BUSY_TEXT
  # arm only, never apply: the launch turn has never advanced past the seed
  # fm-spawn.sh writes at spawn time.
  "$ROOT/bin/fm-busy-event.sh" arm "$d/state" feat-lp >/dev/null
  local out; out=$(run_crew_state "$d" feat-lp)
  assert_not_contains "$out" "state: working" "a launch parked on its trust dialog must never read working"
  assert_contains "$out" "state: unknown" "a parked launch reads unknown, not busy or idle"
  assert_contains "$out" "launch-prompt" "the unknown verdict names the launch-prompt backstop as its source"
  pass "a launch parked on a recognized interactive prompt never reads working, closing the absorb path a stale watcher poll depends on"
}

# A converted adapter must NOT read working from rendered footer text: the
# redesign removed that dependency, so a pane painting "esc to interrupt" with
# no semantic record is unknown, never working and never silently idle.
test_no_run_footer_text_alone_is_not_working() {
  reset_fakes
  local d; d=$(new_case busy-footer-only)
  make_repo_on_branch "$d/wt" fm/feat-h2
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-h2.meta" "window=fm:fm-feat-h2" "worktree=$d/wt" "kind=ship" "harness=claude"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=1
  printf 'done: stale completion event\n' > "$d/state/feat-h2.status"
  local out; out=$(run_crew_state "$d" feat-h2)
  assert_not_contains "$out" "state: working" "a footer alone must not read working for a converted adapter"
  assert_contains "$out" "state: unknown" "no semantic record -> unknown"
  assert_not_contains "$out" "source: status-log" "unknown semantic state must not fall through to a stale log"
  pass "a converted adapter never reads working from rendered footer text"
}

# Grok keeps its isolated temporary rendered-tail fallback until its structured
# lifecycle is live-verified, so a grok crew still reads working from its own
# verified signature.
test_no_run_grok_uses_isolated_fallback() {
  reset_fakes
  local d; d=$(new_case busy-grok)
  make_repo_on_branch "$d/wt" fm/feat-h3
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-h3.meta" "window=fm:fm-feat-h3" "worktree=$d/wt" "kind=ship" "harness=grok"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=1
  FM_FAKE_BUSY_TEXT='Ctrl+c:cancel'
  export FM_FAKE_BUSY_TEXT
  local out; out=$(run_crew_state "$d" feat-h3)
  assert_contains "$out" "state: working" "grok busy tail -> working"
  assert_contains "$out" "grok-regex" "the grok verdict names its isolated fallback source"
  pass "grok still reads working through its isolated rendered-tail fallback"
}

test_untimed_busy_pane_conflicts_with_pause() {
  reset_fakes
  local d out; d=$(new_case busy-grok-paused)
  make_repo_on_branch "$d/wt" fm/feat-h4
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-h4.meta" "window=fm:fm-feat-h4" "worktree=$d/wt" "kind=ship" "harness=grok"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=1
  FM_FAKE_BUSY_TEXT='Ctrl+c:cancel'
  export FM_FAKE_BUSY_TEXT
  printf 'paused [at=%s]: waiting on CI\n' "$(date +%s)" > "$d/state/feat-h4.status"
  out=$(run_crew_state "$d" feat-h4)
  assert_contains "$out" "state: conflict" "an untimed busy pane cannot order a stamped pause"
  assert_contains "$out" "status-log says paused; pane says busy" "the conflict names both sources"
  printf 'blocked [at=%s]: stuck\n' "$(date +%s)" > "$d/state/feat-h4.status"
  out=$(run_crew_state "$d" feat-h4)
  assert_contains "$out" "state: conflict" "an untimed busy pane still contradicts a blocked declaration"
  fm_write_meta "$d/state/feat-h4.meta" "window=fm:fm-feat-h4" "worktree=$d/wt" "project=sample" "kind=scout" "harness=grok"
  mkdir -p "$d/data/feat-h4"
  printf 'finished report\n' > "$d/data/feat-h4/report.md"
  printf 'paused [at=%s]: finished\n' "$(date +%s)" > "$d/state/feat-h4.status"
  out=$(FM_HOME="$d" run_crew_state "$d" feat-h4)
  assert_contains "$out" "state: done" "finished scout evidence survives an untimed busy pane"
  pass "untimed busy conflicts with pauses except evidenced scout completion"
}

# A worker resumed by its captain's reply goes busy after its unkeyed pause. The
# strictly newer busy hook reads working, so the quiet worker keeps absorbing
# routine wakes; a keyed declaration or a blocked line stays a conflict.
test_resumed_worker_after_unkeyed_pause_reads_working() {
  reset_fakes
  local d out gen now
  d=$(new_case resumed-pause)
  make_repo_on_branch "$d/wt" fm/resumed
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/resumed.meta" "window=fm:fm-resumed" "worktree=$d/wt" "project=$d/wt" \
    "kind=ship" "mode=no-mistakes" "harness=claude"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_BUSY=0
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" resumed)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" resumed busy --gen "$gen" \
    --source claude-hook --event user-prompt-submit
  now=$(date +%s)
  printf 'paused [at=%s]: waiting on CI\n' "$((now - 60))" > "$d/state/resumed.status"
  out=$(run_crew_state "$d" resumed)
  assert_contains "$out" "state: working" "a busy hook newer than an unkeyed pause reads working"
  assert_contains "$out" "resumed after status-log paused" "the working read keeps the pause as a note"
  printf 'paused [at=%s]: waiting on CI\n' "$((now + 60))" > "$d/state/resumed.status"
  out=$(run_crew_state "$d" resumed)
  assert_not_contains "$out" "state: working" "a pause newer than the busy hook is not overridden"
  printf 'paused [at=%s] [key=wait-ci]: waiting on CI\n' "$((now - 60))" > "$d/state/resumed.status"
  out=$(run_crew_state "$d" resumed)
  assert_contains "$out" "state: conflict" "a keyed pause still conflicts with a newer busy hook"
  printf 'blocked [at=%s] [key=stuck]: stuck\n' "$((now - 60))" > "$d/state/resumed.status"
  out=$(run_crew_state "$d" resumed)
  assert_contains "$out" "state: conflict" "a keyed blocked line still conflicts with a newer busy hook"
  printf 'needs-decision [at=%s] [key=pick]: pick one\n' "$((now - 60))" > "$d/state/resumed.status"
  out=$(run_crew_state "$d" resumed)
  assert_contains "$out" "state: conflict" "a keyed needs-decision line still conflicts with a newer busy hook"
  pass "a resumed worker reads working after an unkeyed pause; keyed declarations still conflict"
}

test_no_run_herdr_unknown_uses_backend_capture() {
  command -v jq >/dev/null 2>&1 || { pass "herdr pane fallback skipped without jq"; return; }
  reset_fakes
  local d; d=$(new_case herdr-busy)
  make_repo_on_branch "$d/wt" fm/feat-herdr
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-herdr.meta" "window=default:w1:p2" "worktree=$d/wt" "kind=ship" \
    "backend=herdr" "harness=claude"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_TMUX_MISSING=1
  FM_FAKE_HERDR_BUSY=1
  FM_FAKE_HERDR_AGENT_STATUS=working
  local out; out=$(run_crew_state "$d" feat-herdr)
  assert_contains "$out" "state: working" "herdr native busy -> working"
  assert_contains "$out" "source: pane" "herdr native busy -> pane source"
  assert_contains "$out" "herdr-native" "the herdr verdict names its native source"
  pass "herdr's native busy verdict reads working with no record present"
}

# Regression (2026-09 G7 stale-claim incident): a herdr CLI that errors or
# stalls under load made pane_readable's capture fail, and the fallback read
# that single failure as "backend target gone" - text the stale sweep matches
# as positive death - so a busy box briefly scored dozens of live claims dead.
# The reader must separate the two outcomes: only a successful herdr answer
# proving the pane absent may say gone; a CLI that failed to answer is unknown
# and unreachable, never death.
test_no_run_herdr_cli_failure_reads_unreachable_not_gone() {
  command -v jq >/dev/null 2>&1 || { pass "herdr cli-failure fallback skipped without jq"; return; }
  reset_fakes
  local d; d=$(new_case herdr-cli-dead)
  make_repo_on_branch "$d/wt" fm/feat-herdr-cli
  make_fakebin "$d" >/dev/null
  # A herdr whose server is up but whose endpoint calls cannot answer at all:
  # every pane/agent invocation exits non-zero, the busiest-box form of a
  # stalled CLI (capture and pane get alike fail). `status` still answers so
  # the reader probes the endpoint instead of waiting out a server start.
  cat > "$d/fakebin/herdr" <<'SH'
#!/usr/bin/env bash
set -u
[ "${1:-}" = status ] && { printf '{"server":{"running":true}}\n'; exit 0; }
exit 1
SH
  chmod +x "$d/fakebin/herdr"
  fm_write_meta "$d/state/feat-herdr-cli.meta" "window=default:w1:p2" "worktree=$d/wt" "kind=ship" \
    "backend=herdr" "harness=claude"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_TMUX_MISSING=1
  local out; out=$(run_crew_state "$d" feat-herdr-cli)
  assert_contains "$out" "state: unknown" "a failed herdr CLI must stay unknown"
  assert_contains "$out" "source: none" "a failed herdr CLI has no state source"
  assert_contains "$out" "backend unreachable" "a failed herdr CLI must read as unreachable, not gone"
  assert_not_contains "$out" "backend target gone" "a failed herdr CLI is not positive death evidence"
  pass "a herdr CLI that fails to answer reads unknown/unreachable, never gone"
}

# Decision follow-up (2026-09-05 review): an `alive` endpoint answer is
# authoritative even when the heavy scrollback read failed - the live state is
# classified by the normal flow, never discarded as unreachable.
test_no_run_herdr_alive_with_failed_read_stays_live() {
  command -v jq >/dev/null 2>&1 || { pass "herdr alive/read-fail test skipped without jq"; return; }
  reset_fakes
  local d; d=$(new_case herdr-alive-readfail)
  make_repo_on_branch "$d/wt" fm/feat-herdr-alive
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-herdr-alive.meta" "window=default:w1:p2" "worktree=$d/wt" "kind=ship" \
    "backend=herdr" "harness=claude"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_TMUX_MISSING=1
  # The 200-line scrollback read fails while the cheap pane get / agent get
  # pair answers: the pane is present and its agent is working.
  FM_FAKE_HERDR_READ_FAIL=1
  FM_FAKE_HERDR_AGENT_STATUS=working
  local out; out=$(run_crew_state "$d" feat-herdr-alive)
  assert_contains "$out" "state: working" "an alive endpoint with a failed scrollback read stays live"
  assert_not_contains "$out" "backend unreachable" "an authoritative alive answer is never unreachable"
  assert_not_contains "$out" "backend target gone" "an authoritative alive answer is never death"
  pass "an alive endpoint whose scrollback read failed stays working"
}

# Decision follow-up (2026-09-05 review): a husk pane (pane present,
# agent_not_found) is authoritative death evidence - it keeps the gone-class
# text so the stale sweep may still reclaim it, never unknown/unreachable.
test_no_run_herdr_husk_dead_still_reads_gone() {
  command -v jq >/dev/null 2>&1 || { pass "herdr husk test skipped without jq"; return; }
  reset_fakes
  local d; d=$(new_case herdr-husk-dead)
  make_repo_on_branch "$d/wt" fm/feat-herdr-husk
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-herdr-husk.meta" "window=default:w1:p2" "worktree=$d/wt" "kind=ship" \
    "backend=herdr" "harness=claude"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_TMUX_MISSING=1
  # The pane exists and answers pane get, but no agent is registered in it,
  # and the scrollback read fails besides.
  FM_FAKE_HERDR_READ_FAIL=1
  FM_FAKE_HERDR_HUSK=1
  local out; out=$(run_crew_state "$d" feat-herdr-husk)
  assert_contains "$out" "state: unknown" "a husk pane has no live current state"
  assert_contains "$out" "backend target gone" "a husk pane keeps its gone-class death evidence"
  assert_contains "$out" "agent gone, pane shell remains" "the husk verdict names what actually died"
  assert_not_contains "$out" "backend unreachable" "a husk pane is not an unreachable backend"
  pass "a husk pane (agent gone) still reads gone for reclaim"
}

# Regression (2026-07 herdr false-surface incident, now solved semantically):
# herdr's agent.get reports generation state ("working" only while the model is
# actively streaming - docs/herdr-backend.md "Busy state"), not "this crew's
# turn is still in progress". A crew blocked on its own long-running foreground
# `no-mistakes axi run` (no --yes; blocks until a gate or outcome) is not
# generating for that whole span, so agent.get reads idle. The crew's own
# semantic lifecycle record still says busy for the whole turn, and it outranks
# the narrower native verdict - so the crew is no longer misread as not-working.
test_no_run_herdr_idle_agent_status_outranked_by_record() {
  command -v jq >/dev/null 2>&1 || { pass "herdr idle corroboration skipped without jq"; return; }
  reset_fakes
  local d; d=$(new_case herdr-idle-busy-record)
  make_repo_on_branch "$d/wt" fm/feat-herdr-idle
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-herdr-idle.meta" "window=default:w1:p3" "worktree=$d/wt" "kind=ship" \
    "backend=herdr" "harness=claude"
  # No run attributable (mirrors a no-mistakes run-step lookup that found no
  # matching row within the configured runs-list window): the crew's semantic
  # busy state is the only remaining signal.
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_TMUX_MISSING=1
  FM_FAKE_HERDR_AGENT_STATUS=idle
  FM_FAKE_HERDR_BUSY=0
  local gen; gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" feat-herdr-idle)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" feat-herdr-idle busy --gen "$gen" \
    --source claude-hook --event user-prompt-submit
  local out; out=$(run_crew_state "$d" feat-herdr-idle)
  assert_contains "$out" "state: working" "a busy record with herdr idle agent_status -> working"
  assert_contains "$out" "claude-hook" "the record's source outranks herdr's narrower native verdict"
  pass "a mid-tool-call crew stays working because its record outranks herdr's generation state"
}

# The record must not mask a genuinely idle or human-blocked agent: an idle
# record with idle agent_status still reads not-busy.
test_no_run_herdr_idle_agent_status_and_idle_record_stays_idle() {
  command -v jq >/dev/null 2>&1 || { pass "herdr idle+idle-record skipped without jq"; return; }
  reset_fakes
  local d; d=$(new_case herdr-idle-idle-record)
  make_repo_on_branch "$d/wt" fm/feat-herdr-stopped
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-herdr-stopped.meta" "window=default:w1:p4" "worktree=$d/wt" "kind=ship" \
    "backend=herdr" "harness=claude"
  printf 'working: implementing\n' > "$d/state/feat-herdr-stopped.status"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_RUNS_LIST=""
  FM_FAKE_TMUX_MISSING=1
  FM_FAKE_HERDR_AGENT_STATUS=idle
  FM_FAKE_HERDR_BUSY=0
  local gen; gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" feat-herdr-stopped)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" feat-herdr-stopped idle --gen "$gen" \
    --source claude-hook --event stop
  local out; out=$(run_crew_state "$d" feat-herdr-stopped)
  assert_not_contains "$out" "source: pane" "an idle record must not read as busy"
  assert_contains "$out" "source: status-log" "an idle record falls to the status log"
  pass "an idle record with idle agent_status stays not-busy (no regression for a human-blocked agent)"
}

# (g) no run + idle pane -> the status-log verb, as-is
test_no_run_idle_pane_uses_log() {
  reset_fakes
  local d; d=$(new_case idle)
  make_repo_on_branch "$d/wt" fm/feat-i
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-i.meta" "window=fm:fm-feat-i" "worktree=$d/wt" "kind=ship" "harness=claude"
  printf 'needs-decision: which database?\n' > "$d/state/feat-i.status"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" feat-i
  local out; out=$(run_crew_state "$d" feat-i)
  assert_contains "$out" "state: parked" "needs-decision log -> parked"
  assert_contains "$out" "source: status-log" "idle pane -> status-log source"
  pass "no run + idle pane uses the status-log verb"
}

test_no_run_idle_pane_uses_keyed_log() {
  reset_fakes
  local d; d=$(new_case keyed-idle)
  make_repo_on_branch "$d/wt" fm/feat-keyed
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-keyed.meta" "window=fm:fm-feat-keyed" "worktree=$d/wt" "kind=ship" "harness=claude"
  printf 'needs-decision [key=q1]: which database?\n' > "$d/state/feat-keyed.status"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" feat-keyed
  local out; out=$(run_crew_state "$d" feat-keyed)
  assert_contains "$out" "state: parked" "keyed needs-decision log -> parked"
  assert_contains "$out" "which database?" "key token is excluded from status detail"
  pass "no run + idle pane parses keyed status syntax"
}

# (g') no run + idle pane on a DECLARED external-wait pause -> state: paused, so a
# supervisor reading the crew sees a distinct pause (and its reason) rather than a
# wedge-suspect idle. This is the reader half the watcher/daemon build on.
test_no_run_idle_pane_paused() {
  reset_fakes
  local d; d=$(new_case paused)
  make_repo_on_branch "$d/wt" fm/feat-pause
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-pause.meta" "window=fm:fm-feat-pause" "worktree=$d/wt" "kind=ship" "harness=claude"
  printf 'paused: holding for the upstream tool release\n' > "$d/state/feat-pause.status"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" feat-pause
  local out; out=$(run_crew_state "$d" feat-pause)
  assert_contains "$out" "state: paused" "paused log -> paused"
  assert_contains "$out" "source: status-log" "idle pause -> status-log source"
  assert_contains "$out" "holding for the upstream tool release" "the pause reason is carried in the detail"
  printf 'The release window opens tomorrow.\n\n' >> "$d/state/feat-pause.status"
  out=$(run_crew_state "$d" feat-pause)
  assert_contains "$out" "state: paused" "continuation prose and trailing blanks preserve the pause"
  assert_contains "$out" "holding for the upstream tool release" "multiline pause preserves its declared reason"
  pass "no run + idle pane on a paused: status reports state: paused with its reason"
}
test_terminal_passed_no_forge_switch_skips_read_but_keeps_receipt
test_terminal_passed_with_open_pr_does_not_claim_merged
test_terminal_passed_run_pr_overrides_stale_metadata
test_terminal_passed_without_readable_pr_identity_reports_unknown
test_terminal_passed_with_open_gitlab_mr_does_not_claim_merged
test_terminal_passed_with_merged_gitlab_mr_reports_merged
test_terminal_passed_with_failed_gitlab_read_reports_unknown
test_terminal_passed_with_open_gerrit_change_does_not_claim_merged
test_terminal_passed_with_merged_gerrit_change_reports_merged
test_terminal_passed_with_unreadable_gerrit_change_reports_unknown
test_terminal_failed
test_terminal_failed_ci_orphan_after_green_reads_done
test_terminal_failed_ci_orphan_status_only_reads_done
test_terminal_failed_ci_genuine_red_stays_failed
test_terminal_failed_ci_orphan_second_failed_step_stays_failed
test_cross_branch_attribution_via_runs_list
test_coarse_socket_refusal_reports_blocked
test_coarse_failed_ledger_with_daemon_down_reports_unknown
test_cross_branch_attribution_picks_most_recent_row
test_terminal_run_keeps_newer_failure_over_live_sibling
test_runs_list_newer_failure_outranks_older_live_row
test_unfetched_older_live_sibling_does_not_hide_failure
test_only_terminal_rows_keep_newest_first_precedence
test_unknown_status_row_keeps_newest_first_precedence
test_terminal_run_without_live_sibling_is_unchanged
test_coarse_run_does_not_probe_other_branch_ci_log_for_ready_status
test_other_branch_run_ignored
test_unpushed_ship_done_is_blocked
test_merged_pr_reads_done_under_captured_meta
test_no_mistakes_done_without_pr_url_reads_blocked
test_moved_remote_branch_without_named_head_is_blocked
test_no_run_busy_pane
test_permission_prompt_reads_as_named_blocker
test_no_run_launch_prompt_parked_is_not_working
test_no_run_footer_text_alone_is_not_working
test_no_run_grok_uses_isolated_fallback
test_untimed_busy_pane_conflicts_with_pause
test_resumed_worker_after_unkeyed_pause_reads_working
test_no_run_herdr_unknown_uses_backend_capture
test_no_run_herdr_cli_failure_reads_unreachable_not_gone
test_no_run_herdr_alive_with_failed_read_stays_live
test_no_run_herdr_husk_dead_still_reads_gone
test_no_run_herdr_idle_agent_status_outranked_by_record
test_no_run_herdr_idle_agent_status_and_idle_record_stays_idle
test_no_run_idle_pane_uses_log
test_no_run_idle_pane_uses_keyed_log
test_no_run_idle_pane_paused
