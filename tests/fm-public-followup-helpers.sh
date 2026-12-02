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
  fm_fake_exit0 "$home/fakebin" tmux treehouse no-mistakes gh gh-axi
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

emit_terminal() {  # <child-run-dir> <owning-home> <obligation> <work-home> <work-id> [pr-url] [outcome]
  local owning=$2 obligation=$3 work_home=$4 work_id=$5
  local pr=${6:-https://github.com/example/repo/pull/7} outcome=${7:-pr-merged}
  "$EMIT" --home "$owning" --obligation "$obligation" --relation rel-code \
    --source-home "$work_home" --work-id "$work_id" --generation 1 \
    --outcome "$outcome" --deliverable "pr_url=$pr" \
    --outcome-text 'Fixed: workers now land in the launching workspace even when two spaces share a name.'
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

followup_posts() {  # <log>
  local n
  n=$(grep -c 'connector/followup' "$1" 2>/dev/null) || n=0
  printf '%s' "${n:-0}"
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
REMOTE_FIXTURE_JOBS=
