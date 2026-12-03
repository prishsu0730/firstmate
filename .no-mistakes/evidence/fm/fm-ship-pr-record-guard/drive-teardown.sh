#!/usr/bin/env bash
# Live driver: builds throwaway git repos + home dirs, then runs the real
# bin/fm-teardown.sh. Only the GitHub forge (gh-axi) is simulated, per scenario.
set -u
ROOT=${1:?worktree root}
cd "$ROOT"
. tests/fm-teardown-helpers.sh
forge() {  # <case_dir> <view-state|ERR> <upstream-open-count> [origin-open-count]
  local c=$1
  cat > "$c/fakebin/gh-axi" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\${0%/*}/gh-axi.calls"
case "\${1:-} \${2:-} \$*" in
  "pr view "*) [ "$2" = ERR ] && { echo 'error: network unreachable' >&2; exit 1; }
               printf '%s\n' 'pull_request:' '  state: $2'; exit 0 ;;
  "pr list "*"--repo upstream/repo "*) if [ "$3" = 0 ]; then printf '%s\n' 'count: 0' 'pull_requests: []'; else
     printf '%s\n' 'count: 1 of 1 total' 'pull_requests[1]{number,title,state,author,draft,review}:' '  544,"follow-up",open,someone,no,none'; fi; exit 0 ;;
  "pr list "*) if [ "${4:-0}" = 0 ]; then printf '%s\n' 'count: 0' 'pull_requests: []'; else
     printf '%s\n' 'count: 1 of 1 total' 'pull_requests[1]{number,title,state,author,draft,review}:' '  545,"same-repo",open,someone,no,none'; fi; exit 0 ;;
esac
exit 1
SH
  chmod +x "$c/fakebin/gh-axi"
}
scenario() {  # name view upstream-open origin-open origin-url
  local name=$1 c rc=0
  c=$(make_case "$name")
  write_meta "$c" no-mistakes ship
  printf '%s\n' 'branch=fm/task-x1' 'pr=https://github.com/upstream/repo/pull/543' \
    'pr_head=0123456789abcdef0123456789abcdef01234567' >> "$c/state/task-x1.meta"
  wt_commit_file "$c" feature.txt "work for $name"
  git -C "$c/wt" push -q origin fm/task-x1
  git -C "$c/project" remote set-url origin "$5"
  seed_backlog_in_flight "$c"
  forge "$c" "$2" "$3" "$4"
  echo "=================== SCENARIO: $name"
  echo "forge: recorded PR #543 state=$2; open PRs on branch upstream=$3 origin-repo=$4; origin=$5"
  echo "backlog before: $(backlog_row_state "$c")"
  echo "\$ fm-teardown.sh task-x1"
  run_teardown "$c" > "$c/out" 2>&1 || rc=$?
  sed 's/^/  | /' "$c/out" | tail -8
  echo "exit code: $rc"
  echo "task record present: $([ -f "$c/state/task-x1.meta" ] && echo yes || echo no)"
  echo "backlog after: $(backlog_row_state "$c")"
  echo "forge calls:"; sed 's/^/  > gh-axi /' "$c/fakebin/gh-axi.calls" 2>/dev/null
}
scenario open-pr-543            open   0 0 https://github.com/upstream/repo.git
scenario fork-merged-newer-open merged 1 0 https://github.com/fork/repo.git
scenario closed-newer-open-same closed 1 0 https://github.com/upstream/repo.git
scenario forge-unreachable      ERR    0 0 https://github.com/upstream/repo.git
scenario merged-nothing-open    merged 0 0 https://github.com/fork/repo.git
echo "TMP_ROOT=$TMP_ROOT" >&2
