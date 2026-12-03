#!/usr/bin/env bash
# Tests for bin/fm-pr-merge.sh: the one path firstmate uses to merge a task's
# PR, which must record pr= and any available pr_head= into the task's meta so
# fm-teardown.sh's landed-check has a PR reference to verify against, even on
# repos with no PR CI where the usual "checks green" fm-pr-check.sh trigger
# never fires.
#
# The test_* functions below name the covered merge, refusal, live-head,
# away-authority, outcome-publication, and recovery behavior directly.

# shellcheck source=tests/fm-pr-merge-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-pr-merge-helpers.sh"

merge_review_case() {
  set +e
  run_pr_merge "$CASE" task-x1 "$REVIEW_URL" > "$CASE/stdout" 2> "$CASE/stderr"
  RC=$?
  set -e
}

assert_review_refusal() {
  local label=$1
  expect_code 1 "$RC" "$label: the merge must refuse (stderr: $(cat "$CASE/stderr"))"
  assert_grep 'review' "$CASE/stderr" "$label: the refusal did not mention the review"
  assert_no_grep 'pr merge' "$CASE/gh.log" "$label: the merge reached the forge"
}

test_review_tier_low_needs_no_review() {
  local tier n=0
  for tier in 'LOW' 'No Greptile' 'low'; do
    n=$((n + 1))
    make_review_case "review-low-$n" "$tier"
    merge_review_case
    expect_code 0 "$RC" "review-low '$tier': a LOW tier needs no review (stderr: $(cat "$CASE/stderr"))"
    assert_logged_gh_merge "$CASE" 610 example/repo --squash
  done
  pass "fm-pr-merge merges a LOW / No Greptile tier with no review recorded"
}

test_review_tier_base_refuses_without_a_review() {
  local tier n=0
  for tier in 'MEDIUM (Base)' 'Base' 'MEDIUM' 'mEdIuM (bAsE)'; do
    n=$((n + 1))
    make_review_case "review-base-none-$n" "$tier"
    merge_review_case
    assert_review_refusal "review-base-none '$tier'"
    assert_grep 'needs 1 ' "$CASE/stderr" "review-base-none '$tier': the refusal did not name the count needed"
    assert_grep 'found 0' "$CASE/stderr" "review-base-none '$tier': the refusal did not name the count found"
    assert_grep "$REVIEW_HEAD" "$CASE/stderr" "review-base-none '$tier': the refusal did not name the head"
    assert_grep "$REVIEW_URL|$REVIEW_HEAD|<reviewer-task-id>|no merge-blocking finding" "$CASE/stderr" \
      "review-base-none '$tier': the refusal did not show the line a reviewer records"
  done
  pass "fm-pr-merge refuses a Base/MEDIUM tier with no review and names the line to record"
}

test_review_tier_base_merges_with_one_review() {
  make_review_case review-base-one 'MEDIUM (Base)'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1
  merge_review_case
  expect_code 0 "$RC" "review-base-one: one review at the head must allow the merge (stderr: $(cat "$CASE/stderr"))"
  assert_logged_gh_merge "$CASE" 610 example/repo --squash
  pass "fm-pr-merge merges a Base/MEDIUM tier with one review at the current head"
}

test_review_from_an_older_head_is_void() {
  make_review_case review-stale-head 'MEDIUM (Base)'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_OLD_HEAD" scout-r1
  merge_review_case
  assert_review_refusal "review-stale-head"
  assert_grep 'found 0' "$CASE/stderr" "review-stale-head: a review of an older head was counted"
  pass "fm-pr-merge voids a review recorded for an older head"
}

test_review_for_another_pr_is_void() {
  make_review_case review-other-pr 'MEDIUM (Base)'
  add_review "$CASE" task-x1 https://github.com/example/repo/pull/611 "$REVIEW_HEAD" scout-r1
  add_review "$CASE" task-x1 https://github.com/other/repo/pull/610 "$REVIEW_HEAD" scout-r2
  merge_review_case
  assert_review_refusal "review-other-pr"
  assert_grep 'found 0' "$CASE/stderr" "review-other-pr: a review of another PR was counted"
  pass "fm-pr-merge ignores reviews recorded for a different pull request"
}

test_review_without_a_clean_verdict_is_void() {
  make_review_case review-blocking-verdict 'MEDIUM (Base)'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1 'merge-blocking finding'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r2 'no merge-blocking finding but unfinished'
  printf '%s\n' 'not a review line' "$REVIEW_URL|$REVIEW_HEAD|scout-r3" >> "$CASE/home/data/task-x1/reviews"
  merge_review_case
  assert_review_refusal "review-blocking-verdict"
  assert_grep 'found 0' "$CASE/stderr" "review-blocking-verdict: a review without the clean verdict was counted"
  pass "fm-pr-merge counts only reviews whose verdict is no merge-blocking finding"
}

test_review_by_the_implementer_does_not_count() {
  make_review_case review-self 'MEDIUM (Base)'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" task-x1
  merge_review_case
  assert_review_refusal "review-self"
  assert_grep 'found 0' "$CASE/stderr" "review-self: the task's own review was counted"
  pass "fm-pr-merge does not count the shipping task reviewing itself"
}

test_review_tier_plus_needs_two_independent_reviews() {
  make_review_case review-plus-one 'HIGH (Plus)'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" firstmate 'synthesis: no merge-blocking finding'
  merge_review_case
  assert_review_refusal "review-plus-one"
  assert_grep 'needs 2 ' "$CASE/stderr" "review-plus-one: the refusal did not name 2 reviews needed"
  assert_grep 'found 1' "$CASE/stderr" "review-plus-one: the refusal did not name 1 review found"

  make_review_case review-plus-dup 'Plus'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1
  merge_review_case
  assert_review_refusal "review-plus-dup"
  assert_grep 'found 1' "$CASE/stderr" "review-plus-dup: one reviewer counted twice"

  make_review_case review-plus-two 'HIGH (Plus)'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r2
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1 'synthesis: no merge-blocking finding'
  merge_review_case
  expect_code 0 "$RC" "review-plus-two: two independent reviews must allow the merge (stderr: $(cat "$CASE/stderr"))"
  assert_logged_gh_merge "$CASE" 610 example/repo --squash
  pass "fm-pr-merge needs two distinct reviewers for a Plus/HIGH tier"
}

test_review_tier_apex_needs_four_reviews() {
  local n
  make_review_case review-apex-three 'CRITICAL (Apex)'
  for n in 1 2 3; do add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" "scout-r$n"; done
  merge_review_case
  assert_review_refusal "review-apex-three"
  assert_grep 'needs 4 ' "$CASE/stderr" "review-apex-three: the refusal did not name 4 reviews needed"
  assert_grep 'found 3' "$CASE/stderr" "review-apex-three: the refusal did not name 3 reviews found"

  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r4
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" firstmate 'synthesis: no merge-blocking finding'
  : > "$CASE/gh.log"
  merge_review_case
  expect_code 0 "$RC" "review-apex-four: four reviews must allow the merge (stderr: $(cat "$CASE/stderr"))"
  assert_logged_gh_merge "$CASE" 610 example/repo --squash
  pass "fm-pr-merge needs four distinct reviewers for an Apex/CRITICAL tier"
}

test_review_new_head_voids_older_reviews() {
  make_review_case review-new-head 'MEDIUM (Base)'
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_OLD_HEAD" scout-r1
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_OLD_HEAD" scout-r2
  merge_review_case
  assert_review_refusal "review-new-head"
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r3
  : > "$CASE/gh.log"
  merge_review_case
  expect_code 0 "$RC" "review-new-head: a review at the new head must allow the merge (stderr: $(cat "$CASE/stderr"))"
  pass "fm-pr-merge needs a fresh review after the head moves"
}

test_review_tier_unknown_or_missing_refuses_with_the_fix() {
  local tier n=0
  for tier in 'SOMETIMES' 'MEDIUM or HIGH' '{REVIEW_TIER}' '' 'Base LOW' 'Base/MEDIUM' 'Plus/HIGH' 'Base Base' 'LOW / No Greptile'; do
    n=$((n + 1))
    make_review_case "review-unknown-$n" "$tier"
    merge_review_case
    expect_code 1 "$RC" "review-unknown '$tier': an unknown tier must refuse"
    assert_grep 'review tier' "$CASE/stderr" "review-unknown '$tier': the refusal did not name the review tier"
    assert_grep 'Review tier:' "$CASE/stderr" "review-unknown '$tier': the refusal did not name the brief line to fix"
    assert_no_grep 'pr merge' "$CASE/gh.log" "review-unknown '$tier': the merge reached the forge"
  done

  make_review_case review-no-line LOW
  printf '%s\n' '# Task' 'Blast radius: COMPONENT' > "$CASE/home/data/task-x1/brief.md"
  merge_review_case
  expect_code 1 "$RC" "review-no-line: a brief without a tier line must refuse"
  assert_grep 'no Review tier line' "$CASE/stderr" "review-no-line: the refusal did not say the line is missing"
  assert_no_grep 'pr merge' "$CASE/gh.log" "review-no-line: the merge reached the forge"

  make_review_case review-two-lines LOW
  printf '%s\n' 'Review tier: HIGH (Plus)' >> "$CASE/home/data/task-x1/brief.md"
  merge_review_case
  expect_code 1 "$RC" "review-two-lines: two tier lines must refuse, not pick the lower one"
  assert_grep 'more than one' "$CASE/stderr" "review-two-lines: the refusal did not say the line repeats"
  assert_no_grep 'pr merge' "$CASE/gh.log" "review-two-lines: the merge reached the forge"

  make_review_case review-no-brief LOW
  unlink "$CASE/home/data/task-x1/brief.md"
  merge_review_case
  expect_code 1 "$RC" "review-no-brief: a task with no brief must refuse"
  assert_grep 'brief' "$CASE/stderr" "review-no-brief: the refusal did not name the missing brief"
  assert_no_grep 'pr merge' "$CASE/gh.log" "review-no-brief: the merge reached the forge"
  pass "fm-pr-merge refuses an unknown or missing review tier and names the brief line to fix"
}

# bin/fm-spawn.sh refuses a brief whose Review tier or Type this merge gate would
# refuse. The values below are written out by hand, not read from the shared
# label file, so a spelling spawn accepts but merge refuses fails here. The same
# lists sit in tests/fm-task-delivery.test.sh for the spawn side.
test_merge_accepts_every_label_value_the_spawn_accepts() {
  local tier type n=0
  for tier in 'LOW' 'low' 'LOW (No Greptile)' 'low (no greptile)' 'No Greptile' \
    'No Greptile; no-mistakes only.' 'MEDIUM (Base)' 'medium' 'HIGH (Plus)' 'high' \
    'CRITICAL (Apex)' 'critical'; do
    n=$((n + 1))
    make_review_case "label-tier-$n" LOW
    sed -e "s|^Review tier: .*|Review tier: $tier|" "$CASE/home/data/task-x1/brief.md" > "$CASE/brief.next"
    mv "$CASE/brief.next" "$CASE/home/data/task-x1/brief.md"
    merge_review_case
    assert_no_grep 'is not recognised' "$CASE/stderr" "label-tier '$tier': the merge refused a Review tier the spawn accepts (stderr: $(cat "$CASE/stderr"))"
  done
  [ "$n" -ge 12 ] || fail "label-tier: only $n Review tier spellings were tried"

  n=0
  for type in 'bug fix' 'Bug Fix' 'feature' 'docs' 'chore' 'refactor'; do
    n=$((n + 1))
    make_review_case "label-type-$n" LOW
    sed -e "s|^Type: .*|Type: $type|" "$CASE/home/data/task-x1/brief.md" > "$CASE/brief.next"
    mv "$CASE/brief.next" "$CASE/home/data/task-x1/brief.md"
    merge_review_case
    assert_no_grep 'is not recognised' "$CASE/stderr" "label-type '$type': the merge refused a Type the spawn accepts (stderr: $(cat "$CASE/stderr"))"
  done
  [ "$n" -ge 6 ] || fail "label-type: only $n Type spellings were tried"

  make_review_case label-tier-light LOW
  sed -e "s|^Review tier: .*|Review tier: Light|" "$CASE/home/data/task-x1/brief.md" > "$CASE/brief.next"
  mv "$CASE/brief.next" "$CASE/home/data/task-x1/brief.md"
  merge_review_case
  assert_grep 'is not recognised' "$CASE/stderr" "label-tier-light: the merge accepted a Review tier the spawn refuses"
  pass "fm-pr-merge accepts every Review tier and Type spelling that fm-spawn accepts"
}

test_review_record_that_cannot_be_read_refuses() {
  make_review_case review-record-unreadable 'MEDIUM (Base)'
  mkdir "$CASE/home/data/task-x1/reviews"
  merge_review_case
  assert_review_refusal "review-record-unreadable"
  pass "fm-pr-merge refuses when the review record exists but cannot be read"
}

test_review_gate_does_not_bypass_other_guards() {
  make_review_case review-still-red 'MEDIUM (Base)'
  write_github_red_json "$CASE" "$REVIEW_HEAD" ci
  add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1
  merge_review_case
  expect_code 1 "$RC" "review-still-red: a review must not excuse a red check"
  assert_no_grep 'pr merge' "$CASE/gh.log" "review-still-red: the merge reached the forge"

  make_review_case review-attended-override 'HIGH (Plus)'
  set +e
  run_pr_merge "$CASE" task-x1 "$REVIEW_URL" --attended-override -- --admin > "$CASE/stdout" 2> "$CASE/stderr"
  RC=$?
  set -e
  assert_review_refusal "review-attended-override"
  pass "fm-pr-merge keeps its other guards, and no override skips the review gate"
}

test_review_tier_gitlab_needs_reviews_at_the_head() {
  local case_dir rc
  case_dir=$(make_gitlab_case review-gitlab)
  write_review_tier_brief "$case_dir" task-x1 'MEDIUM (Base)'
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "review-gitlab: a Base tier with no review must refuse (stderr: $(cat "$case_dir/stderr"))"
  assert_grep 'found 0' "$case_dir/stderr" "review-gitlab: the refusal did not name the count found"
  assert_no_grep 'mr merge' "$case_dir/glab.log" "review-gitlab: the merge reached the forge"

  add_review "$case_dir" task-x1 "$MR_URL" "$MR_STALE_HEAD" scout-r1
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "review-gitlab: a review of an older head must not count"
  assert_no_grep 'mr merge' "$case_dir/glab.log" "review-gitlab: the merge reached the forge on a stale review"

  add_review "$case_dir" task-x1 "$MR_URL" "$MR_HEAD" scout-r2
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 0 "$rc" "review-gitlab: a review at the head must allow the merge (stderr: $(cat "$case_dir/stderr"))"
  assert_grep 'mr merge 7' "$case_dir/glab.log" "review-gitlab: the merge did not run"
  assert_grep ' --auto-merge=false' "$case_dir/glab.log" "review-gitlab: default auto-merge was not disabled"
  pass "fm-pr-merge applies the review gate to a GitLab merge request at its verified head"
}
test_review_tier_low_needs_no_review
test_review_tier_base_refuses_without_a_review
test_review_tier_base_merges_with_one_review
test_review_from_an_older_head_is_void
test_review_for_another_pr_is_void
test_review_without_a_clean_verdict_is_void
test_review_by_the_implementer_does_not_count
test_review_tier_plus_needs_two_independent_reviews
test_review_tier_apex_needs_four_reviews
test_review_new_head_voids_older_reviews
test_review_tier_unknown_or_missing_refuses_with_the_fix
test_merge_accepts_every_label_value_the_spawn_accepts
test_review_record_that_cannot_be_read_refuses
test_review_gate_does_not_bypass_other_guards
test_review_tier_gitlab_needs_reviews_at_the_head

test_review_required_async_refuses() {
  local flag n=0 case_dir rc
  for flag in --auto --auto=true queue; do
    n=$((n + 1))
    make_review_case "review-async-$n" Base
    add_review "$CASE" task-x1 "$REVIEW_URL" "$REVIEW_HEAD" scout-r1
    if [ "$flag" = queue ]; then
      printf '%s\n' 'merge_method=SQUASH' > "$CASE/github-rules"
      set --
    else
      set -- "$flag"
    fi
    set +e
    run_pr_merge "$CASE" task-x1 "$REVIEW_URL" --attended-override -- "$@" > "$CASE/stdout" 2> "$CASE/stderr"
    RC=$?
    set -e
    assert_review_refusal "review-async-$n"
    assert_grep 'synchronous merge' "$CASE/stderr" "review-async-$n: missing remedy"
  done
  for flag in --auto-merge --when-pipeline-succeeds --auto-merge=true; do
    n=$((n + 1))
    case_dir=$(make_gitlab_case "review-async-$n")
    write_review_tier_brief "$case_dir" task-x1 Base
    add_review "$case_dir" task-x1 "$MR_URL" "$MR_HEAD" scout-r1
    set +e
    run_pr_merge "$case_dir" task-x1 "$MR_URL" --attended-override -- "$flag" > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e
    expect_code 1 "$rc" "review-async-$n: GitLab async must refuse"
    assert_no_grep 'mr merge' "$case_dir/glab.log" "review-async-$n: merge reached forge"
    assert_grep 'synchronous merge' "$case_dir/stderr" "review-async-$n: missing remedy"
  done
  pass "fm-pr-merge refuses asynchronous review-required merges on both forges"
}

test_review_required_async_refuses

# The red/green evidence gate: a brief typed as a bug fix merges only when its
# saved log proves one test failed on a pre-fix ancestor and passed at the head.
RG_URL=https://github.com/example/repo/pull/620
RG_HEAD=6206206206206206206206206206206206206206
RG_BASE=5205205205205205205205205205205205205205
RG_OTHER=7207207207207207207207207207207207207207

# A brief carrying a Type line beside the LOW tier, so only this gate can refuse.
# Args: case_dir task_id type_text
write_bug_fix_brief() {
  local case_dir=$1 id=$2 type=$3
  write_review_tier_brief "$case_dir" "$id" LOW
  python3 -c 'import pathlib,sys; p=pathlib.Path(sys.argv[1]); p.write_text(p.read_text().replace("Type: feature\n", "Type: " + sys.argv[2] + "\n"))' "$case_dir/home/data/$id/brief.md" "$type"
}

# Append one run to the task's evidence log: its marker, then captured output.
# Args: case_dir task_id url sha test_id phase exit [output]
add_red_green_run() {
  local case_dir=$1 id=$2 url=$3 sha=$4 test_id=$5 phase=$6 code=$7 out=${8-ran $5} command=${9-$5}
  mkdir -p "$case_dir/home/data/$id"
  printf '%s|%s|%s|%s|%s|%s\n' "$url" "$sha" "$test_id" "$phase" "$code" "$command" >> "$case_dir/home/data/$id/red-green.log"
  [ -z "$out" ] || printf '%s\n' "$out" >> "$case_dir/home/data/$id/red-green.log"
}

# A GitHub bug-fix case whose forge reports RG_BASE as the merge base. Sets CASE.
# Args: case_name [type_text]
make_red_green_case() {
  CASE=$(make_case "$1")
  add_gh_mocks "$CASE" "$RG_HEAD"
  write_bug_fix_brief "$CASE" task-x1 "${2:-bug fix}"
  printf '{"status":"ahead","merge_base_commit":{"sha":"%s"}}\n' "$RG_BASE" > "$CASE/github-compare.json"
  printf '%s\n' '## Summary' 'Fixes the bug.' '' '- **Root cause:** the parser dropped the last line.' > "$CASE/github-body.md"
}

merge_red_green_case() {
  set +e
  run_pr_merge "$CASE" task-x1 "$RG_URL" "$@" > "$CASE/stdout" 2> "$CASE/stderr"
  RC=$?
  set -e
}

assert_red_green_refusal() {
  local label=$1
  expect_code 1 "$RC" "$label: the merge must refuse (stderr: $(cat "$CASE/stderr"))"
  assert_grep 'red/green' "$CASE/stderr" "$label: the refusal did not name the red/green evidence"
  assert_no_grep 'pr merge' "$CASE/gh.log" "$label: the merge reached the forge"
}

assert_red_green_merged() {
  local label=$1
  expect_code 0 "$RC" "$label: the merge must proceed (stderr: $(cat "$CASE/stderr"))"
  assert_logged_gh_merge "$CASE" 620 example/repo --squash
}

test_red_green_refuses_a_bug_fix_with_no_log() {
  make_red_green_case red-green-no-log
  merge_red_green_case
  assert_red_green_refusal red-green-no-log
  assert_grep "$RG_URL|$RG_BASE|<test-id>|red|<nonzero exit>" "$CASE/stderr" \
    "red-green-no-log: the refusal did not name the red line to record"
  assert_grep "$RG_URL|$RG_HEAD|<test-id>|green|0" "$CASE/stderr" \
    "red-green-no-log: the refusal did not name the green line to record"
  pass "fm-pr-merge refuses a bug fix that has no red/green evidence log"
}

test_red_green_refuses_red_only() {
  make_red_green_case red-green-red-only
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" tests/x.test.sh red 1
  merge_red_green_case
  assert_red_green_refusal red-green-red-only
  pass "fm-pr-merge refuses a bug fix whose log holds only the red run"
}

test_red_green_order_and_branch_ancestor() {
  local base red head
  make_red_green_case red-green-reversed
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
  merge_red_green_case
  assert_red_green_refusal red-green-reversed

  make_red_green_case red-green-branch-ancestor
  base=$(git -C "$CASE/wt" rev-parse HEAD)
  git -C "$CASE/wt" commit --allow-empty -qm buggy
  red=$(git -C "$CASE/wt" rev-parse HEAD)
  git -C "$CASE/wt" commit --allow-empty -qm fixed
  head=$(git -C "$CASE/wt" rev-parse HEAD)
  write_github_live_json "$CASE" "$head"
  printf '{"merge_base_commit":{"sha":"%s"}}\n' "$base" > "$CASE/github-compare.json"
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$red" t1 red 1
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$head" t1 green 0
  merge_red_green_case
  assert_red_green_merged red-green-branch-ancestor
}

test_red_green_refuses_mismatched_test_ids() {
  make_red_green_case red-green-mismatch
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" tests/a.test.sh red 1
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" tests/b.test.sh green 0
  merge_red_green_case
  assert_red_green_refusal red-green-mismatch
  pass "fm-pr-merge refuses red and green runs of different tests"
}

test_red_green_allows_a_valid_pair() {
  local upper_base
  make_red_green_case red-green-valid
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" tests/x.test.sh red 1 'FAIL: x'
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" tests/x.test.sh green 0 'PASS: x'
  merge_red_green_case
  assert_red_green_merged red-green-valid
  assert_grep 'red/green evidence for test tests/x.test.sh' "$CASE/stderr" \
    "red-green-valid: the merge did not report the verified test"
  assert_grep "compare/main...$RG_HEAD" "$CASE/gh.log" \
    "red-green-valid: the merge base was not read for the verified head"

  make_red_green_case red-green-piped-command
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1 'FAIL' 'npm test | tee output.log'
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0 'PASS' 'npm test | tee output.log'
  merge_red_green_case
  assert_red_green_merged red-green-piped-command

  make_red_green_case red-green-valid-forms 'BugFix'
  upper_base=abcabcabcabcabcabcabcabcabcabcabcabcabca
  printf '{"merge_base_commit":{"sha":"%s"}}\n' "$upper_base" > "$CASE/github-compare.json"
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$(printf '%s' "$upper_base" | tr a-f A-F)" t1 red 2
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
  merge_red_green_case
  assert_red_green_merged red-green-valid-forms
  pass "fm-pr-merge merges a bug fix with a red run at the merge base and a green run at the head"
}

test_red_green_leaves_other_types_untouched() {
  local type n=0
  for type in feature docs Chore refactor; do
    n=$((n + 1))
    CASE=$(make_case "red-green-other-$n")
    add_gh_mocks "$CASE" "$RG_HEAD"
    write_bug_fix_brief "$CASE" task-x1 "$type"
    merge_red_green_case
    assert_red_green_merged "red-green-other-$type"
    assert_no_grep 'compare/' "$CASE/gh.log" "red-green-other-$type: a non-bug-fix read the merge base"
  done
  CASE=$(make_case red-green-legacy-no-type)
  add_gh_mocks "$CASE" "$RG_HEAD"
  write_bug_fix_brief "$CASE" task-x1 feature
  sed -i.bak '/^Type:/d' "$CASE/home/data/task-x1/brief.md"
  merge_red_green_case
  assert_red_green_merged red-green-legacy-no-type
  assert_grep 'has no Type line' "$CASE/stderr" "red-green-legacy-no-type: the merge did not warn about the missing Type line"
  assert_no_grep 'compare/' "$CASE/gh.log" "red-green-legacy-no-type: a brief with no Type read the merge base"
  pass "fm-pr-merge leaves a pull request that is not typed as a bug fix untouched, and warns when a legacy brief has no Type line"
}

test_red_green_refuses_a_merge_proof_brief_with_no_type() {
  CASE=$(make_case red-green-marked-no-type)
  add_gh_mocks "$CASE" "$RG_HEAD"
  write_bug_fix_brief "$CASE" task-x1 'bug fix'
  grep -v '^Type:' "$CASE/home/data/task-x1/brief.md" > "$CASE/brief.notype"
  printf '# Merge proof\nWrite the proof.\n' >> "$CASE/brief.notype"
  mv "$CASE/brief.notype" "$CASE/home/data/task-x1/brief.md"
  merge_red_green_case
  assert_grep "carries the '# Merge proof' section but has no Type line" "$CASE/stderr" "red-green-marked-no-type: the merge did not refuse for the missing Type line"
  assert_no_grep 'compare/' "$CASE/gh.log" "red-green-marked-no-type: a refused merge read the merge base"
  pass "fm-pr-merge refuses a brief that carries the Merge proof section but has no Type line"
}

test_red_green_runs_must_be_at_the_base_and_head() {
  make_red_green_case red-green-red-not-at-base
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_OTHER" t1 red 1
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
  merge_red_green_case
  assert_red_green_refusal red-green-red-not-at-base

  make_red_green_case red-green-old-head
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_OTHER" t1 green 0
  merge_red_green_case
  assert_red_green_refusal red-green-old-head

  make_red_green_case red-green-other-pr
  add_red_green_run "$CASE" task-x1 https://github.com/example/repo/pull/621 "$RG_BASE" t1 red 1
  add_red_green_run "$CASE" task-x1 https://github.com/example/repo/pull/621 "$RG_HEAD" t1 green 0
  merge_red_green_case
  assert_red_green_refusal red-green-other-pr
  pass "fm-pr-merge counts only runs of this pull request at its merge base and its verified head"
}

test_red_green_exit_codes_and_output_must_prove_the_runs() {
  local phase code output
  make_red_green_case red-green-command-mismatch
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1 'FAIL' 'test one'
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0 'PASS' 'test two'
  merge_red_green_case
  assert_red_green_refusal red-green-command-mismatch

  for phase in red green; do
    for code in 126 127; do
      make_red_green_case "red-green-$phase-$code"
      if [ "$phase" = red ]; then
        add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red "$code"
        add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
      else
        add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
        add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green "$code"
      fi
      merge_red_green_case
      assert_red_green_refusal "red-green-$phase-$code"
    done
    for output in 'command not found' 'no tests found'; do
      make_red_green_case "red-green-$phase-output-${output%% *}"
      if [ "$phase" = red ]; then
        add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1 "$output"
        add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
      else
        add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
        add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0 "$output"
      fi
      merge_red_green_case
      assert_red_green_refusal "red-green-$phase-output-${output%% *}"
    done
  done
  make_red_green_case red-green-red-passed
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 0
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
  merge_red_green_case
  assert_red_green_refusal red-green-red-passed

  make_red_green_case red-green-green-failed
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 1
  merge_red_green_case
  assert_red_green_refusal red-green-green-failed

  make_red_green_case red-green-no-output
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1 ''
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
  merge_red_green_case
  assert_red_green_refusal red-green-no-output
  make_red_green_case red-green-other-marker
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1 ''
  add_red_green_run "$CASE" task-x1 https://github.com/example/repo/pull/621 "$RG_BASE" t1 red 1
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
  merge_red_green_case
  assert_red_green_refusal red-green-other-marker
  pass "fm-pr-merge needs a failing red exit, a passing green exit, and captured output for each run"
}

test_red_green_unreadable_inputs_refuse() {
  make_red_green_case red-green-log-unreadable
  mkdir "$CASE/home/data/task-x1/red-green.log"
  merge_red_green_case
  assert_red_green_refusal red-green-log-unreadable
  assert_grep 'cannot be read' "$CASE/stderr" "red-green-log-unreadable: the refusal did not say why"

  make_red_green_case red-green-base-unreadable
  printf '%s\n' '{"message":"Not Found"}' > "$CASE/github-compare.json"
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
  merge_red_green_case
  assert_red_green_refusal red-green-base-unreadable
  assert_grep 'merge base' "$CASE/stderr" "red-green-base-unreadable: the refusal did not name the merge base"

  make_red_green_case red-green-type-placeholder '{TYPE}'
  merge_red_green_case
  expect_code 1 "$RC" "red-green-type-placeholder: an unfilled Type placeholder must refuse"
  assert_grep 'Type line of task task-x1 is not recognised' "$CASE/stderr" \
    "red-green-type-placeholder: the refusal did not name the Type line"
  assert_no_grep 'pr merge' "$CASE/gh.log" "red-green-type-placeholder: the merge reached the forge"

  make_red_green_case red-green-type-unknown 'bug'
  merge_red_green_case
  expect_code 1 "$RC" "red-green-type-unknown: an unrecognised Type must refuse"
  assert_grep 'Type line of task task-x1 is not recognised' "$CASE/stderr" \
    "red-green-type-unknown: the refusal did not name the Type line"
  assert_no_grep 'pr merge' "$CASE/gh.log" "red-green-type-unknown: the merge reached the forge"

  make_red_green_case red-green-type-repeated
  printf '%s\n' 'Type: feature' >> "$CASE/home/data/task-x1/brief.md"
  merge_red_green_case
  expect_code 1 "$RC" "red-green-type-repeated: a repeated Type must refuse"
  assert_grep 'more than one Type line' "$CASE/stderr" "red-green-type-repeated: the refusal did not say why"
  assert_no_grep 'pr merge' "$CASE/gh.log" "red-green-type-repeated: the merge reached the forge"
  pass "fm-pr-merge refuses a bug fix whose log, merge base, or Type line cannot be read"
}

test_red_green_waiver_is_the_attended_allow_red() {
  make_red_green_case red-green-override
  set +e
  run_pr_merge "$CASE" task-x1 "$RG_URL" --attended-override -- --admin > "$CASE/stdout" 2> "$CASE/stderr"
  RC=$?
  set -e
  assert_red_green_refusal red-green-override

  make_red_green_case red-green-other-waiver
  merge_red_green_case --allow-red ci
  assert_red_green_refusal red-green-other-waiver

  make_red_green_case red-green-waived
  merge_red_green_case --allow-red red-green-evidence
  assert_red_green_refusal red-green-waived
  pass "merge flags cannot waive red/green evidence"
}

test_red_green_gitlab_reads_the_merge_base() {
  local case_dir rc
  case_dir=$(make_gitlab_case red-green-gitlab)
  write_bug_fix_brief "$case_dir" task-x1 'bug fix'
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "red-green-gitlab: a bug fix with no log must refuse"
  assert_grep 'red/green' "$case_dir/stderr" "red-green-gitlab: the refusal did not name the evidence"
  assert_grep "$MR_BASE" "$case_dir/stderr" "red-green-gitlab: the refusal did not name the merge base"
  assert_no_grep 'mr merge' "$case_dir/glab.log" "red-green-gitlab: the merge reached the forge"

  add_red_green_run "$case_dir" task-x1 "$MR_URL" "$MR_BASE" t1 red 1
  add_red_green_run "$case_dir" task-x1 "$MR_URL" "$MR_HEAD" t1 green 0
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 0 "$rc" "red-green-gitlab: valid evidence must allow the merge (stderr: $(cat "$case_dir/stderr"))"
  assert_grep 'mr merge 7' "$case_dir/glab.log" "red-green-gitlab: the merge did not run"
  pass "fm-pr-merge applies the red/green gate to a GitLab merge request at its merge base"
}

test_bug_fix_needs_a_root_cause_line() {
  local body n=0
  for body in '' 'Root cause:' 'The root cause: is unknown' 'Cause: the parser'; do
    n=$((n + 1))
    make_red_green_case "root-cause-missing-$n"
    printf '%s\n' '## Summary' "$body" > "$CASE/github-body.md"
    add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
    add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
    merge_red_green_case
    expect_code 1 "$RC" "root-cause-missing-$n: valid red/green evidence without a Root cause line must refuse"
    assert_grep 'Root cause: <one sentence>' "$CASE/stderr" "root-cause-missing-$n: the refusal did not name the line"
    assert_no_grep 'pr merge' "$CASE/gh.log" "root-cause-missing-$n: the merge reached the forge"
  done

  for body in 'Root cause: the parser dropped the last line.' '> root CAUSE: a stale cache' '### Root cause: off by one'; do
    n=$((n + 1))
    make_red_green_case "root-cause-present-$n"
    printf '%s\n' "$body" > "$CASE/github-body.md"
    add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
    add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
    merge_red_green_case
    assert_red_green_merged "root-cause-present-$n"
  done

  make_red_green_case root-cause-unreadable
  mv "$CASE/github-body.md" "$CASE/github-body.md.gone"
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_BASE" t1 red 1
  add_red_green_run "$CASE" task-x1 "$RG_URL" "$RG_HEAD" t1 green 0
  merge_red_green_case
  expect_code 1 "$RC" "root-cause-unreadable: an unreadable description must refuse"
  assert_grep 'description could not be read' "$CASE/stderr" "root-cause-unreadable: the refusal did not say why"
  assert_no_grep 'pr merge' "$CASE/gh.log" "root-cause-unreadable: the merge reached the forge"

  make_red_green_case root-cause-not-waived
  printf '%s\n' 'no cause here' > "$CASE/github-body.md"
  merge_red_green_case --allow-red red-green-evidence
  expect_code 1 "$RC" "root-cause-not-waived: the red/green waiver must not skip the Root cause line"
  assert_grep 'Root cause: <one sentence>' "$CASE/stderr" "root-cause-not-waived: the refusal did not name the line"
  assert_no_grep 'pr merge' "$CASE/gh.log" "root-cause-not-waived: the merge reached the forge"

  CASE=$(make_case root-cause-not-a-bug-fix)
  add_gh_mocks "$CASE" "$RG_HEAD"
  write_bug_fix_brief "$CASE" task-x1 feature
  merge_red_green_case
  assert_red_green_merged root-cause-not-a-bug-fix
  pass "a bug fix needs a Root cause line in its description, even with red/green evidence"
}

test_root_cause_line_gitlab() {
  local case_dir rc
  case_dir=$(make_gitlab_case root-cause-gitlab description='Fixes it.')
  write_bug_fix_brief "$case_dir" task-x1 'bug fix'
  add_red_green_run "$case_dir" task-x1 "$MR_URL" "$MR_BASE" t1 red 1
  add_red_green_run "$case_dir" task-x1 "$MR_URL" "$MR_HEAD" t1 green 0
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "root-cause-gitlab: a description with no Root cause line must refuse"
  assert_grep 'Root cause: <one sentence>' "$case_dir/stderr" "root-cause-gitlab: the refusal did not name the line"
  assert_no_grep 'mr merge' "$case_dir/glab.log" "root-cause-gitlab: the merge reached the forge"
  pass "fm-pr-merge reads the Root cause line from a GitLab merge request description"
}

test_bug_fix_needs_a_root_cause_line
test_root_cause_line_gitlab
test_red_green_refuses_a_bug_fix_with_no_log
test_red_green_refuses_red_only
test_red_green_order_and_branch_ancestor
test_red_green_refuses_mismatched_test_ids
test_red_green_allows_a_valid_pair
test_red_green_leaves_other_types_untouched
test_red_green_refuses_a_merge_proof_brief_with_no_type
test_red_green_runs_must_be_at_the_base_and_head
test_red_green_exit_codes_and_output_must_prove_the_runs
test_red_green_unreadable_inputs_refuse
test_red_green_waiver_is_the_attended_allow_red
test_red_green_gitlab_reads_the_merge_base

# Issue auto-close after a merge. The shared gh mock answers the combined
# closing-references read from github-closing.json, each issue read from
# github-issues/<n>.json, and an issue close from the close-fails marker.
# Args: case_dir number state [extra-json-key]
write_issue() {
  local case_dir=$1 number=$2 state=$3 extra=${4:-}
  mkdir -p "$case_dir/github-issues"
  printf '{"number":%s,"state":"%s"%s}\n' "$number" "$state" "${extra:+,$extra}" \
    > "$case_dir/github-issues/$number.json"
}

# Args: case_dir base refs-json body
write_closing() {
  local case_dir=$1 base=$2 refs=$3 body=$4
  jq -n --arg base "$base" --argjson refs "$refs" --arg body "$body" \
    '{baseRefName: $base, closingIssuesReferences: $refs, body: $body}' \
    > "$case_dir/github-closing.json"
}

merge_for_issue_close() {
  local case_dir=$1
  add_gh_mocks "$case_dir" 2020202020202020202020202020202020202020
  : > "$case_dir/gh-axi.log"
  set +e
  run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/71 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  RC=$?
  set -e
}

test_merge_closes_an_open_referenced_issue() {
  local case_dir
  case_dir=$(make_case issue-close-open)
  write_issue "$case_dir" 7 open
  write_closing "$case_dir" main '[{"number":7,"repository":{"name":"repo","owner":{"login":"example"}}}]' ''
  add_gh_mocks "$case_dir" 2020202020202020202020202020202020202020
  merge_for_issue_close "$case_dir"
  expect_code 0 "$RC" "issue-close-open: the merge must succeed (stderr: $(cat "$case_dir/stderr"))"
  grep -qxF 'issue close 7 --repo example/repo --comment Closed automatically: the fix merged in https://github.com/example/repo/pull/71 into main.' "$case_dir/gh.log" \
    || fail "issue-close-open: the open issue was not closed with a comment naming the PR and base"
  assert_grep 'closed: issue #7' "$case_dir/stdout" "issue-close-open: the close was not reported"
  pass "fm-pr-merge closes an open issue the merged PR references"
}

test_merge_skips_an_already_closed_issue() {
  local case_dir
  case_dir=$(make_case issue-close-already-closed)
  write_issue "$case_dir" 8 closed
  write_closing "$case_dir" main '[{"number":8,"repository":{"name":"repo","owner":{"login":"example"}}}]' ''
  merge_for_issue_close "$case_dir"
  expect_code 0 "$RC" "issue-close-already-closed: the merge must succeed"
  assert_no_grep 'issue close ' "$case_dir/gh.log" "issue-close-already-closed: a closed issue was closed again"
  assert_no_grep 'but could not' "$case_dir/stderr" "issue-close-already-closed: a closed issue raised a warning"
  actual_state=$(jq -r '.state' "$case_dir/github-issues/8.json")
  [ "$actual_state" = closed ] || fail "issue-close-already-closed: expected GitHub's closed issue state, got $actual_state"
  pass "fm-pr-merge skips an issue that is already closed"
}

test_merge_closes_body_references_on_a_non_default_base() {
  local case_dir
  case_dir=$(make_case issue-close-non-default-base)
  write_issue "$case_dir" 9 open
  write_issue "$case_dir" 10 open
  write_issue "$case_dir" 11 open
  write_issue "$case_dir" 12 open
  write_issue "$case_dir" 13 open '"pull_request":{}'
  write_issue "$case_dir" 16 open
  write_closing "$case_dir" m2-staging '[{"number":14,"repository":{"name":"other","owner":{"login":"example"}}}]' \
    $'Fixes the thing.\n\nCloses #9\nfixes #10 and Resolves: #11\nSee #12 and closes other/repo#15\nCloses #13\nCloses EXAMPLE/REPO#16'
  merge_for_issue_close "$case_dir"
  expect_code 0 "$RC" "issue-close-non-default-base: the merge must succeed (stderr: $(cat "$case_dir/stderr"))"
  grep -qxF 'issue close 9 --repo example/repo --comment Closed automatically: the fix merged in https://github.com/example/repo/pull/71 into m2-staging.' "$case_dir/gh.log" \
    || fail "issue-close-non-default-base: Closes #9 in the body was not closed with the base named"
  assert_grep 'issue close 10 --repo example/repo ' "$case_dir/gh.log" "issue-close-non-default-base: fixes #10 was not closed"
  assert_grep 'issue close 11 --repo example/repo ' "$case_dir/gh.log" "issue-close-non-default-base: Resolves: #11 was not closed"
  assert_grep 'issue close 16 --repo example/repo ' "$case_dir/gh.log" "issue-close-non-default-base: qualified same-repository reference was not closed"
  assert_no_grep 'issue close 12 ' "$case_dir/gh.log" "issue-close-non-default-base: a mention without a keyword was closed"
  assert_no_grep 'issue close 13 ' "$case_dir/gh.log" "issue-close-non-default-base: a pull request number was closed"
  assert_no_grep 'issue close 14 ' "$case_dir/gh.log" "issue-close-non-default-base: another repository's issue was closed"
  assert_no_grep 'issue close 15 ' "$case_dir/gh.log" "issue-close-non-default-base: a cross-repository reference was closed"
  pass "fm-pr-merge closes body-referenced issues when the base is not the default branch"
}

test_issue_close_failure_never_fails_the_merge() {
  local case_dir
  case_dir=$(make_case issue-close-fails)
  write_issue "$case_dir" 7 open
  : > "$case_dir/github-issues/close-fails"
  write_closing "$case_dir" main '[{"number":7,"repository":{"name":"repo","owner":{"login":"example"}}}]' ''
  merge_for_issue_close "$case_dir"
  expect_code 0 "$RC" "issue-close-fails: a close failure must not fail the merge (stderr: $(cat "$case_dir/stderr"))"
  assert_grep 'warning: merged https://github.com/example/repo/pull/71 but could not close issue #7' "$case_dir/stderr" \
    "issue-close-fails: the failed close was not warned about"
  assert_grep 'verified: https://github.com/example/repo/pull/71 is merged' "$case_dir/stdout" \
    "issue-close-fails: the merge was not reported as verified"

  case_dir=$(make_case issue-close-read-fails)
  FM_TEST_GH_CLOSING_RC=1 merge_for_issue_close "$case_dir"
  expect_code 0 "$RC" "issue-close-read-fails: an unreadable reference list must not fail the merge"
  assert_grep 'could not read the issues it fixes; no issue was closed' "$case_dir/stderr" \
    "issue-close-read-fails: the unreadable list was not warned about"
  assert_no_grep 'issue close ' "$case_dir/gh.log" "issue-close-read-fails: an issue was closed with no readable list"
  pass "fm-pr-merge reports an issue close failure without failing or undoing the merge"
}

test_merge_closes_an_open_referenced_issue
test_merge_skips_an_already_closed_issue
test_merge_closes_body_references_on_a_non_default_base
test_issue_close_failure_never_fails_the_merge
