# shellcheck shell=bash
# fm-task-runtime-lib.sh - removal of a retired task's runtime directories:
# the steering inbox (bin/fm-task-inbox-lib.sh) and the spawn-owned commit-msg
# strip directory, which its installer leaves read-only.
# Sourced, never executed; no side effects on source.

fm_task_runtime_dirs_remove() { # <state-dir> <task-id>
  local state=${1:?state dir required} id=${2:?task id required}
  chmod u+w "$state/$id.git-hooks" 2>/dev/null || true
  rm -rf "$state/$id.inbox" "$state/$id.git-hooks"
}
