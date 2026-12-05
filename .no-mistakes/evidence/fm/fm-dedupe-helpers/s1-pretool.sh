#!/usr/bin/env bash
# Live: the three PreToolUse guards deny with valid JSON from a copied checkout,
# and still deny when bin/fm-json-escape-lib.sh is missing.
set -u
ROOT=$1
T=$(mktemp -d "${TMPDIR:-/tmp}/fm-s1.XXXXXX")
mk() { local d=$1; mkdir -p "$d/bin" "$d/state"; cp -R "$ROOT/bin/." "$d/bin/"; : > "$d/AGENTS.md"; }
run() { # label dir args...
  local label=$1 d=$2; shift 2
  local out err rc=0
  out=$(cd "$d" && FM_ROOT_OVERRIDE="$d" FM_HOME="$d" FM_STATE_OVERRIDE="$d/state" "$@" 2>"$T/err") || rc=$?
  err=$(cat "$T/err")
  echo "--- $label: exit=$rc"
  [ -z "$out" ] || echo "stdout: $out"
  [ -z "$err" ] || echo "stderr: $err"
  for j in "$out" "$err"; do
    [ -n "$j" ] || continue
    printf '%s\n' "$j" | while IFS= read -r line; do
      if printf '%s' "$line" | jq -e . >/dev/null 2>&1; then
        echo "  parses as JSON; decision=$(printf '%s' "$line" | jq -c '[.permission?, .hookSpecificOutput.permissionDecision?, .decision?] | map(select(.!=null))')"
      fi
    done
  done
}
mk "$T/ok"; mk "$T/nolib"; mv "$T/nolib/bin/fm-json-escape-lib.sh" "$T/nolib.moved"
for d in ok nolib; do
  run "$d arm --claude" "$T/$d" "$T/$d/bin/fm-arm-pretool-check.sh" --claude --command='bin/fm-watch-arm.sh &'
  run "$d arm --cursor" "$T/$d" "$T/$d/bin/fm-arm-pretool-check.sh" --cursor --command='bin/fm-watch-arm.sh &'
  run "$d cd --claude" "$T/$d" "$T/$d/bin/fm-cd-pretool-check.sh" --claude --command 'cd /tmp'
  run "$d subagent --claude Task" "$T/$d" "$T/$d/bin/fm-subagent-pretool-check.sh" --claude --tool Task
done
echo "scratch: $T"
