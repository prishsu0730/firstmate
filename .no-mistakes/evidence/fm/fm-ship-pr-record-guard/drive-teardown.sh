#!/usr/bin/env bash
# Live driver: runs the real bin/fm-teardown.sh in a disposable marked lab home.
# Usage: drive-teardown.sh <worktree-root> <scenario> [--force]
# The fixture "origin" is a throwaway bare repo inside the lab, like the repo's
# own teardown tests build; it is removed with the lab.
set -u
ROOT=$1 SC=$2 FORCE=${3:-}
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX")
"$ROOT/bin/fm-lab-home.sh" create "$LAB" >/dev/null
LAB_TMUX_DIR=$("$ROOT/bin/fm-lab-home.sh" tmux-dir "$LAB")
BIN="$LAB/bin"; mkdir -p "$BIN"
# External tools that would touch real machine state are stubbed: treehouse
# (worktree pool) and no-mistakes (real daemon). tmux runs on the lab socket.
printf '#!/usr/bin/env bash\necho "treehouse $*" >> "%s/treehouse.log"\nexit 0\n' "$LAB" > "$BIN/treehouse"
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/no-mistakes"
chmod +x "$BIN"/*
SB="fm/task-x1"; ORIGIN_URL=""
case "$SC" in real-*) SB=fm/orca-per-workspace-env-20261201; ORIGIN_URL=https://github.com/kunchenguid/firstmate.git ;; esac
# Synthetic forge (gh-axi) for scenarios that need a PR state GitHub cannot give on demand.
fake() { cat > "$BIN/gh-axi"; chmod +x "$BIN/gh-axi"; }
case "$SC" in
  fake-unrecorded-open-draft) fake <<'S'
#!/usr/bin/env bash
echo "$*" >> "${0%/*}/calls"
case "$1 $2" in "pr list") printf '%s\n' 'count: 1 of 1 total' 'pull_requests[1]{number,title,state,author,draft,review}:' '  543,"rewrite",open,someone,yes,none';; esac
S
  ;;
  fake-recorded-unreadable) fake <<'S'
#!/usr/bin/env bash
echo "$*" >> "${0%/*}/calls"; echo "error: network" >&2; exit 1
S
  ;;
  fake-recorded-merged-newer-open) fake <<'S'
#!/usr/bin/env bash
echo "$*" >> "${0%/*}/calls"
case "$1 $2" in
 "pr view") printf '%s\n' 'pull_request:' '  state: merged';;
 "pr list") printf '%s\n' 'count: 1 of 1 total' 'pull_requests[1]{number,title,state,author,draft,review}:' '  544,"follow-up",open,someone,no,none';;
esac
S
  ;;
  fake-recorded-merged-landed) fake <<'S'
#!/usr/bin/env bash
echo "$*" >> "${0%/*}/calls"
case "$1 $2" in
 "pr view") printf '%s\n' 'pull_request:' '  number: 7' '  state: merged';;
 "pr list") case " $* " in *" --state open "*) printf '%s\n' 'count: 0' 'pull_requests: []';; *) printf '%s\n' 'count: 1' 'pull_requests[1]{number,state}:' '  7,merged';; esac;;
esac
S
  ;;
esac
P="$LAB/projects/proj"; O="$LAB/origin.git"
git init -q --bare "$O"; git -C "$O" symbolic-ref HEAD refs/heads/main
git clone -q "$O" "$LAB/seed" 2>/dev/null
git -C "$LAB/seed" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
git -C "$LAB/seed" push -q origin main
git clone -q "$O" "$P"; git -C "$P" remote set-head origin main
WT="$LAB/wt"; git -C "$P" worktree add -q -b "$SB" "$WT" main
echo work > "$WT/feature.txt"; git -C "$WT" add feature.txt
git -C "$WT" -c user.email=t@t -c user.name=t commit -q -m "ship work"
git -C "$WT" push -q origin "$SB"
if [ "$SC" = fake-recorded-merged-landed ]; then
  git -C "$P" push -q origin "refs/heads/$SB:refs/heads/main"; git -C "$P" fetch -q origin
fi
[ -z "$ORIGIN_URL" ] || git -C "$P" remote set-url origin "$ORIGIN_URL"
M="$LAB/state/task-x1.meta"
printf '%s\n' "window=firstmate:fm-task-x1" "endpoint_task_id=task-x1" "worktree=$WT" "project=$P" \
  "kind=ship" "mode=no-mistakes" "spawn_gen=lab-task-x1" "branch=$SB" > "$M"
case "$SC" in
  real-recorded-open-draft) echo "pr=https://github.com/kunchenguid/firstmate/pull/8916" >> "$M" ;;
  fake-recorded-*) echo "pr=https://github.com/example/repo/pull/7" >> "$M" ;;
esac
touch "$LAB/state/.last-watcher-beat"
printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$LAB/data/backlog.md"
tasks-axi add task-x1 "lab ship task" --kind ship --file "$LAB/data/backlog.md" >/dev/null
tasks-axi start task-x1 --file "$LAB/data/backlog.md" >/dev/null
echo "=== scenario: $SC ${FORCE}"
echo "--- meta before:"; cat "$M"
rc=0
( cd "$ROOT" && env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE \
  -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE -u TMUX \
  FM_HOME="$LAB" TMUX_TMPDIR="$LAB_TMUX_DIR" PATH="$BIN:$PATH" \
  bin/fm-teardown.sh task-x1 $FORCE ) > "$LAB/out" 2> "$LAB/err" || rc=$?
echo "--- teardown exit: $rc"
echo "--- stderr:"; cat "$LAB/err"
echo "--- stdout (tail):"; tail -5 "$LAB/out"
echo "--- gh-axi calls (synthetic forge only):"; cat "$BIN/calls" 2>/dev/null || echo "(real gh-axi used)"
echo "--- task record after: $([ -f "$M" ] && echo PRESENT || echo REMOVED)"
echo "--- backlog state after: $(tasks-axi show task-x1 --file "$LAB/data/backlog.md" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)"
echo "--- worktree returned: $([ -f "$LAB/treehouse.log" ] && echo yes || echo no)"
"$ROOT/bin/fm-lab-home.sh" teardown "$LAB" >/dev/null 2>&1 || { echo "lab teardown refused; trashing"; trash "$LAB" 2>/dev/null || true; }
[ -e "$LAB" ] && echo "LAB LEFT: $LAB" || echo "--- lab removed"
