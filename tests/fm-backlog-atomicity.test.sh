#!/usr/bin/env bash
# Behavior tests for the backlog<->record pairing invariant:
# `state/<id>.meta` exists <=> this home's backlog row for that id is In flight.
#
# bin/fm-backlog-transition-lib.sh states the contract; the three scripts that
# own a task's physical record enforce it. These tests drive those real scripts
# against a real backlog file and the real tasks-axi CLI, and assert the
# resulting RECORD STATE - never the wording of a reminder a later turn was
# expected to act on, which is exactly what let the two records drift before.
#
#   dispatch    bin/fm-spawn.sh moves the row In flight in the same run that
#               publishes the record, so a live worker the backlog does not own
#               cannot arise on the ordinary path.
#   completion  bin/fm-teardown.sh closes the row before it reports success, so
#               a finished task cannot be left showing as running.
#   recovery    bin/fm-bootstrap.sh reconciles THIS home's own books at session
#               start, covering the millisecond crash window inside those two
#               scripts and any drift a home was already carrying.
#
# The invariant is single-host: a home's backlog and its records live together,
# so a persistent secondmate keeps its own books through its own copies of these
# scripts. A parent's view of a mate lagging is a freshness question and is
# deliberately not asserted here.

# shellcheck source=tests/fm-backlog-atomicity-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-backlog-atomicity-helpers.sh"

configure_env_backend_tasks_axi() {  # <case-dir>
  local case_dir=$1
  rm -f "$(backlog_of "$case_dir")"
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
case "\${1:-}" in
  --version) printf '0.2.6\n' ;;
  update) printf '%s\n' '--archive-body' ;;
  mv) printf '%s\n' '[<id>...]' ;;
  show)
    printf 'task:\n  state: queued\n  held: no\n  blocked: no\n'
    ;;
  start)
    printf '%s\n' "\$*" > "$case_dir/env-backend-start"
    ;;
  *) exit 2 ;;
esac
SH
  chmod +x "$case_dir/fakebin/tasks-axi"
}

track_teardown_resource_actions() {  # <case-dir>
  local case_dir=$1
  cat > "$case_dir/fakebin/tmux" <<SH
#!/usr/bin/env bash
: > "$case_dir/backend-resource-action"
exit 0
SH
  cat > "$case_dir/fakebin/treehouse" <<SH
#!/usr/bin/env bash
: > "$case_dir/local-copy-resource-action"
exit 0
SH
  chmod +x "$case_dir/fakebin/tmux" "$case_dir/fakebin/treehouse"
}

interrupt_teardown_during_treehouse_return() {  # <case-dir>
  local case_dir=$1
  cat > "$case_dir/fakebin/treehouse" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = return ] && [ ! -f "$case_dir/teardown-interrupted" ]; then
  : > "$case_dir/teardown-interrupted"
  teardown_pid=\$(ps -o ppid= -p "\$PPID" | tr -d ' ')
  case "\$teardown_pid" in ''|*[!0-9]*) exit 1 ;; esac
  kill -TERM "\$teardown_pid"
  kill -TERM "\$\$"
fi
exit 0
SH
  chmod +x "$case_dir/fakebin/treehouse"
}

remove_data_during_startup_budget_check() {  # <case-dir>
  local case_dir=$1 real data saved budget
  real=$(command -v stat)
  data="$(home_of "$case_dir")/data"
  saved="$case_dir/bootstrap-data"
  budget="$(home_of "$case_dir")/config/startup-memory-budget"
  printf '7500\n' > "$budget"
  cat > "$case_dir/fakebin/stat" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = "$budget" ] && [ ! -e "$case_dir/data-removed" ]; then
    mv "$data" "$saved" || exit 1
    : > "$case_dir/data-removed"
  fi
done
exec "$real" "\$@"
SH
  chmod +x "$case_dir/fakebin/stat"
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

test_interrupted_destructive_cleanup_leaves_a_recoverable_close() {
  local case_dir home id marker out rc=0
  id=atomic-close-destructive-interrupt-b8
  case_dir=$(make_home close-destructive-interrupt "$id")
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  out=$(run_ship_spawn "$case_dir" "$id") || fail "spawn failed: $out"
  marker="$home/state/$id.backlog-close"
  interrupt_teardown_during_treehouse_return "$case_dir"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "interrupted destructive cleanup reported success"
  assert_present "$marker" \
    "destructive cleanup began before recording its authoritative close"
  assert_present "$home/state/$id.meta" \
    "interrupted destructive cleanup lost the task incarnation"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "interrupted cleanup changed the backlog before recovery"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "restart left interrupted cleanup In flight: $out"
  assert_absent "$marker" "restart retained the recovered close marker"
  assert_absent "$home/state/$id.meta" "restart retained the interrupted task record"
  assert_contains "$out" "endpoint or local copy may remain" \
    "restart silently hid potentially incomplete physical cleanup"
  pass "restart recovers closes recorded before destructive cleanup"
}

test_completion_refuses_a_close_target_symlinked_to_a_directory() {
  local case_dir home id marker external out rc=0
  id=atomic-close-target-directory-symlink-b8
  case_dir=$(make_home close-target-directory-symlink)
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-target-symlink"
  marker="$home/state/$id.backlog-close"
  external="$case_dir/external-directory"
  mkdir -p "$external"
  ln -s "$external" "$marker"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown published through a directory symlink"
  assert_contains "$out" "pending-close record target resolves outside its authorized directory" \
    "teardown did not report the unsafe publication target"
  [ -L "$marker" ] || fail "teardown replaced the unsafe close target"
  [ -z "$(find "$external" -mindepth 1 -maxdepth 1 -print -quit)" ] \
    || fail "teardown wrote a staged close outside the home"
  assert_present "$home/state/$id.meta" \
    "unsafe close publication removed the task record"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "unsafe close publication changed the backlog row"
  pass "completion refuses directory-symlink close targets"
}

test_completion_fails_when_its_close_marker_cannot_be_removed() {
  local case_dir id marker out rc=0
  id=atomic-close-marker-remove-failure-b8
  case_dir=$(make_home close-marker-remove-failure)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-marker-fails"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  break_meta_removal "$case_dir" "$marker"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown reported success while its close marker remained"
  assert_contains "$out" "pending-close record could not be removed" \
    "teardown did not report its incomplete marker cleanup"
  assert_present "$marker" "teardown hid a close-marker removal failure"
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "marker cleanup failure lost the completed backlog transition"
  pass "completion reports failure until its durable close marker is removed"
}

# --- same-home recovery -----------------------------------------------------

test_recovery_retries_when_a_close_marker_cannot_be_removed() {
  local case_dir id marker out
  id=atomic-heal-marker-remove-failure-b8
  case_dir=$(make_home heal-marker-remove-failure)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-marker-retry\narg=--note\narg=local%%20main\n' \
    "$id" "$(home_of "$case_dir")/data" > "$marker"
  break_meta_removal "$case_dir" "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_contains "$out" "pending-close record could not be removed" \
    "session start did not report close-marker removal failure"
  assert_present "$marker" "recovery hid a close-marker removal failure"
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "recovery did not land the close before marker cleanup"

  rm -f "$case_dir/fakebin/rm"
  out=$(run_bootstrap "$case_dir")
  assert_absent "$marker" "recovery did not retry close-marker cleanup: $out"
  pass "session start retries a close whose marker could not be removed"
}

test_recovery_reports_an_owned_row_read_failure() {
  local case_dir id out
  id=atomic-heal-read-failure-b8
  case_dir=$(make_home heal-owned-read-failure)
  add_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes
  break_verb "$case_dir" show

  out=$(run_bootstrap "$case_dir")
  assert_contains "$out" "worker record exists but its backlog item could not be read" \
    "session start silently ignored an owned-row read failure"
  assert_contains "$out" "backlog is unwritable" \
    "session start discarded the backlog reader's diagnostic"
  rm -f "$case_dir/fakebin/tasks-axi"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "owned-row read failure changed the backlog state"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "owned-row read failure removed the worker record"
  pass "session start reports owned backlog rows it cannot read"
}

test_orca_cleanup_recovery_never_transitions_the_backlog() {
  local case_dir id meta out
  id=atomic-orca-cleanup-recovery-b8
  case_dir=$(make_home orca-cleanup-recovery)
  add_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship local-only "cleanup_recovery=orca"
  meta="$(home_of "$case_dir")/state/$id.meta"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "session start treated cleanup recovery as a launched worker: $out"
  assert_present "$meta" "session start removed the cleanup recovery record"

  out=$(run_teardown "$case_dir" "$id") \
    || fail "cleanup recovery teardown failed: $out"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "cleanup recovery teardown completed work that never launched"
  assert_absent "$meta" "cleanup recovery teardown retained its task record"
  pass "Orca cleanup recovery is excluded from backlog lifecycle transitions"
}

test_recovery_marks_an_owned_record_in_flight() {
  local case_dir id out
  id=atomic-heal-b8
  case_dir=$(make_home heal-queued)
  add_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "session start left an owned record's item at $(row_state "$case_dir" "$id"): $out"
  pass "session start marks an item In flight when this home already owns a worker for it"
}

test_recovery_rejects_an_internal_worker_record_symlink() {
  local case_dir home id target_id out rc=0
  id=atomic-heal-internal-symlink-b8
  target_id=atomic-heal-internal-target-b8
  case_dir=$(make_home heal-internal-symlink)
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$target_id" ship no-mistakes "spawn_gen=internal-target"
  ln -s "$target_id.meta" "$home/state/$id.meta"

  out=$(run_bootstrap "$case_dir") || rc=$?
  [ "$rc" -ne 0 ] || fail "session start accepted an internal worker-record symlink"
  assert_contains "$out" "task record resolves through a different final path" \
    "session start did not report the aliased worker record"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "session start paired the aliased worker record with its backlog row"
  [ -L "$home/state/$id.meta" ] \
    || fail "session start replaced or removed the aliased worker record"
  assert_present "$home/state/$target_id.meta" \
    "session start removed the internal symlink target"
  pass "session start rejects internal worker-record symlinks"
}

test_recovery_ignores_a_symlinked_worker_record() {
  local case_dir home id target out rc=0
  id=atomic-heal-symlink-meta-b8
  case_dir=$(make_home heal-symlink-meta)
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  target="$case_dir/symlink-meta-target"
  printf 'kind=ship\nspawn_gen=unpublished\n' > "$target"
  ln -s "$target" "$home/state/$id.meta"

  out=$(run_bootstrap "$case_dir") || rc=$?
  [ "$rc" -ne 0 ] || fail "session start accepted a symlinked worker record"
  assert_contains "$out" "bootstrap refused unsafe worker record" \
    "session start did not report the unsafe worker record"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "session start treated a symlink as an owned worker record: $out"
  [ -L "$home/state/$id.meta" ] \
    || fail "session start replaced or removed the inert symlinked record"
  pass "session start rejects symlinked worker records"
}

test_recovery_replays_a_close_an_interrupted_cleanup_left_open() {
  local case_dir id out
  id=atomic-heal-b9
  case_dir=$(make_home heal-pending-close)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-heal-pr\narg=--pr\narg=https://github.com/example/repo/pull/11\n' \
    "$id" "$(home_of "$case_dir")/data" \
    > "$(home_of "$case_dir")/state/$id.backlog-close"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "session start left an interrupted cleanup's item at $(row_state "$case_dir" "$id"): $out"
  assert_grep 'https://github.com/example/repo/pull/11' "$(backlog_of "$case_dir")" \
    "the replayed close dropped the completion link the cleanup had recorded"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "a replayed close left its record behind"
  assert_not_contains "$out" "endpoint or local copy may remain" \
    "recovery claimed incomplete cleanup without task metadata"
  pass "session start finishes a close an interrupted cleanup recorded but never landed"
}

test_recovery_replays_a_gerrit_close_with_its_change_url_as_a_note() {
  local case_dir id out real_tasks_axi gerrit_url=https://gerrit.example.com/c/project/+/12345
  id=atomic-heal-gerrit-b9
  case_dir=$(make_home heal-pending-gerrit-close)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  # The record a pre-fix teardown left: the Gerrit change URL as a --pr link.
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-heal-gerrit\narg=--pr\narg=%s\n' \
    "$id" "$(home_of "$case_dir")/data" "$gerrit_url" \
    > "$(home_of "$case_dir")/state/$id.backlog-close"
  # Pin the refusal tasks-axi applies to a --pr link that is not a canonical
  # GitHub pull request, so this case keeps reproducing whatever the installed
  # release accepts.
  real_tasks_axi=$(command -v tasks-axi)
  cat > "$case_dir/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
previous=
for arg in "\$@"; do
  if [ "\$previous" = --pr ] && ! [[ "\$arg" =~ ^https://github\.com/[^/]+/[^/]+/pull/[0-9]+\$ ]]; then
    echo "error: \"Task pr link must be a canonical pull request URL\""
    exit 1
  fi
  previous=\$arg
done
exec "$real_tasks_axi" "\$@"
SH
  chmod +x "$case_dir/fakebin/tasks-axi"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "session start left a recorded Gerrit close at $(row_state "$case_dir" "$id"): $out"
  tasks-axi show "$id" --file "$(backlog_of "$case_dir")" --full \
    | grep -F "body: \"Gerrit change $gerrit_url\"" >/dev/null \
    || fail "the replayed Gerrit close did not record its change URL as a note"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "a replayed Gerrit close left its record behind"
  pass "session start replays a recorded Gerrit close with its change URL as a note"
}

test_recovery_backfills_a_recorded_link_on_an_already_done_item() {
  local case_dir id marker out
  id=atomic-heal-done-backfill-b9
  case_dir=$(make_home heal-done-backfill)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  tasks-axi "done" "$id" --file "$(backlog_of "$case_dir")" >/dev/null
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-heal-done\narg=--pr\narg=https://github.com/example/repo/pull/13\n' \
    "$id" "$(home_of "$case_dir")/data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "replaying a completion link changed the closed row: $out"
  assert_grep 'https://github.com/example/repo/pull/13' "$(backlog_of "$case_dir")" \
    "recovery discarded the recorded link because the item was already Done"
  assert_absent "$marker" "recovery retained an applied completion-link marker"
  pass "recovery backfills recorded links onto already Done items"
}

test_recovery_preserves_a_close_when_the_backlog_cannot_be_read() {
  local case_dir id out
  id=atomic-heal-read-error-b10
  case_dir=$(make_home heal-read-error)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-heal-read\narg=--note\narg=local%%20main\n' \
    "$id" "$(home_of "$case_dir")/data" \
    > "$(home_of "$case_dir")/state/$id.backlog-close"
  break_verb "$case_dir" show

  out=$(run_bootstrap "$case_dir")
  assert_present "$(home_of "$case_dir")/state/$id.backlog-close" \
    "a transient backlog read failure discarded the pending close"
  rm -f "$case_dir/fakebin/tasks-axi"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "a failed recovery changed the backlog row: $out"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "the preserved close was not retried after the read recovered: $out"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "a successfully retried close left its marker behind"
  pass "session start preserves a pending close across a transient backlog read failure"
}

test_recovery_retry_preserves_incomplete_cleanup_warning() {
  local case_dir home id marker out
  id=atomic-heal-retry-warning-b10
  case_dir=$(make_home heal-retry-warning)
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-warning"
  marker="$home/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-warning\narg=--note\narg=local%%20main\n' \
    "$id" "$home/data" > "$marker"
  break_verb "$case_dir" show

  out=$(run_bootstrap "$case_dir")
  assert_absent "$home/state/$id.meta" \
    "failed replay did not cross the task-record removal boundary"
  assert_present "$marker" "failed replay discarded its pending close"
  rm -f "$case_dir/fakebin/tasks-axi"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "retried recovery left the item In flight: $out"
  assert_contains "$out" "endpoint or local copy may remain" \
    "retry lost the incomplete-cleanup evidence after removing metadata"
  assert_absent "$marker" "retried recovery retained its applied marker"
  pass "recovery preserves incomplete-cleanup evidence across a failed replay"
}

test_recovery_finishes_a_close_for_the_same_meta_incarnation() {
  local case_dir id out
  id=atomic-heal-same-incarnation-b11
  case_dir=$(make_home heal-same-incarnation)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-one"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-one\narg=--note\narg=local%%20main\n' \
    "$id" "$(home_of "$case_dir")/data" \
    > "$(home_of "$case_dir")/state/$id.backlog-close"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "session start did not close the interrupted incarnation: $out"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "session start retained the interrupted incarnation's meta"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "session start retained the completed incarnation's close marker"
  pass "session start finishes a close for the matching meta incarnation"
}

test_recovery_preserves_a_close_for_ambiguous_incarnation_metadata() {
  local case_dir home id marker out
  id=atomic-heal-ambiguous-incarnation-b12
  case_dir=$(make_home heal-ambiguous-incarnation)
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes \
    "spawn_gen=spawn-old" "spawn_gen=spawn-current"
  marker="$home/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-current\narg=--note\narg=local%%20main\n' \
    "$id" "$home/data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_contains "$out" "has 2 spawn generation fields" \
    "recovery did not report ambiguous incarnation metadata"
  assert_present "$marker" "ambiguous metadata caused recovery to discard the close"
  assert_present "$home/state/$id.meta" \
    "ambiguous metadata caused recovery to remove the task record"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "ambiguous metadata allowed recovery to close the backlog row"
  pass "recovery preserves closes for ambiguous task incarnations"
}

test_recovery_preserves_both_records_when_meta_removal_fails() {
  local case_dir id meta out
  id=atomic-heal-remove-failure-b12
  case_dir=$(make_home heal-remove-failure)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  meta="$(home_of "$case_dir")/state/$id.meta"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-one"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-one\narg=--note\narg=local%%20main\n' \
    "$id" "$(home_of "$case_dir")/data" \
    > "$(home_of "$case_dir")/state/$id.backlog-close"
  break_meta_removal "$case_dir" "$meta"

  out=$(run_bootstrap "$case_dir")
  assert_contains "$out" "the interrupted task record could not be removed" \
    "session start did not surface the record-removal failure"
  assert_present "$meta" "failed recovery removed the task record"
  assert_present "$(home_of "$case_dir")/state/$id.backlog-close" \
    "failed recovery discarded the pending close"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "failed recovery closed the backlog before removing meta"

  rm -f "$case_dir/fakebin/rm"
  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "recovery did not retry after meta removal recovered: $out"
  assert_absent "$meta" "successful retry retained the task record"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "successful retry retained the pending close"
  pass "recovery preserves both records when meta removal fails"
}

test_recovery_preserves_a_close_beside_symlinked_metadata() {
  local case_dir home id marker target out
  id=atomic-heal-symlink-meta-close-b12
  case_dir=$(make_home heal-symlink-meta-close)
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  target="$case_dir/foreign-meta-target"
  printf 'kind=ship\nspawn_gen=other-incarnation\n' > "$target"
  ln -s "$target" "$home/state/$id.meta"
  marker="$home/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=closing-incarnation\narg=--note\narg=local%%20main\n' \
    "$id" "$home/data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_contains "$out" "unsafe interrupted task record" \
    "recovery did not report unsafe metadata beside the close"
  assert_present "$marker" "unsafe metadata caused recovery to discard the close"
  [ -L "$home/state/$id.meta" ] \
    || fail "recovery replaced or removed the unsafe metadata path"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "unsafe metadata allowed recovery to close the backlog row"
  pass "recovery preserves closes beside symlinked metadata"
}

test_recovery_rejects_a_marker_for_another_task_identity() {
  local case_dir locked_id target_id marker out
  locked_id=atomic-marker-lock-owner-b12
  target_id=atomic-marker-target-b12
  case_dir=$(make_home marker-identity-mismatch)
  add_item "$case_dir" "$target_id"
  start_item "$case_dir" "$target_id"
  write_task_meta "$case_dir" "$target_id" ship no-mistakes "spawn_gen=spawn-marker-target"
  marker="$(home_of "$case_dir")/state/$locked_id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-marker-target\narg=--note\narg=local%%20main\n' \
    "$target_id" "$(home_of "$case_dir")/data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_present "$marker" "identity-mismatched close marker was consumed"
  assert_present "$(home_of "$case_dir")/state/$target_id.meta" \
    "identity-mismatched close marker removed another task record"
  [ "$(row_state "$case_dir" "$target_id")" = in_flight ] \
    || fail "identity-mismatched close marker changed another task's row: $out"
  pass "recovery binds close-marker identity to its locked filename"
}

test_recovery_rejects_a_foreign_data_directory() {
  local case_dir foreign_case id marker out
  id=atomic-marker-foreign-data-b12
  case_dir=$(make_home marker-foreign-data-local)
  foreign_case=$(make_home marker-foreign-data-remote)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  add_item "$foreign_case" "$id"
  start_item "$foreign_case" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-foreign-data"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-foreign-data\narg=--note\narg=local%%20main\n' \
    "$id" "$(home_of "$foreign_case")/data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_present "$marker" "foreign-data close marker was consumed"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "foreign-data close marker removed the local task record"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "foreign-data close marker changed the local backlog row: $out"
  [ "$(row_state "$foreign_case" "$id")" = in_flight ] \
    || fail "foreign-data close marker reached into another home's backlog: $out"
  pass "recovery rejects close markers targeting another home's data"
}

test_recovery_rejects_an_unterminated_unknown_field() {
  local case_dir id marker out
  id=atomic-marker-unterminated-field-b12
  case_dir=$(make_home marker-unterminated-field)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-unterminated-field"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-unterminated-field\narg=--note\narg=local%%20main\nunknown=value' \
    "$id" "$(home_of "$case_dir")/data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_present "$marker" "marker with an unterminated unknown field was consumed"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "unterminated unknown marker field allowed task-record removal"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "unterminated unknown marker field changed the backlog row: $out"
  pass "recovery validates an unterminated final marker field"
}

test_recovery_rejects_lexical_data_traversal() {
  local case_dir id marker data out
  id=atomic-marker-data-traversal-b12
  case_dir=$(make_home marker-data-traversal)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-data-traversal"
  data="$(home_of "$case_dir")/data"
  mkdir -p "$data/sub"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s/sub/..\nspawn_gen=spawn-data-traversal\narg=--note\narg=local%%20main\n' \
    "$id" "$data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_present "$marker" "marker with lexical data traversal was consumed"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "lexical data traversal allowed task-record removal"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "lexical data traversal changed the backlog row: $out"
  pass "recovery rejects lexical traversal before resolving marker data"
}

test_recovery_rejects_raw_control_bytes() {
  local case_dir id marker data out
  id=atomic-marker-nul-byte-b12
  case_dir=$(make_home marker-nul-byte)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-nul-byte"
  data="$(home_of "$case_dir")/data"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\0\nspawn_gen=spawn-nul-byte\narg=--note\narg=local%%20main\n' \
    "$id" "$data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_present "$marker" "NUL-bearing close marker was consumed"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "NUL-bearing close marker removed the task record"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "NUL-bearing close marker changed the backlog row: $out"
  pass "recovery rejects marker control bytes before parsing"
}

test_recovery_rejects_malformed_pr_urls() {
  local case_dir first_id second_id third_id first_marker second_marker third_marker out
  first_id=atomic-marker-pr-port-b12
  second_id=atomic-marker-pr-percent-b12
  third_id=atomic-marker-pr-host-label-b12
  case_dir=$(make_home marker-malformed-pr)
  add_item "$case_dir" "$first_id"
  start_item "$case_dir" "$first_id"
  add_item "$case_dir" "$second_id"
  start_item "$case_dir" "$second_id"
  add_item "$case_dir" "$third_id"
  start_item "$case_dir" "$third_id"
  first_marker="$(home_of "$case_dir")/state/$first_id.backlog-close"
  second_marker="$(home_of "$case_dir")/state/$second_id.backlog-close"
  third_marker="$(home_of "$case_dir")/state/$third_id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-pr-port\narg=--pr\narg=https://github.com:abc/pull/1\n' \
    "$first_id" "$(home_of "$case_dir")/data" > "$first_marker"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-pr-percent\narg=--pr\narg=https://github.com/pull/%%ZZ\n' \
    "$second_id" "$(home_of "$case_dir")/data" > "$second_marker"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-pr-host-label\narg=--pr\narg=https://foo.-bar.com/pull/1\n' \
    "$third_id" "$(home_of "$case_dir")/data" > "$third_marker"

  out=$(run_bootstrap "$case_dir")
  assert_present "$first_marker" "PR marker with a nonnumeric port was consumed"
  assert_present "$second_marker" "PR marker with an invalid percent escape was consumed"
  assert_present "$third_marker" "PR marker with a malformed host label was consumed"
  [ "$(row_state "$case_dir" "$first_id")" = in_flight ] \
    || fail "nonnumeric PR port changed the backlog row: $out"
  [ "$(row_state "$case_dir" "$second_id")" = in_flight ] \
    || fail "invalid PR percent escape changed the backlog row: $out"
  [ "$(row_state "$case_dir" "$third_id")" = in_flight ] \
    || fail "malformed PR host label changed the backlog row: $out"
  pass "recovery rejects malformed PR URL values"
}

test_failed_close_replay_is_not_started_as_live_work() {
  local case_dir id marker out
  id=atomic-pending-close-not-started-b12
  case_dir=$(make_home pending-close-not-started)
  add_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-pending-close"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-pending-close\narg=--pr\narg=https://\n' \
    "$id" "$(home_of "$case_dir")/data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_present "$marker" "failed close replay discarded its pending marker"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "failed close replay removed its task record"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "retained pending close was started as live work: $out"
  pass "a retained pending close is never started by reconciliation"
}

test_recovery_rejects_invalid_close_arguments() {
  local case_dir id marker out
  id=atomic-marker-invalid-args-b12
  case_dir=$(make_home marker-invalid-args)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-invalid-args\narg=--unknown\narg=value\n' \
    "$id" "$(home_of "$case_dir")/data" > "$marker"

  out=$(run_bootstrap "$case_dir")
  assert_present "$marker" "invalid-argument close marker was consumed"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "invalid close arguments changed the backlog row: $out"
  pass "recovery rejects close-marker arguments outside its protocol"
}

test_recovery_rejects_a_symlinked_close_marker() {
  local case_dir id marker payload out rc=0
  id=atomic-marker-symlink-b12
  case_dir=$(make_home marker-symlink)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  payload="$(home_of "$case_dir")/state/marker-payload"
  marker="$(home_of "$case_dir")/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-symlink\narg=--note\narg=local%%20main\n' \
    "$id" "$(home_of "$case_dir")/data" > "$payload"
  ln -s "$payload" "$marker"
  rm -f "$payload"

  out=$(run_bootstrap "$case_dir") || rc=$?
  [ "$rc" -ne 0 ] || fail "bootstrap accepted a symlinked close marker"
  [ -L "$marker" ] || fail "dangling symlink close marker was consumed: $out"
  assert_contains "$out" "bootstrap refused unsafe pending close" \
    "dangling symlink close marker was silently skipped"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "symlinked close marker changed the backlog row: $out"
  pass "recovery reports and rejects dangling symlink close markers"
}

test_recovery_drops_a_close_for_a_newer_meta_incarnation() {
  local case_dir id out
  id=atomic-heal-new-incarnation-b12
  case_dir=$(make_home heal-new-incarnation)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-two"
  printf 'id=%s\ndata=%s\nspawn_gen=spawn-one\narg=--note\narg=local%%20main\n' \
    "$id" "$(home_of "$case_dir")/data" \
    > "$(home_of "$case_dir")/state/$id.backlog-close"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "session start closed the newer task incarnation: $out"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "session start removed the newer task incarnation's meta"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "a stale recorded close was left to fire on a later restart"
  pass "session start drops a close recorded for an older meta incarnation"
}

test_recovery_rejects_a_legacy_close_without_an_incarnation() {
  local case_dir id out
  id=atomic-heal-legacy-close-b13
  case_dir=$(make_home heal-legacy-close)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-two"
  printf 'id=%s\ndata=%s\narg=--note\narg=local%%20main\n' \
    "$id" "$(home_of "$case_dir")/data" \
    > "$(home_of "$case_dir")/state/$id.backlog-close"

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "session start guessed that a legacy close belonged to the current meta: $out"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "session start removed meta for an unversioned legacy close"
  assert_present "$(home_of "$case_dir")/state/$id.backlog-close" \
    "session start consumed an unversioned close marker"
  pass "session start rejects an unversioned close marker"
}

test_bootstrap_rechecks_worker_record_boundary_after_locking() {
  local case_dir foreign_case home foreign_state id real_ln out rc=0
  id=atomic-bootstrap-state-swap-b13
  case_dir=$(make_home bootstrap-state-swap)
  foreign_case=$(make_home bootstrap-state-swap-foreign)
  home=$(home_of "$case_dir")
  foreign_state="$(home_of "$foreign_case")/state"
  add_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=local-worker"
  write_task_meta "$foreign_case" "$id" ship no-mistakes "spawn_gen=foreign-worker"
  real_ln=$(command -v ln)
  cat > "$case_dir/fakebin/ln" <<SH
#!/usr/bin/env bash
case "\$*" in
  *"$home/state/.meta-$id.lock"*)
    if [ ! -e "$case_dir/state-swapped" ]; then
      : > "$case_dir/state-swapped"
      mv "$home/state" "$home/state-original" || exit 1
      "$real_ln" -s "$foreign_state" "$home/state" || exit 1
    fi
    ;;
esac
exec "$real_ln" "\$@"
SH
  chmod +x "$case_dir/fakebin/ln"

  out=$(run_bootstrap "$case_dir") || rc=$?
  [ "$rc" -ne 0 ] || fail "bootstrap trusted a worker record after its state boundary changed"
  assert_contains "$out" "post-lock worker record check refused" \
    "bootstrap did not report the post-lock state-boundary failure"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "bootstrap changed the local row after reading through a swapped state path"
  assert_present "$foreign_state/$id.meta" "bootstrap removed the foreign worker record"
  pass "bootstrap rechecks worker-record containment after locking"
}

test_lifecycle_refuses_ancestor_symlinks_outside_home_roots() {
  local backlog_case worker_case close_case home foreign id marker out rc=0
  id=atomic-ancestor-symlink-b14

  backlog_case=$(make_home ancestor-symlink-backlog "$id")
  home=$(home_of "$backlog_case")
  foreign="$backlog_case/foreign-home"
  mkdir -p "$foreign/data"
  cp "$(backlog_of "$backlog_case")" "$foreign/data/backlog.md"
  ln -s "$foreign" "$home/foreign-link"
  out=$(FM_DATA_OVERRIDE="$home/foreign-link/data" run_ship_spawn "$backlog_case" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "dispatch accepted a backlog through an ancestor symlink"
  assert_absent "$home/state/$id.meta" "dispatch published through a foreign backlog root"

  worker_case=$(make_home ancestor-symlink-worker)
  home=$(home_of "$worker_case")
  foreign="$worker_case/foreign-home"
  mkdir -p "$foreign/state"
  add_item "$worker_case" "$id"
  fm_write_meta "$foreign/state/$id.meta" "kind=ship" "spawn_gen=foreign-worker"
  ln -s "$foreign" "$home/foreign-link"
  rc=0
  out=$(FM_STATE_OVERRIDE="$home/foreign-link/state" run_bootstrap "$worker_case") || rc=$?
  [ "$rc" -ne 0 ] || fail "bootstrap accepted a worker record through an ancestor symlink"
  [ "$(row_state "$worker_case" "$id")" = queued ] \
    || fail "bootstrap paired a foreign worker with the local backlog"

  close_case=$(make_home ancestor-symlink-close)
  home=$(home_of "$close_case")
  foreign="$close_case/foreign-home"
  mkdir -p "$foreign/state"
  add_item "$close_case" "$id"
  start_item "$close_case" "$id"
  marker="$foreign/state/$id.backlog-close"
  printf 'id=%s\ndata=%s\nspawn_gen=foreign-close\narg=--note\narg=local%%20main\n' \
    "$id" "$home/data" > "$marker"
  ln -s "$foreign" "$home/foreign-link"
  rc=0
  out=$(FM_STATE_OVERRIDE="$home/foreign-link/state" run_bootstrap "$close_case") || rc=$?
  [ "$rc" -ne 0 ] || fail "bootstrap accepted a close record through an ancestor symlink"
  assert_present "$marker" "bootstrap discarded a foreign authoritative close"
  [ "$(row_state "$close_case" "$id")" = in_flight ] \
    || fail "bootstrap applied a foreign close to the local backlog"
  pass "lifecycle files reject ancestor symlinks outside home roots"
}

test_same_home_state_override_remains_supported() {
  local case_dir home state id out
  id=atomic-same-home-state-override-b14
  case_dir=$(make_home same-home-state-override)
  home=$(home_of "$case_dir")
  state="$home/runtime-state"
  add_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=same-home-override"
  mv "$home/state" "$state"

  out=$(FM_STATE_OVERRIDE="$state" run_bootstrap "$case_dir") \
    || fail "same-home state override was refused: $out"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "same-home state override did not reconcile its worker"
  pass "same-home state overrides remain supported"
}

test_bootstrap_refuses_a_symlinked_state_directory_before_reconciliation() {
  local case_dir foreign_case home foreign_state id out rc=0
  id=atomic-bootstrap-symlink-state-b11
  case_dir=$(make_home bootstrap-symlink-state)
  foreign_case=$(make_home bootstrap-symlink-state-foreign)
  home=$(home_of "$case_dir")
  foreign_state="$(home_of "$foreign_case")/state"
  add_item "$case_dir" "$id"
  write_task_meta "$foreign_case" "$id" ship no-mistakes "spawn_gen=foreign-worker"
  rm -rf "$home/state"
  ln -s "$foreign_state" "$home/state"

  out=$(run_bootstrap "$case_dir") || rc=$?
  [ "$rc" -ne 0 ] || fail "bootstrap accepted a symlinked state directory"
  assert_contains "$out" "state directory is not a real directory" \
    "bootstrap did not report the unsafe state boundary"
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "bootstrap reconciled a foreign record into the local backlog"
  assert_present "$foreign_state/$id.meta" \
    "bootstrap removed the foreign worker record"
  pass "bootstrap refuses symlinked state before reconciliation"
}

test_bootstrap_stops_when_data_disappears_before_reconciliation() {
  local case_dir id saved out rc=0
  # The data-removal fault is injected by a fake stat on PATH; on Darwin the
  # budget link-count helper now calls /usr/bin/stat directly, so the fake can
  # never fire there. Skip the Darwin run of this case.
  if [ "$(uname)" = Darwin ]; then
    pass "bootstrap data-disappears fault injection is PATH-based; skipped on Darwin where stat is /usr/bin/stat"
    return
  fi
  id=atomic-bootstrap-data-race-b11
  case_dir=$(make_home bootstrap-data-race)
  add_item "$case_dir" "$id"
  start_item "$case_dir" "$id"
  write_task_meta "$case_dir" "$id" ship no-mistakes "spawn_gen=spawn-bootstrap-race"
  remove_data_during_startup_budget_check "$case_dir"
  saved="$case_dir/bootstrap-data"

  out=$(run_bootstrap "$case_dir") || rc=$?
  [ "$rc" -ne 0 ] || fail "bootstrap absorbed a fatal reconciliation addressing error: $out"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "fatal bootstrap reconciliation removed the task record"
  [ "$(tasks-axi show "$id" --file "$saved/backlog.md" 2>/dev/null | sed -n 's/^  state: *//p' | head -1)" = in_flight ] \
    || fail "fatal bootstrap reconciliation changed the backlog row"
  pass "bootstrap stops when backlog data disappears before reconciliation"
}

test_bootstrap_addressing_exemptions_remain_nonfatal() {
  local manual_case no_backlog_case secondmate_case secondmate_id out
  manual_case=$(make_home bootstrap-manual-exempt)
  printf '%s\n' manual > "$(home_of "$manual_case")/config/backlog-backend"
  mv "$(home_of "$manual_case")/data" "$manual_case/manual-data"
  out=$(run_bootstrap "$manual_case") \
    || fail "manual bootstrap exemption became fatal: $out"

  no_backlog_case=$(make_home bootstrap-no-backlog-exempt)
  rm -f "$(backlog_of "$no_backlog_case")"
  out=$(run_bootstrap "$no_backlog_case") \
    || fail "no-backlog bootstrap exemption became fatal: $out"

  secondmate_id=atomic-bootstrap-secondmate-exempt-b11
  secondmate_case=$(make_home bootstrap-secondmate-exempt)
  write_task_meta "$secondmate_case" "$secondmate_id" secondmate '' \
    "spawn_gen=spawn-secondmate-exempt"
  mv "$(home_of "$secondmate_case")/data" "$secondmate_case/secondmate-data"
  out=$(run_bootstrap "$secondmate_case") \
    || fail "secondmate bootstrap exemption became fatal: $out"
  assert_present "$(home_of "$secondmate_case")/state/$secondmate_id.meta" \
    "secondmate bootstrap exemption removed the persistent agent record"
  pass "bootstrap preserves secondmate, manual, and absent-backlog exemptions"
}

test_recovery_leaves_a_captain_held_item_alone() {
  local case_dir id out
  id=atomic-heal-b11
  case_dir=$(make_home heal-held)
  add_item "$case_dir" "$id"
  tasks-axi hold "$id" --reason "captain decision pending" --kind captain \
    --file "$(backlog_of "$case_dir")" >/dev/null
  write_task_meta "$case_dir" "$id" ship no-mistakes

  out=$(run_bootstrap "$case_dir")
  [ "$(row_state "$case_dir" "$id")" = queued ] \
    || fail "session start moved a captain-held item to $(row_state "$case_dir" "$id"): $out"
  pass "session start leaves a captain-held item where the captain put it"
}

# --- backend selection and secondmate scope ---------------------------------

test_no_backlog_teardown_refuses_a_symlinked_task_record_at_entry() {
  local case_dir home id target target_dir foreign_worktree out rc=0
  id=atomic-no-backlog-symlink-meta-b12
  case_dir=$(make_home no-backlog-symlink-meta)
  home=$(home_of "$case_dir")
  rm -f "$(backlog_of "$case_dir")"
  foreign_worktree="$case_dir/foreign-worktree"
  mkdir -p "$foreign_worktree"
  target_dir="$home/state-foreign"
  target="$target_dir/$id.meta"
  mkdir -p "$target_dir"
  fm_write_meta "$target" \
    "window=firstmate:fm-$id" "endpoint_task_id=$id" \
    "worktree=$foreign_worktree" "project=$case_dir/foreign-project" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off"
  ln -s "$target" "$home/state/$id.meta"
  track_teardown_resource_actions "$case_dir"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "no-backlog teardown accepted a symlinked task record"
  assert_contains "$out" "task record resolves outside its authorized directory" \
    "teardown did not identify the unsafe task record"
  [ -L "$home/state/$id.meta" ] || fail "teardown removed the symlinked task record"
  assert_present "$foreign_worktree" "teardown removed a foreign local copy"
  assert_absent "$case_dir/backend-resource-action" \
    "teardown acted on the foreign endpoint"
  assert_absent "$case_dir/local-copy-resource-action" \
    "teardown acted on the foreign local copy"
  pass "no-backlog teardown refuses symlinked records before resource actions"
}

test_teardown_rechecks_record_parent_after_lock_acquisition() {
  local case_dir home id foreign_state foreign_worktree real_ln out rc=0
  id=atomic-state-parent-swap-b12
  case_dir=$(make_home state-parent-swap)
  home=$(home_of "$case_dir")
  rm -f "$(backlog_of "$case_dir")"
  write_task_meta "$case_dir" "$id" ship local-only
  foreign_state="$case_dir/foreign-state"
  foreign_worktree="$case_dir/foreign-worktree"
  mkdir -p "$foreign_state" "$foreign_worktree"
  fm_write_meta "$foreign_state/$id.meta" \
    "window=firstmate:fm-$id" "endpoint_task_id=$id" \
    "worktree=$foreign_worktree" "project=$case_dir/foreign-project" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off"
  track_teardown_resource_actions "$case_dir"
  real_ln=$(command -v ln)
  cat > "$case_dir/fakebin/ln" <<SH
#!/usr/bin/env bash
case "\$*" in
  *"$home/state/.meta-$id.lock"*)
    if [ ! -e "$case_dir/state-swapped" ]; then
      : > "$case_dir/state-swapped"
      mv "$home/state" "$home/state-original" || exit 1
      "$real_ln" -s "$foreign_state" "$home/state" || exit 1
    fi
    ;;
esac
exec "$real_ln" "\$@"
SH
  chmod +x "$case_dir/fakebin/ln"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown trusted a record after its parent was swapped"
  assert_contains "$out" "task record authorized directory resolves outside this home" \
    "post-lock record check did not report the swapped parent"
  assert_present "$foreign_state/$id.meta" "teardown removed the foreign record"
  assert_present "$foreign_worktree" "teardown removed the foreign local copy"
  assert_absent "$case_dir/backend-resource-action" \
    "teardown acted on a foreign endpoint after the parent swap"
  assert_absent "$case_dir/local-copy-resource-action" \
    "teardown acted on a foreign local copy after the parent swap"
  pass "teardown rechecks record parents after locking"
}

test_teardown_refuses_a_symlinked_state_directory_at_entry() {
  local case_dir home id external_state out rc=0
  id=atomic-symlink-state-b12
  case_dir=$(make_home symlink-state)
  home=$(home_of "$case_dir")
  external_state="$case_dir/external-state"
  mv "$home/state" "$external_state"
  fm_write_meta "$external_state/$id.meta" \
    "window=firstmate:fm-$id" "endpoint_task_id=$id" \
    "worktree=$case_dir/foreign-worktree" "project=$case_dir/foreign-project" \
    "harness=claude" "kind=ship" "mode=local-only" "yolo=off"
  ln -s "$external_state" "$home/state"
  track_teardown_resource_actions "$case_dir"

  out=$(run_teardown "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "teardown accepted a symlinked state directory"
  assert_contains "$out" "state directory is not a real directory" \
    "teardown did not identify the unsafe state directory"
  assert_present "$external_state/$id.meta" \
    "teardown removed metadata through the symlinked state directory"
  assert_absent "$case_dir/backend-resource-action" \
    "teardown acted on an endpoint through symlinked state"
  assert_absent "$case_dir/local-copy-resource-action" \
    "teardown acted on a local copy through symlinked state"
  pass "teardown refuses symlinked state before resource actions"
}

test_home_without_a_backlog_dispatches_and_completes() {
  local case_dir id out
  id=atomic-no-backlog-b12
  case_dir=$(make_home no-backlog "$id")
  rm -f "$(backlog_of "$case_dir")"
  cat > "$(home_of "$case_dir")/.tasks.toml" <<'EOF'
backend = "markdown"

[markdown]
path = "data/backlog.md"
EOF
  make_tasks_axi_incompatible "$case_dir"

  out=$(run_ship_spawn "$case_dir" "$id") || fail "no-backlog spawn failed: $out"
  assert_present "$(home_of "$case_dir")/state/$id.meta" \
    "no-backlog spawn did not publish its task record"
  out=$(run_teardown "$case_dir" "$id") || fail "no-backlog teardown failed: $out"
  assert_absent "$(home_of "$case_dir")/state/$id.meta" \
    "no-backlog teardown retained its task record"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "no-backlog teardown recorded a close marker"
  pass "a home with no backlog remains exempt from lifecycle transitions"
}

test_spawn_refuses_a_special_file_tasks_config() {
  local case_dir home id out rc=0
  id=atomic-special-config-b15
  case_dir=$(make_home special-config "$id")
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  rm -f "$home/.tasks.toml"
  mkfifo "$home/.tasks.toml"

  out=$(fm_run_timed 60 env FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$home" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$case_dir/wt" TMUX="fake,1,0" \
    CLAUDE_CONFIG_DIR='' \
    PATH="$case_dir/fakebin:$PATH" \
    "$SPAWN" "$id" "$case_dir/project" --mode no-mistakes --yolo off 2>&1) || rc=$?
  [ "$rc" -ne 124 ] || fail "spawn hung reading a special-file tasks-axi config"
  [ "$rc" -ne 0 ] || fail "spawn accepted a special-file tasks-axi config"
  assert_contains "$out" "tasks-axi config is not a regular file" \
    "spawn did not identify the unsafe tasks-axi config"
  assert_absent "$home/state/$id.meta" \
    "spawn published a task record through an unsafe tasks-axi config"
  pass "spawn refuses a special-file tasks-axi config instead of blocking on it"
}

test_spawn_refuses_an_unsafe_tasks_config_before_exempting_a_missing_backlog() {
  local case_dir home id out rc=0
  id=atomic-unsafe-config-b15
  case_dir=$(make_home unsafe-config "$id")
  home=$(home_of "$case_dir")
  rm -f "$(backlog_of "$case_dir")"
  mkdir -p "$case_dir/outside"
  cat > "$case_dir/outside/tasks.toml" <<'EOF'
backend = "markdown"

[markdown]
path = "records/tasks.md"
EOF
  rm -f "$home/.tasks.toml"
  ln -s "$case_dir/outside/tasks.toml" "$home/.tasks.toml"

  out=$(run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn accepted a tasks-axi config resolving outside the home"
  assert_contains "$out" "tasks-axi config resolves outside its authorized directory" \
    "spawn silently exempted the home instead of reporting the unsafe config"
  assert_absent "$home/state/$id.meta" \
    "spawn published a task record through an unsafe tasks-axi config"
  pass "spawn refuses an unsafe tasks-axi config before any exemption is derived from it"
}


test_spawn_refuses_a_data_directory_symlinked_outside_the_home() {
  local case_dir home id out rc=0
  id=atomic-external-data-b15
  case_dir=$(make_home external-data "$id")
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  mkdir -p "$case_dir/outside"
  mv "$home/data/backlog.md" "$home/data/$id" "$case_dir/outside/"
  rmdir "$home/data"
  ln -s "$case_dir/outside" "$home/data"

  out=$(TASKS_AXI_BACKEND=markdown run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] || fail "spawn accepted a data directory resolving outside the home"
  assert_contains "$out" "backlog file authorized directory resolves outside this home" \
    "spawn did not identify the data directory escaping the home"
  assert_absent "$home/state/$id.meta" \
    "spawn published a task record through a data directory outside the home"
  pass "spawn refuses a data directory symlinked outside the home"
}


test_configured_adapter_refuses_a_data_directory_outside_the_home() {
  local case_dir home id out rc=0
  id=atomic-external-data-beads-b15
  case_dir=$(make_home external-data-beads "$id")
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  mkdir -p "$case_dir/outside"
  mv "$home/data/backlog.md" "$home/data/$id" "$case_dir/outside/"
  rmdir "$home/data"
  ln -s "$case_dir/outside" "$home/data"

  out=$(TASKS_AXI_BACKEND=beads run_ship_spawn "$case_dir" "$id") || rc=$?
  [ "$rc" -ne 0 ] \
    || fail "a configured adapter accepted a data directory resolving outside the home"
  assert_contains "$out" "backlog data directory authorized directory resolves outside this home" \
    "a configured adapter did not identify the data directory escaping the home"
  assert_absent "$home/state/$id.meta" \
    "a configured adapter published a task record outside the home"
  pass "a configured adapter refuses a data directory outside the home"
}


test_dispatch_and_completion_are_structural() {
  local case_dir home id meta out pr
  id=fm-structural-b15
  pr=https://github.com/example/firstmate/pull/15
  case_dir=$(make_home structural "$id")
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"

  out=$(run_ship_spawn "$case_dir" "$id") \
    || fail "structural spawn failed: $out"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "spawn left the backlog item outside In flight"

  # Recovery may claim an already-live row repeatedly; the transition remains
  # idempotent and does not reopen or duplicate the item.
  run_bootstrap "$case_dir" >/dev/null \
    || fail "first idempotent reconciliation failed"
  run_bootstrap "$case_dir" >/dev/null \
    || fail "second idempotent reconciliation failed"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "repeated claims changed the live backlog state"

  meta="$home/state/$id.meta"
  printf 'pr=%s\n' "$pr" >> "$meta"
  # Teardown closes a recorded GitHub PR only once the forge reads it merged.
  fm_fake_gh_axi_merged_pr "$case_dir/fakebin"
  out=$(run_teardown "$case_dir" "$id") \
    || fail "structural teardown failed: $out"
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "teardown left the backlog item outside Done"
  assert_grep "$pr" "$(backlog_of "$case_dir")" \
    "teardown closed the item without its recorded PR evidence"
  pass "dispatch and completion transition structurally with evidence"
}

test_refused_teardown_leaves_the_item_live() {
  local case_dir home id out rc=0
  id=fm-structural-refusal-b15
  case_dir=$(make_home structural-refusal "$id")
  home=$(home_of "$case_dir")
  add_item "$case_dir" "$id"
  out=$(run_ship_spawn "$case_dir" "$id") \
    || fail "refusal setup spawn failed: $out"

  printf '%s\n' unlanded > "$case_dir/wt/unlanded.txt"
  git -C "$case_dir/wt" add unlanded.txt
  git -C "$case_dir/wt" -c user.name=fmtest -c user.email=fmtest@example.invalid \
    commit -q -m "unlanded fixture work"
  out=$(run_teardown "$case_dir" "$id") || rc=$?

  [ "$rc" -ne 0 ] || fail "teardown accepted unlanded work"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "refused teardown changed the live backlog state"
  assert_present "$home/state/$id.meta" \
    "refused teardown removed the live task record"
  pass "refused teardown leaves the backlog item in flight"
}

test_environment_selected_adapter_is_not_forced_to_markdown() {
  local case_dir id out
  id=fm-env-adapter-b15
  case_dir=$(make_home env-adapter "$id")
  configure_env_backend_tasks_axi "$case_dir"

  out=$(TASKS_AXI_BACKEND=beads run_ship_spawn "$case_dir" "$id") \
    || fail "environment-selected adapter spawn failed: $out"
  [ "$(cat "$case_dir/env-backend-start")" = "start $id" ] \
    || fail "environment-selected adapter received legacy markdown arguments"
  pass "environment-selected adapters bypass the legacy markdown file override"
}

test_manual_backend_home_dispatches_and_completes_without_touching_the_backlog() {
  local case_dir id data data_resolved out
  id=atomic-manual-b12
  case_dir=$(make_home manual-backend "$id")
  printf '%s\n' manual > "$(home_of "$case_dir")/config/backlog-backend"
  pin_markdown_backend "$case_dir"
  data="$case_dir/manual-data"
  mv "$(home_of "$case_dir")/data" "$data"
  data_resolved=$(cd "$data" && pwd -P)
  make_tasks_axi_incompatible "$case_dir"
  # Deliberately no backlog item: on a manual home the operator owns the file,
  # so neither half of the lifecycle may hard-fail over its contents.
  out=$(FM_DATA_OVERRIDE="$data" run_ship_spawn "$case_dir" "$id") \
    || fail "manual-backend spawn failed: $out"
  assert_contains "$out" "spawned $id" "manual-backend spawn did not report success"

  out=$(FM_DATA_OVERRIDE="$data" run_teardown "$case_dir" "$id") \
    || fail "manual-backend teardown failed: $out"
  assert_contains "$out" "Update $data_resolved/backlog.md" \
    "manual-backend teardown did not name its configured backlog path"
  assert_absent "$(home_of "$case_dir")/state/$id.backlog-close" \
    "manual-backend teardown recorded a close it never owed"
  pass "a manual-backlog home dispatches and completes without a hard failure"
}

test_a_secondmate_home_keeps_its_own_books() {
  local case_dir id out
  id=atomic-mate-b13
  case_dir=$(make_home mate-own-books "$id")
  # The mate's home is a firstmate home in its own right; the invariant is
  # single-host, so its own dispatch and completion keep its own two records
  # paired with no parent involved.
  printf '%s\n' mate-h1 > "$(home_of "$case_dir")/.fm-secondmate-home"
  add_item "$case_dir" "$id"

  out=$(run_ship_spawn "$case_dir" "$id") || fail "mate-home spawn failed: $out"
  [ "$(row_state "$case_dir" "$id")" = in_flight ] \
    || fail "a mate's own dispatch left its item at $(row_state "$case_dir" "$id")"

  rm -f "$(home_of "$case_dir")/state/$id.meta"
  write_task_meta "$case_dir" "$id" ship local-only "spawn_gen=spawn-mate-close"
  out=$(run_teardown "$case_dir" "$id") || fail "mate-home teardown failed: $out"
  [ "$(row_state "$case_dir" "$id")" = "done" ] \
    || fail "a mate's own completion left its item at $(row_state "$case_dir" "$id")"
  pass "a secondmate home keeps its own books paired through dispatch and completion"
}

test_a_persistent_secondmate_is_never_a_backlog_item() {
  local case_dir id out mate
  id=atomic-mate-b14
  case_dir=$(make_home mate-not-an-item)
  mate="$case_dir/mate-home"
  mkdir -p "$mate/bin" "$mate/data"
  printf '# Firstmate\n' > "$mate/AGENTS.md"
  printf '%s\n' "$id" > "$mate/.fm-secondmate-home"
  printf 'charter for %s\n' "$id" > "$mate/data/charter.md"
  printf '%s\n' 'projects/' 'state/' 'data/' 'config/' '.no-mistakes/' > "$mate/.gitignore"
  git -C "$mate" init -q -b main

  # No backlog item exists for the mate, and none should be required: agents are
  # not work items. The dispatch must succeed anyway.
  out=$(run_spawn "$case_dir" "$id" "$mate" --secondmate) \
    || fail "secondmate spawn failed: $out"
  assert_contains "$out" "spawned $id" "secondmate spawn did not report success"
  assert_present "$(home_of "$case_dir")/state/$id.meta" "secondmate spawn published no record"
  pass "dispatching a persistent secondmate needs no backlog item"
}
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
test_interrupted_destructive_cleanup_leaves_a_recoverable_close
test_completion_refuses_a_close_target_symlinked_to_a_directory
test_completion_fails_when_its_close_marker_cannot_be_removed
test_recovery_retries_when_a_close_marker_cannot_be_removed
test_recovery_reports_an_owned_row_read_failure
test_orca_cleanup_recovery_never_transitions_the_backlog
test_recovery_marks_an_owned_record_in_flight
test_recovery_rejects_an_internal_worker_record_symlink
test_recovery_ignores_a_symlinked_worker_record
test_recovery_replays_a_close_an_interrupted_cleanup_left_open
test_recovery_replays_a_gerrit_close_with_its_change_url_as_a_note
test_recovery_backfills_a_recorded_link_on_an_already_done_item
test_recovery_preserves_a_close_when_the_backlog_cannot_be_read
test_recovery_retry_preserves_incomplete_cleanup_warning
test_recovery_finishes_a_close_for_the_same_meta_incarnation
test_recovery_preserves_a_close_for_ambiguous_incarnation_metadata
test_recovery_preserves_both_records_when_meta_removal_fails
test_recovery_preserves_a_close_beside_symlinked_metadata
test_recovery_rejects_a_marker_for_another_task_identity
test_recovery_rejects_a_foreign_data_directory
test_recovery_rejects_an_unterminated_unknown_field
test_recovery_rejects_lexical_data_traversal
test_recovery_rejects_raw_control_bytes
test_recovery_rejects_malformed_pr_urls
test_failed_close_replay_is_not_started_as_live_work
test_recovery_rejects_invalid_close_arguments
test_recovery_rejects_a_symlinked_close_marker
test_recovery_drops_a_close_for_a_newer_meta_incarnation
test_recovery_rejects_a_legacy_close_without_an_incarnation
test_bootstrap_rechecks_worker_record_boundary_after_locking
test_lifecycle_refuses_ancestor_symlinks_outside_home_roots
test_same_home_state_override_remains_supported
test_bootstrap_refuses_a_symlinked_state_directory_before_reconciliation
test_bootstrap_stops_when_data_disappears_before_reconciliation
test_bootstrap_addressing_exemptions_remain_nonfatal
test_recovery_leaves_a_captain_held_item_alone
test_no_backlog_teardown_refuses_a_symlinked_task_record_at_entry
test_teardown_rechecks_record_parent_after_lock_acquisition
test_teardown_refuses_a_symlinked_state_directory_at_entry
test_home_without_a_backlog_dispatches_and_completes
test_spawn_refuses_a_special_file_tasks_config
test_spawn_refuses_an_unsafe_tasks_config_before_exempting_a_missing_backlog
test_spawn_refuses_a_data_directory_symlinked_outside_the_home
test_configured_adapter_refuses_a_data_directory_outside_the_home
test_dispatch_and_completion_are_structural
test_refused_teardown_leaves_the_item_live
test_environment_selected_adapter_is_not_forced_to_markdown
test_manual_backend_home_dispatches_and_completes_without_touching_the_backlog
test_a_secondmate_home_keeps_its_own_books
test_a_persistent_secondmate_is_never_a_backlog_item
