#!/usr/bin/env bash
# Shared setup and helpers for tests/fm-backend-herdr.test.sh and its -partN siblings.
# Sourced, never executed.

set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/herdr-test-safety.sh
. "$(dirname "${BASH_SOURCE[0]}")/herdr-test-safety.sh"
# shellcheck source=tests/herdr-client-pair-fixture.sh
. "$(dirname "${BASH_SOURCE[0]}")/herdr-client-pair-fixture.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found (required by the herdr adapter)"; exit 0; }

# These cases script a canned fake CLI; a Herdr pane identity leaked in from the
# developer's own terminal would make the adapter resolve a launcher that this
# fake never models. The launcher cases below set HERDR_PANE_ID themselves.
herdr_forget_inherited_pane

TMP_ROOT=$(fm_test_tmproot fm-backend-herdr-tests)
# Pin the ambient-home default to a marker-free fixture: FM_HOME resolves to
# the suite's own root when unset, and a secondmate-marked checkout (any
# treehouse crew home carries .fm-secondmate-home) would flip the default
# workspace label to 2ndmate-*, silently changing placement behavior for
# every test that does not set FM_HOME itself. Per-test FM_HOME prefixes
# still override this default.
mkdir -p "$TMP_ROOT/ambient-home"
export FM_HOME="$TMP_ROOT/ambient-home"
export FM_BACKEND_HERDR_SUBMIT_MIN_SLEEP=0

# make_herdr_fakebin: a `herdr` stub that logs every invocation (one line,
# unit-separated args, to $FM_HERDR_LOG) and returns the canned response for
# that call read from $FM_HERDR_RESPONSES/<n>.out, consumed IN ORDER (call 1
# reads 1.out, call 2 reads 2.out, ...) so a test can script a short sequence
# of calls precisely. A missing response file means "succeed with empty
# stdout" (mirrors send-text/send-keys/pane close/tab close, which are silent
# on success in the real CLI - verified in herdr-verification-p2.md).
make_herdr_fakebin() {  # <dir> -> echoes fakebin dir
  local dir=$1 fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/herdr" <<'SH'
#!/usr/bin/env bash
set -u
LOG="${FM_HERDR_LOG:?}"
RESP="${FM_HERDR_RESPONSES:?}"
COUNT_FILE="$RESP/.count"
next=$(( $(cat "$COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
{
  printf 'HERDR_SESSION=%s' "${HERDR_SESSION:-}"
  for a in "$@"; do printf '\x1f%s' "$a"; done
  printf '\n'
} >> "$LOG"
if [ "${1:-}" = status ] && [ "${2:-}" = --json ] && [ "${FM_HERDR_SCRIPT_STATUS:-0}" != 1 ]; then
  printf '{"client":{"version":"0.7.1","protocol":14},"server":{"running":true}}\n'
  exit 0
fi
if [ "${1:-}" = terminal ] && [ "${2:-}" = title ] && [ "${3:-}" = clear ]; then
  reason=${FM_FAKE_HERDR_FOREGROUND_REASON:-no_foreground_client}
  printf '{"result":{"reason":"%s"}}\n' "$reason"
  exit 0
fi
n=$next
echo "$n" > "$COUNT_FILE"
[ -f "$RESP/$n.err" ] && cat "$RESP/$n.err" >&2
if [ -f "$RESP/$n.exit" ]; then
  exit "$(cat "$RESP/$n.exit")"
fi
[ -f "$RESP/$n.out" ] && cat "$RESP/$n.out"
exit 0
SH
  chmod +x "$fb/herdr"
  printf '%s\n' "$fb"
}

# herdr_submit_shift: move every canned response <by> slots later, so a
# fixture numbered from the literal send can take new calls in front of it.
herdr_submit_shift() {  # <resp-dir> <by>
  local resp=$1 by=$2 n ext f sorted
  local -a found=()
  shopt -s nullglob
  for f in "$resp"/*.out "$resp"/*.exit; do
    n=$(basename "$f")
    n=${n%%.*}
    found+=("$n")
  done
  shopt -u nullglob
  [ "${#found[@]}" -gt 0 ] || return 0
  sorted=$(printf '%s\n' "${found[@]}" | sort -rn -u)
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    for ext in out exit; do
      f="$resp/$n.$ext"
      if [ -f "$f" ]; then
        mv "$f" "$resp/$((n + by)).$ext"
      fi
    done
  done <<EOF
$sorted
EOF
}

# herdr_submit_identity_prefix: submit first asks `agent get` which harness
# the pane runs. A non-Claude harness skips the payload proof, so a fixture
# numbered for the old send-text-first sequence moves one slot later.
herdr_submit_identity_prefix() {  # <resp-dir> <agent>
  herdr_submit_shift "$1" 1
  printf '{"result":{"agent":{"agent":"%s","agent_status":"idle"}}}\n' "$2" > "$1/1.out"
}

# herdr_submit_claude_prefix: a Claude pane adds the identity probe, an empty
# composer read before the send, and a composer read after it. Call 1 is the
# identity, call 2 the empty composer, call 3 the literal send, and call 4 the
# composer holding <text>. Old call N (N >= 2) moves to N + 3.
herdr_submit_claude_prefix() {  # <resp-dir> <typed-text>
  local resp=$1 text=$2
  herdr_submit_shift "$resp" 3
  printf '{"result":{"agent":{"agent":"claude","agent_status":"idle"}}}\n' > "$resp/1.out"
  printf '  \xe2\x9d\xaf\n' > "$resp/2.out"
  printf '  \xe2\x9d\xaf %s\n' "$text" > "$resp/4.out"
}
