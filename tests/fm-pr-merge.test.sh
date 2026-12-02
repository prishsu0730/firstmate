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

# Append one review report line to the task's durable review record.
# Args: case_dir task_id pr_url head reviewer [verdict]
add_review() {
  local case_dir=$1 id=$2 url=$3 head=$4 reviewer=$5 verdict=${6:-no merge-blocking finding}
  mkdir -p "$case_dir/home/data/$id"
  printf '%s|%s|%s|%s\n' "$url" "$head" "$reviewer" "$verdict" >> "$case_dir/home/data/$id/reviews"
}

# A required check that never reported has no entry in the rollup at all, so
# it can only be found missing by reading the forge's own required set. Each
# case drives the GitHub path through the public entrypoint with a faked forge.
# Args: case_dir pr_number [merge args]...; sets RC.
run_required_case() {
  local case_dir=$1 number=$2
  shift 2
  set +e
  run_pr_merge "$case_dir" task-x1 "https://github.com/example/repo/pull/$number" "$@" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  RC=$?
  set -e
}

test_required_producer_identity() {
  local case_dir head kind variant expected app
  head=a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1
  for kind in classic ruleset; do
    for variant in wrong correct unreadable malformed stale waived; do
      case_dir=$(make_case "required-producer-$kind-$variant")
      add_gh_mocks "$case_dir" "$head"
      write_github_required "$case_dir" "$kind:ci"
      if [ "$kind" = classic ]; then
        jq '.protection.required_status_checks.checks[0].app_id = 15368' \
          "$case_dir/github-branch.json" > "$case_dir/updated.json"
        mv "$case_dir/updated.json" "$case_dir/github-branch.json"
      else
        jq '.[1].parameters.required_status_checks[0].integration_id = 15368' \
          "$case_dir/github-required-rules.json" > "$case_dir/updated.json"
        mv "$case_dir/updated.json" "$case_dir/github-required-rules.json"
      fi
      app=42
      [ "$variant" != correct ] || app=15368
      printf '{"check_runs":[{"name":"ci","app":{"id":%s},"head_sha":"%s"}]}\n' \
        "$app" "$head" > "$case_dir/github-runs.json"
      case "$variant" in
        unreadable) rm "$case_dir/github-runs.json" ;;
        malformed) printf '{}' > "$case_dir/github-runs.json" ;;
        stale) printf '{"check_runs":[{"name":"ci","app":{"id":15368},"head_sha":"bbbb"}]}' > "$case_dir/github-runs.json" ;;
      esac
      expected=1
      if [ "$variant" = waived ]; then
        run_required_case "$case_dir" 110 --attended-override --allow-missing ci -- --admin
        expected=0
      else
        run_required_case "$case_dir" 110 --attended-override -- --admin
        [ "$variant" != correct ] || expected=0
      fi
      expect_code "$expected" "$RC" "producer-$kind-$variant: $(cat "$case_dir/stderr")"
      if [ "$expected" = 1 ]; then
        assert_grep "required check 'ci' has not reported" "$case_dir/stderr" "producer absence not reported"
        assert_no_grep 'pr merge' "$case_dir/gh.log" "wrong producer reached merge"
      else
        assert_grep 'pr merge' "$case_dir/gh.log" "accepted producer did not merge"
      fi
      case "$variant" in
        unreadable|malformed|stale)
          assert_grep 'required check producers at head' "$case_dir/stderr" "producer read error not reported" ;;
      esac
    done
  done
  pass "fm-pr-merge enforces required producer identity and named waivers"
}

# A commit status carries no app id to compare, so an app-bound required context
# that arrives as a green status matches by name, while the same context left
# unreported still refuses.
test_app_bound_required_status_context_matches_by_name() {
  local case_dir head kind variant
  head=a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7a7
  for kind in classic ruleset; do
    for variant in reported absent; do
      case_dir=$(make_case "required-app-status-$kind-$variant")
      add_gh_mocks "$case_dir" "$head"
      if [ "$variant" = reported ]; then
        write_github_rollup_json "$case_dir" "$head" \
          "$(check_run ci COMPLETED SUCCESS)" \
          "$(status_context 'license/cla' SUCCESS)"
      fi
      write_github_required "$case_dir" "$kind:license/cla"
      if [ "$kind" = classic ]; then
        jq '.protection.required_status_checks.checks[0].app_id = 865473' \
          "$case_dir/github-branch.json" > "$case_dir/updated.json"
        mv "$case_dir/updated.json" "$case_dir/github-branch.json"
      else
        jq '.[1].parameters.required_status_checks[0].integration_id = 865473' \
          "$case_dir/github-required-rules.json" > "$case_dir/updated.json"
        mv "$case_dir/updated.json" "$case_dir/github-required-rules.json"
      fi
      printf '{"check_runs":[{"name":"ci","app":{"id":42},"head_sha":"%s"}]}\n' \
        "$head" > "$case_dir/github-runs.json"
      run_required_case "$case_dir" 111
      if [ "$variant" = reported ]; then
        expect_code 0 "$RC" "app-status-$kind-reported: a green app-bound status must merge: $(cat "$case_dir/stderr")"
        assert_logged_gh_merge "$case_dir" 111 example/repo --squash
      else
        expect_code 1 "$RC" "app-status-$kind-absent: an unreported app-bound status must refuse"
        assert_grep "required check 'license/cla' has not reported" "$case_dir/stderr" \
          "app-status-$kind-absent: the unreported status was not named"
        assert_no_grep 'pr merge' "$case_dir/gh.log" \
          "app-status-$kind-absent: gh pr merge ran with the status unreported"
      fi
    done
  done
  pass "fm-pr-merge matches an app-bound required commit status by name"
}

test_required_partial_reads_report_all_failures() {
  local case_dir head variant
  head=a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1
  for variant in branch rules both; do
    case_dir=$(make_case "required-partial-$variant")
    add_gh_mocks "$case_dir" "$head"
    write_github_required "$case_dir" classic:validate ruleset:lint
    case "$variant" in
      branch|both) printf 'read failed' > "$case_dir/github-branch-fail" ;;
    esac
    case "$variant" in
      rules|both) printf 'read failed' > "$case_dir/github-required-rules-fail" ;;
    esac
    run_required_case "$case_dir" 111
    expect_code 1 "$RC" "partial-$variant must refuse"
    case "$variant" in
      branch|both) assert_grep 'branch protection summary for base branch main could not be read' "$case_dir/stderr" "lost branch error" ;;
    esac
    case "$variant" in
      rules|both) assert_grep 'branch rules for base branch main could not be read' "$case_dir/stderr" "lost rules error" ;;
    esac
    case "$variant" in
      branch) assert_grep "required check 'lint' has not reported" "$case_dir/stderr" "lost rules requirement" ;;
      rules) assert_grep "required check 'validate' has not reported" "$case_dir/stderr" "lost classic requirement" ;;
    esac
    assert_no_grep 'pr merge' "$case_dir/gh.log" "partial read reached merge"
  done
  pass "fm-pr-merge reports known missing checks and all independent read errors"
}

test_required_check_that_never_reported_refuses() {
  local case_dir head kind
  head=a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1
  for kind in classic ruleset; do
    case_dir=$(make_case "github-required-absent-$kind")
    add_gh_mocks "$case_dir" "$head"
    write_github_required "$case_dir" "$kind:ci" "$kind:validate"
    run_required_case "$case_dir" 90
    expect_code 1 "$RC" "required-absent-$kind: an unreported required check must refuse"
    assert_grep "required check 'validate' has not reported at head $head" "$case_dir/stderr" \
      "required-absent-$kind: the unreported required check was not named"
    assert_grep 'these required checks have not reported: validate' "$case_dir/stderr" \
      "required-absent-$kind: the summary did not name the unreported check"
    assert_no_grep "required check 'ci'" "$case_dir/stderr" \
      "required-absent-$kind: a reported green required check was called missing"
    assert_no_grep 'pr merge' "$case_dir/gh.log" \
      "required-absent-$kind: gh pr merge ran with a required check unreported"
    assert_no_grep 'verified: ' "$case_dir/stderr" \
      "required-absent-$kind: the refusal still claimed a verified head"
  done
  pass "fm-pr-merge refuses when a required check from branch protection or a ruleset never reported"
}

test_required_checks_reported_and_green_merge() {
  local case_dir head
  head=a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2
  case_dir=$(make_case github-required-present)
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run ci COMPLETED SUCCESS)" \
    "$(status_context 'license/cla' SUCCESS)"
  write_github_required "$case_dir" classic:ci ruleset:license/cla ruleset:ci
  run_required_case "$case_dir" 91
  expect_code 0 "$RC" "required-present: every required check reported and green must merge: $(cat "$case_dir/stderr")"
  assert_grep 'api repos/example/repo/branches/main' "$case_dir/gh.log" \
    "required-present: the branch protection summary was not read"
  assert_grep 'api --paginate repos/example/repo/rules/branches/main' "$case_dir/gh.log" \
    "required-present: the branch rules were not read"
  assert_grep "every unwaived required check reported and every unwaived check green at head $head" \
    "$case_dir/stderr" "required-present: the verified line did not state the required checks reported"
  assert_logged_gh_merge "$case_dir" 91 example/repo --squash
  pass "fm-pr-merge merges when every required check reported and is green"
}

test_red_and_unreported_checks_are_reported_together() {
  local case_dir head
  head=a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3
  case_dir=$(make_case github-red-and-unreported)
  add_gh_mocks "$case_dir" "$head"
  write_github_rollup_json "$case_dir" "$head" \
    "$(check_run lint COMPLETED FAILURE)"
  sed 's/"isDraft":false/"isDraft":true/' "$case_dir/github-view.json" > "$case_dir/view.tmp"
  mv "$case_dir/view.tmp" "$case_dir/github-view.json"
  write_github_required "$case_dir" classic:lint ruleset:validate
  run_required_case "$case_dir" 92
  expect_code 1 "$RC" "red-and-unreported: must refuse"
  assert_grep 'the pull request is a draft' "$case_dir/stderr" \
    "red-and-unreported: the draft condition was dropped"
  assert_grep "check 'lint' is not green" "$case_dir/stderr" \
    "red-and-unreported: the red check was dropped"
  assert_grep "required check 'validate' has not reported" "$case_dir/stderr" \
    "red-and-unreported: the unreported required check was dropped"
  assert_grep 'these checks are not green: lint' "$case_dir/stderr" \
    "red-and-unreported: the red summary was dropped"
  assert_grep 'these required checks have not reported: validate' "$case_dir/stderr" \
    "red-and-unreported: the unreported summary was dropped"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "red-and-unreported: gh pr merge ran"
  pass "fm-pr-merge reports a red check and an unreported required check together with every other failure"
}

test_unreadable_required_set_refuses() {
  local case_dir head label
  head=a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4
  for label in branch-read-fails branch-shape rules-read-fails rules-forbidden rules-shape; do
    case_dir=$(make_case "github-required-unreadable-$label")
    add_gh_mocks "$case_dir" "$head"
    case "$label" in
      branch-read-fails)
        printf 'gh: Not Found (HTTP 404)\n' > "$case_dir/github-branch-fail"
        ;;
      branch-shape)
        printf '{"name":"main","protected":true}\n' > "$case_dir/github-branch.json"
        ;;
      rules-read-fails)
        printf 'gh: Not Found (HTTP 404)\n' > "$case_dir/github-required-rules-fail"
        ;;
      rules-forbidden)
        printf 'gh: Resource not accessible by personal access token (HTTP 403)\n' \
          > "$case_dir/github-required-rules-fail"
        ;;
      rules-shape)
        printf '[{"type":"required_status_checks","parameters":{}}]\n' \
          > "$case_dir/github-required-rules.json"
        ;;
    esac
    # A waiver names one check, so it can never stand in for a required set
    # that could not be read.
    run_required_case "$case_dir" 93 --allow-missing validate
    expect_code 1 "$RC" "required-unreadable-$label: an unreadable required set must refuse"
    case "$label" in
      branch-*)
        assert_grep 'the branch protection summary for base branch main could not be read, so a required check that has not reported cannot be ruled out' \
          "$case_dir/stderr" "required-unreadable-$label: the refusal did not name the unreadable source"
        ;;
      rules-*)
        assert_grep 'the branch rules for base branch main could not be read, so a required check that has not reported cannot be ruled out' \
          "$case_dir/stderr" "required-unreadable-$label: the refusal did not name the unreadable source"
        ;;
    esac
    assert_no_grep 'pr merge' "$case_dir/gh.log" \
      "required-unreadable-$label: gh pr merge ran on an unreadable required set"
  done

  # GitHub's plan-gated refusal means the repository cannot have branch rules
  # at all, which is a readable answer, so the classic set alone decides.
  case_dir=$(make_case github-required-plan-gated)
  add_gh_mocks "$case_dir" "$head"
  printf 'gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)\n' \
    > "$case_dir/github-required-rules-fail"
  run_required_case "$case_dir" 94
  expect_code 0 "$RC" "required-plan-gated: a plan without branch rules must not read as unreadable: $(cat "$case_dir/stderr")"
  assert_logged_gh_merge "$case_dir" 94 example/repo --squash

  case_dir=$(make_case github-required-plan-gated-classic-absent)
  add_gh_mocks "$case_dir" "$head"
  write_github_required "$case_dir" classic:validate
  printf 'gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)\n' \
    > "$case_dir/github-required-rules-fail"
  run_required_case "$case_dir" 95
  expect_code 1 "$RC" "required-plan-gated-classic-absent: a classic required check must still be enforced"
  assert_grep "required check 'validate' has not reported" "$case_dir/stderr" \
    "required-plan-gated-classic-absent: the unreported classic check was not named"
  pass "fm-pr-merge refuses when the required checks cannot be read, and tells a plan without rules apart"
}

test_allow_missing_waives_only_the_named_unreported_check() {
  local case_dir head
  head=a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5

  case_dir=$(make_case github-allow-missing-named)
  add_gh_mocks "$case_dir" "$head"
  write_github_required "$case_dir" classic:ci ruleset:validate
  run_required_case "$case_dir" 96 --allow-missing validate
  expect_code 0 "$RC" "allow-missing-named: the named waiver should merge: $(cat "$case_dir/stderr")"
  assert_logged_gh_merge "$case_dir" 96 example/repo --squash

  case_dir=$(make_case github-allow-missing-other-missing)
  add_gh_mocks "$case_dir" "$head"
  write_github_required "$case_dir" ruleset:validate ruleset:e2e
  run_required_case "$case_dir" 97 --allow-missing validate
  expect_code 1 "$RC" "allow-missing-other-missing: another unreported check must still refuse"
  assert_grep "required check 'e2e' has not reported" "$case_dir/stderr" \
    "allow-missing-other-missing: the other unreported check was not named"
  assert_no_grep "required check 'validate'" "$case_dir/stderr" \
    "allow-missing-other-missing: the waived check was still reported"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "allow-missing-other-missing: gh pr merge ran with an unwaived unreported check"

  case_dir=$(make_case github-allow-missing-other-red)
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint
  write_github_required "$case_dir" ruleset:validate
  run_required_case "$case_dir" 98 --allow-missing validate
  expect_code 1 "$RC" "allow-missing-other-red: a red check must still refuse"
  assert_grep "check 'lint' is not green" "$case_dir/stderr" \
    "allow-missing-other-red: the red check was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "allow-missing-other-red: gh pr merge ran with a red check"

  # The waiver covers absence only: a required check that did report red is
  # not missing, and waiving it takes --allow-red.
  case_dir=$(make_case github-allow-missing-names-red)
  add_gh_mocks "$case_dir" "$head"
  write_github_red_json "$case_dir" "$head" lint
  write_github_required "$case_dir" classic:lint
  run_required_case "$case_dir" 99 --allow-missing lint
  expect_code 1 "$RC" "allow-missing-names-red: a reported red check must not be waived as missing"
  assert_grep "check 'lint' is not green" "$case_dir/stderr" \
    "allow-missing-names-red: the red check was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "allow-missing-names-red: gh pr merge ran with a red required check"
  pass "fm-pr-merge --allow-missing waives only its named unreported check"
}

test_allow_missing_follows_the_allow_red_rules() {
  local case_dir head
  head=a6a6a6a6a6a6a6a6a6a6a6a6a6a6a6a6a6a6a6a6

  case_dir=$(make_case github-allow-missing-equals)
  add_gh_mocks "$case_dir" "$head"
  write_github_required "$case_dir" ruleset:validate
  run_required_case "$case_dir" 100 --allow-missing=validate
  expect_code 2 "$RC" "allow-missing-equals: the equals form must be refused"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "allow-missing-equals: gh pr merge ran for the equals form"

  case_dir=$(make_case github-allow-missing-duplicate)
  add_gh_mocks "$case_dir" "$head"
  write_github_required "$case_dir" ruleset:validate ruleset:e2e
  run_required_case "$case_dir" 101 --allow-missing validate --allow-missing e2e
  expect_code 2 "$RC" "allow-missing-duplicate: a second waiver must be refused"
  assert_grep '--allow-missing may be specified only once' "$case_dir/stderr" \
    "allow-missing-duplicate: the refusal did not say single use"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "allow-missing-duplicate: gh pr merge ran for two waivers"

  case_dir=$(make_case github-allow-missing-away)
  add_gh_mocks "$case_dir" "$head"
  write_github_required "$case_dir" ruleset:validate
  write_away_record "$case_dir" --words 'merge task-x1 when green'
  run_required_case "$case_dir" 102 --allow-missing validate
  expect_code 2 "$RC" "allow-missing-away: the waiver must be refused while away"
  assert_grep '--allow-missing is attended-only' "$case_dir/stderr" \
    "allow-missing-away: the refusal did not name attended-only"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "allow-missing-away: gh pr merge ran despite an away waiver"

  case_dir=$(make_case github-allow-missing-away-after-view)
  add_gh_mocks "$case_dir" "$head"
  write_github_required "$case_dir" ruleset:validate
  write_away_record "$case_dir" --words 'merge task-x1 when green'
  mv "$case_dir/state/.afk-contract" "$case_dir/away-record-after-view"
  run_required_case "$case_dir" 102 --allow-missing validate
  expect_code 2 "$RC" "allow-missing-away-after-view: late away publication must refuse the waiver"
  assert_grep '--allow-missing is attended-only' "$case_dir/stderr" \
    "allow-missing-away-after-view: the late refusal did not name attended-only"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "allow-missing-away-after-view: gh pr merge ran after late away publication"

  case_dir=$(make_case github-unreported-away)
  add_gh_mocks "$case_dir" "$head"
  write_github_required "$case_dir" ruleset:validate
  write_away_record "$case_dir" --words 'merge task-x1 when green'
  run_required_case "$case_dir" 103
  expect_code 1 "$RC" "unreported-away: the away record must not waive an unreported check"
  assert_no_grep 'pr merge' "$case_dir/gh.log" \
    "unreported-away: gh pr merge ran with an unreported check while away"

  case_dir=$(make_gitlab_case gitlab-allow-missing)
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" --allow-missing validate \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  RC=$?
  set -e
  expect_code 2 "$RC" "gitlab-allow-missing: the waiver must not apply on GitLab"
  assert_grep '--allow-missing does not apply to GitLab' "$case_dir/stderr" \
    "gitlab-allow-missing: the refusal did not name GitLab"
  [ ! -s "$case_dir/glab.log" ] || fail "gitlab-allow-missing: glab ran despite the waiver"
  pass "fm-pr-merge --allow-missing is single use, attended-only, and GitHub-only like --allow-red"
}
test_required_check_that_never_reported_refuses
test_required_checks_reported_and_green_merge
test_red_and_unreported_checks_are_reported_together
test_unreadable_required_set_refuses
test_allow_missing_waives_only_the_named_unreported_check
test_allow_missing_follows_the_allow_red_rules

test_required_producer_identity
test_app_bound_required_status_context_matches_by_name
test_required_partial_reads_report_all_failures

# A task with a recorded allowed-file list is refused when its live pull request
# changes a file outside it, and a task with no list is untouched. The shared
# gh mock is wrapped so the pull request's file list can be served and failed;
# every other call falls through to it unchanged.
FILE_BOUNDARY_HEAD=f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1

# add_pr_files_mock <case_dir> <path>...: serve these paths as the pull
# request's changed files; a pr-files-fail marker in the case dir fails the read.
add_pr_files_mock() {
  local case_dir=$1 path out='' sep=''
  shift
  for path in "$@"; do
    out="$out$sep{\"filename\":\"$path\"}"
    sep=,
  done
  printf '[%s]\n' "$out" > "$case_dir/pr-files.json"
  mv "$case_dir/fakebin/gh" "$case_dir/fakebin/gh-base"
  cat > "$case_dir/fakebin/gh" <<'SH'
#!/usr/bin/env bash
case_dir=$(cd "$(dirname "$0")/.." && pwd)
if [ "${1:-} ${2:-}" = "api --paginate" ]; then
  case " $* " in
    *"/pulls/"*"/files "*)
      printf '%s\n' "$*" >> "$case_dir/gh.log"
      [ ! -e "$case_dir/pr-files-fail" ] || exit 1
      expr=
      prev=
      for arg in "$@"; do
        [ "$prev" = --jq ] && expr=$arg
        prev=$arg
      done
      exec jq -r "${expr:-.}" "$case_dir/pr-files.json"
      ;;
  esac
fi
exec "$(dirname "$0")/gh-base" "$@"
SH
  chmod +x "$case_dir/fakebin/gh"
}

# write_boundary_list <case_dir> <entry>...: record the task's allowed-file list.
write_boundary_list() {
  local case_dir=$1
  shift
  mkdir -p "$case_dir/home/data/task-x1"
  printf '%s\n' "$@" > "$case_dir/home/data/task-x1/allowed-files"
}

# bind_boundary_pr <case_dir> <number>: the task already owns this pull request,
# as it does by the time a ship's PR is ready.
bind_boundary_pr() {
  printf 'pr=https://github.com/example/repo/pull/%s\n' "$2" >> "$1/state/task-x1.meta"
}

test_file_boundary_in_list_merges() {
  local case_dir
  case_dir=$(make_case boundary-in-list)
  bind_boundary_pr "$case_dir" 41
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/fm-brief.sh tests/fm-brief.test.sh
  write_boundary_list "$case_dir" bin/fm-brief.sh 'tests/fm-brief*.test.sh'
  run_required_case "$case_dir" 41
  expect_code 0 "$RC" "boundary-in-list: an in-list change must merge (stderr: $(cat "$case_dir/stderr"))"
  assert_grep '/pulls/41/files' "$case_dir/gh.log" "boundary-in-list: the live file list was not read"
  assert_grep 'file boundary ok for task task-x1' "$case_dir/stderr" \
    "boundary-in-list: the verdict was not reported"
  assert_logged_gh_merge "$case_dir" 41 example/repo --squash
  pass "fm-pr-merge merges a task whose live files are all in its allowed list"
}

test_file_boundary_extra_file_refuses_and_is_named() {
  local case_dir
  case_dir=$(make_case boundary-extra)
  bind_boundary_pr "$case_dir" 42
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/fm-brief.sh bin/fm-spawn.sh
  write_boundary_list "$case_dir" bin/fm-brief.sh
  run_required_case "$case_dir" 42
  expect_code 1 "$RC" "boundary-extra: a file outside the list must refuse the merge"
  assert_grep 'the file boundary recorded for task task-x1 is not met' "$case_dir/stderr" \
    "boundary-extra: the refusal was not stated"
  assert_grep 'bin/fm-spawn.sh' "$case_dir/stderr" "boundary-extra: the extra file was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "boundary-extra: the merge reached the forge"
  pass "fm-pr-merge refuses a live pull request with a file outside the allowed list, naming it"
}

test_file_boundary_absent_list_changes_nothing() {
  local case_dir
  case_dir=$(make_case boundary-absent)
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/anything.sh docs/at-all.md
  run_required_case "$case_dir" 43
  expect_code 0 "$RC" "boundary-absent: a task with no list must merge (stderr: $(cat "$case_dir/stderr"))"
  assert_no_grep '/pulls/43/files' "$case_dir/gh.log" "boundary-absent: the file list was read for a task with no list"
  assert_no_grep 'boundary' "$case_dir/stderr" "boundary-absent: the merge said something about a boundary"
  assert_logged_gh_merge "$case_dir" 43 example/repo --squash
  pass "fm-pr-merge reads no file list and says nothing for a task with no allowed list"
}

test_file_boundary_unreadable_file_list_refuses() {
  local case_dir
  case_dir=$(make_case boundary-unreadable)
  bind_boundary_pr "$case_dir" 44
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/fm-brief.sh
  write_boundary_list "$case_dir" bin/fm-brief.sh
  : > "$case_dir/pr-files-fail"
  run_required_case "$case_dir" 44
  expect_code 1 "$RC" "boundary-unreadable: an unreadable file list must not merge"
  assert_grep 'could not read the changed files' "$case_dir/stderr" \
    "boundary-unreadable: the refusal did not say why"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "boundary-unreadable: the merge reached the forge"
  pass "fm-pr-merge refuses when a recorded boundary's live file list cannot be read"
}

test_file_boundary_on_gitlab_refuses() {
  local case_dir rc
  case_dir=$(make_gitlab_case boundary-gitlab)
  printf 'pr=%s\n' "$MR_URL" >> "$case_dir/state/task-x1.meta"
  write_boundary_list "$case_dir" bin/fm-brief.sh
  set +e
  run_pr_merge "$case_dir" task-x1 "$MR_URL" \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  rc=$?
  set -e
  expect_code 1 "$rc" "boundary-gitlab: a boundary this forge cannot be checked against must not merge"
  assert_grep 'the file boundary recorded for task task-x1 is not met' "$case_dir/stderr" \
    "boundary-gitlab: the refusal was not stated"
  [ -z "$(glab_merge_line "$case_dir/glab.log")" ] || fail "boundary-gitlab: glab was asked to merge"
  pass "fm-pr-merge refuses a bounded task on a forge whose file list it cannot read"
}

test_file_boundary_in_list_merges
test_file_boundary_extra_file_refuses_and_is_named
test_file_boundary_absent_list_changes_nothing
test_file_boundary_unreadable_file_list_refuses
test_file_boundary_on_gitlab_refuses

test_file_boundary_wrong_task_id_refuses() {
  local case_dir
  case_dir=$(make_case boundary-wrong-id)
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/fm-brief.sh bin/fm-spawn.sh
  write_boundary_list "$case_dir" bin/fm-brief.sh
  bind_boundary_pr "$case_dir" 47
  fm_write_meta "$case_dir/state/task-y1.meta" \
    "window=fm-task-y1" \
    "worktree=$case_dir/wt" \
    "project=$case_dir/project" \
    "kind=ship" \
    "mode=no-mistakes"
  set +e
  run_pr_merge "$case_dir" task-y1 https://github.com/example/repo/pull/47 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  RC=$?
  set -e
  expect_code 1 "$RC" "boundary-wrong-id: a bounded task's pull request must not merge under another task id"
  assert_grep 'bound to task task-x1, which has a file boundary' "$case_dir/stderr" \
    "boundary-wrong-id: the owning task was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "boundary-wrong-id: the merge reached the forge"
  pass "fm-pr-merge refuses a bounded task's pull request under a task id that has no boundary"
}

test_file_boundary_lost_list_refuses() {
  local case_dir
  case_dir=$(make_case boundary-lost)
  bind_boundary_pr "$case_dir" 48
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/fm-brief.sh
  mkdir -p "$case_dir/home/data/task-x1"
  printf '%s\n' '# Allowed files' 'File boundary: required' > "$case_dir/home/data/task-x1/brief.md"
  run_required_case "$case_dir" 48
  expect_code 1 "$RC" "boundary-lost: a briefed-with-a-list task whose list is gone must not merge"
  assert_grep 'cannot be read' "$case_dir/stderr" "boundary-lost: the refusal did not say why"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "boundary-lost: the merge reached the forge"

  printf '%s\n' '# Task' 'no boundary here' '## Risk and review' \
    'Type: feature' 'Review tier: LOW (No Greptile / Base / Plus / Apex)' > "$case_dir/home/data/task-x1/brief.md"
  run_required_case "$case_dir" 48
  expect_code 0 "$RC" "boundary-lost: a brief with no boundary line is a task with no boundary (stderr: $(cat "$case_dir/stderr"))"
  pass "fm-pr-merge refuses a lost boundary record, and leaves a never-bounded task alone"
}

test_file_boundary_wrong_task_id_refuses
test_file_boundary_lost_list_refuses

# write_boundary_marker <case_dir>: the state-side marker bin/fm-brief.sh leaves
# for a task briefed with a list, which outlives the task's data directory.
write_boundary_marker() {
  printf 'File boundary: required\n' > "$1/state/task-x1.file-boundary"
}

test_file_boundary_deleted_task_directory_refuses() {
  local case_dir
  case_dir=$(make_case boundary-dir-present)
  bind_boundary_pr "$case_dir" 49
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/fm-brief.sh
  write_boundary_list "$case_dir" bin/fm-brief.sh
  write_boundary_marker "$case_dir"
  run_required_case "$case_dir" 49
  expect_code 0 "$RC" "boundary-dir-present: a bounded in-list change must still merge (stderr: $(cat "$case_dir/stderr"))"
  assert_logged_gh_merge "$case_dir" 49 example/repo --squash

  case_dir=$(make_case boundary-dir-deleted)
  bind_boundary_pr "$case_dir" 50
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/fm-brief.sh
  write_boundary_list "$case_dir" bin/fm-brief.sh
  write_boundary_marker "$case_dir"
  rm -rf "$case_dir/home/data/task-x1"
  run_required_case "$case_dir" 50
  expect_code 1 "$RC" "boundary-dir-deleted: losing the task's data directory must not read as no boundary"
  assert_grep 'cannot be read' "$case_dir/stderr" "boundary-dir-deleted: the refusal did not say why"
  assert_grep 'task-x1.file-boundary' "$case_dir/stderr" "boundary-dir-deleted: the state marker was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "boundary-dir-deleted: the merge reached the forge"
  pass "fm-pr-merge refuses a bounded task whose data directory was deleted, and merges it while intact"
}

test_file_boundary_deleted_directory_of_the_owner_refuses_a_wrong_id() {
  local case_dir
  case_dir=$(make_case boundary-owner-dir-deleted)
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  add_pr_files_mock "$case_dir" bin/fm-brief.sh bin/fm-spawn.sh
  bind_boundary_pr "$case_dir" 51
  write_boundary_marker "$case_dir"
  fm_write_meta "$case_dir/state/task-y1.meta" \
    "window=fm-task-y1" \
    "worktree=$case_dir/wt" \
    "project=$case_dir/project" \
    "kind=ship" \
    "mode=no-mistakes"
  set +e
  run_pr_merge "$case_dir" task-y1 https://github.com/example/repo/pull/51 \
    > "$case_dir/stdout" 2> "$case_dir/stderr"
  RC=$?
  set -e
  expect_code 1 "$RC" "boundary-owner-dir-deleted: an owner whose directory is gone must still stop a wrong id"
  assert_grep 'bound to task task-x1, which has a file boundary' "$case_dir/stderr" \
    "boundary-owner-dir-deleted: the owning task was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "boundary-owner-dir-deleted: the merge reached the forge"
  pass "fm-pr-merge refuses a wrong task id even when the owning task's data directory is gone"
}

test_file_boundary_unreadable_task_record_refuses() {
  local case_dir
  # A pull request no other task claims, with an unrelated readable record
  # beside it: the merge is the ordinary one.
  case_dir=$(make_case boundary-other-record-readable)
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  fm_write_meta "$case_dir/state/task-z1.meta" \
    "window=fm-task-z1" \
    "project=$case_dir/project" \
    "kind=ship" \
    "mode=no-mistakes" \
    "pr=https://github.com/example/repo/pull/999"
  run_required_case "$case_dir" 52
  expect_code 0 "$RC" "boundary-other-record-readable: an unrelated readable record must not stop a merge (stderr: $(cat "$case_dir/stderr"))"
  assert_logged_gh_merge "$case_dir" 52 example/repo --squash

  # A record that cannot be followed might be the bounded owner of this pull
  # request; it is refused, not skipped.
  case_dir=$(make_case boundary-other-record-dangling)
  add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
  ln -s "$case_dir/nowhere" "$case_dir/state/task-z1.meta"
  run_required_case "$case_dir" 53
  expect_code 1 "$RC" "boundary-other-record-dangling: a task record that cannot be read must not be skipped"
  assert_grep 'task record of task-z1 cannot be read' "$case_dir/stderr" \
    "boundary-other-record-dangling: the unreadable record was not named"
  assert_no_grep 'pr merge' "$case_dir/gh.log" "boundary-other-record-dangling: the merge reached the forge"

  if [ "$(id -u)" -ne 0 ]; then
    case_dir=$(make_case boundary-other-record-mode-000)
    add_gh_mocks "$case_dir" "$FILE_BOUNDARY_HEAD"
    fm_write_meta "$case_dir/state/task-z1.meta" \
      "window=fm-task-z1" \
      "project=$case_dir/project" \
      "kind=ship" \
      "mode=no-mistakes" \
      "pr=https://github.com/example/repo/pull/54"
    chmod 000 "$case_dir/state/task-z1.meta"
    run_required_case "$case_dir" 54
    chmod 644 "$case_dir/state/task-z1.meta"
    expect_code 1 "$RC" "boundary-other-record-mode-000: an unreadable task record must not be skipped"
    assert_grep 'task record of task-z1 cannot be read' "$case_dir/stderr" \
      "boundary-other-record-mode-000: the unreadable record was not named"
    assert_no_grep 'pr merge' "$case_dir/gh.log" "boundary-other-record-mode-000: the merge reached the forge"
  fi
  pass "fm-pr-merge refuses when another task's record cannot be read, and ignores a readable unrelated one"
}

test_file_boundary_deleted_task_directory_refuses
test_file_boundary_deleted_directory_of_the_owner_refuses_a_wrong_id
test_file_boundary_unreadable_task_record_refuses

# Full messages come from the paginated forge response, including bodies.
test_commit_address_boundaries_and_bodies() {
  local mode case_dir rc message subject head
  head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  for mode in body period ellipsis hyphen slash underscore leading-period leading-hyphen leading-slash leading-underscore tokens clean controls later-page; do
    case_dir=$(make_case "commit-address-$mode")
    add_gh_mocks "$case_dir" "$head"
    subject='fix: preserve merge refusal'
    case "$mode" in
      body) message=$'fix: preserve merge refusal\n\nThanks, cApTaIn!' ;;
      period) message='Thanks, Captain.' ;;
      ellipsis) message='Captain... added tests' ;;
      hyphen) message=$'fix: preserve merge refusal\n\nCaptain- added tests' ;;
      slash) message='fix: /Captain/' ;;
      underscore) message='fix: Captain_' ;;
      leading-period) message='fix: .Captain' ;;
      leading-hyphen) message='fix: -Captain' ;;
      leading-slash) message='fix: /Captain' ;;
      leading-underscore) message='fix: _Captain' ;;
      tokens) message=$'fix(captain-hold): preserve merge refusal\n\ndata/captain.md fm-captain-hold.sh captain-hold captain_hold captain.md captain/log data/captain data.captain data-captain data_captain captains precaptain captain2' ;;
      clean) message=$'fix: preserve merge refusal\n\nAdded regression tests.' ;;
      controls) subject=$'fix: Captain, added tests\033]52;c;payload\a\r'; message=$subject ;;
      later-page) message='CAPTAIN: added tests' ;;
    esac
    jq -n --arg head "$head" --arg message "$message" --arg mode "$mode" '
      if $mode == "later-page" then
        [(range(0; 100) | {sha: "earlier", commit: {message: "fix: clean"}})],
        [{sha: $head, commit: {message: $message}}]
        | .
      else [{sha: $head, commit: {message: $message}}] end
      ' | jq -s '.' > "$case_dir/github-commits.json"
    set +e
    FM_TEST_GH_COMMITS_JSON="$case_dir/github-commits.json" \
      run_pr_merge "$case_dir" task-x1 https://github.com/example/repo/pull/401 > "$case_dir/stdout" 2> "$case_dir/stderr"
    rc=$?
    set -e
    case "$mode" in
      tokens|clean)
        expect_code 0 "$rc" "commit-address-$mode: clean message must merge"
        assert_grep 'pr merge' "$case_dir/gh.log" "commit-address-$mode: merge missing"
        ;;
      *)
        expect_code 1 "$rc" "commit-address-$mode: address must refuse"
        assert_grep 'aaaaaaaa' "$case_dir/stderr" "commit-address-$mode: missing short SHA"
        assert_grep 'reword before merge' "$case_dir/stderr" "commit-address-$mode: missing remedy"
        assert_no_grep 'pr merge' "$case_dir/gh.log" "commit-address-$mode: merge ran"
        if [ "$mode" = body ]; then
          assert_grep "$subject" "$case_dir/stderr" "commit-address-body: missing subject"
        fi
        if LC_ALL=C grep -q $'[\001-\010\013-\037\177]' "$case_dir/stderr"; then
          fail "commit-address-$mode: stderr emitted a control byte"
        fi
        ;;
    esac
  done
  pass "fm-pr-merge checks bodies and later pages, escapes controls, and permits joined tokens and clean messages"
}

test_commit_address_boundaries_and_bodies

# --- review-tier merge gate --------------------------------------------------

REVIEW_URL=https://github.com/example/repo/pull/610
REVIEW_HEAD=6106106106106106106106106106106106106106
REVIEW_OLD_HEAD=1111111111111111111111111111111111111111

# A fresh GitHub case whose brief carries the given tier text. Sets CASE.
# Args: case_name tier_text
make_review_case() {
  CASE=$(make_case "$1")
  add_gh_mocks "$CASE" "$REVIEW_HEAD"
  write_review_tier_brief "$CASE" task-x1 "$2"
}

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

test_review_tier_scaffold_forms_merge() {
  local tier needed n case_dir url head provider rc
  for provider in github gitlab; do
    for tier in LOW Base Plus Apex; do
      case "$tier" in
        LOW) needed=0 ;;
        Base) needed=1 ;;
        Plus) needed=2 ;;
        Apex) needed=4 ;;
      esac
      if [ "$provider" = github ]; then
        make_review_case "review-scaffold-$provider-$tier" "$tier"
        case_dir=$CASE
        url=$REVIEW_URL
        head=$REVIEW_HEAD
      else
        case_dir=$(make_gitlab_case "review-scaffold-$provider-$tier")
        write_review_tier_brief "$case_dir" task-x1 "$tier"
        url=$MR_URL
        head=$MR_HEAD
      fi
      for ((n = 1; n <= needed; n++)); do
        add_review "$case_dir" task-x1 "$url" "$head" "scout-r$n"
      done
      if [ "$needed" -gt 1 ]; then
        add_review "$case_dir" task-x1 "$url" "$head" firstmate 'synthesis: no merge-blocking finding'
      fi
      set +e
      run_pr_merge "$case_dir" task-x1 "$url" > "$case_dir/stdout" 2> "$case_dir/stderr"
      rc=$?
      set -e
      expect_code 0 "$rc" "review-scaffold-$provider-$tier: filled scaffold must merge (stderr: $(cat "$case_dir/stderr"))"
      if [ "$provider" = github ]; then
        assert_logged_gh_merge "$case_dir" 610 example/repo --squash
      else
        assert_grep 'mr merge 7' "$case_dir/glab.log" "review-scaffold-$provider-$tier: merge did not run"
      fi
    done
  done
  pass "fm-pr-merge accepts all four filled scaffold tiers on both forges"
}

test_review_synthesis_required() {
  local provider tier needed case_dir url head mode n rc log
  for provider in github gitlab; do
    for tier in Plus Apex; do
      needed=2
      [ "$tier" != Apex ] || needed=4
      for mode in missing stale other-pr self blocking early; do
        if [ "$provider" = github ]; then
          make_review_case "synthesis-$provider-$tier-$mode" "$tier"
          case_dir=$CASE url=$REVIEW_URL head=$REVIEW_HEAD log=gh.log
        else
          case_dir=$(make_gitlab_case "synthesis-$provider-$tier-$mode")
          write_review_tier_brief "$case_dir" task-x1 "$tier"
          url=$MR_URL head=$MR_HEAD log=glab.log
        fi
        if [ "$mode" = early ]; then
          add_review "$case_dir" task-x1 "$url" "$head" firstmate 'synthesis: no merge-blocking finding'
        fi
        for ((n = 1; n <= needed; n++)); do
          add_review "$case_dir" task-x1 "$url" "$head" "scout-r$n"
        done
        case "$mode" in
          stale) add_review "$case_dir" task-x1 "$url" "$REVIEW_OLD_HEAD" firstmate 'synthesis: no merge-blocking finding' ;;
          other-pr) add_review "$case_dir" task-x1 "$url/other" "$head" firstmate 'synthesis: no merge-blocking finding' ;;
          self) add_review "$case_dir" task-x1 "$url" "$head" task-x1 'synthesis: no merge-blocking finding' ;;
          blocking) add_review "$case_dir" task-x1 "$url" "$head" firstmate 'synthesis: merge-blocking finding' ;;
        esac
        set +e
        run_pr_merge "$case_dir" task-x1 "$url" > "$case_dir/stdout" 2> "$case_dir/stderr"
        rc=$?
        set -e
        expect_code 1 "$rc" "synthesis-$provider-$tier-$mode: incomplete synthesis must refuse"
        assert_grep 'needs synthesis' "$case_dir/stderr" "synthesis-$provider-$tier-$mode: missing remedy"
        assert_no_grep ' merge ' "$case_dir/$log" "synthesis-$provider-$tier-$mode: merge ran"
        add_review "$case_dir" task-x1 "$url" "$head" firstmate 'synthesis: no merge-blocking finding'
        set +e
        run_pr_merge "$case_dir" task-x1 "$url" > "$case_dir/stdout" 2> "$case_dir/stderr"
        rc=$?
        set -e
        expect_code 0 "$rc" "synthesis-$provider-$tier-$mode: completed synthesis must merge (stderr: $(cat "$case_dir/stderr"))"
        assert_grep ' merge ' "$case_dir/$log" "synthesis-$provider-$tier-$mode: merge missing"
      done
    done
  done
  pass "Plus and Apex require clean synthesis after distinct reviews on both forges"
}

test_review_synthesis_required

test_review_tier_scaffold_forms_merge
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
