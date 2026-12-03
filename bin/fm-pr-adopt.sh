#!/usr/bin/env bash
# Give a pull request that no task record owns a minimal task record, so
# bin/fm-pr-land.sh can resolve it and bin/fm-pr-merge.sh can run its gates.
# Usage: fm-pr-adopt.sh <task-id> <pr-url>
# Use it for a PR opened outside bin/fm-spawn.sh, such as one an unattended
# night run opened. Write <data>/<task-id>/brief.md first: its
# `## Risk and review` section must carry exactly one `Review tier:` line and
# exactly one `Type:` line with values the merge accepts. A hand-written
# brief lacks the `# Merge proof` section, so adopting refuses it here, and
# bin/fm-pr-merge.sh also refuses a kind=adopted brief with no Type line.
# The record is <state>/<task-id>.meta holding kind=adopted, mode=no-mistakes,
# and pr=<url>. It names no worker, window, or worktree, and grants no merge
# authority: every merge gate still reads the live forge, the brief, the
# reviews, the red/green log, the captain hold, and the away-posture record.
# Refuses a malformed ID or URL, an existing record for the ID, a PR that any
# record in this home's state directory already claims, and a missing brief or
# one without those two labels.
# Once the PR is merged, bin/fm-teardown.sh <task-id> removes the record; it
# refuses while the PR is open.
set -eu
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-brief-heading-lib.sh
. "$SCRIPT_DIR/fm-brief-heading-lib.sh"
# shellcheck source=bin/fm-brief-labels-lib.sh
. "$SCRIPT_DIR/fm-brief-labels-lib.sh"
case "${1:-}" in
  -h|--help) sed -n '2,19s/^# \{0,1\}//p' "$0"; exit 0 ;;
esac
if [ "$#" -ne 2 ] || ! fm_task_id_creation_valid "$1" || ! fm_pr_url_parse "$2"; then
  echo 'error: usage: fm-pr-adopt.sh <task-id> <pr-url>' >&2
  exit 2
fi
ID=$1
URL=$FM_PR_URL
META="$STATE/$ID.meta"
BRIEF="$DATA/$ID/brief.md"

[ -d "$STATE" ] && [ ! -L "$STATE" ] || {
  printf 'error: state directory is missing or unsafe: %s\n' "$STATE" >&2; exit 1;
}
[ ! -e "$META" ] && [ ! -L "$META" ] || {
  printf 'error: task %s already has a record; choose another task ID\n' "$ID" >&2; exit 1;
}
[ -f "$BRIEF" ] && [ ! -L "$BRIEF" ] && [ -r "$BRIEF" ] || {
  printf 'error: write the brief of task %s first, with Review tier and Type lines under ## Risk and review: %s\n' "$ID" "$BRIEF" >&2
  exit 1
}
SECTION=$(fm_brief_task_heading_body "$BRIEF" "## Risk and review") || SECTION=
for label in 'Type' 'Review tier'; do
  [ "$(printf '%s\n' "$SECTION" | grep -c "^$label:" || true)" -eq 1 ] || {
    printf "error: the brief of task %s needs exactly one '%s:' line under '## Risk and review', so the merge cannot skip a gate: %s\n" "$ID" "$label" "$BRIEF" >&2
    exit 1
  }
done
fm_brief_labels_check "$BRIEF" || exit 1
for other in "$STATE"/*.meta; do
  [ -e "$other" ] || [ -L "$other" ] || continue
  [ -f "$other" ] && [ ! -L "$other" ] && [ -r "$other" ] || {
    printf 'error: unsafe or unreadable task record, so ownership of %s cannot be told: %s\n' "$URL" "$other" >&2
    exit 1
  }
  [ "$(sed -n 's/^pr=//p' "$other" | tail -1)" = "$URL" ] || continue
  other=${other##*/}
  printf 'error: %s is already owned by task %s; land it as that task\n' "$URL" "${other%.meta}" >&2
  exit 1
done

TMP=$(mktemp "$STATE/.$ID.meta.adopt.XXXXXX")
trap 'rm -f -- "$TMP"' EXIT
printf 'kind=adopted\nmode=no-mistakes\npr=%s\n' "$URL" > "$TMP"
chmod 0600 "$TMP"
# A hard link publishes the record only if no record appeared meanwhile.
ln -- "$TMP" "$META" 2>/dev/null || {
  printf 'error: task %s already has a record; choose another task ID\n' "$ID" >&2; exit 1;
}
printf 'adopted: %s is task %s; land it with bin/fm-pr-land.sh %s\n' "$URL" "$ID" "$URL"
