#!/usr/bin/env bash
# shellcheck disable=SC2030,SC2031 # each case scopes its overrides to a subshell on purpose.
# Part 2 of the tests/fm-backlog-atomicity.test.sh cases; that file describes the subject.

# shellcheck source=tests/fm-backlog-atomicity-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-backlog-atomicity-helpers.sh"

# Shadow tasks-axi with a wrapper that fails one verb and delegates every other
# verb to the real binary, so a test can drive a genuine mid-transition failure
# without faking the reads around it.
require_show_cwd() {  # <case-dir> <expected-dir>
  local case_dir=$1 expected=$2 real
  real=$(command -v tasks-axi)
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
case "\${1:-}" in
  show|start|done)
    if [ "\$PWD" != "$expected" ]; then
      echo "error: wrong tasks root: \$PWD" >&2
      exit 1
    fi
    ;;
esac
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
}

record_tasks_axi_calls() {  # <case-dir>
  local case_dir=$1 real
  real=$(command -v tasks-axi)
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$case_dir/tasks-axi-calls"
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
}

make_beads_tasks_axi_stub() {  # <case-dir> <id>
  local case_dir=$1 id=$2
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$case_dir/tasks-axi-calls"
case "\${1:-}" in
  --version)
    printf '%s\n' '0.2.6'
    ;;
  update)
    [ "\${2:-}" = --help ] || exit 1
    printf '%s\n' '--archive-body'
    ;;
  mv)
    [ "\${2:-}" = --help ] || exit 1
    printf '%s\n' 'usage: tasks-axi mv [<id>...]'
    ;;
  show)
    [ "\${2:-}" = "$id" ] || exit 1
    if [ "\${3:-}" = --file ]; then
      printf '%s\n' 'error: beads show failed' >&2
      printf '%s\n' 'code: UNKNOWN' >&2
      exit 1
    fi
    printf '%s\n' 'task:'
    printf '  id: %s\n' "$id"
    printf '%s\n' '  state: in_flight' '  held: no' '  blocked: no'
    ;;
  *)
    exit 1
    ;;
esac
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
}

interrupt_spawn_during_start() {  # <case-dir> <before|after>
  local case_dir=$1 timing=$2 real
  real=$(command -v tasks-axi)
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = start ] && [ ! -f "$case_dir/start-interrupted" ]; then
  : > "$case_dir/start-interrupted"
  spawn_pid=\$(ps -o ppid= -p "\$PPID" | tr -d ' ')
  case "\$spawn_pid" in ''|*[!0-9]*) exit 1 ;; esac
  if [ "$timing" = before ]; then
    kill -TERM "\$spawn_pid"
    kill -TERM "\$\$"
  fi
  "$real" "\$@" || exit \$?
  if [ "$timing" = after ]; then
    kill -TERM "\$spawn_pid"
    kill -TERM "\$\$"
  fi
  exit 0
fi
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
}

# The commit's `start` reports success but never moves the row - the beads
# failure pattern - and interrupts the spawn, so the deferred-signal exit path
# must read the preserved state back before it claims anything about it.
# <repair> decides whether a LATER start (the error path's own read-back
# repair) can move the row, or fails too.
lie_start_then_interrupt() {  # <case-dir> <repair: works|fails>
  local case_dir=$1 repair=$2 real
  real=$(command -v tasks-axi)
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = start ]; then
  if [ ! -f "$case_dir/start-interrupted" ]; then
    : > "$case_dir/start-interrupted"
    spawn_pid=\$(ps -o ppid= -p "\$PPID" | tr -d ' ')
    case "\$spawn_pid" in ''|*[!0-9]*) exit 1 ;; esac
    kill -TERM "\$spawn_pid"
    exit 0
  fi
  if [ "$repair" = fails ]; then
    echo 'error: "backlog is unwritable"' >&2
    exit 1
  fi
fi
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
}

# The commit's `start` reports success but never moves the row - the beads
# failure pattern - and interrupts the spawn; every later `start` (the error
# path's own read-back repair) never answers. With FM_TASKS_AXI_TIMEOUT
# bounding each call, the verification must time out and exit with the honest
# attempted wording instead of holding the per-task meta lock open forever.
hang_start_after_first() {  # <case-dir>
  local case_dir=$1 real
  real=$(command -v tasks-axi)
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = start ]; then
  if [ ! -f "$case_dir/start-interrupted" ]; then
    : > "$case_dir/start-interrupted"
    spawn_pid=\$(ps -o ppid= -p "\$PPID" | tr -d ' ')
    case "\$spawn_pid" in ''|*[!0-9]*) exit 1 ;; esac
    kill -TERM "\$spawn_pid"
    exit 0
  fi
  sleep 300
fi
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
}

# --- fm_tasks_axi's own bound -------------------------------------------------

# A PATH with no timeout variant on it - the stock-macOS shape, where GNU
# timeout is absent and coreutils does not ship gtimeout. fm_tasks_axi must
# still bound the call, through its perl watchdog, instead of running it
# unbounded under the per-task meta lock.
make_fallback_bin() {  # <case-dir> <tasks-axi-stub-script>
  local case_dir=$1 stub=$2 fb="$1/fallbackbin"
  mkdir -p "$fb"
  ln -s "$(command -v perl)" "$fb/perl"
  ln -s "$(command -v sleep)" "$fb/sleep"
  printf '%s\n' "$stub" > "$fb/tasks-axi"
  chmod +x "$fb/tasks-axi"
  printf '%s\n' "$fb"
}

run_bounded_fm_tasks_axi() {  # <fallback-bin> <bound> [args...]
  local fb=$1 bound=$2 out rc=0
  shift 2
  # The fallback shape itself: a PATH with no timeout variant on it, in force
  # for the bounded call only. The library is sourced first under the ordinary
  # PATH, as every real caller does.
  out=$(
    . "$ROOT/bin/fm-backlog-transition-lib.sh"
    PATH="$fb" FM_TASKS_AXI_TIMEOUT="$bound" fm_tasks_axi "$@" 2>&1
  ) || rc=$?
  printf '%s' "$out"
  return "$rc"
}

test_fm_tasks_axi_fallback_bounds_the_call_without_a_timeout_binary() {
  local case_dir fb out rc=0 started
  case_dir=$(make_home fm-tasks-axi-fallback)
  fb=$(make_fallback_bin "$case_dir" '#!/bin/bash
exec sleep 300')
  started=$SECONDS
  out=$(run_bounded_fm_tasks_axi "$fb" 2 show never-answers) || rc=$?
  [ "$rc" -eq 124 ] \
    || fail "the perl watchdog fallback did not report the call as timed out (rc=$rc, out=$out)"
  [ $((SECONDS - started)) -ge 2 ] \
    || fail "the perl watchdog fallback fired before the bound elapsed"
  [ $((SECONDS - started)) -lt 20 ] \
    || fail "the perl watchdog fallback did not bound the call (${SECONDS}s)"
  pass "fm_tasks_axi bounds the call through its perl watchdog when no timeout binary exists"
}

test_fm_tasks_axi_fallback_passes_the_child_status_and_output_through() {
  local case_dir fb out rc=0
  case_dir=$(make_home fm-tasks-axi-passthrough)
  fb=$(make_fallback_bin "$case_dir" '#!/bin/bash
echo "stub failed"
exit 7')
  out=$(run_bounded_fm_tasks_axi "$fb" 5 show x) || rc=$?
  [ "$rc" -eq 7 ] \
    || fail "the perl watchdog fallback did not pass the child status through (rc=$rc)"
  assert_contains "$out" "stub failed" "the perl watchdog fallback lost the child's output"
  pass "fm_tasks_axi's perl watchdog passes the child status and output through unchanged"
}

test_fm_tasks_axi_fails_closed_when_nothing_can_bound_the_call() {
  local case_dir fb out rc=0
  case_dir=$(make_home fm-tasks-axi-unboundable)
  fb="$case_dir/unboundablebin"
  mkdir -p "$fb"
  printf '#!/bin/bash\nexit 0\n' > "$fb/tasks-axi"
  chmod +x "$fb/tasks-axi"
  out=$(run_bounded_fm_tasks_axi "$fb" 5 show x) || rc=$?
  [ "$rc" -eq 127 ] \
    || fail "fm_tasks_axi ran the call although nothing could bound it (rc=$rc)"
  assert_contains "$out" "cannot bound tasks-axi" \
    "the fail-closed diagnostic did not say why the call was refused"
  pass "fm_tasks_axi fails closed rather than running unbounded when no bounding mechanism exists"
}

test_fm_tasks_axi_gnu_timeout_forces_termination_of_a_sigterm_ignoring_child() {
  local case_dir fb out rc=0 started
  if ! command -v timeout >/dev/null 2>&1; then
    pass "fm_tasks_axi's GNU timeout forces termination (skipped: no timeout binary on this host)"
    return 0
  fi
  case_dir=$(make_home fm-tasks-axi-kill-after)
  # A real GNU timeout on the PATH, and a tasks-axi that ignores SIGTERM
  # (the ignored disposition survives exec into sleep). timeout alone would
  # wait forever for such a child; only its kill-after stops it, so this
  # test fails on an unforced bound and passes once TERM is followed by
  # KILL at one further bound.
  fb="$case_dir/gnubin"
  mkdir -p "$fb"
  ln -s "$(command -v timeout)" "$fb/timeout"
  ln -s "$(command -v sleep)" "$fb/sleep"
  printf '#!/bin/bash\ntrap "" TERM\nexec sleep 300\n' > "$fb/tasks-axi"
  chmod +x "$fb/tasks-axi"
  started=$SECONDS
  out=$(run_bounded_fm_tasks_axi "$fb" 2 show never-answers) || rc=$?
  case $rc in
    124 | 137) ;;
    *) fail "the GNU timeout path did not report the TERM-ignoring child as timed out (rc=$rc, out=$out)" ;;
  esac
  [ $((SECONDS - started)) -ge 2 ] \
    || fail "the GNU timeout path fired before the bound elapsed"
  [ $((SECONDS - started)) -lt 20 ] \
    || fail "the GNU timeout path did not force-terminate the TERM-ignoring child (${SECONDS}s)"
  pass "fm_tasks_axi's GNU timeout kills a child that ignores SIGTERM after one further bound"
}

change_row_on_second_show() {  # <case-dir> <done|rm>
  local case_dir=$1 action=$2 real
  real=$(command -v tasks-axi)
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = show ]; then
  count=0
  [ ! -f "$case_dir/show-count" ] || count=\$(cat "$case_dir/show-count")
  count=\$((count + 1))
  printf '%s\n' "\$count" > "$case_dir/show-count"
  if [ "\$count" -eq 2 ]; then
    "$real" "$action" "\$2" --file "\$4" >/dev/null || exit 1
  fi
fi
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
}

break_launch_delivery() {  # <case-dir>
  local case_dir=$1
  cat > "$case_dir/fakebin/tmux" <<'SH'
#!/usr/bin/env bash
case "$*" in *"#{pane_current_path}"*) printf '%s\n' "${FM_FAKE_PANE_PATH:-}"; exit 0 ;; esac
case "${1:-}" in
  display-message) printf 'firstmate\n'; exit 0 ;;
  send-keys) exit 1 ;;
esac
exit 0
SH
  chmod +x "$case_dir/fakebin/tmux"
}

interrupt_kimi_readiness() {  # <case-dir>
  local case_dir=$1 home
  home=$(home_of "$case_dir")
  mkdir -p "$home/.kimi-code"
  printf '# test config\n' > "$home/.kimi-code/config.toml"
  fm_fake_exit0 "$case_dir/fakebin" kimi
  cat > "$case_dir/fakebin/tmux" <<SH
#!/usr/bin/env bash
case "\$*" in
  *"#{pane_current_path}"*) printf '%s\\n' "\${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
  *"#{cursor_y}"*) printf '1\\n'; exit 0 ;;
esac
case "\${1:-}" in
  display-message) printf 'firstmate\\n'; exit 0 ;;
  capture-pane)
    if [ ! -f "$case_dir/kimi-interrupted" ]; then
      : > "$case_dir/kimi-interrupted"
      spawn_pid=\$(ps -o ppid= -p "\$PPID" | tr -d ' ')
      case "\$spawn_pid" in ''|*[!0-9]*) exit 1 ;; esac
      kill -TERM "\$spawn_pid"
    fi
    printf 'shell starting\\n$ \\n'
    exit 0
    ;;
esac
exit 0
SH
  chmod +x "$case_dir/fakebin/tmux"
}

break_busy_removal() {  # <case-dir> <id>
  local case_dir=$1 id=$2 real state
  real=$(command -v rm)
  state="$(home_of "$case_dir")/state"
  cat > "$case_dir/fakebin/rm" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  case "\$arg" in
    "$state/$id.busy-state"|"$state/$id.busy-gen") exit 1 ;;
  esac
done
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/rm"
}

break_meta_publication() {  # <case-dir> <meta-path>
  local case_dir=$1 meta=$2 real
  real=$(command -v mv)
  cat > "$case_dir/fakebin/mv" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  [ "\$arg" != "$meta" ] || exit 1
done
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/mv"
}

# --- dispatch ---------------------------------------------------------------

test_backend_resolution_preserves_config_errors() {
  local case_dir project_config user_config config resolver out rc probe
  case_dir="$TMP_ROOT/backend-resolution-errors"
  project_config="$case_dir/home/.tasks.toml"
  user_config="$case_dir/user-home/.tasks-axi/config.toml"
  mkdir -p "$case_dir/home" "$case_dir/user-home/.tasks-axi"
  # shellcheck disable=SC2016 # $1..$3 must expand when bash -c evaluates the probe with its supplied arguments.
  probe='. "$1/bin/fm-tasks-axi-lib.sh"; "$2" "$3"'
  printf '%s\n' 'backend = "beads"' > "$user_config"
  printf '%s\n' 'backend = "markdown"' > "$project_config"
  for config in "$project_config" "$user_config"; do
    chmod 000 "$config"
    [ ! -r "$config" ] || fail "the backend configuration fixture is still readable"
    for resolver in fm_tasks_axi_backend fm_tasks_axi_backend_resolve; do
      rc=0
      out=$(env -u TASKS_AXI_BACKEND HOME="$case_dir/user-home" bash -c "$probe" _ \
        "$ROOT" "$resolver" "$case_dir/home" 2>"$case_dir/stderr") || rc=$?
      [ "$rc" -eq 2 ] || fail "$resolver concealed an unreadable configuration: $config (exit $rc)"
      [ -z "$out" ] || fail "$resolver returned a backend for an unreadable configuration: $out"
      assert_grep "tasks-axi backend configuration cannot be read at $config" "$case_dir/stderr" \
        "$resolver did not identify the unreadable configuration"
    done
    chmod 600 "$config"
    rm "$config"
  done
  pass "backend resolution preserves unreadable configuration errors for every caller"
}

test_backend_resolution_preserves_precedence_and_defaults() {
  local case_dir resolver out probe
  case_dir="$TMP_ROOT/backend-resolution-precedence"
  mkdir -p "$case_dir/home" "$case_dir/user-home/.tasks-axi"
  # shellcheck disable=SC2016 # $1..$3 must expand when bash -c evaluates the probe with its supplied arguments.
  probe='. "$1/bin/fm-tasks-axi-lib.sh"; "$2" "$3"'
  for resolver in fm_tasks_axi_backend fm_tasks_axi_backend_resolve; do
    out=$(env -u TASKS_AXI_BACKEND HOME="$case_dir/user-home" bash -c "$probe" _ \
      "$ROOT" "$resolver" "$case_dir/home") || fail "$resolver rejected absent configuration"
    [ "$out" = markdown ] || fail "$resolver changed the unconfigured default"
    printf '%s\n' 'backend = "beads"' > "$case_dir/user-home/.tasks-axi/config.toml"
    out=$(env -u TASKS_AXI_BACKEND HOME="$case_dir/user-home" bash -c "$probe" _ \
      "$ROOT" "$resolver" "$case_dir/home") || fail "$resolver rejected readable user configuration"
    [ "$out" = beads ] || fail "$resolver ignored the user backend"
    chmod 000 "$case_dir/user-home/.tasks-axi/config.toml"
    printf '%s\n' 'backend = "markdown"' > "$case_dir/home/.tasks.toml"
    out=$(env -u TASKS_AXI_BACKEND HOME="$case_dir/user-home" bash -c "$probe" _ \
      "$ROOT" "$resolver" "$case_dir/home") || fail "$resolver read a lower-priority user configuration"
    [ "$out" = markdown ] || fail "$resolver ignored the project backend"
    chmod 000 "$case_dir/home/.tasks.toml"
    out=$(env TASKS_AXI_BACKEND=beads HOME="$case_dir/user-home" bash -c "$probe" _ \
      "$ROOT" "$resolver" "$case_dir/home") || fail "$resolver read configuration despite an environment override"
    [ "$out" = beads ] || fail "$resolver ignored the environment backend"
    chmod 600 "$case_dir/home/.tasks.toml" "$case_dir/user-home/.tasks-axi/config.toml"
    rm "$case_dir/home/.tasks.toml" "$case_dir/user-home/.tasks-axi/config.toml"
  done
  pass "backend resolution preserves environment, project, user, and default precedence"
}

test_backlog_callers_refuse_unreadable_backend_config() (
  local case_dir data id operation rc diagnostic
  local args=()
  case_dir="$TMP_ROOT/backend-callers"
  data="$case_dir/records"
  id='backend-callers-row'
  mkdir -p "$data" "$case_dir/data" "$case_dir/config"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$data/backlog.md"
  cp "$data/backlog.md" "$case_dir/data/backlog.md"
  TASKS_AXI_BACKEND=markdown tasks-axi add "$id" "Configured row" --file "$data/backlog.md" >/dev/null \
    || fail "could not create the configured backlog"
  TASKS_AXI_BACKEND=markdown tasks-axi add "$id" "Default row" --file "$case_dir/data/backlog.md" >/dev/null \
    || fail "could not create the default backlog"
  cp "$data/backlog.md" "$case_dir/configured-before"
  cp "$case_dir/data/backlog.md" "$case_dir/default-before"
  ln -s missing-config "$case_dir/.tasks.toml"
  . "$ROOT/bin/fm-tasks-axi-lib.sh"
  . "$ROOT/bin/fm-backlog-transition-lib.sh"
  unset TASKS_AXI_BACKEND
  for operation in fm_backlog_transition_applies fm_backlog_row_show fm_backlog_row_list fm_backlog_row_probe fm_backlog_mutate; do
    case "$operation" in
      fm_backlog_transition_applies) args=("$case_dir/config" "$data" ship) ;;
      fm_backlog_row_list) args=("$data") ;;
      fm_backlog_mutate) args=("$data" start "$id") ;;
      *) args=("$data" "$id") ;;
    esac
    rc=0
    "$operation" "${args[@]}" > "$case_dir/stdout" 2> "$case_dir/stderr" || rc=$?
    [ "$rc" -eq 2 ] || fail "$operation ignored the backend error (exit $rc)"
    [ ! -s "$case_dir/stdout" ] || fail "$operation returned data despite the backend error"
    case "$operation" in
      fm_backlog_row_probe) diagnostic=$FM_BACKLOG_ROW_ERROR ;;
      fm_backlog_transition_applies|fm_backlog_mutate) diagnostic=$FM_BACKLOG_TRANSITION_ERROR ;;
      *) diagnostic=$(cat "$case_dir/stderr") ;;
    esac
    assert_contains "$diagnostic" "tasks-axi backend configuration cannot be read at $case_dir/.tasks.toml" \
      "$operation lost the configuration diagnostic"
    cmp -s "$case_dir/configured-before" "$data/backlog.md" || fail "$operation changed the configured backlog"
    cmp -s "$case_dir/default-before" "$case_dir/data/backlog.md" || fail "$operation changed the default backlog"
  done
  pass "backlog readers and mutations refuse unresolved backends without touching either backlog"
)

test_captain_hold_preserves_relocated_backlog_on_backend_error() {
  local case_dir home data config_state id out rc show
  id='backend-hold-row'
  for config_state in dangling absent readable; do
    case_dir="$TMP_ROOT/backend-hold-$config_state"
    home="$case_dir/home"
    data="$home/records"
    mkdir -p "$data" "$home/data" "$home/config" "$home/state" "$case_dir/user-home"
    printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$data/backlog.md"
    cp "$data/backlog.md" "$home/data/backlog.md"
    TASKS_AXI_BACKEND=markdown tasks-axi add "$id" "Hold regression" --file "$data/backlog.md" >/dev/null \
      || fail "could not create the configured hold row"
    TASKS_AXI_BACKEND=markdown tasks-axi add "$id" "Hold regression" --file "$home/data/backlog.md" >/dev/null \
      || fail "could not create the default hold row"
    cp "$data/backlog.md" "$case_dir/configured-before"
    cp "$home/data/backlog.md" "$case_dir/default-before"
    case "$config_state" in
      dangling) ln -s missing-config "$home/.tasks.toml" ;;
      readable) printf '%s\n' 'backend = "markdown"' > "$home/.tasks.toml" ;;
    esac
    rc=0
    out=$(env -u TASKS_AXI_BACKEND HOME="$case_dir/user-home" FM_HOME="$home" \
      FM_DATA_OVERRIDE="$data" "$ROOT/bin/fm-captain-hold.sh" hold "$id" \
      --title "Hold regression" --reason "Captain must choose" 2>&1) || rc=$?
    if [ "$config_state" = dangling ]; then
      [ "$rc" -ne 0 ] || fail "captain hold accepted an unresolved backend and changed the wrong backlog"
      assert_contains "$out" "tasks-axi backend configuration cannot be read at $home/.tasks.toml" \
        "captain hold did not report its configuration error"
      cmp -s "$case_dir/configured-before" "$data/backlog.md" \
        || fail "refused captain hold changed the configured backlog"
    else
      [ "$rc" -eq 0 ] || fail "captain hold rejected $config_state configuration: $out"
      show=$(TASKS_AXI_BACKEND=markdown tasks-axi show "$id" --file "$data/backlog.md") \
        || fail "the configured hold row disappeared"
      assert_contains "$show" "held: yes" "captain hold did not update the configured backlog"
    fi
    cmp -s "$case_dir/default-before" "$home/data/backlog.md" \
      || fail "captain hold changed the default backlog with $config_state configuration"
  done
  pass "captain hold refuses backend errors and preserves relocated addressing for valid configuration"
}

test_dispatch_moves_the_item_in_flight_in_the_same_run() {
  local case_dir id out
  id=atomic-dispatch-b1
  case_dir=$(make_home dispatch-ok "$id")
  add_item "$case_dir" "$id"
  fm_test_tasks_toml "$(home_of "$case_dir")/.tasks.toml"
  record_tasks_axi_calls "$case_dir"

  out=$(run_ship_spawn "$case_dir" "$id") || fail "spawn failed: $out"
  assert_contains "$out" "spawned $id" "spawn did not report success"
  assert_present "$(home_of "$case_dir")/state/$id.meta" "spawn published no record"
  assert_grep "show $id --file $(backlog_of "$case_dir")" \
    "$case_dir/tasks-axi-calls" \
    "markdown dispatch did not pass the backlog file to show"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "spawn reported success with its backlog item still $(row_state "$case_dir" "$id")"
  pass "dispatch publishes the record and moves the backlog item In flight in one run"
}

test_dispatch_omits_the_file_for_a_beads_show() {
  local case_dir home id out
  id=atomic-dispatch-beads-b1
  case_dir=$(make_home dispatch-beads "$id")
  home=$(home_of "$case_dir")
  printf '%s\n' 'backend = "beads"' '[beads]' 'path = ".beads"' \
    'prefix = "atomic"' > "$home/.tasks.toml"
  make_beads_tasks_axi_stub "$case_dir" "$id"

  out=$(run_ship_spawn "$case_dir" "$id") || fail "Beads spawn failed: $out"
  assert_contains "$out" "spawned $id" "Beads spawn did not report success"
  assert_grep "show $id" "$case_dir/tasks-axi-calls" \
    "Beads dispatch did not probe the backlog row"
  assert_no_grep "show $id --file" "$case_dir/tasks-axi-calls" \
    "Beads dispatch passed the markdown file to show"
  pass "dispatch omits the markdown file when probing a Beads backlog"
}

test_a_leftover_markdown_symlink_does_not_brick_a_beads_home() {
  local case_dir home id out
  id=atomic-dispatch-beads-b2
  case_dir=$(make_home dispatch-beads-leftover "$id")
  home=$(home_of "$case_dir")
  printf '%s\n' 'backend = "beads"' '[beads]' 'path = ".beads"' \
    'prefix = "atomic"' > "$home/.tasks.toml"
  mkdir -p "$home/archive"
  mv "$home/data/backlog.md" "$home/archive/backlog.md"
  ln -s ../archive/backlog.md "$home/data/backlog.md"
  make_beads_tasks_axi_stub "$case_dir" "$id"

  out=$(run_ship_spawn "$case_dir" "$id") \
    || fail "Beads spawn failed over a leftover markdown symlink: $out"
  assert_contains "$out" "spawned $id" "Beads spawn did not report success"
  assert_present "$home/state/$id.meta" "spawn published no record"
  assert_grep "show $id" "$case_dir/tasks-axi-calls" \
    "Beads dispatch did not probe the backlog row"
  pass "a leftover markdown symlink does not brick a Beads home's dispatch"
}

test_completion_omits_the_file_for_a_beads_done() {
  local case_dir home id out
  id=atomic-completion-beads-b1
  case_dir=$(make_home completion-beads "$id")
  home=$(home_of "$case_dir")
  printf '%s\n' 'backend = "beads"' '[beads]' 'path = ".beads"' \
    'prefix = "atomic"' > "$home/.tasks.toml"
  # A Beads home keeps no markdown backlog at all: the transition gate, the
  # row probe, and the close must all address the configured backend without
  # requiring or overriding a markdown file.
  rm -f "$home/data/backlog.md"
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$case_dir/tasks-axi-calls"
case "\${1:-}" in
  --version) printf '%s\n' '0.2.6' ;;
  update)
    [ "\${2:-}" = --help ] || exit 1
    printf '%s\n' '--archive-body'
    ;;
  mv)
    [ "\${2:-}" = --help ] || exit 1
    printf '%s\n' 'usage: tasks-axi mv [<id>...]'
    ;;
  show)
    [ "\${2:-}" = "$id" ] || exit 1
    case " \$* " in
      *" --file "*)
        printf '%s\n' 'error: beads show received a markdown file override' >&2
        exit 1
        ;;
    esac
    printf '%s\n' 'task:'
    printf '  id: %s\n' "$id"
    printf '%s\n' '  state: in_flight' '  held: no' '  blocked: no'
    ;;
  done)
    [ "\${2:-}" = "$id" ] || exit 1
    case " \$* " in
      *" --file "*)
        printf '%s\n' 'error: beads done received a markdown file override' >&2
        exit 1
        ;;
    esac
    printf 'ok: done %s\n' "$id"
    ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-beads-done"

  out=$(run_teardown "$case_dir" "$id") \
    || fail "Beads completion teardown failed without a markdown backlog: $out"
  assert_grep "done $id" "$case_dir/tasks-axi-calls" \
    "the Beads close never ran"
  assert_no_grep "done $id --file" "$case_dir/tasks-axi-calls" \
    "the Beads close passed the markdown file to done"
  assert_absent "$home/state/$id.meta" \
    "the Beads completion teardown left the task record behind"
  assert_absent "$home/state/$id.backlog-close" \
    "the Beads completion teardown left its pending-close record behind"
  assert_not_contains "$out" "backlog.md" \
    "the Beads teardown reported the close against a markdown file this home has not got"
  pass "completion applies and closes a Beads backlog without any markdown file"
}

test_dispatch_refuses_a_pending_authoritative_close() {
  local case_dir id marker out rc=0
  id=atomic-dispatch-pending-close-b1
  case_dir=$(make_home dispatch-pending-close "$id")
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-closing\narg=--pr\narg=https://github.com/example/repo/pull/12\n' \
    "$id" "$(home_of "$case_dir")/data" > "$marker"
  cat > "$case_dir/fakebin/tmux" <<SH
#!/usr/bin/env bash
case "\$*" in
  *new-window*) : > "$case_dir/task-endpoint-created" ;;
  *treehouse\\ get*) : > "$case_dir/local-copy-requested" ;;
  *"#{pane_current_path}"*) printf '%s\n' "\${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
esac
case "\${1:-}" in display-message) printf 'firstmate\n'; exit 0 ;; esac
exit 0
SH
  chmod +x "$case_dir/fakebin/tmux"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn accepted work with an authoritative close still pending"
  assert_contains "$out" "pending authoritative backlog close" \
    "spawn did not explain why the pending close blocks dispatch"
  assert_present "$marker" "spawn discarded the pending authoritative close"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "spawn published a new worker over a pending close"
  assert_absent "$case_dir/task-endpoint-created" \
    "spawn created an unowned endpoint before refusing the pending close"
  assert_absent "$case_dir/local-copy-requested" \
    "spawn requested an unowned local copy before refusing the pending close"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "refused dispatch changed the pending close's backlog row"
  pass "dispatch refuses to supersede a pending authoritative close"
}

test_dispatch_refuses_a_held_row_before_creating_resources() {
  local case_dir id out rc=0
  id=atomic-dispatch-held-b1
  case_dir=$(make_home dispatch-held "$id")
  add_item "$case_dir" "$id"
  tasks-axi hold "$id" --reason "captain decision pending" --kind captain \
    --file "$(backlog_of "$case_dir")" >/dev/null
  cat > "$case_dir/fakebin/tmux" <<SH
#!/usr/bin/env bash
case "\$*" in
  *new-window*) : > "$case_dir/task-endpoint-created" ;;
  *treehouse\\ get*) : > "$case_dir/local-copy-requested" ;;
  *"#{pane_current_path}"*) printf '%s\n' "\${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
esac
case "\${1:-}" in display-message) printf 'firstmate\n'; exit 0 ;; esac
exit 0
SH
  chmod +x "$case_dir/fakebin/tmux"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn accepted a held backlog row"
  assert_contains "$out" "state queued yes" \
    "held-row refusal did not name the actual ineligible state"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "held-row refusal published a task record"
  assert_absent "$case_dir/task-endpoint-created" \
    "held-row refusal created an unowned endpoint"
  assert_absent "$case_dir/local-copy-requested" \
    "held-row refusal requested an unowned local copy"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "held-row refusal changed the backlog state"
  pass "dispatch refuses held rows before creating resources"
}

test_dispatch_refuses_a_blocked_row_before_creating_resources() {
  local case_dir id blocker out rc=0
  id=atomic-dispatch-blocked-b16
  blocker=atomic-dispatch-blocker-b16
  case_dir=$(make_home dispatch-blocked "$id" "$blocker")
  add_item "$case_dir" "$blocker"
  tasks-axi add "$id" "item for $id" --kind ship --blocked-by "$blocker" \
    --file "$(backlog_of "$case_dir")" >/dev/null
  cat > "$case_dir/fakebin/tmux" <<SH
#!/usr/bin/env bash
case "\$*" in
  *new-window*) : > "$case_dir/task-endpoint-created" ;;
  *treehouse\\ get*) : > "$case_dir/local-copy-requested" ;;
  *"#{pane_current_path}"*) printf '%s\n' "\${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
esac
case "\${1:-}" in display-message) printf 'firstmate\n'; exit 0 ;; esac
exit 0
SH
  chmod +x "$case_dir/fakebin/tmux"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn accepted a dependency-blocked backlog row"
  assert_contains "$out" "state queued no yes" \
    "blocked-row refusal did not name the actual ineligible state"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "blocked-row refusal published a task record"
  assert_absent "$case_dir/task-endpoint-created" \
    "blocked-row refusal created an unowned endpoint"
  assert_absent "$case_dir/local-copy-requested" \
    "blocked-row refusal requested an unowned local copy"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "blocked-row refusal changed the backlog state"
  pass "dispatch refuses dependency-blocked rows before creating resources"
}

test_dispatch_refuses_a_held_in_flight_row_before_relaunch() {
  local case_dir id out rc=0
  id=atomic-dispatch-held-in-flight-b16
  case_dir=$(make_home dispatch-held-in-flight "$id")
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  tasks-axi hold "$id" --reason "captain decision pending" --kind captain \
    --file "$(backlog_of "$case_dir")" >/dev/null
  cat > "$case_dir/fakebin/tmux" <<SH
#!/usr/bin/env bash
case "\$*" in
  *new-window*) : > "$case_dir/task-endpoint-created" ;;
  *treehouse\\ get*) : > "$case_dir/local-copy-requested" ;;
  *"#{pane_current_path}"*) printf '%s\n' "\${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
esac
case "\${1:-}" in display-message) printf 'firstmate\n'; exit 0 ;; esac
exit 0
SH
  chmod +x "$case_dir/fakebin/tmux"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn accepted a held In-flight backlog row"
  assert_contains "$out" "state in_flight yes no" \
    "held In-flight refusal did not name the actual ineligible state"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "held In-flight refusal published a task record"
  assert_absent "$case_dir/task-endpoint-created" \
    "held In-flight refusal created a replacement endpoint"
  assert_absent "$case_dir/local-copy-requested" \
    "held In-flight refusal requested a replacement local copy"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "held In-flight refusal changed the backlog state"
  pass "dispatch refuses held In-flight rows before relaunch"
}

test_dispatch_reads_the_row_from_the_backlog_root() {
  local case_dir id out
  id=atomic-dispatch-root-b2
  case_dir=$(make_home dispatch-root "$id")
  add_item "$case_dir" "$id"
  require_show_cwd "$case_dir" "$(cd "$(home_of "$case_dir")" && pwd -P)"

  out=$(run_ship_spawn "$case_dir" "$id") || fail "spawn read outside the backlog root: $out"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "root-addressed dispatch left the backlog row queued"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "root-addressed dispatch did not publish its task record"
  pass "dispatch reads backlog rows from the backlog addressing root"
}

test_recovery_uses_the_parent_of_a_trailing_slash_data_record() {
  local case_dir id relocated backlog marker out
  id=atomic-recovery-relocated-root-b2
  case_dir=$(make_home recovery-relocated-root)
  relocated="$case_dir/fm-records"
  mkdir -p "$relocated"
  pin_markdown_backend "$case_dir"
  backlog="$relocated/backlog.md"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$backlog"
  tasks-axi add "$id" "item for $id" --kind ship --file "$backlog" >/dev/null
  tasks-axi start "$id" --file "$backlog" >/dev/null
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s/\nspawn_gen=spawn-relocated-recovery\narg=--note\narg=local%%20main\n' "$id" "$relocated" > "$marker"
  require_show_cwd "$case_dir" "$(cd "$case_dir" && pwd -P)"

  out=$(FM_DATA_OVERRIDE="$relocated/" run_bootstrap "$case_dir")
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = "done" ] \
    || fail "relocated-data recovery used the wrong addressing root: $out"
  assert_absent "$marker" "relocated-data recovery retained its close marker"
  pass "recovery uses the parent of a trailing-slash data record"
}

test_completion_targets_a_nested_relative_data_directory() {
  local case_dir id relative_data data data_resolved backlog out
  id=atomic-close-relative-data-b2
  case_dir=$(make_home close-relative-data)
  relative_data=relocated/data
  data="$case_dir/$relative_data"
  mkdir -p "$case_dir/relocated"
  pin_markdown_backend "$case_dir/relocated"
  mv "$(home_of "$case_dir")/data" "$data"
  data_resolved=$(cd "$data" && pwd -P)
  backlog="$data/backlog.md"
  tasks-axi add "$id" "item for $id" --kind ship --file "$backlog" >/dev/null
  tasks-axi start "$id" --file "$backlog" >/dev/null
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-relative-data"

  out=$(cd "$case_dir" && \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$(home_of "$case_dir")" \
    FM_DATA_OVERRIDE="$relative_data" PATH="$case_dir/fakebin:$PATH" \
    "$TEARDOWN" "$id" 2>&1) \
    || fail "relative-data teardown failed: $out"
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = "done" ] \
    || fail "relative-data teardown mutated a different backlog file"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "relative-data teardown retained its task record"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "relative-data teardown retained its close marker"
  assert_contains "$out" "closed in $data_resolved/backlog.md" \
    "relative-data completion collapsed the configured backlog path"
  pass "completion targets nested relative data from the caller directory"
}

test_immediate_child_absolute_data_dispatches_and_completes() {
  local case_dir id data data_resolved backlog out
  id=atomic-immediate-child-data-b2
  case_dir=$(make_home immediate-child-data "$id")
  pin_markdown_backend "$case_dir"
  data="$case_dir/fm-records"
  mv "$(home_of "$case_dir")/data" "$data"
  data_resolved=$(cd "$data" && pwd -P)
  backlog="$data/backlog.md"
  tasks-axi add "$id" "item for $id" --kind ship --file "$backlog" >/dev/null

  out=$(FM_DATA_OVERRIDE="$data" run_ship_spawn "$case_dir" "$id") \
    || fail "immediate-child-data spawn failed: $out"
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = in_flight ] \
    || fail "immediate-child absolute dispatch mutated a different backlog"
  rm -f "$(home_of "$case_dir")/state/$id.meta"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-immediate-child"
  out=$(FM_DATA_OVERRIDE="$data" run_teardown "$case_dir" "$id") \
    || fail "immediate-child-data teardown failed: $out"
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = "done" ] \
    || fail "immediate-child absolute completion mutated a different backlog"
  assert_contains "$out" "closed in $data_resolved/backlog.md" \
    "relocated completion confirmed the wrong backlog path"
  pass "an immediate-child absolute data path keeps one paired backlog"
}

test_bare_relative_data_dispatches_and_completes() {
  local case_dir id data backlog out
  id=atomic-bare-relative-data-b2
  case_dir=$(make_home bare-relative-data "$id")
  pin_markdown_backend "$case_dir"
  data="$case_dir/records"
  mv "$(home_of "$case_dir")/data" "$data"
  backlog="$data/backlog.md"
  tasks-axi add "$id" "item for $id" --kind ship --file "$backlog" >/dev/null

  out=$(cd "$case_dir" && FM_DATA_OVERRIDE=records run_ship_spawn "$case_dir" "$id") \
    || fail "bare-relative-data spawn failed: $out"
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = in_flight ] \
    || fail "bare relative dispatch mutated a different backlog"
  rm -f "$(home_of "$case_dir")/state/$id.meta"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-bare-relative"
  out=$(cd "$case_dir" && FM_DATA_OVERRIDE=records run_teardown "$case_dir" "$id") \
    || fail "bare-relative-data teardown failed: $out"
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = "done" ] \
    || fail "bare relative completion mutated a different backlog"
  pass "bare relative data addresses one backlog through dispatch and completion"
}

test_dispatch_refuses_a_symlinked_backlog_without_crossing_homes() {
  local case_dir foreign_case id local_backlog foreign_backlog out rc=0
  id=atomic-dispatch-symlink-backlog-b2
  case_dir=$(make_home dispatch-symlink-backlog "$id")
  foreign_case=$(make_home dispatch-symlink-backlog-foreign)
  add_item "$foreign_case" "$id"
  local_backlog=$(backlog_of "$case_dir")
  foreign_backlog=$(backlog_of "$foreign_case")
  rm -f "$local_backlog"
  ln -s "$foreign_backlog" "$local_backlog"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn accepted a symlinked backlog"
  assert_contains "$out" "backlog file resolves outside its authorized directory" \
    "spawn did not identify the unsafe backlog boundary"
  [ -L "$local_backlog" ] || fail "spawn replaced the local backlog symlink"
  [ "$(row_state "$foreign_case" "$id")" = queued ] \
    || fail "spawn mutated the foreign backlog row"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "unsafe backlog dispatch published a local task record"
  pass "dispatch refuses symlinked backlogs without crossing homes"
}

test_automatic_backend_refuses_incompatible_tasks_axi_before_mutation() {
  local spawn_case teardown_case id out rc=0
  id=atomic-incompatible-tasks-axi-b2
  spawn_case=$(make_home incompatible-tasks-axi-spawn "$id")
  add_item "$spawn_case" "$id"
  make_tasks_axi_incompatible "$spawn_case"

  out=$(run_ship_spawn "$spawn_case" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "automatic spawn succeeded without compatible tasks-axi"
  assert_contains "$out" "automatic backlog transitions require tasks-axi" \
    "automatic spawn did not report its unavailable transition tool"
  assert_absent "$(home_of "$spawn_case")/state/$id.meta" \
    "automatic spawn published a record without transition tooling"
  rm -f "$spawn_case/fakebin/tasks-axi"
  [ "$(row_state "$spawn_case" "$id")" = queued ] \
    || fail "automatic spawn changed the row without transition tooling"

  teardown_case=$(make_home incompatible-tasks-axi-teardown)
  add_item "$teardown_case" "$id"
  start_item "$teardown_case" "$id"
  write_task_meta "$teardown_case" "$id" ship local-only "spawn_gen=spawn-incompatible"
  make_tasks_axi_incompatible "$teardown_case"
  rc=0
  out=$(run_teardown "$teardown_case" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "automatic teardown succeeded without compatible tasks-axi"
  assert_contains "$out" "automatic backlog transitions require tasks-axi" \
    "automatic teardown did not report its unavailable transition tool"
  assert_present "$(home_of "$teardown_case")/state/$id.meta" \
    "automatic teardown removed its record without transition tooling"
  rm -f "$teardown_case/fakebin/tasks-axi"
  [ "$(row_state "$teardown_case" "$id")" = in_flight ] \
    || fail "automatic teardown changed the row without transition tooling"
  pass "automatic homes refuse lifecycle mutation without compatible tasks-axi"
}

test_dispatch_refuses_an_unresolvable_data_directory() {
  local case_dir id saved out rc=0
  id=atomic-dispatch-missing-data-b2
  case_dir=$(make_home dispatch-missing-data "$id")
  add_item "$case_dir" "$id"
  saved="$case_dir/backlog-data"
  mv "$(home_of "$case_dir")/data" "$saved"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn succeeded with an unresolvable data directory"
  assert_contains "$out" "task $id" \
    "spawn did not identify the task blocked by fatal backlog addressing"
  assert_contains "$out" "$(home_of "$case_dir")/data" \
    "spawn did not identify the inaccessible data directory"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "fatal backlog addressing created a task record"
  [ "$(tasks-axi show "$id" --file "$saved/backlog.md" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = queued ] \
    || fail "fatal backlog addressing changed the queued row"
  pass "dispatch refuses an unresolvable backlog data directory"
}

test_completion_refuses_an_unresolvable_data_directory() {
  local case_dir id saved meta out rc=0
  id=atomic-close-missing-data-b2
  case_dir=$(make_home close-missing-data)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-missing-data"
  meta="$(home_of "$case_dir")/state/$id.meta"
  saved="$case_dir/backlog-data"
  mv "$(home_of "$case_dir")/data" "$saved"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown succeeded with an unresolvable data directory"
  assert_contains "$out" "task $id cannot be torn down" \
    "teardown did not identify the task blocked by fatal backlog addressing"
  assert_present "$meta" "fatal backlog addressing removed the task record"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "fatal backlog addressing wrote a close marker"
  [ "$(tasks-axi show "$id" --file "$saved/backlog.md" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = in_flight ] \
    || fail "fatal backlog addressing changed the In-flight row"
  pass "completion refuses before mutation when backlog data is unresolvable"
}

test_dispatch_refuses_an_id_this_home_has_no_item_for() {
  local case_dir id out rc=0
  id=atomic-dispatch-b2
  case_dir=$(make_home dispatch-no-item "$id")

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn dispatched work no backlog item owns"
  assert_contains "$out" "no backlog item in this home" \
    "spawn refused without naming the missing backlog item"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "refused dispatch still left a record behind"
  pass "dispatch refuses, before creating anything, when the home has no item for the id"
}

test_dispatch_reports_a_backlog_read_failure() {
  local case_dir id out rc=0
  id=atomic-dispatch-read-failure-b3
  case_dir=$(make_home dispatch-read-failure "$id")
  add_item "$case_dir" "$id"
  break_verb "$case_dir" show

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn succeeded though backlog preflight could not read its item"
  assert_contains "$out" "backlog item could not be read before dispatch" \
    "spawn misreported a backlog read failure"
  assert_contains "$out" "backlog is unwritable" \
    "spawn discarded the backlog reader's diagnostic"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "failed backlog preflight created a task record"
  pass "dispatch distinguishes backlog read failures from missing items"
}

test_dispatch_refuses_a_closed_item() {
  local case_dir id out rc=0
  id=atomic-dispatch-b3
  case_dir=$(make_home dispatch-closed "$id")
  add_item "$case_dir" "$id"
  tasks-axi "done" "$id" --file "$(backlog_of "$case_dir")" >/dev/null

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn dispatched onto an item the backlog already closed"
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "refused dispatch silently reopened a closed item"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "refused dispatch onto a closed item still left a record behind"
  pass "dispatch refuses a closed item instead of silently reopening it"
}

test_dispatch_refuses_to_commit_without_a_published_record() {
  local case_dir id meta out rc=0
  id=atomic-dispatch-publish-failure-b4
  case_dir=$(make_home dispatch-publish-failure "$id")
  add_item "$case_dir" "$id"
  meta="$(home_of "$case_dir")/state/$id.meta"
  break_meta_publication "$case_dir" "$meta"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn succeeded without publishing its task record"
  assert_contains "$out" "task record for $id could not be published" \
    "spawn did not report task-record publication failure"
  assert_absent "$meta" "failed publication left a task record"
  assert_absent "$(home_of "$case_dir")/state/$id.busy-state" \
    "failed publication retained its busy state"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "failed publication moved the backlog row"
  pass "dispatch cannot commit without a verified task-record publication"
}

test_dispatch_leaves_no_record_when_the_transition_fails() {
  local case_dir id out rc=0
  id=atomic-dispatch-b4
  case_dir=$(make_home dispatch-transition-fails "$id")
  add_item "$case_dir" "$id"
  break_verb "$case_dir" start

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn reported success though the backlog transition failed"
  assert_contains "$out" "could not be moved to In flight" \
    "spawn failed without explaining the backlog transition failure"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "a failed backlog transition left an orphaned record behind"
  assert_absent "$(home_of "$case_dir")/state/$id.busy-state" \
    "a failed backlog transition left the task's armed busy generation behind"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "a failed dispatch left the backlog item in $(row_state "$case_dir" "$id")"
  pass "a failed backlog transition fails the dispatch loudly and leaves no record"
}

test_dispatch_reports_an_incomplete_record_rollback() {
  local case_dir id meta out rc=0
  id=atomic-dispatch-remove-failure-b5
  case_dir=$(make_home dispatch-remove-failure "$id")
  add_item "$case_dir" "$id"
  meta="$(home_of "$case_dir")/state/$id.meta"
  break_verb "$case_dir" start
  break_meta_removal "$case_dir" "$meta"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn reported success though transition and rollback failed"
  assert_contains "$out" "failed-dispatch cleanup is incomplete" \
    "spawn did not report that its provisional record remained"
  assert_present "$meta" "failed record removal was reported as successful"
  assert_absent "$(home_of "$case_dir")/state/$id.busy-state" \
    "record-removal failure prevented busy-state rollback"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "failed rollback changed the backlog row"
  pass "dispatch reports when failed-transition rollback cannot remove its record"
}

test_dispatch_reports_an_incomplete_busy_rollback() {
  local case_dir id out rc=0
  id=atomic-dispatch-busy-remove-failure-b5
  case_dir=$(make_home dispatch-busy-remove-failure "$id")
  add_item "$case_dir" "$id"
  break_verb "$case_dir" start
  break_busy_removal "$case_dir" "$id"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn succeeded though busy rollback failed"
  assert_contains "$out" "did not remove both task and busy records" \
    "spawn did not report incomplete busy rollback"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "busy rollback failure retained the provisional task record"
  assert_present "$(home_of "$case_dir")/state/$id.busy-state" \
    "busy removal failure was reported as successful"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "failed busy rollback changed the backlog row"
  pass "dispatch verifies both task and busy records during rollback"
}

test_dispatch_rolls_back_before_a_failed_launch_delivery() {
  local case_dir id out rc=0
  id=atomic-dispatch-delivery-fails-b5
  case_dir=$(make_home dispatch-delivery-fails "$id")
  add_item "$case_dir" "$id"
  break_launch_delivery "$case_dir"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn reported success though launch delivery failed"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "a failed launch delivery left its provisional record behind"
  assert_absent "$(home_of "$case_dir")/state/$id.busy-state" \
    "a failed launch delivery left its provisional busy generation behind"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "launch delivery failed after committing backlog state $(row_state "$case_dir" "$id")"
  pass "dispatch commits neither record nor backlog state before launch delivery succeeds"
}

test_dispatch_defers_interruption_across_backlog_commit() {
  local timing case_dir id out rc
  for timing in before after; do
    id="atomic-dispatch-interrupted-$timing-b5"
    case_dir=$(make_home "dispatch-interrupted-$timing" "$id")
    add_item "$case_dir" "$id"
    interrupt_spawn_during_start "$case_dir" "$timing"

    rc=0
    out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
    [ "$rc" -ne 0 ] || fail "a $timing-commit interruption was reported as success"
    assert_contains "$out" "verified preserved: its paired task record is present and its backlog item is In flight" \
      "a $timing-commit interruption did not report its verified atomic outcome"
    [ "$(row_state "$case_dir" "$id")" = in_flight ] \
      || fail "a $timing-commit interruption left the backlog row queued"
    assert_present "$(home_of "$case_dir")/state/$id.meta" \
      "a $timing-commit interruption removed the paired task record"
  done
  pass "dispatch retries interrupted transitions before honoring termination"
}

test_deferred_signal_reads_back_preserved_state() {
  local case_dir id out rc=0
  id=atomic-dispatch-signal-readback-b5
  case_dir=$(make_home dispatch-signal-readback "$id")
  add_item "$case_dir" "$id"
  lie_start_then_interrupt "$case_dir" works

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "an interrupted spawn reported success"
  assert_contains "$out" "moved to In flight now and verified" \
    "a signal-deferred spawn did not read the row back and repair it"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "the read-back repair left the backlog row at $(row_state "$case_dir" "$id")"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "the read-back repair lost the paired task record"
  pass "a signal-deferred spawn verifies its preserved state and repairs a row that did not move"
}

test_deferred_signal_never_claims_unverified_preservation() {
  local case_dir id out rc=0
  id=atomic-dispatch-signal-unverified-b5
  case_dir=$(make_home dispatch-signal-unverified "$id")
  add_item "$case_dir" "$id"
  lie_start_then_interrupt "$case_dir" fails

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "an interrupted spawn reported success"
  assert_contains "$out" "preservation could not be verified" \
    "an unverifiable preservation was not reported as attempted, not verified"
  case "$out" in
    *"In-flight backlog state were preserved"*) \
      fail "the interrupted spawn still claimed a preservation it never verified" ;;
  esac
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "the failed repair left the backlog row at $(row_state "$case_dir" "$id")"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "the failed repair removed the paired task record"
  pass "a signal-deferred spawn reports attempted preservation as attempted when it cannot be verified"
}

test_deferred_signal_verification_outlives_an_unresponsive_tasks_axi() {
  local case_dir id out rc=0
  id=atomic-dispatch-signal-hang-b5
  case_dir=$(make_home dispatch-signal-hang "$id")
  add_item "$case_dir" "$id"
  hang_start_after_first "$case_dir"

  # The read-back's own `start` never answers, so the spawn must bound it
  # (FM_TASKS_AXI_TIMEOUT=3), print the attempted wording naming the timeout,
  # and exit - the outer 30s bound (fm_run_timed, portable to a host with no
  # timeout binary) only turns a regression back into the lock-held-forever
  # hang it exists to catch.
  mkdir -p "$case_dir/user-home"
  out=$(fm_run_timed 30 env FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$(home_of "$case_dir")" \
    HOME="$case_dir/user-home" FM_SPAWN_NO_GUARD=1 \
    FM_FAKE_PANE_PATH="$case_dir/wt" TMUX="fake,1,0" CLAUDE_CONFIG_DIR='' \
    FM_TASKS_AXI_TIMEOUT=3 PATH="$case_dir/fakebin:$PATH" \
    "$SPAWN" "$id" "$case_dir/project" \
    --mode no-mistakes --yolo off 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "an interrupted spawn reported success"
  case "$rc" in
    124|137) fail "the verification hung on the unresponsive start instead of timing out: $out" ;;
  esac
  assert_contains "$out" "preservation could not be verified" \
    "a timed-out verification did not report the preservation as attempted, not verified"
  assert_contains "$out" "did not finish within 3s" \
    "the attempted-preservation wording did not name the timeout as its reason"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "the timed-out repair left the backlog row at $(row_state "$case_dir" "$id")"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "the timed-out repair removed the paired task record"
  pass "a signal-deferred spawn bounds its verification so an unresponsive tasks-axi cannot hold the meta lock forever"
}

test_dispatch_interruption_during_kimi_readiness_fails_before_commit() {
  local case_dir home id out rc=0
  id=atomic-dispatch-kimi-readiness-signal-b5
  case_dir=$(make_home dispatch-kimi-readiness-signal "$id")
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  interrupt_kimi_readiness "$case_dir"

  out=$(HOME="$home" FM_KIMI_READY_POLLS=2 FM_KIMI_POLL_INTERVAL=0 \
    run_spawn "$case_dir" "$id" "$case_dir/project" --harness kimi \
      --mode no-mistakes --yolo off) || rc=$?
  [ "$rc" -ne 0 ] || fail "Kimi readiness interruption was reported as success"
  assert_absent "$home/state/$id.meta" \
    "Kimi readiness interruption retained an unconfirmed task record"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "Kimi readiness interruption committed unconfirmed work In flight: $out"
  pass "Kimi readiness interruptions fail before backlog commit"
}

test_dispatch_does_not_resurrect_a_row_closed_after_preflight() {
  local case_dir id out rc=0
  id=atomic-dispatch-closed-race-b5
  case_dir=$(make_home dispatch-closed-race "$id")
  add_item "$case_dir" "$id"
  change_row_on_second_show "$case_dir" "done"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn succeeded after its backlog row was closed"
  assert_contains "$out" "state done" "spawn did not report the row's ineligible state"
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "spawn resurrected a row closed after preflight"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "spawn retained a record after its row was closed"
  pass "dispatch does not resurrect a row closed after preflight"
}

test_dispatch_fails_when_its_row_vanishes_after_preflight() {
  local case_dir id out rc=0
  id=atomic-dispatch-removed-race-b6
  case_dir=$(make_home dispatch-removed-race "$id")
  add_item "$case_dir" "$id"
  change_row_on_second_show "$case_dir" rm

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn succeeded after its backlog row vanished"
  assert_contains "$out" "vanished before dispatch commit" \
    "spawn did not report that its backlog row vanished"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "spawn retained a record after its backlog row vanished"
  [ -z "$(row_state "$case_dir" "$id")" ] || fail "spawn recreated a removed backlog row"
  pass "dispatch fails when its backlog row vanishes after preflight"
}

# --- completion -------------------------------------------------------------

test_completion_closes_a_local_only_ship_before_reporting_success() {
  local case_dir id out
  id=atomic-close-b5
  case_dir=$(make_home close-local-only)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-close-local"

  out=$(run_teardown "$case_dir" "$id") || fail "teardown failed: $out"
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "teardown reported success with the item still $(row_state "$case_dir" "$id")"
  assert_grep 'local main' "$(backlog_of "$case_dir")" \
    "a local-only landing was closed without its local-main note"
  pass "completion closes a local-only ship, with its landing note, before reporting success"
}

test_completion_closes_a_scout_with_its_report() {
  local case_dir id out
  id=atomic-close-b6
  case_dir=$(make_home close-scout)
  add_item "$case_dir" "$id" scout
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" scout '' "spawn_gen=spawn-close-scout"
  # A scout's deliverable is its report, and teardown also enforces the shared
  # captain-call completion gate; satisfy both the way a real scout does.
  mkdir -p "$(home_of "$case_dir")/data/$id"
  printf 'findings\n' > "$(home_of "$case_dir")/data/$id/report.md"
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$(home_of "$case_dir")" \
    PATH="$case_dir/fakebin:$PATH" \
    "$ROOT/bin/fm-captain-hold.sh" complete "$id" --none >/dev/null \
    || fail "could not record the scout's completed captain-call inventory"

  out=$(run_teardown "$case_dir" "$id") || fail "teardown failed: $out"
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "teardown reported success with the scout item still $(row_state "$case_dir" "$id")"
  assert_grep "data/$id/report.md" "$(backlog_of "$case_dir")" \
    "a closed scout item did not record its report"
  pass "completion closes a scout item against its report"
}

test_completion_refuses_a_legacy_record_without_an_incarnation() {
  local case_dir id meta out rc=0
  id=atomic-close-legacy-no-incarnation-b7
  case_dir=$(make_home close-legacy-no-incarnation)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only
  meta="$(home_of "$case_dir")/state/$id.meta"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown accepted a record with no durable incarnation"
  assert_contains "$out" "record has no spawn_gen" \
    "teardown did not explain why the legacy record cannot close automatically"
  assert_present "$meta" "legacy-record refusal removed the task record"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "legacy-record refusal wrote an unrecoverable close marker"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "legacy-record refusal changed the backlog row"
  pass "completion leaves legacy records open when no incarnation can be recorded"
}

test_completion_refuses_ambiguous_incarnation_metadata() {
  local case_dir id meta marker out rc=0
  id=atomic-close-ambiguous-incarnation-b7
  case_dir=$(make_home close-ambiguous-incarnation)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only \
    "spawn_gen=spawn-old" "spawn_gen=spawn-current"
  meta="$(home_of "$case_dir")/state/$id.meta"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown accepted ambiguous incarnation metadata"
  assert_contains "$out" "has 2 spawn generation fields" \
    "teardown did not report the ambiguous incarnation"
  assert_present "$meta" "ambiguous-incarnation refusal removed the task record"
  assert_absent "$marker" "ambiguous-incarnation refusal published a close"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "ambiguous-incarnation refusal changed the backlog row"
  pass "completion refuses ambiguous task incarnations"
}

test_completion_records_a_relative_report_for_relocated_data() {
  local case_dir id relocated backlog out
  id=atomic-close-relocated-scout-b7
  case_dir=$(make_home close-relocated-scout)
  relocated="$case_dir/relocated/data"
  mkdir -p "$case_dir/relocated"
  pin_markdown_backend "$case_dir/relocated"
  mv "$(home_of "$case_dir")/data" "$relocated"
  backlog="$relocated/backlog.md"
  tasks-axi add "$id" "item for $id" --kind scout --file "$backlog" >/dev/null
  tasks-axi start "$id" --file "$backlog" >/dev/null
  write_task_meta "$case_dir" "$id" scout '' "spawn_gen=spawn-relocated-scout"
  mkdir -p "$relocated/$id"
  printf 'findings\n' > "$relocated/$id/report.md"
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$(home_of "$case_dir")" \
    FM_DATA_OVERRIDE="$relocated////" PATH="$case_dir/fakebin:$PATH" \
    "$ROOT/bin/fm-captain-hold.sh" complete "$id" --none >/dev/null \
    || fail "could not record the relocated scout's captain-call inventory"

  out=$(FM_DATA_OVERRIDE="$relocated////" run_teardown "$case_dir" "$id") \
    || fail "relocated scout teardown failed: $out"
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = "done" ] \
    || fail "relocated scout backlog row was not closed"
  assert_grep "data/$id/report.md" "$backlog" \
    "relocated scout close did not record a relative report path"
  pass "completion records relocated scout reports relative to the backlog root"
}

test_space_containing_scout_report_marker_replays() {
  local case_dir id data backlog marker out rc=0
  id=atomic-space-report-replay-b7
  case_dir=$(make_home space-report-replay)
  data="$case_dir/crew space/data"
  mkdir -p "$case_dir/crew space"
  pin_markdown_backend "$case_dir/crew space"
  mv "$(home_of "$case_dir")/data" "$data"
  backlog="$data/backlog.md"
  tasks-axi add "$id" "item for $id" --kind scout --file "$backlog" >/dev/null
  tasks-axi start "$id" --file "$backlog" >/dev/null
  write_task_meta "$case_dir" "$id" scout '' "spawn_gen=spawn-space-report"
  mkdir -p "$data/$id"
  printf 'findings\n' > "$data/$id/report.md"
  FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$(home_of "$case_dir")" \
    FM_DATA_OVERRIDE="$data" PATH="$case_dir/fakebin:$PATH" \
    "$ROOT/bin/fm-captain-hold.sh" complete "$id" --none >/dev/null \
    || fail "could not record the space-path scout's captain-call inventory"
  break_verb "$case_dir" "done"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"

  out=$(FM_DATA_OVERRIDE="$data" run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "space-path scout teardown unexpectedly completed"
  assert_present "$marker" "space-path scout teardown recorded no pending close"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "space-path scout teardown retained meta after recording its close"
  rm -f "$case_dir/fakebin/tasks-axi"

  out=$(FM_DATA_OVERRIDE="$data" run_bootstrap "$case_dir")
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = "done" ] \
    || fail "space-containing report marker did not replay: $out"
  assert_grep "data/$id/report.md" "$backlog" \
    "report path from a space-containing data directory was lost during replay"
  assert_absent "$marker" "space-containing report marker remained after replay"
  pass "space-containing scout report paths round-trip through recovery"
}

test_trailing_newline_data_path_fails_closed() {
  local case_dir home id data backlog_alias out rc=0
  id=atomic-newline-data-refusal-c8
  case_dir=$(make_home newline-data-refusal "$id")
  home=$(home_of "$case_dir")
  data="$home/data"$'\n'
  mv "$home/data" "$data"
  mkdir -p "$home/data/$id"
  cp "$data/$id/brief.md" "$home/data/$id/brief.md"
  ln -s "$data" "$case_dir/data-alias"
  backlog_alias="$case_dir/data-alias/backlog.md"
  tasks-axi add "$id" "item for $id" --kind ship --file "$backlog_alias" >/dev/null

  out=$(FM_DATA_OVERRIDE="$data" run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "trailing-newline data path bypassed dispatch transition"
  assert_absent "$home/state/$id.meta" \
    "trailing-newline dispatch published a task record"
  [ "$(tasks-axi show "$id" --file "$backlog_alias" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = queued ] \
    || fail "trailing-newline dispatch changed the real backlog row: $out"

  tasks-axi start "$id" --file "$backlog_alias" >/dev/null
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-newline-data"
  rc=0
  out=$(FM_DATA_OVERRIDE="$data" run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "trailing-newline data path bypassed completion transition"
  assert_present "$home/state/$id.meta" \
    "trailing-newline teardown removed the task record"
  assert_absent "$home/state/$id.backlog-close" \
    "trailing-newline teardown published a close marker"
  [ "$(tasks-axi show "$id" --file "$backlog_alias" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = in_flight ] \
    || fail "trailing-newline teardown changed the real backlog row: $out"
  pass "control-byte data paths fail closed before paired transitions"
}

test_control_character_data_path_is_refused_before_cleanup() {
  local case_dir id data backlog marker out rc=0
  id=atomic-control-data-refusal-b7
  case_dir=$(make_home control-data-refusal "$id")
  data="$case_dir/crew"$'\t'"data"
  mv "$(home_of "$case_dir")/data" "$data"
  backlog="$data/backlog.md"
  tasks-axi add "$id" "item for $id" --kind ship --file "$backlog" >/dev/null

  out=$(FM_DATA_OVERRIDE="$data" run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "control-character data path passed dispatch preflight"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "control-character dispatch published a task record"
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = queued ] \
    || fail "control-character dispatch changed the backlog row: $out"

  tasks-axi start "$id" --file "$backlog" >/dev/null
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-control-data"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  rc=0
  out=$(FM_DATA_OVERRIDE="$data" run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "control-character data path passed close preflight"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "control-character close preflight removed the task record"
  assert_absent "$marker" "control-character close preflight published a marker"
  [ "$(tasks-axi show "$id" --file "$backlog" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = in_flight ] \
    || fail "control-character close preflight changed the backlog row: $out"
  pass "unreplayable data paths are refused before destructive cleanup"
}

test_completion_preserves_records_when_meta_removal_fails() {
  local case_dir id meta marker out rc=0
  id=atomic-close-meta-remove-failure-b7
  case_dir=$(make_home close-meta-remove-failure)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-one"
  meta="$(home_of "$case_dir")/state/$id.meta"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  break_meta_removal "$case_dir" "$meta"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown succeeded though task-record removal failed"
  assert_contains "$out" "task record could not be removed" \
    "teardown did not report task-record removal failure"
  assert_present "$meta" "teardown lost meta after its removal failed"
  assert_present "$marker" "teardown discarded recovery after meta removal failed"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "teardown closed the row before verifying meta removal"
  pass "completion preserves recovery state when task-record removal fails"
}

test_completion_fails_loudly_and_records_the_close_it_still_owes() {
  local case_dir id out rc=0
  id=atomic-close-b7
  case_dir=$(make_home close-fails)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-close-fails"
  break_verb "$case_dir" "done"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown reported success while its item was still In flight"
  assert_contains "$out" "could not be closed" \
    "teardown failed without explaining the unclosed backlog item"
  assert_present "$(home_of "$case_dir")/state/$id.backlog-close" \
    "teardown lost the close it still owes"
  pass "completion refuses to report success while its item is still open, and records what it owes"
}

test_backend_resolution_preserves_config_errors
test_backend_resolution_preserves_precedence_and_defaults
test_backlog_callers_refuse_unreadable_backend_config
test_captain_hold_preserves_relocated_backlog_on_backend_error
test_dispatch_moves_the_item_in_flight_in_the_same_run
test_dispatch_omits_the_file_for_a_beads_show
test_a_leftover_markdown_symlink_does_not_brick_a_beads_home
test_completion_omits_the_file_for_a_beads_done
test_dispatch_refuses_a_pending_authoritative_close
test_dispatch_refuses_a_held_row_before_creating_resources
test_dispatch_refuses_a_blocked_row_before_creating_resources
test_dispatch_refuses_a_held_in_flight_row_before_relaunch
test_dispatch_reads_the_row_from_the_backlog_root
test_recovery_uses_the_parent_of_a_trailing_slash_data_record
test_completion_targets_a_nested_relative_data_directory
test_immediate_child_absolute_data_dispatches_and_completes
test_bare_relative_data_dispatches_and_completes
test_dispatch_refuses_a_symlinked_backlog_without_crossing_homes
test_automatic_backend_refuses_incompatible_tasks_axi_before_mutation
test_dispatch_refuses_an_unresolvable_data_directory
test_completion_refuses_an_unresolvable_data_directory
test_dispatch_refuses_an_id_this_home_has_no_item_for
test_dispatch_reports_a_backlog_read_failure
test_dispatch_refuses_a_closed_item
test_dispatch_refuses_to_commit_without_a_published_record
test_dispatch_leaves_no_record_when_the_transition_fails
test_dispatch_reports_an_incomplete_record_rollback
test_dispatch_reports_an_incomplete_busy_rollback
test_dispatch_rolls_back_before_a_failed_launch_delivery
test_dispatch_defers_interruption_across_backlog_commit
test_deferred_signal_reads_back_preserved_state
test_deferred_signal_never_claims_unverified_preservation
test_deferred_signal_verification_outlives_an_unresponsive_tasks_axi
test_fm_tasks_axi_fallback_bounds_the_call_without_a_timeout_binary
test_fm_tasks_axi_fallback_passes_the_child_status_and_output_through
test_fm_tasks_axi_fails_closed_when_nothing_can_bound_the_call
test_fm_tasks_axi_gnu_timeout_forces_termination_of_a_sigterm_ignoring_child
test_dispatch_interruption_during_kimi_readiness_fails_before_commit
test_dispatch_does_not_resurrect_a_row_closed_after_preflight
test_dispatch_fails_when_its_row_vanishes_after_preflight
test_completion_closes_a_local_only_ship_before_reporting_success
test_completion_closes_a_scout_with_its_report
test_completion_refuses_a_legacy_record_without_an_incarnation
test_completion_refuses_ambiguous_incarnation_metadata
test_completion_records_a_relative_report_for_relocated_data
test_space_containing_scout_report_marker_replays
test_trailing_newline_data_path_fails_closed
test_control_character_data_path_is_refused_before_cleanup
test_completion_preserves_records_when_meta_removal_fails
test_completion_fails_loudly_and_records_the_close_it_still_owes
