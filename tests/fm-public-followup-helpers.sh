#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables here are read by the files that source this one.
# Shared setup and helpers for tests/fm-public-followup.test.sh and its -partN siblings.
# Sourced, never executed.

set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$ROOT/bin/fm-timeout-lib.sh"

PF="$ROOT/bin/fm-public-followup.sh"
EMIT="$ROOT/bin/fm-public-followup-emit.sh"
POLL="$ROOT/bin/fm-x-poll.sh"
TEARDOWN="$ROOT/bin/fm-teardown.sh"
PROMOTE="$ROOT/bin/fm-promote.sh"
SESSION_START="$ROOT/bin/fm-session-start.sh"
TMP_ROOT=$(fm_test_tmproot fm-public-followup)
PF_TEST_NOW=1787539200
PF_TEST_LOCK_HOLDER=

# The remote-route cases drive the real remote job worker, which outlives the
# command that staged its job. Stop it before the shared fixture cleanup runs,
# and keep that cleanup (tests/lib.sh owns it) rather than replacing the trap.
pf_test_cleanup() {
  local pid_file="${REMOTE_FIXTURE_JOBS:-$TMP_ROOT/remote-jobs}/worker.pid"
  if [ -n "$PF_TEST_LOCK_HOLDER" ]; then
    kill "$PF_TEST_LOCK_HOLDER" 2>/dev/null || true
    wait "$PF_TEST_LOCK_HOLDER" 2>/dev/null || true
    PF_TEST_LOCK_HOLDER=
  fi
  if [ -f "$pid_file" ]; then
    # shellcheck source=bin/fm-remote-job-lib.sh
    . "$ROOT/bin/fm-remote-job-lib.sh"
    fm_remote_job_stop_worker_tree "$(cat "$pid_file" 2>/dev/null)" || true
  fi
  fm_test_cleanup
}
trap pf_test_cleanup EXIT
trap 'pf_test_cleanup; exit 130' INT
trap 'pf_test_cleanup; exit 143' TERM

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

# A fakebin `curl` standing in for the relay. It logs every call so a test can
# prove exactly how many public posts happened, and honours FAKE_FOLLOWUP_CODE so
# a transport failure can be simulated.
make_fake_curl() {  # <home>
  local fakebin
  fakebin=$(fm_fakebin "$1")
  cat > "$fakebin/curl" <<'SH'
#!/usr/bin/env bash
ofile="" url="" data=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) ofile=$2; shift 2 ;;
    --data-binary)
      case "$2" in
        @-) data=$(cat) ;;
        @*) data=$(cat -- "${2#@}") ;;
        *) data=$2 ;;
      esac
      shift 2
      ;;
    -H|-m|-w|-X) shift 2 ;;
    -s) shift ;;
    http://*|https://*) url=$1; shift ;;
    *) shift ;;
  esac
done
if [ -n "${FAKE_CURL_LOG:-}" ]; then
  { echo "url=$url"; echo "data=$data"; } >> "$FAKE_CURL_LOG"
fi
case "$url" in
  */connector/followup) printf '%s' "${FAKE_FOLLOWUP_CODE:-200}" ;;
  */connector/answer) printf '200' ;;
  */connector/request-context)
    [ -n "$ofile" ] && printf '%s' "${FAKE_REQCTX_BODY:-}" > "$ofile"
    printf '%s' "${FAKE_REQCTX_CODE:-404}"
    ;;
  */connector/poll) printf '204' ;;
  *) printf '204' ;;
esac
exit 0
SH
  chmod +x "$fakebin/curl"
  printf '%s\n' "$fakebin"
}

# make_home <name> [relay-on|relay-off]: a firstmate home with its own backlog.
# relay-off omits .env entirely, which is exactly what a home that never opted
# into the myfirstmate relay looks like.
make_home() {  # <name> [relay-on|relay-off]
  local home="$TMP_ROOT/$1" relay=${2:-relay-on}
  mkdir -p "$home/data" "$home/state" "$home/config" "$home/projects"
  fm_test_tasks_toml "$home/.tasks.toml"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight

## Queued

## Done
EOF
  [ "$relay" = relay-off ] || printf 'FMX_PAIRING_TOKEN=test-token\n' > "$home/.env"
  make_fake_curl "$home" >/dev/null
  fm_fake_exit0 "$home/fakebin" tmux treehouse no-mistakes gh
  fm_fake_gh_axi_no_open_pr "$home/fakebin"
  printf '%s\n' "$home"
}

run_pf() {  # <home> <args...>
  local home=$1
  shift
  PATH="$home/fakebin:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FAKE_CURL_LOG="${FAKE_CURL_LOG:-}" \
    FAKE_FOLLOWUP_CODE="${FAKE_FOLLOWUP_CODE:-200}" \
    FMX_NOW_OVERRIDE="${FMX_NOW_OVERRIDE:-$PF_TEST_NOW}" "$PF" "$@"
}

tasks_in() {  # <home> <tasks-axi args...>
  local home=$1
  shift
  (cd "$home" && tasks-axi "$@")
}

# seed_commitment <home> <obligation> <request> <platform> <work-home> <work-id>
# Simulates the intake half that already works today: the relay mention arrives,
# the typed obligation is created with its opaque thread binding, the work is
# bound, and the private request context is retained.
seed_commitment() {
  local home=$1 obligation=$2 request=$3 platform=$4 work_home=$5 work_id=$6
  jq -n --arg r "$request" --arg p "$platform" \
    '{request_id:$r, platform:$p,
      context_binding:{version:"ctx1", value:("ctx1_" + $r)},
      public_safe_summary:"fix worker placement when two spaces share a name",
      received_at:"2026-07-30T10:00:00Z",
      followup_expires_at:"2026-08-06T10:00:00Z",
      reservation_expires_at:"2026-08-06T10:00:00Z"}' > "$home/request.json"
  jq -n '{type:"pr-merged", project:"firstmate",
          required_deliverables:["pr_url"], completion_policy:"all-required"}' \
    > "$home/expected.json"
  jq -n --arg h "$work_home" --arg w "$work_id" \
    '{relation_id:"rel-code", work_ref:{home_id:$h, task_id:$w},
      role:"fulfills", required:true, generation:1}' > "$home/relation.json"

  tasks_in "$home" public-followup add "$obligation" \
    --request-context-file "$home/request.json" --purpose promised-final \
    --expected-final-file "$home/expected.json" --expires-at 2026-10-01T00:00:00Z >/dev/null \
    || fail "could not create the public commitment"
  tasks_in "$home" public-followup bind-work "$obligation" \
    --relation-file "$home/relation.json" >/dev/null \
    || fail "could not bind work to the public commitment"

  # The mention payload and the durable per-request context, exactly as the relay
  # poll records them at intake.
  mkdir -p "$home/state/x-inbox"
  jq -n --arg r "$request" --arg p "$platform" \
    '{request_id:$r, platform:$p, text:"please fix worker placement"}' \
    > "$home/state/x-inbox/$request.json"
  chmod 700 "$home/state/x-inbox"
  chmod 600 "$home/state/x-inbox/$request.json"
  FM_HOME="$home" FMX_NOW_OVERRIDE="$PF_TEST_NOW" bash -c \
    ". '$ROOT/bin/fm-x-lib.sh'; fmx_context_registry_set '$home/state' '$request' '$platform' 1900" \
    || fail "could not retain the private request context"

  run_pf "$home" register "$obligation" --relation rel-code \
    --work-home "$work_home" --work-id "$work_id" --generation 1 >/dev/null \
    || fail "could not register the public commitment"
}

# The pi-rearm shape: a report-ready promised-final bound to a secondmate.
seed_repro_commitment() {   # <home> <obligation> <request> <work-home> <work-id>
  local home=$1 obligation=$2 request=$3 work_home=$4 work_id=$5
  jq -n --arg r "$request" \
    '{request_id:$r, platform:"discord",
      context_binding:{version:"ctx1", value:("ctx1_" + $r)},
      public_safe_summary:"reproduce a Pi recovery notification loop",
      received_at:"2026-08-21T01:12:00Z",
      followup_expires_at:"2026-08-28T01:12:00Z",
      reservation_expires_at:"2026-08-28T01:12:00Z"}' > "$home/request.json"
  jq -n '{type:"report-ready", project:"firstmate",
          required_deliverables:["report_path"], completion_policy:"all-required"}' \
    > "$home/expected.json"
  jq -n --arg h "$work_home" --arg w "$work_id" \
    '{relation_id:"rel-code", work_ref:{home_id:$h, task_id:$w},
      role:"fulfills", required:true, generation:1}' > "$home/relation.json"
  tasks_in "$home" public-followup add "$obligation" --request-context-file "$home/request.json" \
    --purpose promised-final --expected-final-file "$home/expected.json" \
    --expires-at 2026-10-01T00:00:00Z >/dev/null || fail "add failed"
  tasks_in "$home" public-followup bind-work "$obligation" --relation-file "$home/relation.json" >/dev/null \
    || fail "bind-work failed"
  FM_HOME="$home" FMX_NOW_OVERRIDE="$PF_TEST_NOW" bash -c \
    ". '$ROOT/bin/fm-x-lib.sh'; fmx_context_registry_set '$home/state' '$request' discord 2000" \
    || fail "context retain failed"
  run_pf "$home" register "$obligation" --relation rel-code --work-home "$work_home" \
    --work-id "$work_id" --generation 1 >/dev/null || fail "register failed"
}

delivery_state() {  # <home> <obligation>
  tasks_in "$1" public-followup list --json 2>/dev/null \
    | jq -r --arg id "$2" '(.public_followups // [])
        | map(select(.id == $id)) | .[0].public_followup.delivery.state // "absent"'
}

task_state() {  # <home> <obligation>
  tasks_in "$1" public-followup list --json 2>/dev/null \
    | jq -r --arg id "$2" '(.public_followups // [])
        | map(select(.id == $id)) | .[0].state // "absent"'
}

# expect_failure <label> <command...>: run <command>, require a non-zero exit, and
# leave its combined output in EXPECT_OUT for the assertions that follow. Keeps
# refusal tests readable without toggling errexit around every case.
EXPECT_OUT=
expect_failure() {
  local label=$1
  shift
  if EXPECT_OUT=$("$@" 2>&1); then
    fail "$label (unexpectedly succeeded)"$'\n'"--- output ---"$'\n'"$EXPECT_OUT"
  fi
}

# --- remote secondmate work homes ---------------------------------------------
#
# A REMOTE secondmate route's home exists only on the other machine. Registration
# therefore stores an empty work_home_path, so every close that must first clear
# the bound legacy X link has to reach that home over the route's SSH transport,
# and a worker there cannot write into the owning home's typed terminal-result
# inbox either: the instructions it receives must name paths that exist WHERE IT
# RUNS, and the owning home must collect the staged result over that same route.
#
# The transport is faked at the FM_SSH_BIN process seam and then runs the REAL
# tracked remote entrypoint against a local "remote" checkout, so the work that
# has to happen actually happens: no live host, no network, and no assumption
# baked into a stub about what the far side would have done.

REMOTE_FIXTURE_ROOT=
REMOTE_FIXTURE_SSH=
REMOTE_FIXTURE_JOBS=

# remote_fixture_prepare: build the shared remote checkout and fake ssh once.
# The remote root is a real git repo holding the real bin/, because both fm-on.sh
# and the entrypoint refuse anything that is not a genuine tracked executable.
remote_fixture_prepare() {
  local fakebin
  [ -z "$REMOTE_FIXTURE_ROOT" ] || return 0
  # TMPDIR on macOS carries a trailing slash, and the route validation rejects an
  # empty path component, so physicalize both fixture paths before registering.
  REMOTE_FIXTURE_ROOT="$TMP_ROOT/remote-root"
  mkdir -p "$REMOTE_FIXTURE_ROOT/bin/backends"
  REMOTE_FIXTURE_ROOT=$(cd "$REMOTE_FIXTURE_ROOT" && pwd -P)
  mkdir -p "$TMP_ROOT/remote-jobs"
  REMOTE_FIXTURE_JOBS=$(cd "$TMP_ROOT/remote-jobs" && pwd -P)
  cp "$ROOT"/bin/fm-*.sh "$REMOTE_FIXTURE_ROOT/bin/"
  cp "$ROOT"/bin/backends/*.sh "$REMOTE_FIXTURE_ROOT/bin/backends/"
  chmod +x "$REMOTE_FIXTURE_ROOT/bin"/*.sh
  printf 'fixture\n' > "$REMOTE_FIXTURE_ROOT/AGENTS.md"
  git -C "$REMOTE_FIXTURE_ROOT" init -q -b main
  git -C "$REMOTE_FIXTURE_ROOT" config user.email test@example.com
  git -C "$REMOTE_FIXTURE_ROOT" config user.name Test
  git -C "$REMOTE_FIXTURE_ROOT" add AGENTS.md bin
  git -C "$REMOTE_FIXTURE_ROOT" commit -qm 'tracked remote fixture'

  fakebin=$(fm_fakebin "$TMP_ROOT/remote-transport")
  cat > "$fakebin/fake-ssh" <<'SH'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) shift 2 ;;
    --) shift; break ;;
    *) exit 90 ;;
  esac
done
host=$1
entry=$2
shift 2
[ "$host" = remote-mac ] || exit 91
[ "$entry" = fm-remote-entrypoint.sh ] || exit 92
case "${FM_FAKE_SSH_MODE:-normal}" in
  unreachable) exit 255 ;;
  *) exec "$FM_FAKE_REMOTE_ENTRYPOINT" "$@" ;;
esac
SH
  chmod +x "$fakebin/fake-ssh"
  REMOTE_FIXTURE_SSH="$fakebin/fake-ssh"
}

# make_remote_route <home> <secondmate-id>: register a REMOTE secondmate route in
# <home> and echo the path standing in for that secondmate's home on the far
# machine. The parent-side task record carries the same route fm-spawn writes.
# Callers run remote_fixture_prepare first, because this one is used in command
# substitution and a subshell cannot publish the shared fixture globals.
make_remote_route() {  # <home> <secondmate-id>
  local home=$1 id=$2 remote_home
  remote_home="$TMP_ROOT/$(basename "$home")-remote-$id"
  mkdir -p "$remote_home/state" "$remote_home/data"
  remote_home=$(cd "$remote_home" && pwd -P)
  cat > "$home/data/secondmates.md" <<EOF
- $id - remote lane (host: remote-mac; root: $REMOTE_FIXTURE_ROOT; home: $remote_home; scope: relay work; projects: firstmate; added 2026-08-02)
EOF
  fm_write_meta "$home/state/$id.meta" "kind=secondmate" "home=$remote_home" \
    "remote_host=remote-mac" "remote_root=$REMOTE_FIXTURE_ROOT"
  printf '%s\n' "$remote_home"
}

run_pf_remote() {  # <home> <args...>
  local home=$1
  shift
  PATH="$home/fakebin:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" \
    FM_STATE_OVERRIDE="$home/state" FAKE_CURL_LOG="${FAKE_CURL_LOG:-}" \
    FAKE_FOLLOWUP_CODE="${FAKE_FOLLOWUP_CODE:-200}" \
    FMX_NOW_OVERRIDE="${FMX_NOW_OVERRIDE:-$PF_TEST_NOW}" \
    FM_SSH_BIN="$REMOTE_FIXTURE_SSH" \
    FM_FAKE_SSH_MODE="${FM_FAKE_SSH_MODE:-normal}" \
    FM_FAKE_REMOTE_ENTRYPOINT="$REMOTE_FIXTURE_ROOT/bin/fm-remote-entrypoint.sh" \
    FM_REMOTE_JOB_PLATFORM_OVERRIDE=Linux \
    FM_REMOTE_JOB_STATE_ROOT="$REMOTE_FIXTURE_JOBS" \
    "$PF" "$@"
}

# publish_raw_event <dir> <obligation> <work-home> <work-id> <outcome> <deliverables-json>
# Publish a well-formed terminal event WITHOUT the emitter's deliverable checks:
# what an emitter from before those checks, or any other producer, would write.
# The identity is derived exactly as the emitter derives it, so the only thing
# under test downstream is the deliverable value. Prints the event id.
publish_raw_event() {
  FM_PF_TEST_DIR=$1 FM_PF_TEST_OBL=$2 FM_PF_TEST_HOME_ID=$3 FM_PF_TEST_WORK=$4 \
    FM_PF_TEST_OUTCOME=$5 FM_PF_TEST_DELIV=$6 bash -c '
      . "$1/bin/fm-public-followup-lib.sh"
      d=$(printf "%s" "$FM_PF_TEST_DELIV" | jq -Sc .) || exit 1
      id=$(fm_pf_event_id "$FM_PF_TEST_OBL" rel-code "$FM_PF_TEST_HOME_ID" \
        "$FM_PF_TEST_WORK" 1 "$FM_PF_TEST_OUTCOME" "$d") || exit 1
      jq -Sc -n --arg id "$id" --arg o "$FM_PF_TEST_OBL" --arg h "$FM_PF_TEST_HOME_ID" \
        --arg w "$FM_PF_TEST_WORK" --arg t "$FM_PF_TEST_OUTCOME" --argjson d "$d" \
        "{schema_version:1, event_id:\$id, obligation_id:\$o, relation_id:\"rel-code\",
          work_id:\$w, generation:1, source_home_id:\$h, outcome_type:\$t,
          deliverables:\$d, public_safe_outcome:\"The work finished.\",
          occurred_at:\"2026-08-21T02:00:00Z\", successor:null}" \
        | fmx_private_artifact_publish_stdin_once "$FM_PF_TEST_DIR" "$id.json" 600 || exit 1
      printf "%s\n" "$id"
    ' _ "$ROOT"
}
