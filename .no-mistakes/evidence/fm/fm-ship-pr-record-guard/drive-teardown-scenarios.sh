#!/usr/bin/env bash
# Live driver: runs the real bin/fm-teardown.sh and bin/fm-pr-check.sh from the
# gate worktree against a disposable marked lab FM_HOME. Only the GitHub boundary
# (gh-axi, gh) and fleet side effects (tmux, treehouse, no-mistakes) are stubbed.
# Each scenario gets its own fresh project dir; the lab teardown deletes all of it.
# Usage: drive-teardown-scenarios.sh <gate-worktree> <lab-home>
set -u
REPO=$1 LAB=$2
FAKE=$LAB/fakebin; mkdir -p "$FAKE"
cat > "$FAKE/gh-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_HOME/gh-axi.calls"
mode=$(cat "$FM_HOME/forge-mode")
case "$mode" in
  unreachable) echo "error: gh-axi: could not reach api.github.com" >&2; exit 1 ;;
esac
view_state=${mode%%:*}; list=${mode#*:}
case "${1:-} ${2:-}" in
  "pr view") printf '%s\n' 'pull_request:' '  number: 543' "  state: $view_state"; exit 0 ;;
  "pr list")
    case "$list" in
      none) printf '%s\n' 'count: 0' 'pull_requests: []' ;;
      open) printf '%s\n' 'count: 1 of 1 total' 'pull_requests[1]{number,title,state,author,draft,review}:' '  544,"rewrite again",open,someone,no,none' ;;
      upstream-only)
        case " $* " in
          *" --repo upstream/site "*) printf '%s\n' 'count: 1 of 1 total' 'pull_requests[1]{number,title,state,author,draft,review}:' '  544,"rewrite again",open,someone,no,none' ;;
          *) printf '%s\n' 'count: 0' 'pull_requests: []' ;;
        esac ;;
    esac; exit 0 ;;
esac
exit 0
SH
cat > "$FAKE/gh" <<'SH'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >> "$FM_HOME/gh-axi.calls"
case "$*" in *isDraft*) printf '%s\n' '{"isDraft":true}'; exit 0 ;; esac
exit 1
SH
for t in tmux treehouse no-mistakes; do printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE/$t"; done
chmod +x "$FAKE"/*

# One local seed repo with a single empty "base" commit on main, made by cloning
# the gate worktree and writing an unrelated root commit.
git clone -q --depth 1 "file://$REPO" "$LAB/seedsrc" 2>/dev/null
EMPTY_TREE=$(git -C "$LAB/seedsrc" hash-object -t tree -w /dev/null)
BASE=$(git -C "$LAB/seedsrc" -c user.email=t@t -c user.name=t commit-tree "$EMPTY_TREE" -m base)
git -C "$LAB/seedsrc" update-ref refs/heads/main "$BASE"

N=0
setup_task() {
  N=$((N+1)); P=$LAB/projects/s$N; mkdir -p "$P"
  : > "$LAB/gh-axi.calls"
  git clone -q --bare --single-branch --branch main "$LAB/seedsrc" "$P/origin.git"
  git clone -q "$P/origin.git" "$P/site"; git -C "$P/site" remote set-head origin main
  git -C "$P/site" worktree add -q -b fm/web-ship-543 "$P/wt" main
  printf 'rewrite\n' > "$P/wt/page.txt"; git -C "$P/wt" add page.txt
  git -C "$P/wt" -c user.email=t@t -c user.name=t commit -q -m rewrite
  git -C "$P/wt" push -q origin fm/web-ship-543
  printf '%s\n' window=firstmate:fm-web-ship-543 endpoint_task_id=web-ship-543 \
    "worktree=$P/wt" "project=$P/site" kind=ship mode=no-mistakes \
    spawn_gen=lab-web-ship-543 branch=fm/web-ship-543 > "$LAB/state/web-ship-543.meta"
  touch "$LAB/state/.last-watcher-beat"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$LAB/data/backlog.md"
  tasks-axi add web-ship-543 "website rewrite" --kind ship --file "$LAB/data/backlog.md" >/dev/null
  tasks-axi start web-ship-543 --file "$LAB/data/backlog.md" >/dev/null
}
run() {  # <script> args...
  local s=$1; shift
  env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE \
    -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE -u TMUX \
    FM_HOME="$LAB" PATH="$FAKE:$PATH" "$REPO/bin/$s" "$@"
}
report() {  # <name> <rc>
  echo "  exit code: $2"
  if [ -f "$LAB/state/web-ship-543.meta" ]; then echo "  task record: KEPT"; else echo "  task record: REMOVED"; fi
  echo "  backlog state: $(tasks-axi show web-ship-543 --file "$LAB/data/backlog.md" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)"
  sed 's/^/  forge call: /' "$LAB/gh-axi.calls"
  echo
}
scenario() {  # <title> <forge-mode> <extra-meta-lines> [teardown args]
  local title=$1 mode=$2 meta=$3; shift 3
  echo "=== $title"; setup_task
  # shellcheck disable=SC2086
  [ -n "$meta" ] && printf '%s\n' $meta >> "$LAB/state/web-ship-543.meta"
  printf '%s' "$mode" > "$LAB/forge-mode"
  echo "  forge mode (view:list): $mode | teardown args: web-ship-543 $*"
  rc=0; out=$(run fm-teardown.sh web-ship-543 "$@" 2>&1) || rc=$?
  printf '%s\n' "$out" | grep -E 'REFUSED|Merge or|Retry' | sed 's/^/  > /'
  report "$title" "$rc"
}
PR=pr=https://github.com/example/site/pull/543
HEAD=pr_head=0123456789abcdef0123456789abcdef01234567
scenario "S1 incident: armed recorded PR still open, branch published" "open:open" "$PR $HEAD"
scenario "S2 recorded PR merged, newer PR still open on same branch" "merged:open" "$PR $HEAD"
scenario "S3 recorded PR closed, newer PR still open on same branch" "closed:open" "$PR $HEAD"
scenario "S4 no pr= recorded, branch has an open PR" "open:open" ""
scenario "S5 recorded PR, forge unreachable" "unreachable" "$PR $HEAD"
echo "=== S6 fork: origin is a fork, recorded PR upstream merged, open PR upstream only"
setup_task
git -C "$P/site" remote set-url --push origin "$P/origin.git"
git -C "$P/site" config remote.origin.url https://github.com/fork/site.git
printf '%s\n' pr=https://github.com/upstream/site/pull/543 "$HEAD" >> "$LAB/state/web-ship-543.meta"
printf '%s' merged:upstream-only > "$LAB/forge-mode"
rc=0; out=$(run fm-teardown.sh web-ship-543 2>&1) || rc=$?
printf '%s\n' "$out" | grep -E 'REFUSED|Merge or|Retry' | sed 's/^/  > /'; report S6 "$rc"
echo "=== S7 happy path: recorded PR merged, work landed on main, no open PR"
setup_task; git -C "$P/wt" push -q origin HEAD:main; git -C "$P/site" fetch -q origin
printf '%s\n' "$PR" "$HEAD" >> "$LAB/state/web-ship-543.meta"; printf '%s' merged:none > "$LAB/forge-mode"
rc=0; out=$(run fm-teardown.sh web-ship-543 2>&1) || rc=$?
printf '%s\n' "$out" | tail -4 | sed 's/^/  > /'; report S7 "$rc"
scenario "S8 --force with recorded PR still open (explicit discard)" "open:open" "$PR $HEAD" --force
echo "=== S9 draft PR: fm-pr-check refuses the draft, then teardown runs"
setup_task; printf '%s' open:open > "$LAB/forge-mode"
rc=0; out=$(run fm-pr-check.sh web-ship-543 https://github.com/example/site/pull/543 2>&1) || rc=$?
echo "  fm-pr-check exit code: $rc"; printf '%s\n' "$out" | tail -2 | sed 's/^/  > /'
echo "  meta pr lines after pr-check:"; grep -E '^pr' "$LAB/state/web-ship-543.meta" | sed 's/^/    /'
: > "$LAB/gh-axi.calls"
rc=0; out=$(run fm-teardown.sh web-ship-543 2>&1) || rc=$?
printf '%s\n' "$out" | grep -E 'REFUSED|Merge or' | sed 's/^/  > /'; report S9 "$rc"
