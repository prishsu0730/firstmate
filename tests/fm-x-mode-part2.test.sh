#!/usr/bin/env bash
# Part 2 of the tests/fm-x-mode.test.sh cases; that file describes the subject.

# shellcheck source=tests/fm-x-mode-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-x-mode-helpers.sh"

test_bootstrap_activates_on_env_token() {
  local home out sum1 sum2 n
  home="$TMP_ROOT/boot-on"; mkdir -p "$home"
  printf 'FMX_PAIRING_TOKEN=tok-boot\n' > "$home/.env"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)
  assert_contains "$out" "FMX: X mode on" "bootstrap must announce X mode"
  assert_present "$home/state/x-watch.check.sh" "bootstrap must drop the check shim"
  [ -x "$home/state/x-watch.check.sh" ] || fail "the check shim must be executable"
  assert_grep "fm-x-poll.sh" "$home/state/x-watch.check.sh" "the shim must exec the poll script"
  assert_present "$home/config/x-mode.env" "bootstrap must drop the cadence config"
  assert_grep "export FM_CHECK_INTERVAL=30" "$home/config/x-mode.env" "cadence must be 30s"
  # Cadence inheritance: sourcing the config exports the 30s interval to a child,
  # exactly how fm-watch-arm.sh's forked watcher inherits it.
  local inherited
  # shellcheck source=/dev/null
  inherited=$( . "$home/config/x-mode.env" && bash -c 'echo "${FM_CHECK_INTERVAL:-300}"' )
  [ "$inherited" = "30" ] \
    || fail "sourcing the cadence config must export FM_CHECK_INTERVAL=30 to a child"
  # Idempotent: re-running changes nothing and does not duplicate the shim.
  sum1=$(cat "$home/state/x-watch.check.sh" "$home/config/x-mode.env" | shasum)
  FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" >/dev/null 2>&1
  sum2=$(cat "$home/state/x-watch.check.sh" "$home/config/x-mode.env" | shasum)
  [ "$sum1" = "$sum2" ] || fail "bootstrap X-mode setup must be idempotent"
  n=$(find "$home/state" -maxdepth 1 -name 'x-watch*' | wc -l | tr -d ' ')
  [ "$n" = "1" ] || fail "bootstrap must not duplicate the shim (found $n)"
  pass "bootstrap activates X mode from an .env token, idempotently"
}

test_bootstrap_relative_home_writes_absolute_poll_shim() {
  local root home out quoted_home
  root="$TMP_ROOT/boot-relative-home"
  mkdir -p "$root/home" "$root/cdpath/home"
  home=$(cd "$root/home" && pwd -P)
  printf 'FMX_PAIRING_TOKEN=tok-relative\n' > "$home/.env"
  out=$(
    cd "$root" || exit 1
    CDPATH="$root/cdpath" FM_HOME=home "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null
  )
  assert_contains "$out" "FMX: X mode on" "relative-home bootstrap must announce X mode"
  quoted_home=$(printf '%q' "$home")
  assert_grep "export FM_HOME=$quoted_home" "$home/state/x-watch.check.sh" \
    "relative FM_HOME leaked into the durable X-mode poll shim"
  pass "bootstrap ignores CDPATH when writing absolute FM_HOME into the durable X-mode poll shim"
}

test_bootstrap_reports_missing_x_dependency() {
  local home fakebin out tool tool_path
  home="$TMP_ROOT/boot-missing-x"; mkdir -p "$home"
  fakebin=$(fm_fakebin "$home")
  fm_fake_exit0 "$fakebin" tmux node no-mistakes chrome-devtools-axi curl
  fm_fake_version_tool "$fakebin" lavish-axi FM_FAKE_LAVISH_AXI_VERSION 0.1.80
  cat > "$fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' '0.1.29'
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/gh-axi"
  for tool in dirname grep tail; do
    tool_path=$(command -v "$tool") || fail "test host must provide $tool"
    ln -s "$tool_path" "$fakebin/$tool"
  done
  cat > "$fakebin/gh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = auth ] && [ "${2:-}" = status ]; then
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/gh"
  cat > "$fakebin/treehouse" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = get ] && [ "${2:-}" = --help ]; then
  printf '%s\n' 'Usage: treehouse get [--lease] [--lease-holder <holder>]'
  exit 0
fi
exit 0
SH
  chmod +x "$fakebin/treehouse"
  printf 'FMX_PAIRING_TOKEN=tok-missing\n' > "$home/.env"
  out=$(PATH="$fakebin" FM_HOME="$home" FM_ROOT_OVERRIDE="$home" \
    "$BASH" "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)
  assert_contains "$out" "MISSING: jq" "bootstrap must report missing jq when X mode is opted in"
  assert_not_contains "$out" "FMX: X mode on" "bootstrap must not announce X mode when a dependency is missing"
  assert_absent "$home/state/x-watch.check.sh" "missing jq must not arm the check shim"
  assert_absent "$home/config/x-mode.env" "missing jq must not write the cadence config"
  pass "bootstrap reports missing X-mode dependencies before arming"
}

test_bootstrap_does_not_announce_when_arm_fails() {
  local home out
  home="$TMP_ROOT/boot-arm-fail"; mkdir -p "$home"
  printf 'FMX_PAIRING_TOKEN=tok-boot\n' > "$home/.env"
  printf '%s\n' 'not a directory' > "$home/config"
  out=$(FM_HOME="$home" FM_CONFIG_OVERRIDE="$home/config" "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)
  assert_contains "$out" "FMX: X mode off - failed to arm relay poll shim or 30s cadence" \
    "bootstrap must report a failed X-mode activation"
  assert_not_contains "$out" "FMX: X mode on" \
    "bootstrap must not announce X mode when the shim or cadence was not armed"
  assert_absent "$home/state/x-watch.check.sh" "failed X-mode activation must not leave an armed shim"
  pass "bootstrap does not report X mode on when activation artifacts cannot be written"
}

test_bootstrap_does_not_follow_x_artifact_symlinks() {
  local home shim_target cadence_target out
  home="$TMP_ROOT/boot-linked-artifacts"
  mkdir -p "$home/state" "$home/config"
  printf 'FMX_PAIRING_TOKEN=tok-linked\n' > "$home/.env"
  shim_target="$home/external-shim"
  cadence_target="$home/external-cadence"
  printf 'external shim sentinel\n' > "$shim_target"
  printf 'external cadence sentinel\n' > "$cadence_target"
  chmod 0640 "$shim_target" "$cadence_target"
  ln -s "$shim_target" "$home/state/x-watch.check.sh"
  ln -s "$cadence_target" "$home/config/x-mode.env"

  out=$(FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" 2>"$home/bootstrap.err")

  assert_contains "$out" "FMX: X mode off - failed to arm relay poll shim or 30s cadence" \
    "bootstrap must reject linked X-mode destinations"
  assert_not_contains "$out" "FMX: X mode on" \
    "bootstrap must not announce X mode after rejecting linked destinations"
  [ "$(cat "$shim_target")" = 'external shim sentinel' ] \
    || fail "bootstrap changed the linked shim target"
  [ "$(cat "$cadence_target")" = 'external cadence sentinel' ] \
    || fail "bootstrap changed the linked cadence target"
  [ "$(path_mode "$shim_target")" = 640 ] \
    || fail "bootstrap changed the linked shim target mode"
  [ "$(path_mode "$cadence_target")" = 640 ] \
    || fail "bootstrap changed the linked cadence target mode"
  assert_absent "$home/state/x-watch.check.sh" "bootstrap must remove the rejected shim link"
  assert_absent "$home/config/x-mode.env" "bootstrap must remove the rejected cadence link"
  pass "bootstrap rejects linked X artifacts without touching their targets"
}

test_bootstrap_inert_without_token() {
  local home out
  # No .env at all.
  home="$TMP_ROOT/boot-off"; mkdir -p "$home"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)
  assert_not_contains "$out" "FMX:" "bootstrap must say nothing about X mode without a token"
  assert_absent "$home/state/x-watch.check.sh" "no token -> no check shim"
  assert_absent "$home/config/x-mode.env" "no token -> no cadence config"
  # .env present but token empty -> still off.
  home="$TMP_ROOT/boot-empty"; mkdir -p "$home"
  printf 'FMX_PAIRING_TOKEN=\n' > "$home/.env"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)
  assert_not_contains "$out" "FMX:" "an empty token must be treated as off"
  assert_absent "$home/state/x-watch.check.sh" "empty token -> no check shim"
  pass "bootstrap is inert without a non-empty .env token (non-X users unaffected)"
}

test_bootstrap_opt_out_cleanup() {
  local home out blind
  home="$TMP_ROOT/boot-optout"; mkdir -p "$home"
  # The remediation wording asserted below is the CLAUDE one, so detect_own has to
  # answer claude. A marker alone no longer pins that - a structural ancestor of a
  # different harness outranks it - so blind the ancestry walk too, or the harness
  # this suite was launched from picks the wording.
  blind=$(fm_fakebin "$TMP_ROOT/boot-optout-blind")
  fm_fake_blind_ancestry "$blind"
  # Opt in, artifacts appear.
  printf 'FMX_PAIRING_TOKEN=tok-out\n' > "$home/.env"
  FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" >/dev/null 2>&1
  assert_present "$home/state/x-watch.check.sh" "opt-in must create the shim"
  assert_present "$home/config/x-mode.env" "opt-in must create the cadence config"
  # Opt out: empty the token, re-run bootstrap -> artifacts removed + one off line.
  printf 'FMX_PAIRING_TOKEN=\n' > "$home/.env"
  out=$(PATH="$blind:$PATH" CLAUDECODE=1 FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)
  assert_contains "$out" "FMX: X mode off" "opt-out must announce X mode off when it removed artifacts"
  assert_contains "$out" "watcher supervision needs Stop-owned automatic recovery" "opt-out remediation must use neutral automatic-recovery guidance"
  assert_not_contains "$out" "is broken" "opt-out remediation claimed an unverified mechanism failure"
  assert_not_contains "$out" "bin/fm-watch-arm.sh --restart" "opt-out remediation must not hardcode a background-arm restart"
  assert_absent "$home/state/x-watch.check.sh" "opt-out must remove the shim"
  assert_absent "$home/config/x-mode.env" "opt-out must remove the cadence config"
  # Steady-state off: another run with nothing to remove is silent.
  out=$(FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)
  assert_not_contains "$out" "FMX:" "steady-state off must be silent"
  pass "bootstrap cleans up X artifacts on opt-out and is silent once off"
}

test_bootstrap_opt_out_reports_cleanup_failure() {
  local home fakebin out
  home="$TMP_ROOT/boot-optout-fail"; mkdir -p "$home"
  printf 'FMX_PAIRING_TOKEN=tok-out\n' > "$home/.env"
  FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" >/dev/null 2>&1
  assert_present "$home/state/x-watch.check.sh" "opt-in must create the shim before cleanup failure"
  assert_present "$home/config/x-mode.env" "opt-in must create the cadence config before cleanup failure"
  fakebin=$(fm_fakebin "$home")
  cat > "$fakebin/rm" <<'SH'
#!/usr/bin/env bash
exit 1
SH
  chmod +x "$fakebin/rm"
  printf 'FMX_PAIRING_TOKEN=\n' > "$home/.env"
  out=$(PATH="$fakebin:$PATH" FM_HOME="$home" "$ROOT/bin/fm-bootstrap.sh" 2>/dev/null)
  assert_contains "$out" "FMX: X mode off - failed to remove relay poll shim or 30s cadence" \
    "opt-out cleanup failure must be reported"
  assert_present "$home/state/x-watch.check.sh" "failed opt-out cleanup must leave the stale shim visible"
  assert_present "$home/config/x-mode.env" "failed opt-out cleanup must leave the stale cadence visible"
  pass "bootstrap reports failed X artifact cleanup on opt-out"
}

test_context_registry_prunes_expired_records() {
  local home dir fakebin keep preserved legacy malformed future out rc
  home="$TMP_ROOT/registry-retention"
  dir="$home/state/x-context"
  private_artifact_dir "$dir"
  keep="$dir/req-keep.json"
  preserved="$dir/req-iP49shRy-8ue4dtxEo87Yw.json"
  legacy="$dir/req-legacy.json"
  malformed="$dir/req-malformed.json"
  future="$dir/req-future.json"
  jq -cn '{request_id:"req-expired",platform:"x",reply_max_chars:"280",recorded_at:1699395199}' \
    > "$dir/req-expired.json"
  jq -cn '{request_id:"req-keep",platform:"discord",reply_max_chars:"1900",recorded_at:1699395200}' \
    > "$keep"
  jq -cn '{request_id:"req-iP49shRy-8ue4dtxEo87Yw",platform:"x",reply_max_chars:"280",recorded_at:1700000000}' \
    > "$preserved"
  jq -cn '{request_id:"req-legacy",platform:"discord",reply_max_chars:"1900"}' > "$legacy"
  printf '{not-json\n' > "$malformed"
  jq -cn '{request_id:"req-future",platform:"x",reply_max_chars:"280",recorded_at:"9999999999999999999"}' \
    > "$future"
  chmod 600 "$dir/"*.json
  touch -t 202001010000 "$legacy" "$malformed" "$future"
  out=$(FMX_NOW_OVERRIDE=1700000000 bash -c \
    '. "$1/bin/fm-x-lib.sh"; fmx_context_registry_get "$2" req-keep' _ "$ROOT" "$home/state")
  [ "$(printf '%s' "$out" | jq -r .platform)" = "discord" ] \
    || fail "a record exactly seven days old must remain usable"
  assert_absent "$dir/req-expired.json" "a registry record beyond seven days must be pruned"
  assert_present "$keep" "a registry record at the seven-day boundary must remain"
  assert_present "$preserved" "the preserved request must remain while it is within the follow-up window"
  assert_absent "$legacy" "an expired legacy record must be pruned using its file timestamp"
  assert_absent "$malformed" "an expired malformed record must be pruned using its file timestamp"
  assert_absent "$future" "an absurd future timestamp must fall back to bounded file age"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-retention\n' > "$home/.env"
  jq -cn '{request_id:"req-poll-expired",platform:"x",reply_max_chars:"280",recorded_at:1699395199}' \
    > "$dir/req-poll-expired.json"
  private_artifact_file "$dir/req-poll-expired.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=204 "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll retention sweep exit"
  [ -z "$out" ] || fail "a 204 poll retention sweep must stay silent (got: $out)"
  assert_absent "$dir/req-poll-expired.json" "a recurring empty poll must prune expired registry records"
  jq -cn '{request_id:"req-short-window",platform:"x",reply_max_chars:"280",recorded_at:1699999899}' \
    > "$dir/req-short-window.json"
  private_artifact_file "$dir/req-short-window.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    FMX_FOLLOWUP_MAX_AGE_SECS=100 FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=204 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "short retention window poll exit"
  assert_absent "$dir/req-short-window.json" "a smaller configured follow-up window must prune earlier"
  jq -cn '{request_id:"req-overlong-window",platform:"x",reply_max_chars:"280",recorded_at:1699395199}' \
    > "$dir/req-overlong-window.json"
  private_artifact_file "$dir/req-overlong-window.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    FMX_FOLLOWUP_MAX_AGE_SECS=999999999 FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=204 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "capped retention window poll exit"
  assert_absent "$dir/req-overlong-window.json" "a configured window must not extend retention past seven days"
  pass "context registry retention is bounded to the seven-day follow-up window"
}

test_context_registry_preserves_first_seen_timestamp() {
  local home fakebin out rc reg
  home="$TMP_ROOT/registry-first-seen"
  mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-first-seen\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 \
    FAKE_POLL_BODY='{"request_id":"req-repeat","platform":"x","reply_max_chars":280,"text":"q"}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "first registry poll exit"
  reg="$home/state/x-context/req-repeat.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000100 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 \
    FAKE_POLL_BODY='{"request_id":"req-repeat","platform":"x","reply_max_chars":280,"text":"q"}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "repeated registry poll exit"
  [ "$(jq -r .recorded_at "$reg")" = "1700000000" ] \
    || fail "repeated writes must preserve the request's first-seen timestamp"
  pass "context registry rewrites preserve the first-seen timestamp"
}

test_context_registry_retention_starts_on_successful_live_answer() {
  local home fakebin out rc reg
  home="$TMP_ROOT/registry-answer-window"
  mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-answer-window\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 \
    FAKE_POLL_BODY='{"request_id":"req-answer-window","platform":"discord","reply_max_chars":1900,"text":"q"}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "answer-window poll exit"
  reg="$home/state/x-context/req-answer-window.json"
  [ "$(jq -r .recorded_at "$reg")" = "1700000000" ] \
    || fail "the pending context must start at poll time"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000100 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 \
    FAKE_POLL_BODY='{"request_id":"req-answer-window","platform":"discord","reply_max_chars":1900,"text":"q"}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "repeated answer-window poll exit"
  [ "$(jq -r .recorded_at "$reg")" = "1700000000" ] \
    || fail "repeated polling must not move the pending context window"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000200 \
    FMX_RELAY_URL="https://relay.test" FAKE_ANSWER_CODE=500 \
    "$ROOT/bin/fm-x-reply.sh" req-answer-window "Working on it." 2>/dev/null); rc=$?
  [ "$rc" -ne 0 ] || fail "the failed answer fixture must fail"
  [ "$(jq -r .recorded_at "$reg")" = "1700000000" ] \
    || fail "a failed answer must not refresh context retention"
  out=$(FM_HOME="$home" FMX_NOW_OVERRIDE=1700000300 FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-answer-window "Working on it." 2>/dev/null); rc=$?
  expect_code 0 "$rc" "answer-window dry-run exit"
  [ "$(jq -r .recorded_at "$reg")" = "1700000000" ] \
    || fail "an answer dry-run must not refresh context retention"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700604900 \
    FMX_RELAY_URL="https://relay.test" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" req-answer-window "Working on it."); rc=$?
  expect_code 0 "$rc" "successful answer-window answer exit"
  [ "$(jq -r .recorded_at "$reg")" = "1700604900" ] \
    || fail "a late successful live initial answer must recreate and start the retained follow-up window"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700605000 \
    FMX_RELAY_URL="https://relay.test" FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" req-answer-window --followup "Still working."); rc=$?
  expect_code 0 "$rc" "answer-window follow-up exit"
  [ "$(jq -r .recorded_at "$reg")" = "1700604900" ] \
    || fail "a follow-up must not refresh context retention"
  pass "context retention starts only when a live initial answer succeeds"
}

# Regression case 1: a Discord follow-up >280 but < the Discord budget stays ONE
# message even after the inbox is deleted AND posted late by request_id.
test_regression_discord_followup_survives_inbox_cleanup() {
  local home fakebin out rc reply reg
  home="$TMP_ROOT/reg-discord-cleanup"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-rc\n' > "$home/.env"
  # 1. Poll a Discord mention: it stashes the inbox AND records the registry.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$(jq -cn '{request_id:"req-disc",platform:"discord",reply_max_chars:1900,text:"q"}')" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll exit"
  reg="$home/state/x-context/req-disc.json"
  assert_present "$reg" "poll recorded the per-request context"
  # 2. The acknowledgement drains the inbox file (fmx-respond step 2f).
  rm -f "$home/state/x-inbox/req-disc.json"
  # 3. The delayed milestone follow-up is posted DIRECTLY by request_id, with no
  #    task link at all - the exact path that regressed.
  reply=$(cat <<'TXT'
Aye captain, the sign-in redirect is patched and up for review. The fix restores the callback path that was dropping the return URL, adds a regression guard so it cannot silently break again, and keeps the existing session handling untouched. This message deliberately runs well past a single X tweet so it proves a Discord follow-up stays one message after the inbox is gone.
TXT
)
  [ "$(printf '%s' "$reply" | wc -m | tr -d '[:space:]')" -gt 280 ] \
    || fail "the regression reply must exceed the X 280-char budget to be meaningful"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-disc --followup - <<<"$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "delayed discord follow-up exit"
  [ "$out" = "req-disc" ] || fail "follow-up must echo the request_id (got: $out)"
  jq -e 'has("texts")|not' "$home/state/x-outbox/req-disc.json" >/dev/null \
    || fail "a >280 <2000 Discord follow-up must post as ONE message after inbox cleanup - NO (1/2) split"
  pass "a delayed Discord follow-up stays one message after inbox cleanup via the durable registry"
}

# Regression case 2: an X follow-up >280 still splits correctly (not broken).
test_regression_x_followup_still_splits_after_cleanup() {
  local home fakebin out rc reply
  home="$TMP_ROOT/reg-x-split"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-rx\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$(jq -cn '{request_id:"req-xs",tweet_id:"777",reply_max_chars:280,text:"q"}')" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll x exit"
  rm -f "$home/state/x-inbox/req-xs.json"
  reply="This X follow-up intentionally runs well beyond the default single-tweet budget so it still needs a numbered thread on X. It carries enough plain words to comfortably cross the two hundred and eighty character limit while staying easy to split at word boundaries, which proves the established X behavior is not broken by the Discord platform fix at all."
  [ "$(printf '%s' "$reply" | wc -m | tr -d '[:space:]')" -gt 280 ] \
    || fail "the X regression reply must exceed 280 chars to force a split"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-xs --followup - <<<"$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "delayed x follow-up exit"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-xs.json" >/dev/null \
    || fail "an X follow-up over 280 characters must still split into a numbered thread"
  [ "$(jq '.texts|map(length)|max' "$home/state/x-outbox/req-xs.json")" -le 280 ] \
    || fail "X follow-up chunks must stay within the X budget"
  pass "an X follow-up over 280 still splits correctly after inbox cleanup"
}

# Regression case 3: when the platform/budget cannot be authoritatively
# determined, a splitting follow-up is REFUSED (fail-safe) - never a silent X
# split, never a wrong-platform post.
test_regression_unresolved_followup_fails_safe() {
  local home fakebin log out rc reply err
  reply="Short follow-up."
  # (a) Dry-run, nothing resolvable, no relay reachable: refuse, no outbox.
  home="$TMP_ROOT/reg-failsafe-dry"; mkdir -p "$home"
  err="$home/err.txt"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-none --followup - <<<"$reply" 2>"$err"); rc=$?
  [ "$rc" -eq 8 ] || fail "any unresolved follow-up must exit 8 (fail-safe), got: $rc"
  [ -z "$out" ] || fail "a refused follow-up must echo nothing (got: $out)"
  assert_absent "$home/state/x-outbox/req-none.json" "a refused follow-up must record NO outbox preview"
  assert_grep "refusing follow-up" "$err" "the refusal must be reported plainly"
  # (b) Live, relay unavailable (404): refuse BEFORE any followup POST.
  home="$TMP_ROOT/reg-failsafe-live"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  err="$home/err.txt"
  printf 'FMX_PAIRING_TOKEN=tok-fs\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_REQCTX_CODE=404 \
    "$ROOT/bin/fm-x-reply.sh" req-live-none --followup - <<<"$reply" 2>"$err"); rc=$?
  [ "$rc" -eq 8 ] || fail "a live unresolved follow-up must exit 8 (fail-safe), got: $rc"
  assert_grep "url=https://relay.test/connector/request-context" "$log" \
    "the fail-safe must have TRIED the authoritative relay lookup first"
  assert_no_grep "url=https://relay.test/connector/followup" "$log" \
    "the fail-safe must refuse BEFORE any follow-up post - no wrong-platform post lands"
  assert_grep "relay did not supply" "$err" "the refusal must note the relay could not supply both values"
  pass "every unresolved follow-up is refused before posting"
}

# Requirement 1 (authoritative relay recovery): a live follow-up with only a
# registry platform recovers the missing explicit budget from the relay by
# request_id, so a Discord reply stays one message.
test_followup_partial_registry_uses_relay_budget_live() {
  local home fakebin log out rc reply data
  home="$TMP_ROOT/reg-relay-fallback"; private_artifact_dir "$home/state/x-context"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-rf\n' > "$home/.env"
  jq -cn '{request_id:"req-relay",platform:"discord",reply_max_chars:""}' \
    > "$home/state/x-context/req-relay.json"
  private_artifact_file "$home/state/x-context/req-relay.json"
  reply=$(cat <<'TXT'
Aye captain, that one is shipped and green. The change is landed, the regression guard is in place, and nothing else was disturbed along the way. This confirmation deliberately runs past a single X tweet so it proves the relay-recovered Discord budget keeps it one message.
TXT
)
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_REQCTX_CODE=200 FAKE_REQCTX_BODY='{"reply_max_chars":1900}' \
    FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" req-relay --followup - <<<"$reply"); rc=$?
  expect_code 0 "$rc" "live relay-fallback follow-up exit"
  [ "$out" = "req-relay" ] || fail "relay-fallback follow-up must echo the request_id (got: $out)"
  assert_grep "url=https://relay.test/connector/request-context" "$log" \
    "a live follow-up with partial local context must consult the relay for the missing budget"
  assert_grep "url=https://relay.test/connector/followup" "$log" "it must then post the follow-up"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  printf '%s' "$data" | jq -e 'has("texts")|not' >/dev/null \
    || fail "the relay-recovered Discord follow-up must post as ONE message, not a thread"
  pass "a partial registry platform combines with the relay's authoritative budget"
}

# Regression case 4: concurrent requests through one secondmate keep their own
# platform/budget - the per-request registry cannot be cross-overwritten the way a
# single x_request per task was.
test_regression_concurrent_requests_keep_own_platform() {
  local home fakebin out rc discord_reply x_reply
  home="$TMP_ROOT/reg-concurrent"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-cc\n' > "$home/.env"
  # Two concurrent public requests arrive (one Discord, one X) - as if routed
  # through ONE persistent secondmate whose single x_request slot would collide.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$(jq -cn '{request_id:"req-cd",platform:"discord",reply_max_chars:1900,text:"q"}')" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll concurrent discord exit"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$(jq -cn '{request_id:"req-cx",tweet_id:"888",reply_max_chars:280,text:"q"}')" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll concurrent x exit"
  # Each keeps its OWN context - neither overwrote the other.
  [ "$(jq -r .platform "$home/state/x-context/req-cd.json")" = "discord" ] \
    || fail "concurrent Discord request must keep its own platform"
  [ "$(jq -r .platform "$home/state/x-context/req-cx.json")" = "x" ] \
    || fail "concurrent X request must keep its own platform"
  # Both inboxes drained; each delayed follow-up recovers its own budget.
  rm -f "$home/state/x-inbox/req-cd.json" "$home/state/x-inbox/req-cx.json"
  discord_reply=$(cat <<'TXT'
The Discord one is done, captain - patched, guarded, and up for review. This reply is deliberately over a single X tweet to prove the Discord follow-up recovers its own one-message budget while a concurrent X request is in flight.
TXT
)
  x_reply="The X request is progressing on its own track, and this update deliberately runs well beyond the single-tweet budget on purpose, proving that the concurrent X follow-up still threads correctly at the X budget and did not inherit the larger Discord budget from the other in-flight request routed through the same secondmate."
  [ "$(printf '%s' "$x_reply" | wc -m | tr -d '[:space:]')" -gt 280 ] \
    || fail "the concurrent X reply must exceed 280 chars to force a split"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-cd --followup - <<<"$discord_reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "concurrent discord follow-up exit"
  jq -e 'has("texts")|not' "$home/state/x-outbox/req-cd.json" >/dev/null \
    || fail "the concurrent Discord follow-up must stay one message"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-cx --followup - <<<"$x_reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "concurrent x follow-up exit"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-cx.json" >/dev/null \
    || fail "the concurrent X follow-up must still split - it kept the X budget"
  pass "concurrent requests each recover their own platform/budget with no cross-overwrite"
}

test_dismiss_clears_context_registry() {
  local home out rc reg
  home="$TMP_ROOT/dismiss-clears-registry"; private_artifact_dir "$home/state/x-context"
  reg="$home/state/x-context/req-dis.json"
  jq -cn '{request_id:"req-dis",platform:"discord",reply_max_chars:""}' > "$reg"
  private_artifact_file "$reg"
  # A dismissed mention will never get a follow-up, so its context is dropped.
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-dismiss.sh" req-dis 2>/dev/null); rc=$?
  expect_code 0 "$rc" "dismiss registry-clear exit"
  [ "$out" = "req-dis" ] || fail "dismiss must still echo the request_id (got: $out)"
  assert_absent "$reg" "dismiss must clear the durable per-request context"
  pass "fm-x-dismiss clears the durable per-request context (a dismissed mention gets no follow-up)"
}

# --- fm-x-dismiss: drop a mention at the relay without replying ---------------

test_dismiss_success_posts_request_only() {
  local home fakebin log out rc data keys
  home="$TMP_ROOT/dismiss-ok"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-d\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_DISMISS_CODE=200 \
    "$ROOT/bin/fm-x-dismiss.sh" "req-9"); rc=$?
  expect_code 0 "$rc" "dismiss success exit"
  [ "$out" = "req-9" ] || fail "dismiss must echo only the request_id (got: $out)"
  assert_grep "url=https://relay.test/connector/dismiss" "$log" "dismiss must POST /connector/dismiss"
  assert_grep "method=POST" "$log" "dismiss must use POST"
  assert_grep "auth=Authorization: Bearer tok-d" "$log" "dismiss must send the bearer token"
  grep '^argv=' "$log" | grep -F 'tok-d' >/dev/null 2>&1 \
    && fail "dismiss must not expose the bearer token in curl argv"
  # The body must be exactly {request_id} - no text, no tweet id.
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  [ "$(printf '%s' "$data" | jq -r .request_id)" = "req-9" ] || fail "dismiss body request_id"
  keys=$(printf '%s' "$data" | jq -r 'keys|join(",")')
  [ "$keys" = "request_id" ] || fail "dismiss body must carry only request_id (got: $keys)"
  pass "fm-x-dismiss posts a request-bound dismiss and echoes only the request_id"
}

test_dismiss_dry_run_records_not_posts() {
  local home fakebin log out rc
  home="$TMP_ROOT/dismiss-dry"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-d\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_DRY_RUN=1 FAKE_CURL_LOG="$log" \
    "$ROOT/bin/fm-x-dismiss.sh" "req-1" 2>"$home/err"); rc=$?
  expect_code 0 "$rc" "dry-run dismiss exit"
  [ "$out" = "req-1" ] || fail "dry-run dismiss must still echo the request_id (got: $out)"
  # It must NOT have posted: the fake curl is never invoked, so no POST is logged.
  [ -f "$log" ] && grep -q "method=POST" "$log" && fail "dry-run dismiss must not POST to the relay"
  assert_present "$home/state/x-outbox/req-1.json" "dry-run dismiss must record the would-be body"
  [ "$(jq -r .request_id "$home/state/x-outbox/req-1.json")" = "req-1" ] \
    || fail "dismiss outbox record must hold the request_id"
  [ "$(jq -r '.endpoint' "$home/state/x-outbox/req-1.json")" = "dismiss" ] \
    || fail "dismiss dry-run preview must carry the endpoint marker"
  assert_grep "DRY RUN" "$home/err" "dry-run dismiss must surface a DRY RUN summary on stderr"
  assert_grep "/connector/dismiss" "$home/err" "dry-run dismiss summary must name the dismiss endpoint"
  pass "fm-x-dismiss dry-run records the would-be body and never posts"
}

test_dismiss_dry_run_needs_no_token() {
  local home out rc
  home="$TMP_ROOT/dismiss-dry-notoken"; mkdir -p "$home"
  # No token at all: dry-run still previews (it neither authenticates nor posts).
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-dismiss.sh" "req-2" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "dry-run no-token dismiss exit"
  [ "$out" = "req-2" ] || fail "dry-run dismiss without a token must still echo the request_id (got: $out)"
  assert_present "$home/state/x-outbox/req-2.json" "dry-run dismiss without a token must still record the preview"
  pass "fm-x-dismiss dry-run works without a token"
}

test_dismiss_dry_run_outbox_private_publication_rejects_unsafe_paths() {
  local home out rc err target

  home="$TMP_ROOT/dismiss-outbox-linked-dir"; mkdir -p "$home/state" "$home/external"
  err="$home/err.txt"
  ln -s "$home/external" "$home/state/x-outbox"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-dismiss.sh" req-x 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "dismiss dry-run must reject a linked outbox directory"
  [ -z "$out" ] || fail "rejected dismiss outbox must not echo the request_id (got: $out)"
  assert_grep "cannot write dry-run outbox" "$err" "dismiss dry-run must report the linked outbox write failure"
  assert_absent "$home/external/req-x.json" "dismiss dry-run must not write through a linked outbox directory"

  home="$TMP_ROOT/dismiss-outbox-linked-dest"; mkdir -p "$home/state/x-outbox"
  err="$home/err.txt"
  chmod 700 "$home/state/x-outbox"
  target="$home/external-target.json"
  printf 'external sentinel\n' > "$target"
  ln -s "$target" "$home/state/x-outbox/req-x.json"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-dismiss.sh" req-x 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "dismiss dry-run must reject a linked outbox destination"
  [ "$(cat "$target")" = "external sentinel" ] || fail "dismiss dry-run must not write through a linked outbox destination"
  [ -L "$home/state/x-outbox/req-x.json" ] || fail "dismiss dry-run must not replace a rejected linked destination"
  assert_no_private_artifact_temps "$home/state/x-outbox"

  home="$TMP_ROOT/dismiss-outbox-private-success"; mkdir -p "$home"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-dismiss.sh" req-x 2>/dev/null); rc=$?
  expect_code 0 "$rc" "dismiss private outbox success exit"
  [ "$out" = "req-x" ] || fail "dismiss dry-run must still echo the request_id after private publication (got: $out)"
  [ "$(path_mode "$home/state/x-outbox")" = 700 ] || fail "dismiss dry-run must create the outbox directory as private"
  [ "$(path_mode "$home/state/x-outbox/req-x.json")" = 600 ] || fail "dismiss dry-run must publish the outbox file as private"
  assert_no_private_artifact_temps "$home/state/x-outbox"
  pass "fm-x-dismiss dry-run publishes outbox records only through private guarded artifacts"
}

test_dismiss_non_2xx_fails() {
  local home fakebin out rc err
  home="$TMP_ROOT/dismiss-500"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  err="$home/err.txt"
  printf 'FMX_PAIRING_TOKEN=tok-d\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_DISMISS_CODE=500 \
    "$ROOT/bin/fm-x-dismiss.sh" "req-9" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "dismiss must exit non-zero on a non-2xx response"
  [ -z "$out" ] || fail "a failed dismiss must not echo the request_id (got: $out)"
  assert_grep "HTTP 500" "$err" "dismiss must report the failing status"
  pass "fm-x-dismiss exits non-zero on a non-2xx relay response"
}

test_dismiss_transport_failure_fails() {
  local home fakebin err out rc
  home="$TMP_ROOT/dismiss-transport"; mkdir -p "$home"
  fakebin=$(fm_fakebin "$home")
  # A curl that fails to reach the relay (non-zero exit, no HTTP code).
  cat > "$fakebin/curl" <<'SH'
#!/usr/bin/env bash
exit 7
SH
  chmod +x "$fakebin/curl"
  err="$home/err.txt"
  printf 'FMX_PAIRING_TOKEN=tok-d\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    "$ROOT/bin/fm-x-dismiss.sh" "req-9" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "dismiss must exit non-zero on a transport failure"
  [ -z "$out" ] || fail "a transport-failed dismiss must not echo the request_id (got: $out)"
  assert_grep "request to relay failed" "$err" "dismiss must report the transport failure"
  pass "fm-x-dismiss exits non-zero on a transport failure"
}

test_dismiss_unsafe_request_id_rejected() {
  local home err out rc
  home="$TMP_ROOT/dismiss-unsafe"; mkdir -p "$home"
  err="$home/err.txt"
  # Path-traversal-shaped id must be refused before it becomes an outbox filename.
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-dismiss.sh" "../evil" 2>"$err"); rc=$?
  expect_code 2 "$rc" "dismiss unsafe id exit"
  [ -z "$out" ] || fail "dismiss must not echo an unsafe request_id (got: $out)"
  assert_grep "unsafe request_id" "$err" "dismiss must reject an unsafe request_id"
  assert_absent "$home/state/../evil.json" "dismiss must not touch a path for an unsafe id"
  pass "fm-x-dismiss rejects an unsafe request_id (path-traversal guard)"
}

test_dismiss_usage_error() {
  local home rc
  home="$TMP_ROOT/dismiss-usage"; mkdir -p "$home"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-dismiss.sh" >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "dismiss missing-arg usage exit"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-dismiss.sh" req-1 extra >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "dismiss extra-arg usage exit"
  pass "fm-x-dismiss rejects missing or extra arguments with a usage error"
}

# A dash-leading request_id (e.g. a mistyped `--help`) must be refused as a
# usage error, not dismissed at the relay under that literal name.
test_dismiss_rejects_dash_leading_request_id() {
  local home out rc err
  home="$TMP_ROOT/dismiss-arg-guard"; mkdir -p "$home"
  err="$home/err.txt"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-dismiss.sh" --bogus 2>"$err"); rc=$?
  expect_code 2 "$rc" "dismiss dash-leading request_id exit"
  assert_grep "unknown option '--bogus'" "$err" "dismiss must name the unknown option it refused"
  [ -z "$out" ] || fail "a refused dismiss must not echo the request_id (got: $out)"
  assert_absent "$home/state/x-outbox" "a refused dismiss must never write a dry-run outbox"
  pass "fm-x-dismiss refuses a dash-leading request_id before recording anything"
}

# --- fm-x-link: task <-> X-request association in meta -----------------------

test_link_records_request_and_timestamp() {
  local home meta out rc
  home="$TMP_ROOT/link-ok"; mkdir -p "$home/state"
  meta="$home/state/fix-login-k3.meta"
  printf 'window=w\nworktree=/wt\nkind=ship\nmode=no-mistakes\nyolo=off\n' > "$meta"
  # No inbox and no relay reachable here: this test pins the request/timestamp
  # recording, not platform resolution, so fm-x-link's no-platform warning to
  # stderr is expected and dropped.
  out=$(FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    "$ROOT/bin/fm-x-link.sh" fix-login-k3 req-42 2>/dev/null); rc=$?
  expect_code 0 "$rc" "link exit"
  assert_grep "x_request=req-42" "$meta" "link must record the request_id"
  assert_grep "x_request_ts=1700000000" "$meta" "link must record the timestamp"
  assert_grep "x_followups=0" "$meta" "a fresh link must start the follow-up counter at 0"
  assert_grep "kind=ship" "$meta" "link must preserve other meta lines"
  assert_grep "yolo=off" "$meta" "link must preserve other meta lines"
  # Re-linking replaces the prior link rather than appending a duplicate.
  FM_HOME="$home" FMX_NOW_OVERRIDE=1700009999 "$ROOT/bin/fm-x-link.sh" fix-login-k3 req-99 >/dev/null 2>&1
  [ "$(grep -c '^x_request=' "$meta")" = "1" ] || fail "re-link must not duplicate x_request"
  [ "$(grep -c '^x_request_ts=' "$meta")" = "1" ] || fail "re-link must not duplicate x_request_ts"
  [ "$(grep -c '^x_followups=' "$meta")" = "1" ] || fail "re-link must not duplicate x_followups"
  assert_grep "x_request=req-99" "$meta" "re-link must replace the request_id"
  assert_grep "x_request_ts=1700009999" "$meta" "re-link must refresh the timestamp"
  assert_grep "x_followups=0" "$meta" "a plain re-link must reset the follow-up counter to 0"
  pass "fm-x-link records and refreshes the X-request link without disturbing meta"
}

test_link_records_discord_platform_for_followups() {
  local home meta out rc reply
  home="$TMP_ROOT/link-discord-platform"; private_artifact_dir "$home/state/x-inbox"
  meta="$home/state/fix-discord.meta"
  printf 'window=w\nworktree=/wt\nkind=ship\nmode=no-mistakes\nyolo=off\n' > "$meta"
  jq -cn '{request_id:"req-discord-follow",tweet_id:"discord:channel:message",reply_max_chars:1900,text:"question"}' \
    > "$home/state/x-inbox/req-discord-follow.json"
  private_artifact_file "$home/state/x-inbox/req-discord-follow.json"
  FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    "$ROOT/bin/fm-x-link.sh" fix-discord req-discord-follow >/dev/null; rc=$?
  expect_code 0 "$rc" "Discord link exit"
  assert_grep "x_platform=discord" "$meta" "link must record Discord platform context"
  assert_grep "x_reply_max_chars=1900" "$meta" "link must record the Discord split budget for follow-ups"
  rm -f "$home/state/x-inbox/req-discord-follow.json"
  reply=$(cat <<'TXT'
The follow-up is longer than an X tweet but should stay in one Discord message because the linked task meta recorded the platform before the inbox was drained.

```bash
printf '%s\n' "this fenced block should stay whole"
```

The final sentence confirms that the follow-up path did not fall back to the X budget after the inbox file disappeared.
TXT
)
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_NOW_OVERRIDE=1700003600 \
    "$ROOT/bin/fm-x-followup.sh" fix-discord - <<<"$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "Discord follow-up dry-run exit"
  [ "$out" = "req-discord-follow" ] || fail "Discord follow-up must echo the request_id (got: $out)"
  jq -e 'has("texts")|not' "$home/state/x-outbox/req-discord-follow.json" >/dev/null \
    || fail "Discord follow-up below its message budget must not split after inbox drain"
  pass "fm-x-link records Discord platform context so follow-ups keep the Discord budget"
}

# Regression (2026-07-10 incident): a ~470-char Discord follow-up posted as a
# (1/2)(2/2) thread because the link was recorded AFTER the ack reply drained the
# inbox file, so the platform was lost and the splitter defaulted to X's 280-char
# budget. The fix resolves the platform AUTHORITATIVELY from the relay by
# request_id, so this ordering no longer loses it: the follow-up posts as ONE
# message even though the inbox file is already gone at link time.
test_link_resolves_platform_by_request_id_after_inbox_cleanup() {
  local home fakebin log meta out rc reply
  home="$TMP_ROOT/link-relay-lookup"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  meta="$home/state/fix-after-cleanup.meta"
  printf 'window=w\nworktree=/wt\nkind=ship\nmode=no-mistakes\nyolo=off\n' > "$meta"
  printf 'FMX_PAIRING_TOKEN=tok-reqctx\n' > "$home/.env"
  # No inbox file at all: the ack reply already cleaned it up before the link.
  # The relay resolves the platform by request_id.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700000000 FAKE_CURL_LOG="$log" \
    FAKE_REQCTX_CODE=200 FAKE_REQCTX_BODY='{"platform":"discord","reply_max_chars":1900}' \
    "$ROOT/bin/fm-x-link.sh" fix-after-cleanup req-after-cleanup); rc=$?
  expect_code 0 "$rc" "link after inbox cleanup exit"
  assert_grep "url=https://relay.test/connector/request-context" "$log" \
    "link must resolve the platform authoritatively by request_id when the inbox is gone"
  grep '^data=' "$log" | tail -1 | sed 's/^data=//' | jq -e '.request_id == "req-after-cleanup"' >/dev/null \
    || fail "the relay lookup must send the request_id in the body"
  assert_grep "x_platform=discord" "$meta" "relay lookup must record the Discord platform after inbox cleanup"
  assert_grep "x_reply_max_chars=1900" "$meta" "relay lookup must record the Discord split budget after inbox cleanup"
  # The follow-up (still with the inbox gone) must post the ~470-char reply as ONE
  # Discord message, not an X-length thread.
  reply=$(cat <<'TXT'
Aye captain, the sign-in redirect is patched and the change is up for review. The fix restores the callback path that was dropping the return URL, adds a regression guard so it cannot silently break again, and keeps the existing session handling untouched. This message is deliberately longer than a single X tweet so the test proves a Discord follow-up stays in one message instead of splitting into a numbered thread.
TXT
)
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_NOW_OVERRIDE=1700003600 \
    "$ROOT/bin/fm-x-followup.sh" fix-after-cleanup - <<<"$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "Discord follow-up after relay lookup exit"
  [ "$out" = "req-after-cleanup" ] || fail "follow-up must echo the request_id (got: $out)"
  [ "$(printf '%s' "$reply" | wc -m | tr -d '[:space:]')" -gt 280 ] \
    || fail "the regression reply must exceed the X 280-char budget to be meaningful"
  jq -e 'has("texts")|not' "$home/state/x-outbox/req-after-cleanup.json" >/dev/null \
    || fail "a >280 <2000 Discord follow-up must post as ONE message even when linked after inbox cleanup"
  pass "fm-x-link resolves the platform by request_id so a post-cleanup link keeps the Discord budget"
}

# Criterion 2 loud-warning branch: when the inbox and relay cannot resolve both
# axes, the link is still recorded but fm-x-link warns loudly and every follow-up
# is refused.
test_link_warns_loudly_when_platform_unresolvable() {
  local home fakebin err meta out rc reply
  home="$TMP_ROOT/link-warn-unresolvable"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  err="$home/err.txt"
  meta="$home/state/fix-unresolvable.meta"
  printf 'window=w\nkind=ship\n' > "$meta"
  printf 'FMX_PAIRING_TOKEN=tok-unresolved\n' > "$home/.env"
  # No inbox, and the relay cannot resolve the request (404).
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700000000 FAKE_REQCTX_CODE=404 \
    "$ROOT/bin/fm-x-link.sh" fix-unresolvable req-unresolvable 2>"$err"); rc=$?
  expect_code 0 "$rc" "link with unresolvable platform still records the link"
  [ "$out" = "linked fix-unresolvable to X request req-unresolvable" ] \
    || fail "link must still succeed on stdout even when the platform is unknown (got: $out)"
  assert_grep "WARNING" "$err" "an unresolvable platform must warn loudly, never silently default to X"
  assert_grep "req-unresolvable" "$err" "the warning must name the request it could not resolve"
  assert_grep "x_request=req-unresolvable" "$meta" "the link itself must still be recorded"
  assert_no_grep "x_platform=" "$meta" "no platform must be recorded when none could be resolved"
  assert_no_grep "x_reply_max_chars=" "$meta" "no split budget must be recorded when none could be resolved"
  reply="Short follow-up."
  err="$home/fu-err.txt"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_NOW_OVERRIDE=1700003600 \
    "$ROOT/bin/fm-x-followup.sh" fix-unresolvable - <<<"$reply" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "an unresolvable follow-up must be held (non-zero), not posted"
  [ -z "$out" ] || fail "a held follow-up must not echo the request_id (got: $out)"
  assert_absent "$home/state/x-outbox/req-unresolvable.json" \
    "a refused follow-up must leave no outbox preview - nothing was posted or split"
  assert_grep "held" "$err" "the hold must be reported plainly for retry"
  assert_grep "x_request=req-unresolvable" "$meta" "a held follow-up must leave the link in place to retry"
  pass "fm-x-link warns loudly and the follow-up is held (not wrongly split) when the platform is unknown"
}

test_link_carry_count_and_ts_preserve_followup_binding() {
  local home meta rc
  home="$TMP_ROOT/link-carry"; mkdir -p "$home/state"
  meta="$home/state/successor-task.meta"
  printf 'window=w\nkind=ship\n' > "$meta"
  FM_HOME="$home" FMX_NOW_OVERRIDE=1700999999 \
    "$ROOT/bin/fm-x-link.sh" successor-task req-carry \
      --carry-count 2 --carry-ts 1700000000 --carry-platform x --carry-max 280 >/dev/null; rc=$?
  expect_code 0 "$rc" "link paired carry flags exit"
  assert_grep "x_request=req-carry" "$meta" "carried link must record the request_id"
  assert_grep "x_request_ts=1700000000" "$meta" "--carry-ts must preserve the original timestamp, not the current time"
  assert_grep "x_followups=2" "$meta" "--carry-count must seed the follow-up counter, not reset it"
  assert_grep "x_platform=x" "$meta" "--carry-platform must preserve the prior reply platform"
  assert_grep "x_reply_max_chars=280" "$meta" "--carry-max must preserve the prior split budget"
  pass "fm-x-link paired carry flags preserve a prior task's follow-up binding onto a successor"
}

test_link_recovery_relink_carries_discord_context_after_inbox_drain() {
  local home meta out rc reply
  home="$TMP_ROOT/link-carry-discord"; mkdir -p "$home/state"
  meta="$home/state/successor-discord.meta"
  printf 'window=w\nkind=ship\n' > "$meta"
  FM_HOME="$home" FMX_NOW_OVERRIDE=1700999999 \
    "$ROOT/bin/fm-x-link.sh" successor-discord req-discord-recovery \
      --carry-count 1 --carry-ts 1700000000 --carry-platform discord --carry-max 1900 >/dev/null; rc=$?
  expect_code 0 "$rc" "Discord recovery relink exit"
  assert_grep "x_platform=discord" "$meta" "Discord recovery relink must preserve the platform after inbox drain"
  assert_grep "x_reply_max_chars=1900" "$meta" "Discord recovery relink must preserve the split budget after inbox drain"
  reply=$(cat <<'TXT'
The recovered task is reporting back with enough text to exceed an X tweet, but it is still comfortably within the Discord budget carried over from the prior task.

```bash
printf '%s\n' "the code fence should not force an unnecessary Discord split"
```

The successor task must post this as one Discord follow-up even though the original inbox payload has already been drained.
TXT
)
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_NOW_OVERRIDE=1700003600 \
    "$ROOT/bin/fm-x-followup.sh" successor-discord - <<<"$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "Discord recovery follow-up dry-run exit"
  [ "$out" = "req-discord-recovery" ] || fail "Discord recovery follow-up must echo the request_id (got: $out)"
  jq -e 'has("texts")|not' "$home/state/x-outbox/req-discord-recovery.json" >/dev/null \
    || fail "Discord recovery follow-up below its message budget must not fall back to X splitting"
  assert_grep "x_followups=2" "$meta" "Discord recovery follow-up must increment the carried count"
  pass "fm-x-link recovery relink preserves Discord platform context after inbox drain"
}

test_link_carry_count_validation() {
  local home rc err
  home="$TMP_ROOT/link-carry-bad"; mkdir -p "$home/state"
  err="$home/err.txt"
  printf 'window=w\nkind=ship\n' > "$home/state/ok.meta"
  PATH="$BASE_PATH" FM_HOME="$home" \
    "$ROOT/bin/fm-x-link.sh" ok req-1 --carry-count abc >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "link --carry-count non-numeric exit"
  assert_grep "non-negative integer" "$err" "link must explain a bad --carry-count value"
  PATH="$BASE_PATH" FM_HOME="$home" \
    "$ROOT/bin/fm-x-link.sh" ok req-1 --carry-ts abc >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "link --carry-ts non-numeric exit"
  assert_grep "non-negative epoch integer" "$err" "link must explain a bad --carry-ts value"
  PATH="$BASE_PATH" FM_HOME="$home" \
    "$ROOT/bin/fm-x-link.sh" ok req-1 --carry-count >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "link --carry-count missing value exit"
  PATH="$BASE_PATH" FM_HOME="$home" \
    "$ROOT/bin/fm-x-link.sh" ok req-1 --carry-count 1 >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "link --carry-count without --carry-ts exit"
  assert_grep "--carry-count requires --carry-ts" "$err" "link must require --carry-ts when carrying count"
  PATH="$BASE_PATH" FM_HOME="$home" \
    "$ROOT/bin/fm-x-link.sh" ok req-1 --carry-ts 1700000000 >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "link --carry-ts without --carry-count exit"
  assert_grep "--carry-ts requires --carry-count" "$err" "link must require --carry-count when carrying timestamp"
  PATH="$BASE_PATH" FM_HOME="$home" \
    "$ROOT/bin/fm-x-link.sh" ok req-1 --carry-count 1 --carry-ts 1700000000 >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "link carry without reply context exit"
  assert_grep "relink requires carried reply context" "$err" "link must not silently drop reply context on relink"
  PATH="$BASE_PATH" FM_HOME="$home" \
    "$ROOT/bin/fm-x-link.sh" ok req-1 --carry-platform discord >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "link --carry-platform without paired carry flags exit"
  assert_grep "--carry-platform and --carry-max require --carry-count and --carry-ts" "$err" \
    "link must require the paired carry binding when carrying reply context"
  PATH="$BASE_PATH" FM_HOME="$home" \
    "$ROOT/bin/fm-x-link.sh" ok req-1 --carry-count 1 --carry-ts 1700000000 --carry-max 49 >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "link --carry-max below floor exit"
  assert_grep "--carry-max needs an integer of at least 50" "$err" "link must reject an unusable carried split budget"
  pass "fm-x-link rejects malformed or unpaired carry flags"
}

test_meta_rewrites_do_not_depend_on_tmpdir() {
  local home badtmp meta out rc
  home="$TMP_ROOT/link-local-tmp"; mkdir -p "$home/state"
  badtmp="$home/missing-tmp"
  meta="$home/state/fix-meta-k4.meta"
  printf 'window=w\nkind=ship\n' > "$meta"
  out=$(TMPDIR="$badtmp" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    "$ROOT/bin/fm-x-link.sh" fix-meta-k4 req-local 2>/dev/null); rc=$?
  expect_code 0 "$rc" "link with unusable TMPDIR exit"
  [ "$out" = "linked fix-meta-k4 to X request req-local" ] \
    || fail "link with unusable TMPDIR must still succeed (got: $out)"
  assert_grep "x_request=req-local" "$meta" "link must record request with an unusable TMPDIR"
  out=$(TMPDIR="$badtmp" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000001 FMX_FOLLOWUP_MAX_AGE_SECS=0 \
    "$ROOT/bin/fm-x-followup.sh" --check fix-meta-k4 2>/dev/null); rc=$?
  expect_code 1 "$rc" "expired check with unusable TMPDIR exit"
  [ -z "$out" ] || fail "expired check must stay silent (got: $out)"
  assert_no_grep "x_request=" "$meta" "clear must remove request with an unusable TMPDIR"
  assert_no_grep "x_followups=" "$meta" "clear must remove the follow-up counter with an unusable TMPDIR"
  assert_grep "kind=ship" "$meta" "clear must preserve other meta lines"
  pass "meta rewrites are independent of TMPDIR"
}

# The shared publisher must refuse a symlink at state/<id>.meta so Relay field
# rewrites cannot follow it and overwrite the target. Each helper is a real
# rewrite path: link, follow-up counter, and clear.
test_meta_helpers_refuse_a_symlinked_task_record() {
  local home meta target original rc leftover fakebin

  assert_symlink_untouched() {
    local why=$1
    [ -L "$meta" ] || fail "$why replaced or removed the symlink record"
    cmp -s "$target" "$original" \
      || fail "$why rewrote the symlink target in place"
    leftover=$(find "$home/state" -maxdepth 1 -name '.*.fm-x.*' -print 2>/dev/null || true)
    [ -z "$leftover" ] || fail "$why left a staging file after a refused publish: $leftover"
  }

  home="$TMP_ROOT/meta-symlink"
  mkdir -p "$home/state"
  meta="$home/state/sym-task.meta"
  target="$TMP_ROOT/meta-symlink-foreign.meta"
  original="$TMP_ROOT/meta-symlink-foreign.expected"

  printf '%s\n' 'window=w' 'kind=ship' 'mode=no-mistakes' 'yolo=off' > "$target"
  cp "$target" "$original"
  ln -s "$target" "$meta"
  FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    "$ROOT/bin/fm-x-link.sh" sym-task req-sym >/dev/null 2>&1; rc=$?
  [ "$rc" -ne 0 ] || fail "link through a symlink record should refuse"
  assert_no_grep "x_request=" "$target" "link wrote an X request through the symlink"
  assert_symlink_untouched "link"

  printf '%s\n' 'window=w' 'kind=ship' 'mode=no-mistakes' 'yolo=off' \
    'x_request=req-sym' 'x_request_ts=1700000000' 'x_followups=0' \
    'x_platform=x' 'x_reply_max_chars=280' > "$target"
  cp "$target" "$original"
  rm -f "$meta"
  ln -s "$target" "$meta"

  FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --clear sym-task >/dev/null 2>&1; rc=$?
  [ "$rc" -ne 0 ] || fail "clear through a symlink record should refuse"
  assert_grep "x_request=req-sym" "$target" "clear removed the X request through the symlink"
  assert_symlink_untouched "clear"

  rm -f "$meta" "$target"
  ln -s "$target" "$meta"
  FM_HOME="$home" STATE="$home/state" ROOT="$ROOT" META="$meta" bash -c '
    . "$ROOT/bin/fm-x-lib.sh"
    . "$ROOT/bin/fm-wake-lib.sh"
    fmx_meta_link_clear "$META"
  ' >/dev/null 2>&1; rc=$?
  [ "$rc" -ne 0 ] || fail "the clear helper should refuse a dangling symlink record"
  [ -L "$meta" ] || fail "the clear helper replaced or removed the dangling symlink record"
  [ ! -e "$target" ] || fail "the clear helper created the dangling symlink target"
  leftover=$(find "$home/state" -maxdepth 1 -name '.*.fm-x.*' -print 2>/dev/null || true)
  [ -z "$leftover" ] || fail "the clear helper left a staging file after refusing a dangling symlink: $leftover"

  printf '%s\n' 'window=w' 'kind=ship' 'mode=no-mistakes' 'yolo=off' \
    'x_request=req-sym' 'x_request_ts=1700000000' 'x_followups=0' \
    'x_platform=x' 'x_reply_max_chars=280' > "$target"
  cp "$target" "$original"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-sym\n' > "$home/.env"
  FM_HOME="$home" FMX_DRY_RUN=1 FMX_NOW_OVERRIDE=1700003600 PATH="$fakebin:$BASE_PATH" \
    "$ROOT/bin/fm-x-followup.sh" sym-task - <<<"milestone update" >/dev/null 2>&1; rc=$?
  [ "$rc" -ne 0 ] || fail "a follow-up through a symlink record should refuse"
  assert_absent "$home/state/x-outbox/req-sym.json" \
    "a refused symlink record still published a follow-up"
  assert_grep "x_followups=0" "$target" "a refused follow-up incremented the counter through the symlink"
  assert_symlink_untouched "follow-up"
  pass "x-lib meta helpers refuse a symlinked task record and leave its target untouched"
}

test_link_rejects_unsafe_and_missing() {
  local home rc
  home="$TMP_ROOT/link-bad"; mkdir -p "$home/state"
  printf 'kind=ship\n' > "$home/state/ok.meta"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-link.sh" "../evil" req-1 >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "link unsafe task id exit"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-link.sh" ok "../../etc/x" >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "link unsafe request_id exit"
  assert_absent "$home/state/../evil.meta" "link must not touch meta for an unsafe id"
  # Missing meta is a hard error, not a silent create.
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-link.sh" no-such req-1 >/dev/null 2>&1; rc=$?
  expect_code 1 "$rc" "link missing meta exit"
  assert_absent "$home/state/no-such.meta" "link must not create meta for a non-existent task"
  # Missing arguments are a usage error.
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-link.sh" ok >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "link missing arg exit"
  pass "fm-x-link rejects unsafe ids, missing meta, and missing arguments"
}

# A home with no secondmates at all learns nothing from the registry, so its
# missing-task error must stay the plain one instead of routing every typo at a
# mechanism that does not apply.
test_link_missing_task_without_secondmates_stays_plain() {
  local home err rc
  home="$TMP_ROOT/link-no-secondmates"; mkdir -p "$home/state" "$home/data"
  err="$TMP_ROOT/link-no-secondmates.err"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-link.sh" no-such req-1 >/dev/null 2>"$err"; rc=$?
  expect_code 1 "$rc" "plain missing-task exit"
  assert_grep "no such task: state/no-such.meta" "$err" "the plain missing-task error must still be reported"
  assert_no_grep "fm-public-followup.sh register" "$err" \
    "a home with no second mates must not be pointed at the promised-final path"
  pass "fm-x-link keeps the plain missing-task error when no second mate is registered"
}

# The link writes into THIS home's own state/<id>.meta, so it can never bind work
# that lives in a secondmate home. Refusing with a bare "no such task" left the
# public promise silently orphaned; the refusal must name the secondmate holding
# the task and the promised-final path that can actually bind it.
test_link_refuses_secondmate_routed_task_with_promised_final_pointer() {
  local main sub err out rc
  main="$TMP_ROOT/link-secondmate-main"; mkdir -p "$main/state" "$main/data"
  sub="$TMP_ROOT/link-secondmate-sub"; mkdir -p "$sub/state"
  printf 'sm-axi\n' > "$sub/.fm-secondmate-home"
  printf 'window=w\nworktree=/wt\nkind=ship\n' > "$sub/state/routed-k1.meta"
  printf '# Second mates\n\n- sm-axi - owns the axi domain (home: %s; scope: axi tooling; projects: axi; added 2026-01-01)\n' \
    "$sub" > "$main/data/secondmates.md"
  err="$TMP_ROOT/link-secondmate.err"
  out=$(PATH="$BASE_PATH" FM_HOME="$main" "$ROOT/bin/fm-x-link.sh" routed-k1 req-routed 2>"$err"); rc=$?
  expect_code 1 "$rc" "secondmate-routed link exit"
  [ -z "$out" ] || fail "a refused link must print no success line (got: $out)"
  assert_grep "sm-axi" "$err" "the refusal must name the second mate holding the task"
  assert_grep "--work-home secondmate:sm-axi" "$err" \
    "the refusal must name the exact promised-final binding for that second mate"
  assert_grep "fm-public-followup.sh register" "$err" \
    "the refusal must point at the promised-final registration command"
  assert_absent "$main/state/routed-k1.meta" "a refused link must not create a local record"
  assert_no_grep "x_request=" "$sub/state/routed-k1.meta" \
    "a refused link must not write into the second mate's task record"
  # The guardrail is scoped to the missing-record case: a task this home does own
  # still links normally with second mates registered.
  printf 'window=w\nworktree=/wt\nkind=ship\n' > "$main/state/local-k1.meta"
  out=$(PATH="$BASE_PATH" FM_HOME="$main" FMX_NOW_OVERRIDE=1700000000 \
    "$ROOT/bin/fm-x-link.sh" local-k1 req-local 2>/dev/null); rc=$?
  expect_code 0 "$rc" "local link exit with second mates registered"
  assert_grep "x_request=req-local" "$main/state/local-k1.meta" \
    "a local task must still link while second mates are registered"
  pass "fm-x-link refuses a second-mate-routed task and points at the promised-final path"
}

# A remote secondmate's home cannot be inspected from here, and neither can a
# task the parent never recorded, so the refusal degrades to naming the routing
# possibility and the mechanism rather than silently reporting a missing file.
test_link_missing_task_with_secondmates_points_at_promised_final() {
  local home err rc
  home="$TMP_ROOT/link-remote-secondmate"; mkdir -p "$home/state" "$home/data"
  printf '# Second mates\n\n- sm-far - owns the far domain (host: box; root: /srv/fm; home: /srv/fm/home; scope: far things; projects: far; added 2026-01-01)\n' \
    > "$home/data/secondmates.md"
  err="$TMP_ROOT/link-remote-secondmate.err"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-link.sh" unknown-k1 req-unknown >/dev/null 2>"$err"; rc=$?
  expect_code 1 "$rc" "unknown-task link exit with second mates registered"
  assert_grep "no such task: state/unknown-k1.meta" "$err" "the concrete missing record must still be reported"
  assert_grep "fm-public-followup.sh register" "$err" \
    "an unlocatable task in a home with second mates must be pointed at the promised-final path"
  assert_grep "--work-home secondmate:<id>" "$err" \
    "an unlocatable task must leave the second mate id for the caller to fill in"
  pass "fm-x-link points an unlocatable task at the promised-final path when second mates exist"
}

# --- fm-x-followup: detect, post up to 3 follow-ups, manage the link --------

mk_linked_task() { # <home> <id> <request_id> <link-epoch> [starting-count]
  local home=$1 id=$2 rid=$3 ts=$4 count=${5:-} meta
  mkdir -p "$home/state"
  meta="$home/state/$id.meta"
  printf 'window=w\nworktree=/wt\nkind=ship\nmode=no-mistakes\nyolo=off\n' > "$meta"
  FM_HOME="$home" FMX_NOW_OVERRIDE="$ts" "$ROOT/bin/fm-x-link.sh" "$id" "$rid" \
    --carry-count "${count:-0}" --carry-ts "$ts" --carry-platform x --carry-max 280 >/dev/null
}

test_followup_check_states() {
  local home out rc
  home="$TMP_ROOT/fu-check"; mkdir -p "$home/state"
  mk_linked_task "$home" task-a req-a 1700000000
  # Within window -> exit 0, prints the request_id.
  out=$(FM_HOME="$home" FMX_NOW_OVERRIDE=1700003600 \
    "$ROOT/bin/fm-x-followup.sh" --check task-a); rc=$?
  expect_code 0 "$rc" "check within-window exit"
  [ "$out" = "req-a" ] || fail "check within window must print the request_id (got: $out)"
  # Not linked -> exit 1, silent.
  printf 'kind=ship\n' > "$home/state/plain.meta"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --check plain 2>/dev/null); rc=$?
  expect_code 1 "$rc" "check not-linked exit"
  [ -z "$out" ] || fail "check on a non-linked task must be silent (got: $out)"
  # Missing meta -> exit 1, silent.
  out=$(FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --check nope 2>/dev/null); rc=$?
  expect_code 1 "$rc" "check missing-meta exit"
  pass "fm-x-followup --check reports postable / not-linked correctly"
}

test_followup_check_expired_prunes_link() {
  local home out rc meta
  home="$TMP_ROOT/fu-check-exp"; mkdir -p "$home/state"
  mk_linked_task "$home" task-e req-e 1700000000
  meta="$home/state/task-e.meta"
  # 8 days later: past the 7-day window -> exit 1, link pruned, other lines intact.
  out=$(FM_HOME="$home" FMX_NOW_OVERRIDE=$((1700000000 + 8*86400)) \
    "$ROOT/bin/fm-x-followup.sh" --check task-e 2>/dev/null); rc=$?
  expect_code 1 "$rc" "check expired exit"
  [ -z "$out" ] || fail "check on an expired link must be silent (got: $out)"
  assert_no_grep "x_request=" "$meta" "expired check must prune the link"
  assert_grep "kind=ship" "$meta" "expired check must preserve other meta lines"
  pass "fm-x-followup --check prunes a link past the 7-day window"
}

test_followup_check_cap_reached_prunes_link() {
  local home out rc meta
  home="$TMP_ROOT/fu-check-cap"; mkdir -p "$home/state"
  # Already at the cap (3 posted) even though well within the window.
  mk_linked_task "$home" task-cap req-cap 1700000000 3
  meta="$home/state/task-cap.meta"
  out=$(FM_HOME="$home" FMX_NOW_OVERRIDE=1700003600 \
    "$ROOT/bin/fm-x-followup.sh" --check task-cap 2>/dev/null); rc=$?
  expect_code 1 "$rc" "check cap-reached exit"
  [ -z "$out" ] || fail "check at the cap must be silent (got: $out)"
  assert_no_grep "x_request=" "$meta" "a cap-reached check must prune the link"
  assert_grep "kind=ship" "$meta" "cap-reached check must preserve other meta lines"
  pass "fm-x-followup --check prunes a link that already reached the follow-up cap"
}

test_followup_post_increments_counter_keeps_link() {
  local home fakebin log out rc meta data
  home="$TMP_ROOT/fu-post"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  mk_linked_task "$home" task-p req-p 1700000000
  meta="$home/state/task-p.meta"
  printf 'Done, captain - build has started.' > "$home/reply.txt"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700003600 FAKE_CURL_LOG="$log" FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-followup.sh" task-p --text-file "$home/reply.txt"); rc=$?
  expect_code 0 "$rc" "followup post exit"
  [ "$out" = "req-p" ] || fail "followup post must echo the request_id (got: $out)"
  assert_grep "url=https://relay.test/connector/followup" "$log" "post must hit the followup endpoint"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  [ "$(printf '%s' "$data" | jq -r .text)" = "Done, captain - build has started." ] \
    || fail "post must send the composed follow-up text"
  # One post under the cap must NOT clear the link - it increments the counter
  # so up to two more follow-ups can still land against the same binding.
  assert_grep "x_request=req-p" "$meta" "a post under the cap must keep the link"
  assert_grep "x_followups=1" "$meta" "a successful post must increment the follow-up counter"
  assert_grep "kind=ship" "$meta" "posting must preserve other meta lines"
  pass "fm-x-followup posts a follow-up, increments the counter, and keeps the link under the cap"
}

test_followup_post_final_clears_link_immediately() {
  local home fakebin out rc meta
  home="$TMP_ROOT/fu-post-final"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  mk_linked_task "$home" task-final req-final 1700000000
  meta="$home/state/task-final.meta"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700003600 FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-followup.sh" task-final --final - <<<"Shipped - all green."); rc=$?
  expect_code 0 "$rc" "followup --final post exit"
  [ "$out" = "req-final" ] || fail "followup --final post must echo the request_id (got: $out)"
  assert_no_grep "x_request=" "$meta" "--final must clear the link even with follow-ups remaining under the cap"
  assert_grep "kind=ship" "$meta" "clearing the link must preserve other meta lines"
  pass "fm-x-followup --final clears the link after one post regardless of the remaining count"
}

test_followup_post_cap_reached_clears_link() {
  local home fakebin out rc meta
  home="$TMP_ROOT/fu-post-cap"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  # Two follow-ups already posted; this third one reaches the cap.
  mk_linked_task "$home" task-cap3 req-cap3 1700000000 2
  meta="$home/state/task-cap3.meta"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700003600 FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-followup.sh" task-cap3 - <<<"Third and final update."); rc=$?
  expect_code 0 "$rc" "followup cap-reaching post exit"
  [ "$out" = "req-cap3" ] || fail "followup cap-reaching post must echo the request_id (got: $out)"
  assert_no_grep "x_request=" "$meta" "reaching the cap must clear the link even without --final"
  pass "fm-x-followup clears the link once the third follow-up reaches the cap"
}

test_followup_post_forwards_image_to_reply_client() {
  local home fakebin log out rc meta data img expected
  home="$TMP_ROOT/fu-post-image"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  img="$home/followup.png"
  make_sample_image "$img"
  expected=$(base64 < "$img" | tr -d '\n\r')
  printf 'FMX_PAIRING_TOKEN=tok-fu-img\n' > "$home/.env"
  mk_linked_task "$home" task-img req-img 1700000000
  meta="$home/state/task-img.meta"
  printf 'Done - generated image attached.' > "$home/reply.txt"
  # --final keeps this test focused on image forwarding, not counter bookkeeping.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700003600 FAKE_CURL_LOG="$log" FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-followup.sh" task-img --image "$img" --final --text-file "$home/reply.txt"); rc=$?
  expect_code 0 "$rc" "followup wrapper image post exit"
  [ "$out" = "req-img" ] || fail "followup wrapper image post must echo the request_id (got: $out)"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  [ "$(printf '%s' "$data" | jq -r '.image.media_type')" = "image/png" ] \
    || fail "followup wrapper must forward image media_type"
  [ "$(printf '%s' "$data" | jq -r '.image.data_base64')" = "$expected" ] \
    || fail "followup wrapper must forward image base64"
  assert_no_grep "x_request=" "$meta" "a --final image followup must clear the link"
  pass "fm-x-followup --image forwards the attachment through fm-x-reply --followup"
}

test_followup_post_failure_keeps_link() {
  local home fakebin out rc meta
  home="$TMP_ROOT/fu-post-fail"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  mk_linked_task "$home" task-f req-f 1700000000
  meta="$home/state/task-f.meta"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700003600 FAKE_FOLLOWUP_CODE=500 \
    "$ROOT/bin/fm-x-followup.sh" task-f - <<<"retry me" 2>/dev/null); rc=$?
  [ "$rc" -ne 0 ] || fail "a failed follow-up post must exit non-zero"
  [ -z "$out" ] || fail "a failed post must not echo the request_id (got: $out)"
  assert_grep "x_request=req-f" "$meta" "a failed post must leave the link for a retry"
  assert_grep "x_followups=0" "$meta" "a failed post must not increment the follow-up counter"
  pass "fm-x-followup keeps the link and counter when the post fails"
}

test_followup_post_record_failure_clears_link() {
  local home fakebin out rc meta err flag mvflag
  home="$TMP_ROOT/fu-post-record-fail"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  flag="$home/fail-followups-write"
  mvflag="$home/mv-failed-once"
  err="$home/err.txt"
  cat > "$fakebin/mv" <<'SH'
#!/usr/bin/env bash
if [ -n "${FAKE_MV_FAIL_AFTER_FLAG:-}" ] \
  && [ -f "$FAKE_MV_FAIL_AFTER_FLAG" ] \
  && [ -n "${FAKE_MV_FAILED_ONCE:-}" ] \
  && [ ! -f "$FAKE_MV_FAILED_ONCE" ]; then
  : > "$FAKE_MV_FAILED_ONCE"
  exit 2
fi
exec /bin/mv "$@"
SH
  chmod +x "$fakebin/mv"
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  mk_linked_task "$home" task-rf req-rf 1700000000
  meta="$home/state/task-rf.meta"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700003600 FAKE_FOLLOWUP_CODE=200 FAKE_CURL_TOUCH_AFTER_POST="$flag" \
    FAKE_MV_FAIL_AFTER_FLAG="$flag" FAKE_MV_FAILED_ONCE="$mvflag" \
    "$ROOT/bin/fm-x-followup.sh" task-rf - <<<"posted but local state write fails" 2>"$err"); rc=$?
  expect_code 0 "$rc" "followup post state-record failure exit"
  [ "$out" = "req-rf" ] || fail "posted followup with tombstoned state must echo the request_id (got: $out)"
  assert_no_grep "x_request=" "$meta" "a failed counter write must tombstone the link"
  assert_no_grep "x_followups=" "$meta" "a failed counter write must remove the stale counter"
  assert_grep "cleared the link to avoid duplicate follow-ups" "$err" "state-record failure must explain the tombstone"
  pass "fm-x-followup tombstones the link when a post-success counter write fails"
}

test_followup_post_relay_rejection_degrades_gracefully() {
  local home fakebin out rc meta err
  home="$TMP_ROOT/fu-post-409"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  err="$home/err.txt"
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  mk_linked_task "$home" task-409 req-409 1700000000
  meta="$home/state/task-409.meta"
  # The relay's own cap/window rejection (HTTP 409) must be treated exactly like
  # a locally-detected expiry - not a transient failure worth retrying - so an
  # old single-follow-up relay or an already-exhausted binding degrades
  # gracefully instead of leaving a link nothing will ever clear.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700003600 FAKE_FOLLOWUP_CODE=409 \
    "$ROOT/bin/fm-x-followup.sh" task-409 - <<<"rejected by relay" 2>"$err"); rc=$?
  expect_code 0 "$rc" "relay-rejected post exit"
  [ -z "$out" ] || fail "a relay-rejected post must echo nothing (got: $out)"
  assert_no_grep "x_request=" "$meta" "a relay rejection must clear the link"
  assert_grep "cap or window" "$err" "a relay rejection must explain itself distinctly from a generic failure"
  pass "fm-x-followup treats a relay cap/window rejection as an already-exhausted link, not a retry"
}

test_followup_post_expired_skips_and_clears() {
  local home fakebin out rc meta
  home="$TMP_ROOT/fu-post-exp"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  mk_linked_task "$home" task-x req-x 1700000000
  meta="$home/state/task-x.meta"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=$((1700000000 + 8*86400)) FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-followup.sh" task-x - <<<"too late" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "expired post exit"
  [ -z "$out" ] || fail "an expired post must post nothing and echo nothing (got: $out)"
  assert_no_grep "x_request=" "$meta" "an expired post must clear the link"
  assert_absent "$home/state/x-outbox/req-x.json" "an expired post must not record any reply"
  pass "fm-x-followup skips silently and clears the link past the 7-day window"
}

test_followup_post_not_linked_is_noop() {
  local home out rc
  home="$TMP_ROOT/fu-noop"; mkdir -p "$home/state"
  printf 'kind=ship\n' > "$home/state/plain.meta"
  out=$(FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" plain - <<<"nothing to do" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "not-linked post exit"
  [ -z "$out" ] || fail "a not-linked post must be a silent no-op (got: $out)"
  assert_absent "$home/state/x-outbox" "a not-linked post must not record a reply"
  pass "fm-x-followup is a no-op for a task with no X link"
}

test_followup_post_dry_run_increments_counter_keeps_link() {
  local home out rc meta
  home="$TMP_ROOT/fu-dry"; mkdir -p "$home/state"
  mk_linked_task "$home" task-d req-d 1700000000
  meta="$home/state/task-d.meta"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_NOW_OVERRIDE=1700003600 \
    "$ROOT/bin/fm-x-followup.sh" task-d - <<<"Shipped in dry run." 2>/dev/null); rc=$?
  expect_code 0 "$rc" "dry-run post exit"
  [ "$out" = "req-d" ] || fail "dry-run post must echo the request_id (got: $out)"
  assert_present "$home/state/x-outbox/req-d.json" "dry-run post must record the would-be follow-up"
  [ "$(jq -r '.endpoint' "$home/state/x-outbox/req-d.json")" = "followup" ] \
    || fail "dry-run post preview must carry the followup endpoint marker"
  # Dry-run must mutate the counter/link exactly as a live post would: keep the
  # link and increment the counter when under the cap and --final is absent.
  assert_grep "x_request=req-d" "$meta" "dry-run under the cap must keep the link just as a live post would"
  assert_grep "x_followups=1" "$meta" "dry-run must increment the follow-up counter just as a live post would"
  pass "fm-x-followup dry-run records the follow-up and increments the counter, keeping the link"
}

test_followup_post_dry_run_final_clears_link() {
  local home out rc meta
  home="$TMP_ROOT/fu-dry-final"; mkdir -p "$home/state"
  mk_linked_task "$home" task-df req-df 1700000000
  meta="$home/state/task-df.meta"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_NOW_OVERRIDE=1700003600 \
    "$ROOT/bin/fm-x-followup.sh" task-df --final - <<<"Shipped in dry run, for real this time." 2>/dev/null); rc=$?
  expect_code 0 "$rc" "dry-run --final post exit"
  [ "$out" = "req-df" ] || fail "dry-run --final post must echo the request_id (got: $out)"
  assert_no_grep "x_request=" "$meta" "dry-run --final must clear the link just as a live --final post would"
  pass "fm-x-followup dry-run --final clears the link just as a live post would"
}

test_followup_usage_errors() {
  local home rc err out
  home="$TMP_ROOT/fu-usage"; mkdir -p "$home/state"
  err="$home/err.txt"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup no-args exit"
  assert_grep "--image <path>" "$err" "followup usage must mention --image"
  assert_grep "--final" "$err" "followup usage must mention --final"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --check >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "followup --check no-id exit"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" some-task >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "followup post no-text-source exit"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --help); rc=$?
  expect_code 0 "$rc" "followup --help exit"
  assert_contains "$out" "--image <path>" "followup help must mention --image"
  assert_contains "$out" "threaded replies attach it to the opener tweet" \
    "followup help must document thread image placement"
  assert_contains "$out" "--final" "followup help must mention --final"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" "../evil" --text-file /dev/null >/dev/null 2>&1; rc=$?
  expect_code 2 "$rc" "followup unsafe-id exit"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" some-task --image >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup missing --image argument exit"
  assert_grep "missing --image path" "$err" "followup missing --image argument must explain the error"
  pass "fm-x-followup rejects malformed invocations"
}

# An unknown dash-leading argument (including a --help after the task id), a
# dash-leading task id, or more than one text source must be a usage error
# before the link is even read, so a refused call never posts or clears a link.
test_followup_rejects_flag_like_arguments() {
  local home fakebin log out rc err meta now id
  home="$TMP_ROOT/fu-arg-guard"; mkdir -p "$home/state"
  err="$home/err.txt"
  printf 'kind=ship\n' > "$home/state/plain.meta"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-followup.sh" plain --bogus - <<<"hi" 2>"$err"); rc=$?
  expect_code 2 "$rc" "followup unknown option exit"
  assert_grep "unknown option '--bogus'" "$err" "followup must name the unknown option it refused"
  [ -z "$out" ] || fail "a refused follow-up must not echo a request_id (got: $out)"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-followup.sh" --bogus - <<<"hi" 2>"$err"); rc=$?
  expect_code 2 "$rc" "followup dash-leading task id exit"

  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --check --bogus >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup --check dash-leading id exit"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --clear -x >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup --clear dash-leading id exit"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --clear plain extra >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup --clear extra argument exit"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" --clear plain --expect-request -x >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup --expect-request dash-leading value exit"

  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" plain --text-file --final >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup flag-swallowing --text-file value exit"
  assert_grep "missing --text-file path" "$err" "followup must refuse a dash-leading --text-file value"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" plain --image --final - <<<"hi" >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup flag-swallowing --image value exit"
  assert_grep "missing --image path" "$err" "followup must refuse a dash-leading --image value"

  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-followup.sh" plain --help >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup --help after task id exit"
  assert_grep "unknown option '--help'" "$err" "followup must refuse --help after the task id"

  # Surplus text sources are refused before the link is read: an unlinked task
  # must not report a no-op success, and a live or expired link must survive.
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-followup.sh" plain one two 2>"$err"); rc=$?
  expect_code 2 "$rc" "followup surplus positionals on an unlinked task exit"
  assert_grep "unexpected extra arguments" "$err" "followup must refuse extra positionals when unlinked"
  PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-followup.sh" plain --text-file /dev/null - <<<"hi" >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "followup two text sources exit"
  assert_grep "unexpected extra arguments" "$err" "followup must refuse two text sources"

  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  for id in task-g task-e; do
    mk_linked_task "$home" "$id" "req-$id" 1700000000
    meta="$home/state/$id.meta"
    if [ "$id" = task-g ]; then now=1700003600; else now=$((1700000000 + 8*86400)); fi
    out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 FMX_NOW_OVERRIDE=$now \
      FAKE_CURL_LOG="$log" \
      "$ROOT/bin/fm-x-followup.sh" "$id" one two 2>"$err"); rc=$?
    expect_code 2 "$rc" "followup surplus positionals on $id exit"
    assert_grep "unexpected extra arguments" "$err" "followup must refuse extra positionals on $id"
    [ -z "$out" ] || fail "a refused follow-up must not echo a request_id (got: $out)"
    assert_grep "x_request=req-$id" "$meta" "a refused follow-up must keep the $id link"
    assert_grep "x_followups=0" "$meta" "a refused follow-up must not change the $id counter"
  done
  assert_absent "$log" "a refused follow-up must never reach the relay"
  assert_absent "$home/state/x-outbox" "a refused follow-up must never write a dry-run outbox"
  pass "fm-x-followup refuses unknown options and surplus positionals without touching the link"
}
test_context_registry_prunes_expired_records
test_context_registry_preserves_first_seen_timestamp
test_context_registry_retention_starts_on_successful_live_answer
test_regression_discord_followup_survives_inbox_cleanup
test_regression_x_followup_still_splits_after_cleanup
test_regression_unresolved_followup_fails_safe
test_followup_partial_registry_uses_relay_budget_live
test_regression_concurrent_requests_keep_own_platform
test_dismiss_clears_context_registry
test_dismiss_success_posts_request_only
test_dismiss_dry_run_records_not_posts
test_dismiss_dry_run_needs_no_token
test_dismiss_dry_run_outbox_private_publication_rejects_unsafe_paths
test_dismiss_non_2xx_fails
test_dismiss_transport_failure_fails
test_dismiss_unsafe_request_id_rejected
test_dismiss_usage_error
test_dismiss_rejects_dash_leading_request_id
test_link_records_request_and_timestamp
test_link_records_discord_platform_for_followups
test_link_resolves_platform_by_request_id_after_inbox_cleanup
test_link_warns_loudly_when_platform_unresolvable
test_link_carry_count_and_ts_preserve_followup_binding
test_link_recovery_relink_carries_discord_context_after_inbox_drain
test_link_carry_count_validation
test_meta_rewrites_do_not_depend_on_tmpdir
test_meta_helpers_refuse_a_symlinked_task_record
test_link_rejects_unsafe_and_missing
test_link_missing_task_without_secondmates_stays_plain
test_link_refuses_secondmate_routed_task_with_promised_final_pointer
test_link_missing_task_with_secondmates_points_at_promised_final
test_followup_check_states
test_followup_check_expired_prunes_link
test_followup_check_cap_reached_prunes_link
test_followup_post_increments_counter_keeps_link
test_followup_post_final_clears_link_immediately
test_followup_post_cap_reached_clears_link
test_followup_post_forwards_image_to_reply_client
test_followup_post_failure_keeps_link
test_followup_post_record_failure_clears_link
test_followup_post_relay_rejection_degrades_gracefully
test_followup_post_expired_skips_and_clears
test_followup_post_not_linked_is_noop
test_followup_post_dry_run_increments_counter_keeps_link
test_followup_post_dry_run_final_clears_link
test_followup_usage_errors
test_followup_rejects_flag_like_arguments
test_bootstrap_activates_on_env_token
test_bootstrap_relative_home_writes_absolute_poll_shim
test_bootstrap_reports_missing_x_dependency
test_bootstrap_does_not_announce_when_arm_fails
test_bootstrap_does_not_follow_x_artifact_symlinks
test_bootstrap_inert_without_token
test_bootstrap_opt_out_cleanup
test_bootstrap_opt_out_reports_cleanup_failure
