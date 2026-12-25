#!/usr/bin/env bash
# Runs the real `bin/fm-fleet-snapshot.sh --json` command in a disposable lab home.
# Two secondmate records point at real windows on the lab's private tmux socket.
set -u
ROOT=$1
unset NO_MISTAKES_GATE FM_GATE_REFUSE_BYPASS FM_ROOT_OVERRIDE FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX")
"$ROOT/bin/fm-lab-home.sh" create "$LAB" >/dev/null || exit 1
LAB_TMUX_DIR=$("$ROOT/bin/fm-lab-home.sh" tmux-dir "$LAB") || exit 1
export TMUX_TMPDIR="$LAB_TMUX_DIR"
T() { tmux -L fm-lab "$@"; }
SHIM=$(mktemp -d "${TMPDIR:-/tmp}/fm-shim.XXXXXX")
printf '#!/usr/bin/env bash\nexec "%s" -L fm-lab "$@"\n' "$(command -v tmux)" > "$SHIM/tmux"; chmod +x "$SHIM/tmux"
T new-session -d -s firstmate -x 120 -y 40
T new-window -d -t firstmate -n fm-live-mate "exec -a claude-probe sleep 300"   # synthetic agent process
T new-window -d -t firstmate -n fm-dead-mate                                    # shell only
mkdir -p "$LAB/mate-home"
for id in live-mate dead-mate gone-mate; do
  printf 'window=firstmate:fm-%s\nworktree=%s\nproject=%s\nharness=claude\nkind=secondmate\nmode=secondmate\nhome=%s\nprojects=alpha\n' \
    "$id" "$LAB/mate-home" "$LAB/mate-home" "$LAB/mate-home" > "$LAB/state/$id.meta"
  printf 'working: lab fixture\n' > "$LAB/state/$id.status"
done
sleep 2
OUT=$(env -u TMUX PATH="$SHIM:$PATH" FM_HOME="$LAB" "$ROOT/bin/fm-fleet-snapshot.sh" --json 2>"$LAB/err.txt"); RC=$?
echo "fm-fleet-snapshot.sh --json exit=$RC"
printf '%s' "$OUT" | jq -c '.tasks[] | {id, kind, backend, endpoint_exists: .endpoint.exists, agent_alive: .endpoint.agent_alive}'
[ -s "$LAB/err.txt" ] && { echo "stderr:"; head -20 "$LAB/err.txt"; }
T kill-server
trash "$SHIM"
"$ROOT/bin/fm-lab-home.sh" teardown "$LAB"; echo "lab teardown exit=$?"
