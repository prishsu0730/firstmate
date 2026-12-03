#!/usr/bin/env bash
# A pull request opened outside bin/fm-spawn.sh (an unattended night run, for
# example) has no task record, so bin/fm-pr-land.sh finds no owner for it.
# bin/fm-pr-adopt.sh gives it a minimal task record; these cases pin that the
# adopted PR then lands through bin/fm-pr-land.sh and that every merge gate
# still applies to it: green checks at the live head, the review tier, and the
# bug-fix root cause and red/green proof. Only forge responses are mocked.

# shellcheck source=tests/fm-pr-merge-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-pr-merge-helpers.sh"

ADOPT="$ROOT/bin/fm-pr-adopt.sh"
LAND="$ROOT/bin/fm-pr-land.sh"
ADOPT_ID=gnhf-812
ADOPT_URL=https://github.com/example/repo/pull/812
ADOPT_HEAD=8128128128128128128128128128128128128128
ADOPT_BASE=0120120120120120120120120120120120120120

# A case with no task record for the PR, a green live head, and a brief for the
# adopted task. Sets CASE. Args: case_name tier_text [type]
make_adopt_case() {
  local type=${3:-feature}
  CASE=$(make_case "$1")
  add_gh_mocks "$CASE" "$ADOPT_HEAD"
  write_review_tier_brief "$CASE" "$ADOPT_ID" "$2"
  if [ "$type" != feature ]; then
    sed -i.bak "s/^Type: feature$/Type: $type/" "$CASE/home/data/$ADOPT_ID/brief.md"
    rm -f "$CASE/home/data/$ADOPT_ID/brief.md.bak"
  fi
}

# Run the adopt script against CASE. Sets RC. Args: adopt arguments...
adopt() {
  RC=0
  FM_HOME="$CASE/home" FM_STATE_OVERRIDE="$CASE/state" \
    "$ADOPT" "$@" > "$CASE/adopt.out" 2> "$CASE/adopt.err" || RC=$?
}

# Land the PR by URL through the real resolver and merge. Sets RC.
land() {
  local saved=$PR_MERGE
  PR_MERGE=$LAND
  RC=0
  FM_TEST_HOME="$CASE/home" run_pr_merge "$CASE" "$ADOPT_URL" \
    > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
  PR_MERGE=$saved
}

test_unadopted_pr_has_no_owner() {
  make_adopt_case no-record 'MEDIUM (Base)'
  land
  [ "$RC" -ne 0 ] || fail "no-record: a PR with no task record must not land"
  assert_grep "no recorded local task owns $ADOPT_URL" "$CASE/stderr" \
    "no-record: the refusal did not name the missing owner"
  assert_no_grep 'pr merge' "$CASE/gh.log" "no-record: a merge ran"
  pass "a PR with no task record is refused by URL landing"
}

test_adopted_pr_lands_through_every_gate() {
  make_adopt_case adopted-lands 'MEDIUM (Base)'
  add_review "$CASE" "$ADOPT_ID" "$ADOPT_URL" "$ADOPT_HEAD" scout-r1
  adopt "$ADOPT_ID" "$ADOPT_URL"
  expect_code 0 "$RC" "adopted-lands: adopt failed ($(cat "$CASE/adopt.err"))"
  land
  expect_code 0 "$RC" "adopted-lands: the adopted PR did not land ($(cat "$CASE/stderr"))"
  assert_grep "resolved: $ADOPT_URL belongs to task $ADOPT_ID" "$CASE/stdout" \
    "adopted-lands: URL landing did not resolve the adopted record"
  assert_grep "verified: review tier medium (base) met by 1 of 1 review(s) at head $ADOPT_HEAD" "$CASE/stderr" \
    "adopted-lands: the review tier gate did not run"
  assert_grep "--match-head-commit $ADOPT_HEAD" "$CASE/gh.log" \
    "adopted-lands: the merge was not bound to the verified head"
  assert_logged_gh_merge "$CASE" 812 example/repo --squash
  assert_grep "pr=$ADOPT_URL" "$CASE/state/$ADOPT_ID.meta" "adopted-lands: the record lost its PR"
  pass "an adopted PR lands by URL through the guarded merge"
}

# The gates an adopted PR passes are the gates a spawned task's PR passes: both
# land in the same mocked setup and must print the same verified checks.
test_adopted_pr_passes_the_same_checks_as_a_spawned_task() {
  local spawned adopted
  make_adopt_case parity-spawned 'MEDIUM (Base)'
  write_review_tier_brief "$CASE" task-x1 'MEDIUM (Base)'
  add_review "$CASE" task-x1 "$ADOPT_URL" "$ADOPT_HEAD" scout-r1
  printf 'pr=%s\n' "$ADOPT_URL" >> "$CASE/state/task-x1.meta"
  land
  expect_code 0 "$RC" "parity: the spawned task's PR did not land ($(cat "$CASE/stderr"))"
  spawned=$(grep '^verified:' "$CASE/stderr" | cut -d' ' -f1-3 | sort -u)
  make_adopt_case parity-adopted 'MEDIUM (Base)'
  add_review "$CASE" "$ADOPT_ID" "$ADOPT_URL" "$ADOPT_HEAD" scout-r1
  adopt "$ADOPT_ID" "$ADOPT_URL"
  expect_code 0 "$RC" "parity: adopt failed ($(cat "$CASE/adopt.err"))"
  land
  expect_code 0 "$RC" "parity: the adopted PR did not land ($(cat "$CASE/stderr"))"
  adopted=$(grep '^verified:' "$CASE/stderr" | cut -d' ' -f1-3 | sort -u)
  [ -n "$spawned" ] || fail "parity: the spawned landing printed no verified check"
  [ "$spawned" = "$adopted" ] \
    || fail "parity: the checks differ; spawned: [$spawned] adopted: [$adopted]"
  pass "an adopted PR passes the same merge checks as a spawned task's PR"
}

test_adopted_pr_with_a_red_check_refuses() {
  make_adopt_case adopted-red 'MEDIUM (Base)'
  add_review "$CASE" "$ADOPT_ID" "$ADOPT_URL" "$ADOPT_HEAD" scout-r1
  write_github_red_json "$CASE" "$ADOPT_HEAD" ci
  adopt "$ADOPT_ID" "$ADOPT_URL"
  expect_code 0 "$RC" "adopted-red: adopt failed ($(cat "$CASE/adopt.err"))"
  land
  [ "$RC" -ne 0 ] || fail "adopted-red: a red PR must not land"
  assert_no_grep 'pr merge' "$CASE/gh.log" "adopted-red: a merge ran on a red check"
  pass "an adopted PR with a red check is refused"
}

test_adopted_pr_needs_its_review_then_lands() {
  make_adopt_case adopted-review 'MEDIUM (Base)'
  adopt "$ADOPT_ID" "$ADOPT_URL"
  expect_code 0 "$RC" "adopted-review: adopt failed ($(cat "$CASE/adopt.err"))"
  land
  [ "$RC" -ne 0 ] || fail "adopted-review: a Base tier with no review must not land"
  assert_grep 'needs 1 independent review' "$CASE/stderr" "adopted-review: the review refusal was not named"
  assert_no_grep 'pr merge' "$CASE/gh.log" "adopted-review: a merge ran with no review"
  # The refused attempt re-recorded the task; a second attempt must still work.
  add_review "$CASE" "$ADOPT_ID" "$ADOPT_URL" "$ADOPT_HEAD" scout-r1
  land
  expect_code 0 "$RC" "adopted-review: the retry after the review did not land ($(cat "$CASE/stderr"))"
  assert_logged_gh_merge "$CASE" 812 example/repo --squash
  pass "an adopted PR is refused until its review tier is met, then lands on retry"
}

test_adopted_bug_fix_needs_its_proof() {
  make_adopt_case adopted-bug 'LOW' 'bug fix'
  printf '{"merge_base_commit":{"sha":"%s"}}\n' "$ADOPT_BASE" > "$CASE/github-compare.json"
  printf 'Root cause: the night run left no task record.\n' > "$CASE/github-body.md"
  adopt "$ADOPT_ID" "$ADOPT_URL"
  expect_code 0 "$RC" "adopted-bug: adopt failed ($(cat "$CASE/adopt.err"))"
  land
  [ "$RC" -ne 0 ] || fail "adopted-bug: a bug fix with no red/green proof must not land"
  assert_grep 'no red/green evidence' "$CASE/stderr" "adopted-bug: the proof refusal was not named"
  assert_no_grep 'pr merge' "$CASE/gh.log" "adopted-bug: a merge ran with no proof"
  {
    printf '%s|%s|t1|red|1|tests/x.test.sh\n' "$ADOPT_URL" "$ADOPT_BASE"
    printf 'not ok - before the fix\n'
    printf '%s|%s|t1|green|0|tests/x.test.sh\n' "$ADOPT_URL" "$ADOPT_HEAD"
    printf 'ok - after the fix\n'
  } > "$CASE/home/data/$ADOPT_ID/red-green.log"
  land
  expect_code 0 "$RC" "adopted-bug: the proven bug fix did not land ($(cat "$CASE/stderr"))"
  assert_grep "verified: bug fix $ADOPT_URL has red/green evidence for test t1" "$CASE/stderr" \
    "adopted-bug: the red/green gate did not run"
  pass "an adopted bug fix lands only with its root cause and red/green proof"
}

test_adopt_refuses_unsafe_records() {
  make_adopt_case adopt-refusals 'MEDIUM (Base)'
  adopt "$ADOPT_ID" not-a-url
  expect_code 2 "$RC" "adopt-refusals: a bad URL was accepted"
  adopt other-task "$ADOPT_URL"
  [ "$RC" -ne 0 ] || fail "adopt-refusals: a task with no brief was adopted"
  assert_grep 'brief' "$CASE/adopt.err" "adopt-refusals: the missing brief was not named"
  [ ! -e "$CASE/state/other-task.meta" ] || fail "adopt-refusals: a record was written without a brief"
  adopt task-x1 "$ADOPT_URL"
  [ "$RC" -ne 0 ] || fail "adopt-refusals: an existing task record was overwritten"
  assert_no_grep "pr=$ADOPT_URL" "$CASE/state/task-x1.meta" "adopt-refusals: the existing record was changed"
  printf 'pr=%s\n' "$ADOPT_URL" >> "$CASE/state/task-x1.meta"
  adopt "$ADOPT_ID" "$ADOPT_URL"
  [ "$RC" -ne 0 ] || fail "adopt-refusals: a PR another record owns was adopted again"
  assert_grep 'task-x1' "$CASE/adopt.err" "adopt-refusals: the owning task was not named"
  [ ! -e "$CASE/state/$ADOPT_ID.meta" ] || fail "adopt-refusals: a second owner was written"
  pass "adopt refuses a bad URL, a missing brief, an existing record, and an owned PR"
}

# Teardown closes an adopted record only once its PR is merged: after landing,
# an open PR refuses and keeps the record, and the merged PR removes it with
# the PR-check files landing left behind.
test_teardown_closes_adopted_record_once_merged() {
  local saved=$PR_MERGE
  make_adopt_case adopted-teardown 'MEDIUM (Base)'
  add_review "$CASE" "$ADOPT_ID" "$ADOPT_URL" "$ADOPT_HEAD" scout-r1
  adopt "$ADOPT_ID" "$ADOPT_URL"
  expect_code 0 "$RC" "adopted-teardown: adopt failed ($(cat "$CASE/adopt.err"))"
  land
  expect_code 0 "$RC" "adopted-teardown: the adopted PR did not land ($(cat "$CASE/stderr"))"
  [ -e "$CASE/state/$ADOPT_ID.check.sh" ] || fail "adopted-teardown: landing armed no PR check"
  [ -e "$CASE/state/$ADOPT_ID.merge-authority" ] || fail "adopted-teardown: landing wrote no merge authority"
  PR_MERGE=$ROOT/bin/fm-teardown.sh
  RC=0
  FM_TEST_GH_MERGE_STATE=open run_pr_merge "$CASE" "$ADOPT_ID" \
    > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
  [ "$RC" -ne 0 ] || fail "adopted-teardown: teardown removed the record of an open PR"
  assert_grep 'not merged' "$CASE/stderr" "adopted-teardown: the open-PR refusal was not named"
  assert_grep "pr=$ADOPT_URL" "$CASE/state/$ADOPT_ID.meta" "adopted-teardown: the open PR's record changed"
  RC=0
  FM_TEST_GH_MERGE_STATE=merged run_pr_merge "$CASE" "$ADOPT_ID" \
    > "$CASE/stdout" 2> "$CASE/stderr" || RC=$?
  PR_MERGE=$saved
  expect_code 0 "$RC" "adopted-teardown: teardown of a merged PR failed ($(cat "$CASE/stderr"))"
  [ ! -e "$CASE/state/$ADOPT_ID.meta" ] || fail "adopted-teardown: the merged PR's record stayed"
  [ ! -e "$CASE/state/$ADOPT_ID.check.sh" ] || fail "adopted-teardown: the PR check stayed"
  [ ! -e "$CASE/state/$ADOPT_ID.merge-authority" ] || fail "adopted-teardown: the merge authority stayed"
  [ -f "$CASE/state/task-x1.meta" ] || fail "adopted-teardown: another task's record was removed"
  pass "teardown keeps an adopted landed record while its PR is open and removes it and its PR-check files once merged"
}

# A spawned brief carries the '# Merge proof' section, so a missing Type line
# refuses at merge. An adopted brief is hand-written and usually lacks it, so a
# brief with no Type line would merge as not a bug fix and skip the red/green
# proof. Adopting must refuse such a brief, and any label the merge would refuse.
test_adopt_refuses_a_brief_without_its_labels() {
  local brief
  make_adopt_case adopt-no-type 'LOW'
  brief="$CASE/home/data/$ADOPT_ID/brief.md"
  sed -i.bak '/^Type:/d' "$brief"
  rm -f "$brief.bak"
  adopt "$ADOPT_ID" "$ADOPT_URL"
  [ "$RC" -ne 0 ] || fail "adopt-no-type: a brief with no Type line was adopted"
  assert_grep 'Type' "$CASE/adopt.err" "adopt-no-type: the missing Type line was not named"
  [ ! -e "$CASE/state/$ADOPT_ID.meta" ] || fail "adopt-no-type: a record was written"
  land
  [ "$RC" -ne 0 ] || fail "adopt-no-type: the PR landed with no Type line"
  assert_no_grep 'pr merge' "$CASE/gh.log" "adopt-no-type: a merge ran"

  make_adopt_case adopt-no-tier 'LOW'
  brief="$CASE/home/data/$ADOPT_ID/brief.md"
  sed -i.bak '/^Review tier:/d' "$brief"
  rm -f "$brief.bak"
  adopt "$ADOPT_ID" "$ADOPT_URL"
  [ "$RC" -ne 0 ] || fail "adopt-no-tier: a brief with no Review tier line was adopted"
  assert_grep 'Review tier' "$CASE/adopt.err" "adopt-no-tier: the missing Review tier line was not named"
  [ ! -e "$CASE/state/$ADOPT_ID.meta" ] || fail "adopt-no-tier: a record was written"

  make_adopt_case adopt-bad-type 'LOW' 'bugs'
  adopt "$ADOPT_ID" "$ADOPT_URL"
  [ "$RC" -ne 0 ] || fail "adopt-bad-type: a Type the merge refuses was adopted"
  [ ! -e "$CASE/state/$ADOPT_ID.meta" ] || fail "adopt-bad-type: a record was written"

  make_adopt_case adopt-two-types 'LOW'
  printf 'Type: bug fix\n' >> "$CASE/home/data/$ADOPT_ID/brief.md"
  adopt "$ADOPT_ID" "$ADOPT_URL"
  [ "$RC" -ne 0 ] || fail "adopt-two-types: a brief with two Type lines was adopted"
  [ ! -e "$CASE/state/$ADOPT_ID.meta" ] || fail "adopt-two-types: a record was written"
  pass "adopt refuses a brief without exactly one valid Type and Review tier line"
}

# The merge reads the brief live, so a Type line removed after adopting must
# still refuse at merge rather than land the PR as not a bug fix.
test_adopted_brief_losing_its_type_refuses_at_merge() {
  local brief
  make_adopt_case adopted-type-lost 'MEDIUM (Base)' 'bug fix'
  add_review "$CASE" "$ADOPT_ID" "$ADOPT_URL" "$ADOPT_HEAD" scout-r1
  adopt "$ADOPT_ID" "$ADOPT_URL"
  expect_code 0 "$RC" "adopted-type-lost: adopt failed ($(cat "$CASE/adopt.err"))"
  brief="$CASE/home/data/$ADOPT_ID/brief.md"
  grep -v '^Type:' "$brief" > "$brief.new"
  mv "$brief.new" "$brief"
  land
  [ "$RC" -ne 0 ] || fail "adopted-type-lost: the PR landed after its Type line was removed"
  assert_grep 'no Type line' "$CASE/stderr" "adopted-type-lost: the missing Type line was not named"
  assert_no_grep 'pr merge' "$CASE/gh.log" "adopted-type-lost: a merge ran"
  pass "an adopted PR whose brief loses its Type line refuses at merge"
}

test_unadopted_pr_has_no_owner
test_adopt_refuses_a_brief_without_its_labels
test_adopted_pr_lands_through_every_gate
test_adopted_pr_passes_the_same_checks_as_a_spawned_task
test_adopted_pr_with_a_red_check_refuses
test_adopted_pr_needs_its_review_then_lands
test_adopted_bug_fix_needs_its_proof
test_adopt_refuses_unsafe_records
test_teardown_closes_adopted_record_once_merged
test_adopted_brief_losing_its_type_refuses_at_merge
