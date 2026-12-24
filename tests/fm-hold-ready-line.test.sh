#!/usr/bin/env bash
# One open question must not leave independent ready work unnamed: a successful
# hold and a teardown both name what `tasks-axi ready` offers.
set -u

# shellcheck source=tests/fm-teardown-helpers.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/fm-teardown-helpers.sh"

command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

CAPTAIN_HOLD="$ROOT/bin/fm-captain-hold.sh"

make_home() {  # <name>
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/data" "$home/state" "$home/config" "$home/fakebin"
  fm_test_tasks_toml "$home/.tasks.toml"
  printf '%s\n' '## In flight' '' '## Queued' '' '## Done' > "$home/data/backlog.md"
  fm_fake_exit0 "$home/fakebin" tmux treehouse no-mistakes gh gh-axi
  printf '%s\n' "$home"
}

add_row() {  # <home> <id> [tasks-axi add args...]
  local home=$1 id=$2
  shift 2
  (cd "$home" && tasks-axi add "$id" "title of $id" --repo demo "$@" >/dev/null) \
    || fail "fixture: could not add $id"
}

hold() {  # <home> <id>; sets HOLD_OUT HOLD_ERR HOLD_RC
  local home=$1
  HOLD_RC=0
  HOLD_OUT=$(PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" \
    "$CAPTAIN_HOLD" hold "$2" --reason "pick A or B" 2>"$home/hold.err") || HOLD_RC=$?
  HOLD_ERR=$(cat "$home/hold.err")
}

ready_line() {  # <text>
  printf '%s\n' "$1" | grep '^Ready now: ' || true
}

test_hold_names_only_independent_ready_work() {
  local home
  home=$(make_home names-ready)
  add_row "$home" open-question
  add_row "$home" free-story
  add_row "$home" waits-on-question --blocked-by open-question
  add_row "$home" other-question
  hold "$home" other-question
  hold "$home" open-question
  [ "$HOLD_RC" = 0 ] || fail "hold failed: $HOLD_ERR"
  [ "$HOLD_OUT" = open-question ] || fail "hold stdout changed: $HOLD_OUT"
  case "$(ready_line "$HOLD_ERR")" in
    'Ready now: free-story. '*) : ;;
    *) fail "hold did not name exactly the independent ready task: $HOLD_ERR" ;;
  esac
  pass "a hold names the independent ready task and nothing blocked or held"
}

test_hold_is_silent_with_nothing_ready() {
  local home
  home=$(make_home nothing-ready)
  add_row "$home" open-question
  add_row "$home" waits-on-question --blocked-by open-question
  hold "$home" open-question
  [ "$HOLD_RC" = 0 ] || fail "hold failed: $HOLD_ERR"
  [ -z "$(ready_line "$HOLD_ERR")" ] || fail "empty ready queue still printed: $HOLD_ERR"
  pass "a hold with nothing ready prints nothing"
}

test_long_ready_list_is_bounded() {
  local home n
  home=$(make_home many-ready)
  add_row "$home" open-question
  for n in 1 2 3 4 5 6 7; do add_row "$home" "story-$n"; done
  hold "$home" open-question
  case "$(ready_line "$HOLD_ERR")" in
    'Ready now: story-1, story-2, story-3, story-4, story-5 (+2 more). '*) : ;;
    *) fail "ready line is not bounded: $HOLD_ERR" ;;
  esac
  pass "a long ready list is cut to five ids and a count"
}

test_number_like_ids_are_named_and_counted() {
  local home id
  home=$(make_home number-like-ids)
  add_row "$home" open-question
  for id in 407 story-a 1e5 story-b 416 398 story-c; do add_row "$home" "$id"; done
  hold "$home" open-question
  [ "$HOLD_RC" = 0 ] || fail "hold failed: $HOLD_ERR"
  case "$(ready_line "$HOLD_ERR")" in
    'Ready now: 407, story-a, 1e5, story-b, 416 (+2 more). '*) : ;;
    *) fail "number-like ids were dropped, quoted, or miscounted: $HOLD_ERR" ;;
  esac
  pass "number-like ids are named without quotes and counted"
}

test_failed_ready_lookup_keeps_the_hold() {
  local home real
  home=$(make_home ready-fails)
  add_row "$home" open-question
  add_row "$home" free-story
  real=$(command -v tasks-axi)
  cat > "$home/fakebin/tasks-axi" <<SH
#!/usr/bin/env bash
[ "\${1:-}" != ready ] || exit 9
exec "$real" "\$@"
SH
  chmod +x "$home/fakebin/tasks-axi"
  hold "$home" open-question
  [ "$HOLD_RC" = 0 ] || fail "a failed ready lookup failed the hold: $HOLD_ERR"
  [ "$HOLD_OUT" = open-question ] || fail "hold stdout changed: $HOLD_OUT"
  (cd "$home" && tasks-axi show open-question) | grep -q 'held: yes' \
    || fail "a failed ready lookup undid the hold"
  [ -z "$(ready_line "$HOLD_ERR")" ] || fail "failed lookup still printed a ready line: $HOLD_ERR"
  pass "a failed ready lookup never fails or undoes the hold"
}

test_teardown_names_ready_work_when_the_place_frees() {
  local case_dir out
  case_dir=$(make_case frees-place)
  write_meta "$case_dir" no-mistakes ship
  printf '%s\n' 'pr=https://github.com/example/repo/pull/7' >> "$case_dir/state/task-x1.meta"
  fm_fake_gh_axi_merged_pr "$case_dir/fakebin"
  seed_backlog_in_flight "$case_dir"
  tasks-axi add free-story "independent story" --file "$case_dir/data/backlog.md" >/dev/null
  out=$(run_teardown "$case_dir") || fail "teardown failed: $out"
  [ "$(ready_line "$out" | grep -c '^Ready now: free-story\. ')" = 1 ] \
    || fail "teardown did not name the ready task once: $out"
  pass "teardown names the ready task at the moment the place frees"
}

test_hold_names_only_independent_ready_work
test_hold_is_silent_with_nothing_ready
test_long_ready_list_is_bounded
test_number_like_ids_are_named_and_counted
test_failed_ready_lookup_keeps_the_hold
test_teardown_names_ready_work_when_the_place_frees
