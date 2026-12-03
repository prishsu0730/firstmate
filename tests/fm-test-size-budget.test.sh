#!/usr/bin/env bash
# No test script may define more than 80 test functions: one script is what the
# per-script timeout bounds and the CI shards pack. bin/fm-test-run.sh
# --check-size-budget owns the count; this suite drives it.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-test-size-budget)

write_script() {  # <path> <function-count>
  local i=1
  printf '#!/usr/bin/env bash\n' > "$1"
  while [ "$i" -le "$2" ]; do
    printf 'test_case_%s() { :; }\n' "$i" >> "$1"
    i=$((i + 1))
  done
}

test_a_script_at_the_limit_passes() {
  local dir="$TMP_ROOT/at-limit"
  mkdir -p "$dir"
  write_script "$dir/a.test.sh" 80
  printf 'helper() { :; }\n' >> "$dir/a.test.sh"
  write_script "$dir/helpers.sh" 81
  "$ROOT/bin/fm-test-run.sh" --check-size-budget "$dir" >/dev/null 2>&1 \
    || fail "80 test functions must pass"
  pass "a script with 80 test functions passes"
}

test_one_function_over_the_limit_fails_and_names_the_script() {
  local dir="$TMP_ROOT/over" out
  mkdir -p "$dir"
  write_script "$dir/big.test.sh" 80
  printf 'function test_extra {\n  :\n}\n' >> "$dir/big.test.sh"
  if out=$("$ROOT/bin/fm-test-run.sh" --check-size-budget "$dir" 2>&1); then
    fail "81 test functions must fail"
  fi
  assert_contains "$out" "big.test.sh defines 81 test functions" "failure must name the script"
  pass "81 test functions fail and name the script"
}

test_the_repository_test_scripts_are_within_budget() {
  local out
  out=$("$ROOT/bin/fm-test-run.sh" --check-size-budget "$ROOT/tests" 2>&1) \
    || fail "split the listed test scripts:
$out"
  pass "every repository test script is within the size budget"
}

test_a_script_at_the_limit_passes
test_one_function_over_the_limit_fails_and_names_the_script
test_the_repository_test_scripts_are_within_budget
