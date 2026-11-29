#!/usr/bin/env bash
# Behavior tests for bin/fm-dod-lib.sh's named-head reachability gate on ship
# done: acceptance (issue 4768). The gate must test the commit the worker names,
# not merely that some remote-tracking branch exists or moved.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$ROOT/bin/fm-dod-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-dod-lib)
fm_git_identity fmtest fmtest@example.invalid

accept_done() {  # <kind> <mode> <worktree> <project> <line> [<state> <id> <meta>]
  fm_dod_accept_ship_done "$@"
}

write_merge_marker() {  # <state> <id> <provider> <host> <path> <number>
  printf '%s\n' fm-pr-poll-merge-notified-v1 "$3" "$4" "$5" "$6" > "$1/$2.pr-poll-merge-notified"
  chmod 600 "$1/$2.pr-poll-merge-notified"
}

test_scout_done_is_not_gated() {
  local repo wt
  repo="$TMP_ROOT/scout-repo"
  wt="$TMP_ROOT/scout-wt"
  fm_git_worktree "$repo" "$wt" fm/scout
  git -C "$wt" commit -q --allow-empty -m 'only in the disposable copy'
  accept_done scout no-mistakes "$wt" "$repo" 'done: report written' \
    || fail "scout done: must not require named-head reachability outside the copy"
  pass "scout done: is not gated"
}

test_unpushed_ship_done_is_refused() {
  local repo wt sha reason rc
  repo="$TMP_ROOT/unpushed-repo"
  wt="$TMP_ROOT/unpushed-wt"
  fm_git_worktree "$repo" "$wt" fm/unpushed
  git -C "$wt" commit -q --allow-empty -m 'fix only in the worktree'
  sha=$(git -C "$wt" rev-parse HEAD)
  reason=$(accept_done ship no-mistakes "$wt" "$repo" "done: PR https://example.test/o/r/pull/1 checks green")
  rc=$?
  [ "$rc" -eq 1 ] || fail "unpushed ship done: was accepted (exit $rc)"
  case "$reason" in
    *"named head $sha is unreachable outside the worker copy") ;;
    *) fail "unpushed refusal did not name the commit: $reason" ;;
  esac
  pass "unpushed ship done: is refused"
}

test_remote_containing_named_head_is_accepted() {
  local repo wt sha
  repo="$TMP_ROOT/pushed-repo"
  wt="$TMP_ROOT/pushed-wt"
  fm_git_worktree "$repo" "$wt" fm/pushed
  git -C "$wt" commit -q --allow-empty -m 'fix on the branch'
  sha=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" update-ref refs/remotes/origin/fm/pushed "$sha"
  accept_done ship no-mistakes "$wt" "$repo" "done: PR https://example.test/o/r/pull/2 checks green" \
    || fail "named head on a remote-tracking ref was refused"
  pass "named head on a remote-tracking ref is accepted"
}

test_moved_branch_without_named_head_is_refused() {
  local repo wt main_sha fix_sha reason rc
  repo="$TMP_ROOT/moved-repo"
  wt="$TMP_ROOT/moved-wt"
  fm_git_worktree "$repo" "$wt" fm/moved
  main_sha=$(git -C "$repo" rev-parse main)
  git -C "$wt" commit -q --allow-empty -m 'the actual fix'
  fix_sha=$(git -C "$wt" rev-parse HEAD)
  # The fork branch exists and moved, but only to a merge of the default
  # branch: reachability of that branch is not reachability of the named head.
  git -C "$wt" update-ref refs/remotes/origin/fm/moved "$main_sha"
  reason=$(accept_done ship no-mistakes "$wt" "$repo" "done: PR https://example.test/o/r/pull/3 checks green")
  rc=$?
  [ "$rc" -eq 1 ] || fail "moved remote branch without the named head was accepted"
  case "$reason" in
    *"named head $fix_sha is unreachable outside the worker copy") ;;
    *) fail "moved-branch refusal did not name the fix commit: $reason" ;;
  esac
  pass "a moved remote branch that lacks the named head is refused"
}

test_pr_delivery_done_without_pr_url_is_refused() {
  local repo wt reason rc mode pushed line
  repo="$TMP_ROOT/preval-repo"
  wt="$TMP_ROOT/preval-wt"
  fm_git_worktree "$repo" "$wt" fm/preval
  git -C "$wt" commit -q --allow-empty -m 'only in the disposable copy'
  for pushed in no yes; do
    if [ "$pushed" = yes ]; then
      git -C "$wt" update-ref refs/remotes/origin/fm/preval "$(git -C "$wt" rev-parse HEAD)"
    fi
    for mode in no-mistakes direct-PR ''; do
      for line in 'done: implementation complete' 'done [key=fix]: implementation complete' 'done: [key=fix] implementation complete'; do
        rc=0
        reason=$(accept_done ship "$mode" "$wt" "$repo" "$line") || rc=$?
        [ "$rc" -eq 1 ] || fail "mode '$mode' without a PR URL was accepted (pushed=$pushed, exit $rc)"
        case "$reason" in
          "no PR link yet:"*) ;;
          *) fail "PR-less refusal was not the plain message: $reason" ;;
        esac
        if [ "$mode" = direct-PR ]; then
          [ "$reason" = 'no PR link yet: push your branch and open a PR, then report done: PR <url>' ] \
            || fail "direct-PR refusal gave incorrect recovery advice: $reason"
        else
          [ "$reason" = 'no PR link yet: run /no-mistakes to reach a PR, then report done: PR <url> checks green' ] \
            || fail "no-mistakes refusal gave incorrect recovery advice: $reason"
        fi
      done
    done
  done
  pass "PR delivery done: without a PR URL is refused before and after push"
}

test_no_mistakes_done_with_pr_url_is_accepted() {
  local repo wt sha
  repo="$TMP_ROOT/withurl-repo"
  wt="$TMP_ROOT/withurl-wt"
  fm_git_worktree "$repo" "$wt" fm/withurl
  git -C "$wt" commit -q --allow-empty -m 'pushed fix'
  sha=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" update-ref refs/remotes/origin/fm/withurl "$sha"
  accept_done ship no-mistakes "$wt" "$repo" 'done: PR https://example.test/o/r/pull/9 checks green' \
    || fail "no-mistakes done: with a PR URL and a pushed head was refused"
  pass "no-mistakes done: with a PR URL is accepted"
}

test_direct_pr_done_with_pr_url_follows_head_gate() {
  local repo wt sha
  repo="$TMP_ROOT/dpr-repo"
  wt="$TMP_ROOT/dpr-wt"
  fm_git_worktree "$repo" "$wt" fm/dpr
  git -C "$wt" commit -q --allow-empty -m 'unpushed'
  accept_done ship direct-PR "$wt" "$repo" 'done: PR https://example.test/o/r/pull/3' >/dev/null \
    && fail "direct-PR unpushed done: was accepted"
  sha=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" update-ref refs/remotes/origin/fm/dpr "$sha"
  accept_done ship direct-PR "$wt" "$repo" 'done: PR https://example.test/o/r/pull/3' \
    || fail "direct-PR pushed done: was refused"
  pass "direct-PR done: with a PR URL still requires a pushed head"
}

test_local_only_linked_branch_is_accepted() {
  local repo wt
  repo="$TMP_ROOT/local-repo"
  wt="$TMP_ROOT/local-wt"
  fm_git_worktree "$repo" "$wt" fm/local
  git -C "$wt" commit -q --allow-empty -m 'local-only work'
  accept_done ship local-only "$wt" "$repo" "done: ready in branch fm/local" \
    || fail "local-only named branch in a linked worktree was refused"
  pass "local-only linked named branch is reachable from the project clone"
}

test_local_only_detached_head_is_refused() {
  local repo wt sha rc
  repo="$TMP_ROOT/detach-repo"
  wt="$TMP_ROOT/detach-wt"
  fm_git_worktree "$repo" "$wt" fm/detach
  git -C "$wt" commit -q --allow-empty -m 'detached only'
  sha=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" checkout -q --detach HEAD
  git -C "$wt" branch -q -D fm/detach
  accept_done ship local-only "$wt" "$repo" "done: ready in branch fm/detach" >/dev/null \
    && fail "detached local-only head whose branch was deleted was accepted"
  rc=0
  accept_done ship local-only "$wt" "$repo" "done: implementation complete" >/dev/null || rc=$?
  [ "$rc" -eq 1 ] || fail "detached local-only HEAD was accepted as done"
  pass "local-only detached HEAD only in the disposable copy is refused"
}

test_standalone_local_only_needs_project_ref() {
  local repo wt sha
  repo="$TMP_ROOT/stand-project"
  wt="$TMP_ROOT/stand-copy"
  fm_git_init_commit "$repo"
  git clone --quiet "$repo" "$wt"
  git -C "$wt" checkout -q -b fm/stand
  git -C "$wt" commit -q --allow-empty -m 'only in the standalone copy'
  sha=$(git -C "$wt" rev-parse HEAD)
  accept_done ship local-only "$wt" "$repo" "done: ready in branch fm/stand" >/dev/null \
    && fail "standalone local-only copy was accepted without the named head in the project clone"
  git -C "$repo" fetch -q "$wt" "fm/stand:fm/stand"
  [ "$(git -C "$repo" rev-parse fm/stand)" = "$sha" ] \
    || fail "project clone did not gain the named head"
  accept_done ship local-only "$wt" "$repo" "done: ready in branch fm/stand" \
    || fail "standalone local-only named head present in the project clone was refused"
  pass "standalone local-only done: requires the named head in the project clone"
}

test_free_text_sha_is_not_the_named_head() {
  local repo wt old new reason rc
  repo="$TMP_ROOT/hex-repo"
  wt="$TMP_ROOT/hex-wt"
  fm_git_worktree "$repo" "$wt" fm/hex
  old=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" update-ref refs/remotes/origin/main "$old"
  git -C "$wt" commit -q --allow-empty -m 'actual fix'
  new=$(git -C "$wt" rev-parse HEAD)
  reason=$(accept_done ship direct-PR "$wt" "$repo" "done: PR https://example.test/o/r/pull/3 reverted $old and fixed the retry")
  rc=$?
  [ "$rc" -eq 1 ] || fail "free-text SHA on origin/main made an unpushed HEAD accept"
  case "$reason" in
    *"named head $new is unreachable outside the worker copy") ;;
    *) fail "free-text SHA scan still selected the old commit: $reason" ;;
  esac
  pass "a 40-hex token in the note is not the named head"
}

test_recorded_merged_pr_is_landed_after_prune() {
  local repo wt meta state
  repo="$TMP_ROOT/merged-repo"
  wt="$TMP_ROOT/merged-wt"
  state="$TMP_ROOT/merged-state"
  mkdir -p "$state"
  fm_git_worktree "$repo" "$wt" fm/merged
  git -C "$wt" commit -q --allow-empty -m 'fix, squash-merged and branch pruned'
  meta="$state/merged.meta"
  printf 'kind=ship\nmode=direct-PR\nworktree=%s\nproject=%s\npr=https://github.com/o/r/pull/7\n' \
    "$wt" "$repo" > "$meta"
  write_merge_marker "$state" merged github github.com o/r 7
  accept_done ship direct-PR "$wt" "$repo" "done: PR https://github.com/o/r/pull/7" "$state" merged "$meta" \
    || fail "recorded merged PR was refused after its remote-tracking ref was pruned"
  pass "a recorded merged PR satisfies the gate after prune"
}

test_merge_marker_binds_to_the_named_pr() {
  local repo wt meta state reason rc sha
  repo="$TMP_ROOT/bind-repo"
  wt="$TMP_ROOT/bind-wt"
  state="$TMP_ROOT/bind-state"
  mkdir -p "$state"
  fm_git_worktree "$repo" "$wt" fm/bind
  git -C "$wt" commit -q --allow-empty -m 'second PR head, never pushed'
  sha=$(git -C "$wt" rev-parse HEAD)
  meta="$state/bind.meta"
  printf 'kind=ship\nmode=direct-PR\nworktree=%s\nproject=%s\npr=https://github.com/o/r/pull/7\n' \
    "$wt" "$repo" > "$meta"
  write_merge_marker "$state" bind github github.com o/r 7
  reason=$(accept_done ship direct-PR "$wt" "$repo" "done: PR https://github.com/o/r/pull/9" "$state" bind "$meta")
  rc=$?
  [ "$rc" -eq 1 ] || fail "merge of recorded PR 7 accepted an unpushed done naming PR 9"
  case "$reason" in
    *"named head $sha is unreachable outside the worker copy") ;;
    *) fail "PR 9 refusal did not name the unpushed head: $reason" ;;
  esac
  write_merge_marker "$state" bind github github.com other/r 7
  accept_done ship direct-PR "$wt" "$repo" "done: PR https://github.com/o/r/pull/7" "$state" bind "$meta" >/dev/null \
    && fail "merge marker for another repository's PR 7 was accepted"
  pass "the merged-PR short-circuit applies only to the recorded PR the done line names"
}

test_forge_recorded_head_is_accepted_without_local_object() {
  local repo wt meta state forge_head
  repo="$TMP_ROOT/forge-repo"
  wt="$TMP_ROOT/forge-wt"
  state="$TMP_ROOT/forge-state"
  mkdir -p "$state"
  fm_git_worktree "$repo" "$wt" fm/forge
  git -C "$wt" commit -q --allow-empty -m 'worker head, not pushed from this copy'
  # The pipeline's own commit: on the forge and in the gate repo, never
  # fetched into the worker clone.
  forge_head=0123456789abcdef0123456789abcdef01234567
  meta="$state/forge.meta"
  printf 'kind=ship\nmode=no-mistakes\nworktree=%s\nproject=%s\npr=https://github.com/o/r/pull/5\npr_head=%s\n' \
    "$wt" "$repo" "$forge_head" > "$meta"
  accept_done ship no-mistakes "$wt" "$repo" "done: PR https://github.com/o/r/pull/5 checks green" \
    "$state" forge "$meta" \
    || fail "forge-recorded pr_head the worker clone never fetched was refused"
  accept_done ship no-mistakes "$wt" "$repo" "done: PR https://github.com/o/r/pull/6 checks green" \
    "$state" forge "$meta" >/dev/null \
    && fail "pr_head recorded for PR 5 was accepted for a done naming PR 6"
  pass "a forge-recorded head for the named PR is accepted without a local object"
}

# A direct-PR worker pushes from its own copy: a commit made after the PR's
# recorded head, never pushed, is the named head and is refused.
test_direct_pr_recorded_head_does_not_cover_unpushed_commit() {
  local repo wt meta state pushed later reason rc
  repo="$TMP_ROOT/postopen-repo"
  wt="$TMP_ROOT/postopen-wt"
  state="$TMP_ROOT/postopen-state"
  mkdir -p "$state"
  fm_git_worktree "$repo" "$wt" fm/postopen
  git -C "$wt" commit -q --allow-empty -m 'pushed when the PR opened'
  pushed=$(git -C "$wt" rev-parse HEAD)
  git -C "$wt" update-ref refs/remotes/origin/fm/postopen "$pushed"
  git -C "$wt" commit -q --allow-empty -m 'the fix, only in the worktree'
  later=$(git -C "$wt" rev-parse HEAD)
  meta="$state/postopen.meta"
  printf 'kind=ship\nmode=direct-PR\nworktree=%s\nproject=%s\npr=https://github.com/o/r/pull/5\npr_head=%s\n' \
    "$wt" "$repo" "$pushed" > "$meta"
  reason=$(accept_done ship direct-PR "$wt" "$repo" "done: PR https://github.com/o/r/pull/5" "$state" postopen "$meta")
  rc=$?
  [ "$rc" -eq 1 ] || fail "direct-PR recorded pr_head accepted an unpushed later commit"
  case "$reason" in
    *"named head $later is unreachable outside the worker copy") ;;
    *) fail "direct-PR refusal did not name the unpushed commit: $reason" ;;
  esac
  pass "a direct-PR recorded head does not cover a later unpushed commit"
}

test_ci_ready_variants_are_gated() {
  local repo wt line rc
  repo="$TMP_ROOT/variant-repo"
  wt="$TMP_ROOT/variant-wt"
  fm_git_worktree "$repo" "$wt" fm/variant
  git -C "$wt" commit -q --allow-empty -m 'only in the disposable copy'
  for line in \
    'done: PR https://github.com/o/r/pull/5 checks green, risk low' \
    'done: PR https://github.com/o/r/pull/5 - checks green' \
    'done: PR https://github.com/o/r/pull/5 checks green.' \
    'done: PR https://github.com/o/r/pull/5 (checks green)'; do
    rc=0
    accept_done ship no-mistakes "$wt" "$repo" "$line" >/dev/null || rc=$?
    [ "$rc" -eq 1 ] || fail "no-mistakes CI-ready variant skipped the gate: $line"
  done
  pass "no-mistakes CI-ready done: with extra text is gated"
}

test_keyed_and_spaced_done_lines_are_gated() {
  local repo wt line mode rc
  repo="$TMP_ROOT/keyed-repo"
  wt="$TMP_ROOT/keyed-wt"
  fm_git_worktree "$repo" "$wt" fm/keyed
  git -C "$wt" commit -q --allow-empty -m 'only in the disposable copy'
  for line in \
    'no-mistakes|done [key=fix]: PR https://github.com/o/r/pull/5 checks green' \
    'no-mistakes|done : PR https://github.com/o/r/pull/5 checks green' \
    'direct-PR|done [key=fix]: PR https://github.com/o/r/pull/5' \
    'direct-PR|done: [key=fix] PR https://github.com/o/r/pull/5'; do
    mode=${line%%|*}
    rc=0
    accept_done ship "$mode" "$wt" "$repo" "${line#*|}" >/dev/null || rc=$?
    [ "$rc" -eq 1 ] || fail "$mode done line skipped the gate: ${line#*|}"
  done
  pass "keyed and spaced ship done: lines are gated"
}

test_non_done_lines_are_not_gated() {
  local repo wt
  repo="$TMP_ROOT/nongate-repo"
  wt="$TMP_ROOT/nongate-wt"
  fm_git_worktree "$repo" "$wt" fm/nongate
  git -C "$wt" commit -q --allow-empty -m 'unpushed'
  accept_done ship no-mistakes "$wt" "$repo" 'working: still implementing' \
    || fail "working: line was gated"
  accept_done ship no-mistakes "$wt" "$repo" 'blocked: waiting on a credential' \
    || fail "blocked: line was gated"
  pass "non-done lines are not gated"
}

# Issue 3608: a legacy `# Task` body's provenance marker must be read the way
# bin/fm-brief-heading-lib.sh reads headings - outside fenced blocks and never
# from an indented example - or a fenced `Captain:` sample becomes the ship
# contract's intent while the real ask is dropped.
test_fenced_and_indented_captain_lines_are_not_intent() {
  local home id meta out status words
  home="$TMP_ROOT/fenced-home"
  mkdir -p "$home/state" "$home/data"
  words=$(fm_brief_marked_captain_words 'Investigate the promotion gate.

```markdown
Captain: This fenced example must not become intent.
[captain] Neither must this one.
```

~~~
Captain: Nor this tilde-fenced one.
~~~

    Captain: An indented example is not the ask either.
	[captain] Nor a tab-indented one.
Keep this Firstmate constraint out of captain intent.')
  assert_equals "" "$words" "fenced or indented Captain lines were extracted as authorized intent"

  words=$(fm_brief_marked_captain_words '```
Captain: fenced example
```
  [captain] Preserve the real ask after the fence closes.
````
Captain: a longer fence that a shorter closer must not end
```
Captain: still fenced
````')
  assert_equals "Preserve the real ask after the fence closes." "$words" \
    "the marker after a closed fence, or inside a longer fence, was misread"

  id=promote-fenced-captain
  meta="$home/state/$id.meta"
  printf 'window=fm-%s\nkind=scout\nworktree=/tmp/wt\n' "$id" > "$meta"
  mkdir -p "$home/data/$id"
  cat > "$home/data/$id/brief.md" <<'EOF'
# Task
Investigate the promotion gate.

```markdown
Captain: This fenced example must not become intent.
```

    Captain: An indented example is not the ask either.

# Setup
This is a SCOUT task: the deliverable is a written report, not a PR.
EOF
  out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-promote.sh" "$id" --mode direct-PR --yolo off 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "promotion whose only Captain lines are fenced or indented examples should fail"
  assert_contains "$out" "has no provenance-marked Captain's intent" \
    "fenced-example promotion did not refuse like an unmarked legacy brief"
  assert_absent "$home/data/$id/ship-instructions.md" \
    "fenced-example promotion published a fenced sample as captain intent"
  assert_grep 'kind=scout' "$meta" "fenced-example promotion changed the task record"
  pass "fenced and indented Captain lines are not authorized intent"
}

# The draft check the DoD hands a worker must be the gh-axi path that rule 3 of
# every ship brief requires for GitHub operations, never raw gh (issue 5325).
test_pr_based_dod_draft_check_uses_gh_axi() {
  local mode out
  for mode in direct-PR no-mistakes; do
    out="$TMP_ROOT/dod-$mode.md"
    fm_dod_block "$mode" dod-draft-task > "$out"
    assert_no_grep 'gh pr view' "$out" "$mode: DoD must not document a raw gh draft check"
    # shellcheck disable=SC2016  # single quotes are deliberate: the backticks must stay literal
    assert_grep 'confirm it is not a draft (`gh-axi pr view <number>` must print `draft: no`' "$out" \
      "$mode: DoD must read the draft state through gh-axi"
  done
  pass "PR-based DoD draft check uses gh-axi"
}

# A scout spawned on a named base keeps that base through promotion: the ship
# instructions start from it and the PR targets it; local-only cannot carry it.
test_promotion_keeps_the_recorded_base_branch() {
  local home id meta out status mode
  home="$TMP_ROOT/promote-base-home"
  for mode in direct-PR local-only; do
    id="promote-base-$mode"
    meta="$home/state/$id.meta"
    mkdir -p "$home/state" "$home/data/$id"
    printf 'window=fm-%s\nkind=scout\nworktree=/tmp/wt\nbase_branch=feature/hub\n' "$id" > "$meta"
    cat > "$home/data/$id/brief.md" <<'EOF'
# Task
## Captain's intent
Fix the hub bug.

## Firstmate spec
Reproduce it first.

# Setup
You are in a disposable git worktree of proj, at a detached HEAD on a clean copy of its base branch.
Base branch: feature/hub
EOF
    out=$(FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-promote.sh" "$id" --mode "$mode" --yolo off 2>&1)
    status=$?
    if [ "$mode" = direct-PR ]; then
      expect_code 0 "$status" "promoting a scout with a recorded base should succeed"$'\n'"$out"
      # shellcheck disable=SC2016  # literal backticks in rendered prose must stay unexpanded
      assert_grep 'Return to a clean copy of the base branch `feature/hub`' "$home/data/$id/ship-instructions.md" \
        "promotion did not start the ship from the recorded base"
      # shellcheck disable=SC2016
      assert_grep 'against the base branch `feature/hub`' "$home/data/$id/ship-instructions.md" \
        "promotion did not target the PR at the recorded base"
      assert_grep 'base_branch=feature/hub' "$meta" "promotion dropped the recorded base"
    else
      [ "$status" -ne 0 ] || fail "promoting a based scout to local-only should be refused"
      assert_contains "$out" "mode=local-only" "the local-only promotion refusal did not explain itself"
      assert_grep 'kind=scout' "$meta" "a refused promotion changed the task record"
    fi
  done
  pass "promotion keeps a scout's recorded base branch and refuses local-only for it"
}

test_scout_done_is_not_gated
test_unpushed_ship_done_is_refused
test_pr_delivery_done_without_pr_url_is_refused
test_no_mistakes_done_with_pr_url_is_accepted
test_direct_pr_done_with_pr_url_follows_head_gate
test_remote_containing_named_head_is_accepted
test_moved_branch_without_named_head_is_refused
test_free_text_sha_is_not_the_named_head
test_recorded_merged_pr_is_landed_after_prune
test_merge_marker_binds_to_the_named_pr
test_forge_recorded_head_is_accepted_without_local_object
test_direct_pr_recorded_head_does_not_cover_unpushed_commit
test_ci_ready_variants_are_gated
test_keyed_and_spaced_done_lines_are_gated
test_local_only_linked_branch_is_accepted
test_local_only_detached_head_is_refused
test_standalone_local_only_needs_project_ref
test_non_done_lines_are_not_gated
test_fenced_and_indented_captain_lines_are_not_intent
test_pr_based_dod_draft_check_uses_gh_axi
test_promotion_keeps_the_recorded_base_branch

# The launch role is the generated text a worker receives. It must keep the
# skill name, so a session that registers the skill loads it by name, and must
# name the skill file as the fallback for a session where the name does not
# resolve.
test_worker_role_names_skill_and_fallback_file() {
  local role_file path
  role_file="$TMP_ROOT/worker-role.txt"
  path="$ROOT/.agents/skills/firstmate-coding-guidelines/SKILL.md"
  [ -f "$path" ] || fail "Firstmate skill file is missing at $path"
  fm_brief_worker_role "$TMP_ROOT/state" upstream-4751 "$ROOT" >"$role_file"
  assert_grep "\`CONTRIBUTING.md\` and \`firstmate-coding-guidelines\` for Firstmate changes" "$role_file" \
    "worker role did not name the skill"
  assert_grep "If the \`firstmate-coding-guidelines\` skill name does not resolve in this session, read \`$path\` instead." "$role_file" \
    "worker role did not name the skill file as the fallback"
  assert_no_grep "Skill tool cannot resolve" "$role_file" \
    "worker role claims the Skill tool never resolves the skill"
  pass "worker role names the skill and its fallback skill file"
}

test_worker_role_names_skill_and_fallback_file

# --- scope map: a ship done: is refused until every brief item maps ---------

# Build a worktree with one change on its branch, a brief with three items
# (two intent, one spec) that opts in to the scope map, and the state/data
# layout the gate reads. Prints nothing; sets SCOPE_* variables.
scope_fixture() {  # <name> [with-heading]
  local name=$1 heading=${2:-yes}
  SCOPE_REPO="$TMP_ROOT/$name-repo"
  SCOPE_WT="$TMP_ROOT/$name-wt"
  SCOPE_STATE="$TMP_ROOT/$name-home/state"
  SCOPE_DATA="$TMP_ROOT/$name-home/data"
  SCOPE_ID=$name
  mkdir -p "$SCOPE_STATE" "$SCOPE_DATA/$SCOPE_ID"
  fm_git_worktree "$SCOPE_REPO" "$SCOPE_WT" "fm/$name"
  printf 'one\n' > "$SCOPE_WT/one.txt"
  git -C "$SCOPE_WT" add one.txt
  git -C "$SCOPE_WT" commit -q -m 'cover the first intent item'
  SCOPE_SHA=$(git -C "$SCOPE_WT" rev-parse HEAD)
  printf 'two\n' > "$SCOPE_WT/two.txt"
  git -C "$SCOPE_WT" add two.txt
  git -C "$SCOPE_WT" commit -q -m 'cover the second intent item'
  {
    printf '# Task\n## Captain'"'"'s intent\n'
    printf 'Plain prose is not an item.\n'
    printf '1. First intent item\n'
    printf -- '- Second intent item\n'
    printf -- '    - nested detail is not an item\n'
    # shellcheck disable=SC2016 # Literal fence markers must remain unexpanded.
    printf -- '```\n- fenced bullet is not an item\n```\n'
    printf '## Firstmate spec\n'
    printf '* Spec item\n'
    printf '# Setup\n'
    printf '1. not a brief item, outside the Task\n'
    [ "$heading" = yes ] && printf '# Scope map\nWrite the map.\n'
  } > "$SCOPE_DATA/$SCOPE_ID/brief.md"
  # The recorded PR head satisfies the named-head gate, so only the scope map decides.
  SCOPE_DONE='done [at=1]: PR https://example.test/o/r/pull/1 checks green'
  fm_write_meta "$SCOPE_STATE/$SCOPE_ID.meta" pr=https://example.test/o/r/pull/1 "pr_head=$SCOPE_SHA"
}

scope_accept() {  # <done line>
  FM_DATA_OVERRIDE=$SCOPE_DATA accept_done ship no-mistakes "$SCOPE_WT" "$SCOPE_REPO" \
    "$1" "$SCOPE_STATE" "$SCOPE_ID" "$SCOPE_STATE/$SCOPE_ID.meta"
}

test_scope_items_number_only_top_level_brief_items() {
  scope_fixture scope-items
  fm_scope_map_items "$SCOPE_DATA/$SCOPE_ID/brief.md" > "$TMP_ROOT/scope-items.out"
  assert_equals "I1	First intent item
I2	Second intent item
S1	Spec item" "$(cat "$TMP_ROOT/scope-items.out")" "scope items were not the three top-level bullets"
  pass "scope items number only the top-level intent and spec items"
}

test_partial_scope_map_refuses_done() {
  local reason rc
  scope_fixture scope-partial
  printf 'I1: %s\n' "$SCOPE_SHA" > "$SCOPE_DATA/$SCOPE_ID/scope-map.md"
  reason=$(scope_accept "$SCOPE_DONE")
  rc=$?
  [ "$rc" -eq 1 ] || fail "partial scope map accepted done: (exit $rc)"
  assert_contains "$reason" "I2 has no mapping" "refusal did not name the unmapped intent item"
  assert_contains "$reason" "S1 has no mapping" "refusal did not name the unmapped spec item"
  assert_not_contains "$reason" "I1 has no mapping" "refusal named an item that is mapped"
  pass "a partial scope map refuses done:"
}

test_missing_scope_map_refuses_done() {
  local reason rc
  scope_fixture scope-absent
  reason=$(scope_accept "$SCOPE_DONE")
  rc=$?
  [ "$rc" -eq 1 ] || fail "done: was accepted with no scope map (exit $rc)"
  assert_contains "$reason" "I1 has no mapping" "refusal did not name the first item"
  pass "an absent scope map refuses done:"
}

test_full_scope_map_accepts_done() {
  scope_fixture scope-full
  {
    printf 'I1: %s\n' "$SCOPE_SHA"
    # shellcheck disable=SC2016 # Literal backticks must remain unexpanded.
    printf -- '- `I2`: two.txt\n'
    printf 'S1: two.txt\n'
  } > "$SCOPE_DATA/$SCOPE_ID/scope-map.md"
  scope_accept "$SCOPE_DONE" >/dev/null \
    || fail "full scope map refused done: $(scope_accept "$SCOPE_DONE")"
  pass "a full scope map accepts done:"
}

test_scope_map_ref_must_be_on_the_branch() {
  local reason rc
  scope_fixture scope-badref
  {
    printf 'I1: README.md\n'
    printf 'I2: %s\n' "$(git -C "$SCOPE_WT" rev-parse main)"
    printf 'S1: n/a\n'
  } > "$SCOPE_DATA/$SCOPE_ID/scope-map.md"
  reason=$(scope_accept "$SCOPE_DONE")
  rc=$?
  [ "$rc" -eq 1 ] || fail "unchanged file and base commit were accepted (exit $rc)"
  assert_contains "$reason" "I1 maps to README.md" "an unchanged file was accepted as covering an item"
  assert_contains "$reason" "I2 maps to" "a base commit was accepted as covering an item"
  assert_contains "$reason" "S1 maps to n/a" "an n/a mapping was accepted"
  pass "scope map refs must be commits or files on the branch"
}

test_brief_without_scope_map_heading_is_not_gated() {
  scope_fixture scope-legacy no
  scope_accept "$SCOPE_DONE" >/dev/null \
    || fail "a brief with no Scope map section was gated"
  pass "a brief without the Scope map section is not gated"
}

test_scope_map_only_gates_ship_done_lines() {
  scope_fixture scope-verbs
  scope_accept 'working [at=1]: still going' >/dev/null || fail "a working: line was gated"
  FM_DATA_OVERRIDE=$SCOPE_DATA accept_done scout no-mistakes "$SCOPE_WT" "$SCOPE_REPO" \
    'done [at=1]: report' "$SCOPE_STATE" "$SCOPE_ID" "$SCOPE_STATE/$SCOPE_ID.meta" >/dev/null \
    || fail "a scout done: was gated"
  pass "the scope map gates only ship done: lines"
}

test_scope_map_cli_lists_and_checks() {
  local brief map
  scope_fixture scope-cli
  brief=$SCOPE_DATA/$SCOPE_ID/brief.md
  map=$SCOPE_DATA/$SCOPE_ID/scope-map.md
  printf 'I1: %s\n' "$SCOPE_SHA" > "$map"
  "$ROOT/bin/fm-scope-map.sh" items "$brief" | grep -q '^S1	Spec item$' \
    || fail "items did not list the spec item"
  if (cd "$SCOPE_WT" && "$ROOT/bin/fm-scope-map.sh" check "$brief" "$map" > "$TMP_ROOT/scope-cli.out"); then
    fail "check passed a partial map"
  fi
  assert_grep "I2 has no mapping" "$TMP_ROOT/scope-cli.out" "check did not report the unmapped item"
  printf 'I2: two.txt\nS1: two.txt\n' >> "$map"
  (cd "$SCOPE_WT" && "$ROOT/bin/fm-scope-map.sh" check "$brief" "$map") >/dev/null \
    || fail "check refused a full map"
  pass "fm-scope-map.sh lists items and checks the map"
}

test_scope_map_cli_refuses_without_git_worktree() {
  local brief map
  scope_fixture scope-no-worktree
  brief=$SCOPE_DATA/$SCOPE_ID/brief.md
  map=$SCOPE_DATA/$SCOPE_ID/scope-map.md
  printf 'I1: one.txt\nI2: two.txt\nS1: two.txt\n' > "$map"
  if "$ROOT/bin/fm-scope-map.sh" check "$brief" "$map" "$TMP_ROOT/not-a-repo" > "$TMP_ROOT/scope-no-worktree.out"; then
    fail "check accepted mappings without a git worktree"
  fi
  assert_grep "cannot be checked without a git worktree" "$TMP_ROOT/scope-no-worktree.out" \
    "check did not explain the missing git worktree"
  pass "fm-scope-map.sh refuses when no git worktree is available"
}

test_scope_items_number_only_top_level_brief_items
test_partial_scope_map_refuses_done
test_missing_scope_map_refuses_done
test_full_scope_map_accepts_done
test_scope_map_ref_must_be_on_the_branch
test_brief_without_scope_map_heading_is_not_gated
test_scope_map_only_gates_ship_done_lines
test_scope_map_cli_lists_and_checks
test_scope_map_cli_refuses_without_git_worktree

# --- merge proof: a PR-naming done: is refused until the merge gate's proof exists

MP_URL='https://github.com/o/r/pull/1'

# Build a worktree whose branch holds one commit past main, a brief that opts in
# to the merge proof with the given Type and Review tier lines, and the meta that
# records the branch head as the PR head. Sets MP_* variables.
merge_proof_fixture() {  # <name> <type> <tier line value> [with-heading]
  local name=$1 type=$2 tier=$3 heading=${4:-yes}
  MP_REPO="$TMP_ROOT/$name-repo"
  MP_WT="$TMP_ROOT/$name-wt"
  MP_STATE="$TMP_ROOT/$name-home/state"
  MP_DATA="$TMP_ROOT/$name-home/data"
  MP_ID=$name
  mkdir -p "$MP_STATE" "$MP_DATA/$MP_ID"
  fm_git_worktree "$MP_REPO" "$MP_WT" "fm/$name"
  MP_BASE=$(git -C "$MP_WT" rev-parse HEAD)
  printf 'fix\n' > "$MP_WT/fix.txt"
  git -C "$MP_WT" add fix.txt
  git -C "$MP_WT" commit -q -m 'fix the bug'
  MP_HEAD=$(git -C "$MP_WT" rev-parse HEAD)
  {
    printf '# Task\n## Captain'"'"'s intent\nPlain words.\n'
    printf '## Risk and review\nBlast radius: LOCAL\nType: %s\nReview tier: %s (No Greptile / Base / Plus / Apex)\n' "$type" "$tier"
    [ "$heading" = yes ] && printf '# Merge proof\nWrite the proof.\n'
  } > "$MP_DATA/$MP_ID/brief.md"
  fm_write_meta "$MP_STATE/$MP_ID.meta" "pr=$MP_URL" "pr_head=$MP_HEAD"
}

# Append one marker line and its captured output to the task's red-green.log.
merge_proof_run() {  # <sha> <red|green> <exit>
  printf '%s|%s|t1|%s|%s|node --test t1\n' "$MP_URL" "$1" "$2" "$3" >> "$MP_DATA/$MP_ID/red-green.log"
  printf 'captured output of the %s run\n' "$2" >> "$MP_DATA/$MP_ID/red-green.log"
}

merge_proof_accept() {  # <done line>
  FM_DATA_OVERRIDE=$MP_DATA accept_done ship no-mistakes "$MP_WT" "$MP_REPO" \
    "$1" "$MP_STATE" "$MP_ID" "$MP_STATE/$MP_ID.meta"
}

MP_DONE_BASE="done [at=1]: PR $MP_URL checks green"

test_bug_fix_without_red_green_log_refuses_done() {
  local reason rc
  merge_proof_fixture mp-nolog 'bug fix' Base
  reason=$(merge_proof_accept "$MP_DONE_BASE review tier: base")
  rc=$?
  [ "$rc" -eq 1 ] || fail "a bug fix with no red-green.log was accepted (exit $rc)"
  assert_contains "$reason" "merge proof missing, so done is refused" "refusal did not say the merge proof is missing"
  assert_contains "$reason" "$MP_DATA/$MP_ID/red-green.log" "refusal did not name the log to write"
  pass "a bug fix with no red-green.log refuses done:"
}

test_marked_brief_with_no_type_refuses_done() {
  local reason rc
  merge_proof_fixture mp-notype 'bug fix' Base
  grep -v '^Type:' "$MP_DATA/$MP_ID/brief.md" > "$MP_DATA/$MP_ID/brief.notype"
  mv "$MP_DATA/$MP_ID/brief.notype" "$MP_DATA/$MP_ID/brief.md"
  reason=$(merge_proof_accept "$MP_DONE_BASE review tier: base")
  rc=$?
  [ "$rc" -eq 1 ] || fail "a marked brief with no Type line was accepted (exit $rc)"
  assert_contains "$reason" "no Type line under '## Risk and review'" "refusal did not say the Type line is missing"
  pass "a brief with the Merge proof section and no Type line refuses done:"
}

test_bug_fix_with_red_only_refuses_done() {
  local reason rc
  merge_proof_fixture mp-redonly 'bug fix' Base
  merge_proof_run "$MP_BASE" red 1
  reason=$(merge_proof_accept "$MP_DONE_BASE review tier: base")
  rc=$?
  [ "$rc" -eq 1 ] || fail "a bug fix with only a red run was accepted (exit $rc)"
  assert_contains "$reason" "failed at an ancestor of head $MP_HEAD and then passed" "refusal did not name the missing green run"
  pass "a bug fix with only a red run refuses done:"
}

test_bug_fix_with_green_newer_than_a_stale_pr_head_accepts_done() {
  local newer
  merge_proof_fixture mp-stale 'bug fix' Base
  printf 'more\n' >> "$MP_WT/fix.txt"
  git -C "$MP_WT" commit -q -am 'fix round'
  newer=$(git -C "$MP_WT" rev-parse HEAD)
  merge_proof_run "$MP_BASE" red 1
  merge_proof_run "$newer" green 0
  merge_proof_accept "$MP_DONE_BASE review tier: base" >/dev/null \
    || fail "a green run newer than the recorded pr_head refused done: $(merge_proof_accept "$MP_DONE_BASE review tier: base")"
  pass "a green run at a head newer than a stale pr_head accepts done:"
}

test_bug_fix_with_full_proof_and_tier_accepts_done() {
  merge_proof_fixture mp-full 'bug fix' Base
  merge_proof_run "$MP_BASE" red 1
  merge_proof_run "$MP_HEAD" green 0
  merge_proof_accept "$MP_DONE_BASE review tier: base" >/dev/null \
    || fail "complete merge proof refused done: $(merge_proof_accept "$MP_DONE_BASE review tier: base")"
  pass "a bug fix with both runs and a stated tier accepts done:"
}

test_ready_report_without_review_tier_refuses_done() {
  local reason rc
  merge_proof_fixture mp-notier 'bug fix' Base
  merge_proof_run "$MP_BASE" red 1
  merge_proof_run "$MP_HEAD" green 0
  reason=$(merge_proof_accept "$MP_DONE_BASE")
  rc=$?
  [ "$rc" -eq 1 ] || fail "a ready report with no review tier was accepted (exit $rc)"
  assert_contains "$reason" "review tier: base" "refusal did not show the tier line to add"
  reason=$(merge_proof_accept "$MP_DONE_BASE review tier: plus")
  rc=$?
  [ "$rc" -eq 1 ] || fail "a ready report naming a different tier was accepted (exit $rc)"
  merge_proof_accept "$MP_DONE_BASE review tier: MEDIUM (Base)" >/dev/null \
    || fail "a ready report naming the brief's tier as MEDIUM (Base) was refused"
  pass "a ready report that does not state the brief's review tier refuses done:"
}

test_feature_needs_the_tier_but_not_the_log() {
  local reason rc
  merge_proof_fixture mp-feature feature 'No Greptile'
  reason=$(merge_proof_accept "$MP_DONE_BASE")
  rc=$?
  [ "$rc" -eq 1 ] || fail "a feature ready report with no tier was accepted (exit $rc)"
  assert_not_contains "$reason" "red-green.log" "a non-bug-fix was asked for a red-green log"
  merge_proof_accept "$MP_DONE_BASE review tier: no greptile" >/dev/null \
    || fail "a feature with its tier stated was refused: $(merge_proof_accept "$MP_DONE_BASE review tier: no greptile")"
  pass "a non-bug-fix needs the stated tier and no red-green.log"
}

test_unreadable_type_or_tier_refuses_done() {
  local reason rc
  merge_proof_fixture mp-badtype 'wish' Base
  reason=$(merge_proof_accept "$MP_DONE_BASE review tier: base")
  rc=$?
  [ "$rc" -eq 1 ] || fail "an unrecognised Type was accepted (exit $rc)"
  assert_contains "$reason" "Type line is not recognised" "refusal did not name the Type line"
  merge_proof_fixture mp-badtier feature 'Whatever'
  reason=$(merge_proof_accept "$MP_DONE_BASE review tier: whatever")
  rc=$?
  [ "$rc" -eq 1 ] || fail "an unrecognised Review tier was accepted (exit $rc)"
  assert_contains "$reason" "Review tier line is not recognised" "refusal did not name the Review tier line"
  pass "an unrecognised Type or Review tier refuses done:"
}

test_brief_without_merge_proof_heading_is_not_gated() {
  merge_proof_fixture mp-legacy 'bug fix' Base no
  merge_proof_accept "$MP_DONE_BASE" >/dev/null \
    || fail "a brief with no Merge proof section was gated"
  pass "a brief without the Merge proof section is not gated"
}

test_merge_proof_gates_only_ship_done_lines_naming_a_pr() {
  merge_proof_fixture mp-verbs 'bug fix' Base
  merge_proof_accept 'working [at=1]: still going' >/dev/null || fail "a working: line was gated"
  FM_DATA_OVERRIDE=$MP_DATA accept_done scout no-mistakes "$MP_WT" "$MP_REPO" \
    "$MP_DONE_BASE" "$MP_STATE" "$MP_ID" "$MP_STATE/$MP_ID.meta" >/dev/null \
    || fail "a scout done: was gated"
  pass "the merge proof gates only ship done: lines that name a PR"
}

test_bug_fix_with_full_proof_and_tier_accepts_done
test_bug_fix_without_red_green_log_refuses_done
test_marked_brief_with_no_type_refuses_done
test_bug_fix_with_red_only_refuses_done
test_bug_fix_with_green_newer_than_a_stale_pr_head_accepts_done
test_ready_report_without_review_tier_refuses_done
test_feature_needs_the_tier_but_not_the_log
test_unreadable_type_or_tier_refuses_done
test_brief_without_merge_proof_heading_is_not_gated
test_merge_proof_gates_only_ship_done_lines_naming_a_pr

echo "all fm-dod-lib tests passed"
