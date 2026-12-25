#!/usr/bin/env bash
# Drives the real backend dispatcher against a real tmux server on a private socket.
# usage: drive-agent-alive.sh <repo-root> <label>
set -u
ROOT=$1; LABEL=$2
REAL_TMUX=$(command -v tmux)
SOCKET="fm-ev-$$"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-ev.XXXXXX")
cleanup() { "$REAL_TMUX" -L "$SOCKET" kill-server >/dev/null 2>&1 || true; trash "$WORK" 2>/dev/null || true; }
trap cleanup EXIT
printf '#!/usr/bin/env bash\nexec "%s" -L "%s" "$@"\n' "$REAL_TMUX" "$SOCKET" > "$WORK/tmux"
chmod +x "$WORK/tmux"
PATH="$WORK:$PATH"; export PATH
. "$ROOT/bin/fm-backend.sh"
fm_backend_source tmux || { echo "source failed"; exit 1; }
echo "== $LABEL =="
if declare -F fm_backend_tmux_agent_alive >/dev/null; then echo "wrapper fm_backend_tmux_agent_alive: defined"; else echo "wrapper fm_backend_tmux_agent_alive: not defined"; fi
# Count any call into the wrapper while the live paths run.
# The trap appends to a file, so calls inside $(...) subshells are counted too.
CALLLOG="$WORK/calls.log"; : > "$CALLLOG"
trap 'case "${FUNCNAME[0]:-}" in fm_backend_tmux_agent_alive|fm_backend_tmux_agent_state) echo "${FUNCNAME[0]}" >> "$CALLLOG" ;; esac' DEBUG
set -o functrace
tmux new-session -d -s lab -x 120 -y 40 || { echo "tmux new-session failed"; exit 1; }
tmux new-window -d -t lab -n shellwin
tmux new-window -d -t lab -n agentwin "exec -a claude-probe sleep 300"   # synthetic process, argv0 classifies as an agent
sleep 2
for t in lab:agentwin lab:shellwin lab:nosuchwin nosession:win badtarget; do
  s=$(fm_backend_agent_state tmux "$t"); a=$(fm_backend_agent_alive tmux "$t")
  printf 'target=%-16s agent_state=%-11s agent_alive=%s\n' "$t" "$s" "$a"
done
tmux kill-window -t lab:agentwin; sleep 1
printf 'target=%-16s agent_state=%-11s agent_alive=%s   (after the agent window is killed)\n' lab:agentwin "$(fm_backend_agent_state tmux lab:agentwin)" "$(fm_backend_agent_alive tmux lab:agentwin)"
set +o functrace; trap - DEBUG
echo "trace sanity, calls into fm_backend_tmux_agent_state (must be > 0): $(sort -u "$CALLLOG" | grep -c '^fm_backend_tmux_agent_state$')"
echo "calls into fm_backend_tmux_agent_alive during this run: $(grep -c '^fm_backend_tmux_agent_alive$' "$CALLLOG")"
