#!/usr/bin/env bash
# Drives the real bin/fm-pr-check.sh done/merge-proof gate in a disposable lab home.
# Run from the run worktree. gh is replaced by a stub that exits 1 (no forge head).
set -u
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX"); bin/fm-lab-home.sh create "$LAB" >/dev/null 2>&1; echo "lab create=$?"
run(){ env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE PATH="$LAB/fakebin:$PATH" FM_HOME="$LAB" FM_GUARD_GRACE=999999 "$@" 2>&1 | grep -v -e '^●' -e 'watcher still down'; return "${PIPESTATUS[0]}"; }
U=https://github.com/example/repo/pull/1
WT="$LAB/wt"; git clone -q --no-local --depth 1 "file://$PWD" "$WT"; BASE=$(git -C "$WT" rev-parse HEAD)
git -C "$WT" update-ref refs/remotes/origin/main "$BASE"
mkdir -p "$LAB/fakebin"; printf '#!/usr/bin/env bash\nexit 1\n' > "$LAB/fakebin/gh"; chmod +x "$LAB/fakebin/gh"
setup(){ # id type
  run bin/fm-brief.sh "$1" app --mode no-mistakes >/dev/null; B="$LAB/data/$1/brief.md"
  sed "s/^Type: {TYPE}\$/Type: $2/; s/^Review tier: {REVIEW_TIER} (No Greptile \/ Base \/ Plus \/ Apex)\$/Review tier: MEDIUM (Base)/" "$B" > "$B.tmp" && mv "$B.tmp" "$B"
  printf 'project=x\nworktree=%s\n' "$WT" > "$LAB/state/$1.meta"; }
try(){ echo "\$ fm-pr-check.sh $1 $U"; run bin/fm-pr-check.sh "$1" "$U"; echo "exit=$?  check-registered=$([ -e "$LAB/state/$1.check.sh" ] && echo yes || echo no)"; }
setup task-a Feature
echo '--- brief task-a risk lines + Merge proof section:'; grep -nE '^(Type|Review tier):' "$LAB/data/task-a/brief.md"; awk '/^# Merge proof/{p=1} p&&/^# /&&!/^# Merge proof/{exit} p' "$LAB/data/task-a/brief.md"
echo; echo '== S1 ready line without tier (expect refused)'; printf '%s\n' "done [at=1]: PR $U checks green" > "$LAB/state/task-a.status"; try task-a
echo; echo '== S2 tier line only for another PR (expect refused)'; printf '%s\n' "done [at=2]: PR https://github.com/example/repo/pull/2 checks green review tier: MEDIUM (Base)" >> "$LAB/state/task-a.status"; try task-a
echo; echo '== S3 tier line for this PR, then a newer working line (expect accepted)'; printf '%s\n' "done [at=3]: PR $U checks green review tier: MEDIUM (Base)" "working [at=4]: answering a merge question" >> "$LAB/state/task-a.status"; cat "$LAB/state/task-a.status"; try task-a
echo; echo '== S4 synonym tier "base" for brief MEDIUM (Base) (expect accepted)'; setup task-b Feature; printf '%s\n' "done [at=5]: PR $U checks green review tier: base" > "$LAB/state/task-b.status"; try task-b
echo; echo '== S5 bug fix with tier but no red-green.log (expect refused)'; setup task-c 'Bug fix'; grep '^Type:' "$LAB/data/task-c/brief.md"; printf '%s\n' "done [at=6]: PR $U checks green review tier: MEDIUM (Base)" > "$LAB/state/task-c.status"; try task-c
echo; echo '== S6 bug fix with red at base + green at head saved (expect accepted)'
git -C "$WT" -c user.email=t@t -c user.name=t commit -q --allow-empty -m fix; HEAD=$(git -C "$WT" rev-parse HEAD); git -C "$WT" update-ref refs/remotes/origin/fm-task-c "$HEAD"  # simulate the pushed PR head
printf '%s\n' "$U|$BASE|t1|red|1|bash tests/x.test.sh" "FAIL: x" "$U|$HEAD|t1|green|0|bash tests/x.test.sh" "PASS: x" > "$LAB/data/task-c/red-green.log"; cat "$LAB/data/task-c/red-green.log"; try task-c
bin/fm-lab-home.sh teardown "$LAB"; echo "lab teardown=$?"; [ -e "$LAB" ] && echo "lab still exists" || echo "lab removed"
