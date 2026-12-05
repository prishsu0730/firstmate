# shellcheck shell=bash
# fm-json-escape-lib.sh - one-line JSON string escaping for PreToolUse deny
# messages. Sourced, never executed; no side effects on source.
# Newlines become spaces. bin/fm-spawn.sh and bin/fm-branch-outcome.sh keep
# their own json_escape because each treats newlines differently.

json_escape() { # <text>
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}
