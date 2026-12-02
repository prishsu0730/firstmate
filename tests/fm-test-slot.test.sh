#!/usr/bin/env bash
# Behavior tests for the machine-wide test slot of bin/fm-test-run.sh: runs that
# execute scripts wait in line, and the wait never counts against a script.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

make_slot_repo() {  # prints a fixture root holding the real runner
  local tmp repo
  tmp=$(fm_test_tmproot fm-test-slot)
  repo="$tmp/repo"
  mkdir -p "$repo/bin" "$repo/tests" "$tmp/mark"
  cp "$ROOT/bin/fm-test-run.sh" "$ROOT/bin/fm-timeout-lib.sh" "$repo/bin/"
  cp "$ROOT/tests/git-config-helpers.sh" "$repo/tests/"
  cat >"$repo/tests/hold.test.sh" <<'SH'
touch "$MARK/hold-started"
i=0
while [ ! -e "$MARK/release" ] && [ "$i" -lt 600 ]; do
  sleep 0.1
  i=$((i + 1))
done
echo "ok - holder finished"
SH
  cat >"$repo/tests/next.test.sh" <<'SH'
touch "$MARK/next-started"
echo "ok - next ran"
SH
  cat >"$repo/tests/nested.test.sh" <<'SH'
bin/fm-test-run.sh tests/next.test.sh
SH
  printf '%s\n' "$tmp"
}

slot_run() {  # <tmp> <runner args...>: a top-level run against a private slot
  local tmp=$1
  shift
  env -u FM_TEST_SLOT_HELD FM_TEST_SLOT_FILE="$tmp/slot" MARK="$tmp/mark" \
    "$tmp/repo/bin/fm-test-run.sh" "$@"
}

wait_for_file() {  # <path>
  local i=0
  while [ ! -e "$1" ]; do
    [ "$i" -lt 600 ] || fail "timed out waiting for $1"
    sleep 0.1
    i=$((i + 1))
  done
}

test_second_run_waits_and_the_wait_is_not_timed() {
  local tmp holder next rc
  tmp=$(make_slot_repo)
  slot_run "$tmp" tests/hold.test.sh >"$tmp/hold.out" 2>&1 &
  holder=$!
  wait_for_file "$tmp/mark/hold-started"
  slot_run "$tmp" --per-script-timeout-secs 5 tests/next.test.sh >"$tmp/next.out" 2>&1 &
  next=$!
  # Longer than the second run's per-script bound.
  sleep 7
  assert_absent "$tmp/mark/next-started" "a second run started while the slot was held"
  assert_grep 'waiting for the machine-wide test slot' "$tmp/next.out" "the wait is not announced"
  touch "$tmp/mark/release"
  wait "$holder" || fail "holding run failed: $(cat "$tmp/hold.out")"
  rc=0
  wait "$next" || rc=$?
  [ "$rc" -eq 0 ] || fail "the queued run failed with $rc: $(cat "$tmp/next.out")"
  assert_present "$tmp/mark/next-started" "the queued run never executed its script"
  pass "a second run waits for the slot and its wait is not timed"
}

test_killed_holder_frees_the_slot() {
  local tmp holder
  tmp=$(make_slot_repo)
  slot_run "$tmp" tests/hold.test.sh >"$tmp/hold.out" 2>&1 &
  holder=$!
  wait_for_file "$tmp/mark/hold-started"
  kill -9 "$holder"
  wait "$holder" 2>/dev/null
  slot_run "$tmp" tests/next.test.sh >"$tmp/next.out" 2>&1 \
    || fail "a run after a killed holder failed: $(cat "$tmp/next.out")"
  touch "$tmp/mark/release"
  pass "a killed run does not keep the slot"
}

test_nested_run_passes_through() {
  local tmp
  tmp=$(make_slot_repo)
  slot_run "$tmp" --per-script-timeout-secs 60 tests/nested.test.sh >"$tmp/out" 2>&1 \
    || fail "a runner started by a test blocked on its own slot: $(cat "$tmp/out")"
  assert_present "$tmp/mark/next-started" "the nested run never executed its script"
  pass "a runner started inside a run does not queue behind it"
}

test_second_run_waits_and_the_wait_is_not_timed
test_killed_holder_frees_the_slot
test_nested_run_passes_through
