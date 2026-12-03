#!/usr/bin/env bash
# Usage: drive.sh <tree>  - drives the real CLI scripts of <tree> against an emulated GitHub.
TREE=$1
. "$TREE/tests/fm-pr-merge-helpers.sh"
ID=gnhf-812; URL=https://github.com/example/repo/pull/812; HEAD_SHA=8128128128128128128128128128128128128128
show() { echo "\$ $*"; }
runit() { # name cmd args.. ; prints exit code, stdout, stderr
  local c=$1; shift; local rc=0
  "$@" >"$c/o" 2>"$c/e" || rc=$?
  sed 's/^/  out| /' "$c/o"; sed 's/^/  err| /' "$c/e"; echo "  exit=$rc"
}
fresh() { CASE=$(make_case "$1"); add_gh_mocks "$CASE" "$HEAD_SHA"; write_review_tier_brief "$CASE" "$ID" "${2:-MEDIUM (Base)}"; }
adopt() { show "fm-pr-adopt.sh $*"; if [ ! -x "$ROOT/bin/fm-pr-adopt.sh" ]; then echo "  (bin/fm-pr-adopt.sh does not exist in this tree)"; return; fi
  runit "$CASE" env FM_HOME="$CASE/home" FM_STATE_OVERRIDE="$CASE/state" "$ROOT/bin/fm-pr-adopt.sh" "$@"; }
land() { show "fm-pr-land.sh $URL"; PR_MERGE=$ROOT/bin/fm-pr-land.sh; local rc=0
  FM_TEST_HOME="$CASE/home" run_pr_merge "$CASE" "$URL" >"$CASE/o" 2>"$CASE/e" || rc=$?
  sed 's/^/  out| /' "$CASE/o"; grep -E '^(verified|error|REFUSED|merged)|needs|red/green|not merged' "$CASE/e" | sed 's/^/  err| /'; echo "  exit=$rc"
  echo "  forge merge calls: $(grep -c '^pr merge' "$CASE/gh.log")"; grep '^pr merge' "$CASE/gh.log" | sed 's/^/  gh| /'; }
teardown() { show "FM_TEST_GH_MERGE_STATE=$1 fm-teardown.sh $ID"; PR_MERGE=$ROOT/bin/fm-teardown.sh; local rc=0
  FM_TEST_GH_MERGE_STATE=$1 run_pr_merge "$CASE" "$ID" >"$CASE/o" 2>"$CASE/e" || rc=$?
  sed 's/^/  out| /' "$CASE/o"; sed 's/^/  err| /' "$CASE/e" | tail -3; echo "  exit=$rc"
  echo "  state files for $ID: $(cd "$CASE/state" && ls -A | grep "^$ID\." | tr '\n' ' ')"; }

echo "=== S1 GNHF PR with no task record, landed by URL ==="
fresh s1; add_review "$CASE" "$ID" "$URL" "$HEAD_SHA" scout-r1; land

echo; echo "=== S2 adopt the GNHF PR, then land it ==="
fresh s2; add_review "$CASE" "$ID" "$URL" "$HEAD_SHA" scout-r1; adopt "$ID" "$URL"
[ -f "$CASE/state/$ID.meta" ] && { echo "  record:"; sed 's/^/    /' "$CASE/state/$ID.meta"; }
land
[ -x "$ROOT/bin/fm-pr-adopt.sh" ] || exit 0

echo; echo "=== S3a adopted PR with a red CI check ==="
fresh s3a; add_review "$CASE" "$ID" "$URL" "$HEAD_SHA" scout-r1; write_github_red_json "$CASE" "$HEAD_SHA" ci; adopt "$ID" "$URL"; land
echo; echo "=== S3b adopted PR with no review ==="
fresh s3b; adopt "$ID" "$URL"; land
echo; echo "=== S3c adopted bug fix without red/green proof ==="
fresh s3c LOW; sed -i.bak 's/^Type: feature$/Type: bug fix/' "$CASE/home/data/$ID/brief.md"
printf '{"merge_base_commit":{"sha":"%s"}}\n' 0120120120120120120120120120120120120120 > "$CASE/github-compare.json"
printf 'Root cause: no task record.\n' > "$CASE/github-body.md"; adopt "$ID" "$URL"; land

echo; echo "=== S4 adopt refusals ==="
fresh s4; show "(no brief for other-task)"; adopt other-task "$URL"
printf 'pr=%s\n' "$URL" >> "$CASE/state/task-x1.meta"; show "(task-x1 already owns $URL)"; adopt "$ID" "$URL"
show "(bad url)"; adopt "$ID" not-a-url
echo "  records now: $(ls "$CASE/state" | grep '\.meta$' | tr '\n' ' ')"

echo; echo "=== S5 teardown of adopted record after landing ==="
fresh s5; add_review "$CASE" "$ID" "$URL" "$HEAD_SHA" scout-r1; adopt "$ID" "$URL"; land
echo "  state files after landing: $(cd "$CASE/state" && ls -A | grep "^$ID\." | tr '\n' ' ')"
teardown open; teardown merged
echo "  other task record kept: $(ls "$CASE/state/task-x1.meta")"
