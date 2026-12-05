#!/usr/bin/env bash
# Live: cd and subagent guards in a primary-shaped git checkout (seed = clone of this change),
# with and without bin/fm-json-escape-lib.sh.
set -u
LAB=$1
for d in seed primary-nolib; do
  P="$LAB/$d"; mkdir -p "$P/state"
  for spec in "cd|fm-cd-pretool-check.sh --claude --command cd /tmp" "subagent|fm-subagent-pretool-check.sh --claude --tool Task" "arm|fm-arm-pretool-check.sh --claude --command=bin/fm-watch-arm.sh &"; do
    label=${spec%%|*}; rest=${spec#*|}; script=${rest%% *}; args=${rest#* }
    rc=0
    case $label in
      cd) out=$(cd "$P" && FM_ROOT_OVERRIDE="$P" FM_HOME="$P" FM_STATE_OVERRIDE="$P/state" "$P/bin/$script" --claude --command 'cd /tmp' 2>&1) || rc=$? ;;
      subagent) out=$(cd "$P" && FM_ROOT_OVERRIDE="$P" FM_HOME="$P" FM_STATE_OVERRIDE="$P/state" "$P/bin/$script" --claude --tool Task 2>&1) || rc=$? ;;
      arm) out=$(cd "$P" && FM_ROOT_OVERRIDE="$P" FM_HOME="$P" FM_STATE_OVERRIDE="$P/state" "$P/bin/$script" --claude --command='bin/fm-watch-arm.sh &' 2>&1) || rc=$? ;;
    esac
    echo "--- $d $label: exit=$rc"
    printf '%s\n' "$out" | while IFS= read -r line; do
      echo "  $line" | cut -c1-260
      printf '%s' "$line" | jq -e . >/dev/null 2>&1 && echo "  -> parses as JSON, deny=$(printf '%s' "$line" | jq -r '.hookSpecificOutput.permissionDecision // .decision // "none"')"
    done
  done
done
