#!/usr/bin/env bash
# Drives the real bin/fm-pr-adopt.sh, bin/fm-pr-land.sh and bin/fm-teardown.sh
# in a disposable home. Only the forge CLI (gh) is a fake, from the repo helpers.
WT=$1
. "$WT/tests/fm-pr-merge-helpers.sh"
ID=gnhf-812; URL=https://github.com/example/repo/pull/812
HEAD_SHA=8128128128128128128128128128128128128128; BASE_SHA=0120120120120120120120120120120120120120
adopt() { FM_HOME="$CASE/home" FM_STATE_OVERRIDE="$CASE/state" "$WT/bin/fm-pr-adopt.sh" "$@"; echo "[exit $?]"; }
land() { local s=$PR_MERGE; PR_MERGE=$WT/bin/fm-pr-land.sh; FM_TEST_HOME="$CASE/home" run_pr_merge "$CASE" "$URL" 2>&1; echo "[exit $?]"; PR_MERGE=$s; }
merges() { echo "gh merge calls: $(grep -c 'pr merge' "$CASE/gh.log")"; }
newcase() { CASE=$(make_case "$1"); add_gh_mocks "$CASE" "$HEAD_SHA"; write_review_tier_brief "$CASE" "$ID" "$2"; }

echo "=== S1: GNHF PR with no task record, land by URL ==="
newcase s1 'MEDIUM (Base)'; land | tail -3; merges

echo; echo "=== S2: adopt then land (Base review tier, feature) ==="
newcase s2 'MEDIUM (Base)'; add_review "$CASE" $ID $URL $HEAD_SHA scout-r1
echo "\$ fm-pr-adopt.sh $ID $URL"; adopt $ID $URL
echo "record:"; cat "$CASE/state/$ID.meta"
echo "\$ fm-pr-land.sh $URL"; land | grep -E 'resolved|verified|merged|error|exit'; merges
grep 'pr merge' "$CASE/gh.log"

echo; echo "=== S3: adopted bug fix, no red/green proof, then with proof ==="
newcase s3 LOW; sed -i '' 's/^Type: feature$/Type: bug fix/' "$CASE/home/data/$ID/brief.md"
printf '{"merge_base_commit":{"sha":"%s"}}\n' $BASE_SHA > "$CASE/github-compare.json"
printf 'Root cause: the night run left no task record.\n' > "$CASE/github-body.md"
adopt $ID $URL; land | grep -E 'red/green|error|exit' | tail -3; merges
{ printf '%s|%s|t1|red|1|tests/x.test.sh\nnot ok\n%s|%s|t1|green|0|tests/x.test.sh\nok\n' $URL $BASE_SHA $URL $HEAD_SHA; } > "$CASE/home/data/$ID/red-green.log"
land | grep -E 'verified|merged|exit'; merges

echo; echo "=== S4: brief with no Type line ==="
newcase s4 LOW; sed -i '' '/^Type:/d' "$CASE/home/data/$ID/brief.md"
adopt $ID $URL; ls "$CASE/state/$ID.meta" 2>&1; land | tail -2; merges

echo; echo "=== S4b: brief with two Type lines / bad Type ==="
newcase s4b LOW; printf 'Type: bug fix\n' >> "$CASE/home/data/$ID/brief.md"; adopt $ID $URL
newcase s4c LOW; sed -i '' 's/^Type: feature$/Type: bugs/' "$CASE/home/data/$ID/brief.md"; adopt $ID $URL; ls "$CASE/state/$ID.meta" 2>&1

echo; echo "=== S5: Base tier with no review refuses ==="
newcase s5 'MEDIUM (Base)'; adopt $ID $URL >/dev/null; land | grep -E 'review|exit' | tail -2; merges

echo; echo "=== S6: teardown after merge ==="
newcase s6 'MEDIUM (Base)'; add_review "$CASE" $ID $URL $HEAD_SHA scout-r1; adopt $ID $URL >/dev/null; land | tail -1
s=$PR_MERGE; PR_MERGE=$WT/bin/fm-teardown.sh
echo "-- PR still open:"; FM_TEST_GH_MERGE_STATE=open run_pr_merge "$CASE" $ID 2>&1 | tail -1; ls "$CASE/state/$ID.meta"
echo "-- PR merged:"; FM_TEST_GH_MERGE_STATE=merged run_pr_merge "$CASE" $ID 2>&1 | tail -2; echo "[exit $?]"
ls "$CASE/state/" ; PR_MERGE=$s
