#!/usr/bin/env bash
# tests/fm-backend-herdr.test.sh - fake-herdr-CLI unit tests for the herdr
# session-provider adapter (bin/backends/herdr.sh), P2 of
# data/fm-backend-design-d7 (herdr-addendum.md). Mirrors tests/fm-backend.test.sh's
# fakebin/command-log convention, but herdr has no pre-refactor baseline to
# diff against (it is new in this task), so these are direct behavior
# assertions against a small, LOG-based, canned-response fake `herdr` + real
# `jq` (jq itself is a real required tool for this backend, not faked).
# The real-binary smoke test lives in tests/fm-backend-herdr-smoke.test.sh,
# gated on the herdr binary actually being installed.

# shellcheck source=tests/fm-backend-herdr-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-backend-herdr-helpers.sh"

# herdr_case <name> -> sets up FM_HERDR_LOG/FM_HERDR_RESPONSES/fb for one test,
# registers cleanup-free tmp dirs under TMP_ROOT.
herdr_env() {  # <name>
  local name=$1 dir
  dir="$TMP_ROOT/$name"
  mkdir -p "$dir/responses"
  : > "$dir/log"
  printf '%s\n%s\n' "$dir/log" "$dir/responses"
}

# --- version_check / tool_check ----------------------------------------------

test_version_check_accepts_current_protocol() {
  local dir log resp fb status
  dir="$TMP_ROOT/version-ok"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  printf '{"client":{"version":"0.7.1","channel":"stable","protocol":14}}\n' > "$resp/1.out"
  fb=$(make_herdr_fakebin "$dir")
  PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" FM_HERDR_SCRIPT_STATUS=1 \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_version_check' "$ROOT"
  status=$?
  expect_code 0 "$status" "version_check should accept protocol 14 (>= the verified minimum)"
  assert_contains "$(cat "$log")" $'\x1f''status'$'\x1f''--json' "version_check did not call herdr status --json"
  pass "fm_backend_herdr_version_check: accepts the current protocol (14)"
}

test_version_check_refuses_old_protocol() {
  local dir log resp fb out status
  dir="$TMP_ROOT/version-old"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  printf '{"client":{"version":"0.3.0","channel":"stable","protocol":5}}\n' > "$resp/1.out"
  fb=$(make_herdr_fakebin "$dir")
  out=$( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" FM_HERDR_SCRIPT_STATUS=1 \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_version_check' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "version_check should refuse protocol 5 (below min)"
  assert_contains "$out" "protocol 5" "version_check error did not name the rejected protocol"
  pass "fm_backend_herdr_version_check: refuses an old protocol loudly"
}

test_version_check_refuses_missing_herdr() {
  local dir out status
  dir="$TMP_ROOT/version-missing"; mkdir -p "$dir/empty-fakebin"
  # Hermetic PATH: the fakebin carries only bash (so the inner `bash -c`
  # still resolves) and no system dir, so a real herdr installed under
  # /usr/bin (or /bin -> usr/bin) cannot leak into this "not installed"
  # simulation. fm_backend_herdr_tool_check needs no external tool on this
  # path: `command -v` is a builtin and it short-circuits on herdr first.
  ln -sf "$(command -v bash)" "$dir/empty-fakebin/bash"
  out=$( PATH="$dir/empty-fakebin" \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_version_check' "$ROOT" 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "version_check should refuse when herdr is not installed"
  assert_contains "$out" "not installed" "version_check did not report herdr as missing"
  pass "fm_backend_herdr_version_check: refuses loudly when herdr is not installed"
}

# --- workspace_label: per-firstmate-HOME resolution (P3, herdr-sm-spaces-k4) -

test_workspace_label_primary_home_no_marker() {
  local home
  home="$TMP_ROOT/primary-home-no-marker"; mkdir -p "$home"
  out=$( FM_HOME="$home" bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_workspace_label' "$ROOT" )
  [ "$out" = "firstmate" ] || fail "a primary home (no .fm-secondmate-home marker) should resolve to label 'firstmate', got '$out'"
  pass "fm_backend_herdr_workspace_label: a primary home (no marker) resolves to 'firstmate'"
}

test_workspace_label_secondmate_home_uses_marker_id() {
  local home
  home="$TMP_ROOT/secondmate-home"; mkdir -p "$home"
  printf 'sshhip-h7\n' > "$home/.fm-secondmate-home"
  out=$( FM_HOME="$home" bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_workspace_label' "$ROOT" )
  [ "$out" = "2ndmate-sshhip-h7" ] || fail "a secondmate home should resolve to '2ndmate-<id>', got '$out'"
  pass "fm_backend_herdr_workspace_label: a secondmate home (.fm-secondmate-home) resolves to '2ndmate-<id>'"
}

test_workspace_label_secondmate_marker_trims_whitespace() {
  local home
  home="$TMP_ROOT/secondmate-home-ws"; mkdir -p "$home"
  printf '  sshhip-h7  \n\n' > "$home/.fm-secondmate-home"
  out=$( FM_HOME="$home" bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_workspace_label' "$ROOT" )
  [ "$out" = "2ndmate-sshhip-h7" ] || fail "the marker id should be trimmed of surrounding whitespace, got '$out'"
  pass "fm_backend_herdr_workspace_label: trims whitespace around the marker's secondmate id"
}

test_workspace_label_empty_marker_falls_back_to_primary() {
  local home
  home="$TMP_ROOT/secondmate-home-empty"; mkdir -p "$home"
  : > "$home/.fm-secondmate-home"
  out=$( FM_HOME="$home" bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_workspace_label' "$ROOT" )
  [ "$out" = "firstmate" ] || fail "an empty/unreadable marker should fall back to 'firstmate', got '$out'"
  pass "fm_backend_herdr_workspace_label: an empty marker file falls back to the primary label 'firstmate'"
}

test_workspace_label_different_secondmates_get_different_labels() {
  local home1 home2 out1 out2
  home1="$TMP_ROOT/secondmate-a"; mkdir -p "$home1"; printf 'alpha-a1\n' > "$home1/.fm-secondmate-home"
  home2="$TMP_ROOT/secondmate-b"; mkdir -p "$home2"; printf 'bravo-b2\n' > "$home2/.fm-secondmate-home"
  out1=$( FM_HOME="$home1" bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_workspace_label' "$ROOT" )
  out2=$( FM_HOME="$home2" bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_workspace_label' "$ROOT" )
  [ "$out1" = "2ndmate-alpha-a1" ] || fail "secondmate home1 label mismatch: $out1"
  [ "$out2" = "2ndmate-bravo-b2" ] || fail "secondmate home2 label mismatch: $out2"
  [ "$out1" != "$out2" ] || fail "two different secondmate homes must not collide on the same label"
  pass "fm_backend_herdr_workspace_label: two different secondmate homes get two different, non-colliding labels"
}

# --- fm_backend_herdr_cli: session targeting (2026-07-02 incident fix) -------

test_cli_helper_sets_env_and_appends_trailing_session_flag() {
  local dir log resp fb
  dir="$TMP_ROOT/cli-helper"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  fb=$(make_herdr_fakebin "$dir")
  PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_cli fmtest workspace list' "$ROOT"
  expect_code 0 $? "fm_backend_herdr_cli should succeed"
  assert_contains "$(cat "$log")" "HERDR_SESSION=fmtest"$'\x1f''workspace'$'\x1f''list' \
    "fm_backend_herdr_cli did not set the HERDR_SESSION env var"
  assert_contains "$(cat "$log")" $'\x1f''workspace'$'\x1f''list'$'\x1f''--session'$'\x1f''fmtest' \
    "fm_backend_herdr_cli did not append a trailing --session <name> flag (the fix for the env-var-alone routing bug)"
  pass "fm_backend_herdr_cli: sets HERDR_SESSION AND appends a trailing --session flag on every call"
}

# --- client selection: a stale client shadowing a compatible one -------------
#
# Two herdr clients on PATH is a real host shape (a self-updated ~/.local/bin
# copy next to a package-managed one), and the fixed remote-job PATH resolves
# ~/.local/bin first. A client older than the running server answers every
# command with error code protocol_mismatch (verified: herdr 0.8.2, protocol
# 20, against a 0.9.0 server, protocol 22), and until the adapter learned to
# step around it, a live remote secondmate read `unreadable`, every doorbell
# into it failed, and the relaunch that would repair it was refused.

# run_with_clients <dir> <path-dirs...> -- <bash -c body>: sources the adapter
# in a fresh shell whose PATH holds exactly the named client directories plus
# jq and the system tail, so no herdr from the runner's own PATH can leak in.
# Bodies are bash -c sources, so their single-quoted $ expansions are
# deliberate (SC2016).
# shellcheck disable=SC2016
run_with_clients() {  # <dir> <path> <body>
  local dir=$1 path=$2 body=$3
  FM_HERDR_PAIR_DIR="$dir" PATH="$path:$dir/tools:/usr/bin:/bin" \
    bash -c ". \"\$0/bin/backends/herdr.sh\"; $body" "$ROOT"
}

# The #4091 widening, and the boundary it is deliberately confined to.
#
# A recovery-grade read that cannot confirm the pane is `missing` only when the
# session's server is POSITIVELY stopped - absence for that whole session -
# and stays `unreadable` otherwise. The two signals are driven apart here on
# purpose: the SAME failed pane read is settled two ways by the server state
# alone, so the case cannot go quietly vacuous if one signal stops being read.
#
# The second half matters as much as the first: the widening must not reach the
# husk classifier under it, because that one licenses CLOSING panes.
test_recovery_grade_read_widens_only_at_its_own_boundary() {
  local dir log resp fb gone running husk

  herdr_state_with_server() {  # <dir-suffix> <server-running-json>
    local dir="$TMP_ROOT/recovery-widen-$1" resp log fb
    mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
    # 1: the pane read, failing in a way this parse cannot interpret.
    printf 'Error: socket unavailable\n' > "$resp/1.out"
    printf '1\n' > "$resp/1.exit"
    # 2: the server-state read that settles it.
    printf '{"client":{"protocol":22},"server":{"running":%s}}\n' "$2" > "$resp/2.out"
    fb=$(make_herdr_fakebin "$dir")
    PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" FM_HERDR_SCRIPT_STATUS=1 \
      bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_agent_state fmtest:w1:p2' "$ROOT"
  }

  gone=$(herdr_state_with_server gone false)
  running=$(herdr_state_with_server running true)
  [ "$gone" = missing ] \
    || fail "an uninterpretable pane read against a positively stopped server must read missing, got '$gone'"
  [ "$running" = unreadable ] \
    || fail "an uninterpretable pane read against a RUNNING server must stay unreadable, got '$running'"
  [ "$gone" != "$running" ] \
    || fail "the server-state signal is not being consulted: both verdicts are '$gone'"

  # An unreadable server state is not evidence of absence either.
  dir="$TMP_ROOT/recovery-widen-unknown"; mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
  printf 'Error: socket unavailable\n' > "$resp/1.out"; printf '1\n' > "$resp/1.exit"
  printf 'not json at all\n' > "$resp/2.out"; printf '1\n' > "$resp/2.exit"
  fb=$(make_herdr_fakebin "$dir")
  out=$(PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" FM_HERDR_SCRIPT_STATUS=1 \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_agent_state fmtest:w1:p2' "$ROOT")
  [ "$out" = unreadable ] \
    || fail "a server state that cannot itself be read must keep the conservative verdict, got '$out'"

  # The confinement: the husk classifier sees the SAME stopped-server read and
  # must still refuse, because it is what licenses closing a pane.
  dir="$TMP_ROOT/recovery-widen-husk"; mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
  printf 'Error: socket unavailable\n' > "$resp/1.out"; printf '1\n' > "$resp/1.exit"
  printf '{"client":{"protocol":22},"server":{"running":false}}\n' > "$resp/2.out"
  fb=$(make_herdr_fakebin "$dir")
  husk=$(PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" FM_HERDR_SCRIPT_STATUS=1 \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_pane_agent_state fmtest w1:p2; printf " "; fm_backend_herdr_tab_is_husk fmtest w1:p2 && printf husk || printf refused' "$ROOT")
  [ "$husk" = "unknown refused" ] \
    || fail "the stopped-server rule leaked into the husk classifier, which licenses closing panes: got '$husk'"
  pass "herdr recovery-grade read: a stopped server means missing there, and nowhere else"
}

# --- stale agent registration over a shell-only pane (issue #4115) -----------
#
# Herdr keeps a Pi registration (`agent get` -> agent=pi, agent_status=idle)
# after the Pi process has exited to a plain shell whenever a nested interactive
# shell sits under the pane's top shell (the `treehouse get` crew shape;
# reproduced on Herdr 0.9.0 - docs/verification/runtime-backends.md "Stale agent
# registration"). Trusting that registration alone classified the pane `live`,
# so every relaunch and recovery was refused forever. The classifier must now
# prove an agent at process level before reporting one, exactly as the tmux
# adapter does, and a registration with no live agent process is agent-free
# with an explicit reason.
#
# The fixture pairs a canned `pane process-info` body with REAL processes:
# the shell pid it names is a real process this test owns, so the descendant
# walk runs against the real operating-system process table.

stale_registration_case() {  # <dir-suffix> <agent_status> <process-info-body|-> [process-info-exit]
  local dir="$TMP_ROOT/stale-reg-$1" resp log fb n
  mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
  # The probe below classifies the same pane three times (pane state, the
  # recovery-grade read, the husk check), and the canned fake consumes
  # responses in call order, so the same three-call script is laid down for
  # each pass:
  for n in 0 3 6; do
    # +1: pane get -> the pane structurally exists
    printf '{"result":{"pane":{"pane_id":"w1:p2"}}}\n' > "$resp/$((n + 1)).out"
    # +2: agent get -> a registered agent with the given status
    printf '{"result":{"agent":{"agent":"pi","agent_status":"%s"}}}\n' "$2" > "$resp/$((n + 2)).out"
    # +3: pane process-info -> the pane's actual process view
    [ "$3" = - ] || printf '%s\n' "$3" > "$resp/$((n + 3)).out"
    [ -z "${4:-}" ] || printf '%s\n' "$4" > "$resp/$((n + 3)).exit"
  done
  fb=$(make_herdr_fakebin "$dir")
  PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    bash -c '. "$0/bin/backends/herdr.sh"
      printf "%s %s " "$(fm_backend_herdr_pane_agent_state fmtest w1:p2)" "$(fm_backend_herdr_agent_state fmtest:w1:p2)"
      fm_backend_herdr_tab_is_husk fmtest w1:p2 && printf husk || printf refused' "$ROOT"
}

shell_only_process_info() {  # <shell-pid>
  printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w1:p2","shell_pid":%s,"foreground_process_group_id":%s,"foreground_processes":[{"pid":%s,"name":"zsh","argv0":"zsh","argv":["-zsh"],"cmdline":"-zsh"}]}}}' "$1" "$1" "$1"
}

test_stale_registration_over_a_shell_only_pane_is_agent_free() {
  local sleep_bin shell_pid out
  sleep_bin=$(command -v sleep) || fail "sleep not found"
  # A real, childless process stands in for the pane's shell.
  "$sleep_bin" 300 &
  shell_pid=$!
  out=$(stale_registration_case shell-only idle "$(shell_only_process_info "$shell_pid")")
  kill "$shell_pid" 2>/dev/null || true
  [ "$out" = "stale-agent dead refused" ] \
    || fail "a registered idle agent over a shell-only pane must read stale-agent, recover as dead, and still refuse husk closing; got '$out'"
  pass "herdr stale registration: a shell-only pane with a lingering Pi record is agent-free with an explicit reason"
}

test_stale_registration_ignores_status_and_reads_the_process() {
  local sleep_bin shell_pid out status
  sleep_bin=$(command -v sleep) || fail "sleep not found"
  "$sleep_bin" 300 &
  shell_pid=$!
  for status in working 'done' blocked; do
    out=$(stale_registration_case "shell-only-$status" "$status" "$(shell_only_process_info "$shell_pid")")
    [ "$out" = "stale-agent dead refused" ] \
      || { kill "$shell_pid" 2>/dev/null; fail "a lingering '$status' record over a shell-only pane must still read stale-agent/dead, got '$out'"; }
  done
  kill "$shell_pid" 2>/dev/null || true
  pass "herdr stale registration: no registered status can outrank a shell-only process view"
}

test_registered_agent_with_a_live_foreground_process_stays_alive() {
  local out
  # The real Pi shape on Herdr 0.9.0: the kernel name is the interpreter and
  # only argv0 says pi.
  out=$(stale_registration_case live-pi idle \
    '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w1:p2","shell_pid":4242,"foreground_process_group_id":4243,"foreground_processes":[{"pid":4243,"name":"node","argv0":"pi","argv":["pi"],"cmdline":"pi"}]}}}')
  [ "$out" = "live alive refused" ] \
    || fail "a registered agent whose foreground process is Pi must stay live/alive, got '$out'"
  pass "herdr stale registration: a registered agent with a live Pi foreground process still reads alive"
}

# --- the bound agent session reference (relaunch session continuity) --------
#
# Herdr applies only reports carrying the session identity it bound to a pane,
# and that registration survives its agent process in the crew shape above. A
# worker relaunched with a FRESH session therefore reports into a pane that
# ignores it and reads idle while it works. bin/fm-spawn.sh hands the
# replacement the reference this read returns: the exact identity the
# endpoint's own runtime recorded, never a guess about which session looks
# recent. It must return that record and nothing else - a reference handed to
# `pi --session` is a launch input, so an unreadable, foreign-shaped, or
# non-resumable value degrades to the ordinary fresh launch.
pane_agent_session_ref_read() {  # <agent-get-body> [exit-status]
  local dir resp log fb
  dir=$(mktemp -d "$TMP_ROOT/session-ref.XXXXXX")
  mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
  printf '%s\n' "$1" > "$resp/1.out"
  [ -z "${2:-}" ] || printf '%s\n' "$2" > "$resp/1.exit"
  fb=$(make_herdr_fakebin "$dir")
  PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_pane_agent_session_ref fmtest w1:p2' "$ROOT"
}

test_pane_agent_session_ref_reports_a_resumable_reference_with_its_agent() {
  local out
  out=$(pane_agent_session_ref_read \
    '{"result":{"agent":{"agent":"pi","agent_status":"stale","agent_session":{"agent":"pi","kind":"path","source":"herdr:pi","value":"/home/u/.pi/agent/sessions/--wt--/2026-09-20T07-14-40-136Z_01a0bdaa.jsonl"}}}}')
  [ "$out" = $'pi\t/home/u/.pi/agent/sessions/--wt--/2026-09-20T07-14-40-136Z_01a0bdaa.jsonl' ] \
    || fail "an absolute path reference must be reported with its agent label, got '$out'"

  out=$(pane_agent_session_ref_read \
    '{"result":{"agent":{"agent":"pi","agent_session":{"agent":"pi","kind":"id","source":"herdr:pi","value":"01a0bdaa-c387-749d-966c-0dcd96a4b755"}}}}')
  [ "$out" = $'pi\t01a0bdaa-c387-749d-966c-0dcd96a4b755' ] \
    || fail "a bare session id must be reported as-is, got '$out'"
  pass "herdr pane agent session: a resumable reference is reported with the agent label that reported it"
}

test_pane_agent_session_ref_degrades_to_nothing_when_not_resumable() {
  local out body
  for body in \
    '{"error":{"code":"agent_not_found","message":"agent target w1:p2 not found"}}' \
    '{"result":{"agent":{"agent":"pi","agent_status":"idle"}}}' \
    '{"result":{"agent":{"agent":"pi","agent_session":{"agent":"pi","kind":"path","value":"relative/session.jsonl"}}}}' \
    '{"result":{"agent":{"agent":"pi","agent_session":{"agent":"pi","kind":"id","value":"not a token"}}}}' \
    '{"result":{"agent":{"agent":"pi","agent_session":{"agent":"pi","kind":"id","value":""}}}}' \
    '{"result":{"agent":{"agent":"pi","agent_session":{"agent":"pi","kind":"opaque","value":"whatever"}}}}' \
    'not json at all'; do
    out=$(pane_agent_session_ref_read "$body") \
      && fail "an unresumable registration must report nothing resumable, but the read succeeded for: $body"
    [ -z "$out" ] \
      || fail "an unresumable registration read must print nothing (got '$out') for: $body"
  done
  out=$(pane_agent_session_ref_read \
    '{"result":{"agent":{"agent":"pi","agent_session":{"agent":"pi","kind":"path","value":"/abs/session.jsonl"}}}}' 1)
  [ -z "$out" ] \
    || fail "a failed agent read must print nothing, got '$out'"
  pass "herdr pane agent session: anything unresumable degrades to a nonzero read with no output"
}

test_registered_agent_with_a_non_shell_foreground_process_stays_alive() {
  local out
  # A registered agent running a foreground tool in its own process group is
  # not a shell-only pane, so the registration keeps its authority.
  out=$(FM_BACKEND_HERDR_IDLE_SHELL_PROOF_POLLS=1 stale_registration_case live-tool working \
    '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w1:p2","shell_pid":4242,"foreground_process_group_id":4250,"foreground_processes":[{"pid":4250,"name":"git","argv0":"git","argv":["git","status"],"cmdline":"git status"}]}}}')
  [ "$out" = "live alive refused" ] \
    || fail "a registered agent with a non-shell foreground process must stay live/alive, got '$out'"
  pass "herdr stale registration: only a shell-only pane demotes a registration"
}

# settle_registration_case: one pane classification over a scripted sequence
# of `pane process-info` samples, so the settle window's resampling is
# observable in the fake CLI's call log.
settle_registration_case() {  # <dir-suffix> <polls> <process-info-body>...
  local dir="$TMP_ROOT/settle-reg-$1" polls=$2 resp log fb n
  shift 2
  mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
  printf '{"result":{"pane":{"pane_id":"w1:p2"}}}\n' > "$resp/1.out"
  printf '{"result":{"agent":{"agent":"pi","agent_status":"idle"}}}\n' > "$resp/2.out"
  n=3
  for body in "$@"; do
    printf '%s\n' "$body" > "$resp/$n.out"
    n=$((n + 1))
  done
  fb=$(make_herdr_fakebin "$dir")
  PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    FM_BACKEND_HERDR_IDLE_SHELL_PROOF_POLLS="$polls" \
    bash -c '. "$0/bin/backends/herdr.sh"
      printf "%s %s" "$(fm_backend_herdr_pane_agent_state fmtest w1:p2)" "$(grep -c "process-info" "$1")"' "$ROOT" "$log"
}

prompt_helper_process_info() {  # <shell-pid>
  printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w1:p2","shell_pid":%s,"foreground_process_group_id":%s,"foreground_processes":[{"pid":99998,"name":"starship","argv":["/usr/local/bin/starship","prompt","--continuation"]},{"pid":%s,"name":"zsh","argv0":"zsh","argv":["-zsh"],"cmdline":"-zsh"}]}}}' "$1" "$1" "$1"
}

test_transient_prompt_helper_settles_into_stale_agent() {
  local sleep_bin shell_pid out
  sleep_bin=$(command -v sleep) || fail "sleep not found"
  "$sleep_bin" 300 &
  shell_pid=$!
  # Sample 1: the shell is redrawing its prompt with starship beside it (the
  # real 0.7.5 shape); sample 2: the helper is gone and the shell is alone.
  out=$(settle_registration_case helper-settles 3 \
    "$(prompt_helper_process_info "$shell_pid")" "$(shell_only_process_info "$shell_pid")")
  kill "$shell_pid" 2>/dev/null || true
  [ "$out" = "stale-agent 2" ] \
    || fail "a transient prompt helper followed by a shell-only sample must settle into stale-agent after exactly two samples, got '$out'"
  pass "herdr stale registration: a transient prompt helper settles into stale-agent instead of reading live"
}

test_exhausted_settle_window_keeps_a_non_shell_foreground_live() {
  local sleep_bin shell_pid out
  sleep_bin=$(command -v sleep) || fail "sleep not found"
  "$sleep_bin" 300 &
  shell_pid=$!
  out=$(settle_registration_case helper-persists 2 \
    "$(prompt_helper_process_info "$shell_pid")" "$(prompt_helper_process_info "$shell_pid")" \
    "$(shell_only_process_info "$shell_pid")")
  kill "$shell_pid" 2>/dev/null || true
  [ "$out" = "live 2" ] \
    || fail "a foreground that never settles within the bound must stay live after exactly the bounded sample count, got '$out'"
  pass "herdr stale registration: an exhausted settle window still reads a non-shell foreground as live"
}

test_registered_agent_with_an_agent_descendant_outside_the_foreground_stays_alive() {
  local lab standin sleep_bin shell_pid out shell_verdict
  sleep_bin=$(command -v sleep) || fail "sleep not found"
  lab="$TMP_ROOT/stale-reg-descendant-bin"; mkdir -p "$lab"
  # A symlink to a real long-running stand-in so the kernel records `pi` as the
  # executable identity (tests/lib.sh fm_agent_standin owns why not host sleep).
  standin=$(fm_agent_standin "$TMP_ROOT/standin") || {
    echo "skip: no long-running stand-in survives a rename, so the agent-named descendant case cannot run"
    return 0
  }
  ln -sf "$standin" "$lab/pi"
  # A real shell whose child is that agent-named process, while the canned
  # foreground view shows only the shell (a suspended or backgrounded agent).
  sh -c "'$lab/pi' 300; :" &
  shell_pid=$!
  sleep 0.3
  out=$(stale_registration_case descendant idle "$(shell_only_process_info "$shell_pid")")
  pkill -P "$shell_pid" 2>/dev/null || true
  kill "$shell_pid" 2>/dev/null || true
  [ "$out" = "live alive refused" ] \
    || fail "a registered agent with a live agent-named descendant must stay live/alive, got '$out'"
  # The divergence itself: the identical canned foreground view reads
  # stale-agent for a childless shell, so the descendant walk is what carried
  # this verdict.
  "$sleep_bin" 300 &
  shell_pid=$!
  shell_verdict=$(stale_registration_case descendant-childless idle "$(shell_only_process_info "$shell_pid")")
  kill "$shell_pid" 2>/dev/null || true
  [ "$shell_verdict" = "stale-agent dead refused" ] \
    || fail "the childless control must read stale-agent so the descendant case is not vacuous, got '$shell_verdict'"
  pass "herdr stale registration: an agent process outside the foreground group still counts as alive"
}

test_agent_descendant_under_a_spaced_install_path_stays_alive() {
  local lab standin shell_pid out
  standin=$(fm_agent_standin "$TMP_ROOT/standin") || {
    echo "skip: no long-running stand-in survives a rename, so the spaced-path descendant case cannot run"
    return 0
  }
  # The executable path the process table reports contains a space (the macOS
  # `/Library/Application Support/...` shape), so a field-split read of the
  # process table sees only a fragment of the name.
  lab="$TMP_ROOT/stale-reg-spaced-bin/Application Support/Some Dir"; mkdir -p "$lab"
  ln -sf "$standin" "$lab/pi"
  sh -c "'$lab/pi' 300; :" &
  shell_pid=$!
  sleep 0.3
  out=$(stale_registration_case spaced-descendant idle "$(shell_only_process_info "$shell_pid")")
  pkill -P "$shell_pid" 2>/dev/null || true
  kill "$shell_pid" 2>/dev/null || true
  [ "$out" = "live alive refused" ] \
    || fail "an agent-named descendant under a spaced install path must stay live/alive, got '$out'"
  pass "herdr stale registration: the descendant walk reads a spaced executable path whole"
}

test_registered_agent_with_an_unreadable_process_view_is_unknown() {
  local out
  out=$(stale_registration_case unreadable-exit idle 'Error: socket unavailable' 1)
  [ "$out" = "unknown unreadable refused" ] \
    || fail "a failed process-info read must not demote OR trust the registration: expected unknown/unreadable, got '$out'"
  out=$(stale_registration_case unreadable-empty idle -)
  [ "$out" = "unknown unreadable refused" ] \
    || fail "an empty process-info read must read unknown/unreadable, got '$out'"
  out=$(stale_registration_case unreadable-mismatch idle \
    '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w9:p9","shell_pid":4242,"foreground_process_group_id":4242,"foreground_processes":[{"pid":4242,"name":"zsh","argv0":"zsh"}]}}}')
  [ "$out" = "unknown unreadable refused" ] \
    || fail "a process view for a different pane must read unknown/unreadable, got '$out'"
  out=$(stale_registration_case unreadable-no-foreground idle \
    '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w1:p2","shell_pid":4242,"foreground_process_group_id":4242,"foreground_processes":[]}}}')
  [ "$out" = "unknown unreadable refused" ] \
    || fail "an empty foreground list must read unknown/unreadable, got '$out'"
  pass "herdr stale registration: an unreadable process view refuses instead of guessing either way"
}

test_registered_agent_with_an_empty_foreground_over_a_real_shell_settles_via_descendant_walk() {
  local sleep_bin shell_pid out
  sleep_bin=$(command -v sleep) || fail "sleep not found"
  # A real, childless shell process stands in for the pane's shell, and the
  # foreground list is empty - the exec-to-shell handoff shape the flake fix
  # targets. Unlike unreadable-no-foreground above (a synthetic pid absent
  # from `ps`), this shell_pid is real, so the descendant walk can run to
  # completion and prove the empty array settles to stale-agent, not
  # unreadable.
  "$sleep_bin" 300 &
  shell_pid=$!
  out=$(stale_registration_case empty-foreground idle \
    "$(printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w1:p2","shell_pid":%s,"foreground_process_group_id":%s,"foreground_processes":[]}}}' "$shell_pid" "$shell_pid")")
  kill "$shell_pid" 2>/dev/null || true
  [ "$out" = "stale-agent dead refused" ] \
    || fail "an empty foreground list over a real childless shell must settle to stale-agent via the descendant walk, not unreadable, got '$out'"
  pass "herdr stale registration: an empty foreground list over a real shell is not unreadable, it settles via the descendant walk"
}

test_projection_reclaim_rollback_refuses_a_stale_registration() {
  local out
  out=$(bash -c '. "$0/bin/backends/herdr.sh"
    fm_backend_herdr_pane_agent_state() { printf stale-agent; }
    fm_backend_herdr_projection_close_pane_focus_preserving() { printf "CLOSED %s\n" "$2" >&2; exit 99; }
    fm_backend_herdr_projection_reclaim_rollback fmtest w1:p9; printf "rc=%s" "$?"' "$ROOT" 2>&1)
  [ "$out" = "rc=1" ] \
    || fail "reclaim rollback must refuse (never close) a pane with a stale registration, got '$out'"
  pass "herdr stale registration: presentation reclaim never closes a stale-registration pane"
}

test_busy_state_never_reports_a_shell_only_pane_busy() {
  local sleep_bin shell_pid dir resp log fb out
  sleep_bin=$(command -v sleep) || fail "sleep not found"
  "$sleep_bin" 300 &
  shell_pid=$!
  dir="$TMP_ROOT/busy-stale"; mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
  # 1: agent get -> a lingering working record; 2: process-info -> shell only
  printf '{"result":{"agent":{"agent":"pi","agent_status":"working"}}}\n' > "$resp/1.out"
  shell_only_process_info "$shell_pid" > "$resp/2.out"
  fb=$(make_herdr_fakebin "$dir")
  out=$(PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_busy_state fmtest:w1:p2' "$ROOT")
  kill "$shell_pid" 2>/dev/null || true
  [ "$out" = unknown ] \
    || fail "a working record over a shell-only pane must not read busy, got '$out'"
  assert_contains "$(cat "$log")" $'pane\x1fprocess-info' "busy_state did not verify the working record at process level"

  # The control: the same working record with a live Pi foreground reads busy.
  dir="$TMP_ROOT/busy-live"; mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
  printf '{"result":{"agent":{"agent":"pi","agent_status":"working"}}}\n' > "$resp/1.out"
  printf '{"result":{"type":"pane_process_info","process_info":{"pane_id":"w1:p2","shell_pid":4242,"foreground_process_group_id":4243,"foreground_processes":[{"pid":4243,"name":"node","argv0":"pi","argv":["pi"],"cmdline":"pi"}]}}}\n' > "$resp/2.out"
  fb=$(make_herdr_fakebin "$dir")
  out=$(PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_busy_state fmtest:w1:p2' "$ROOT")
  [ "$out" = busy ] || fail "a working record with a live Pi foreground must read busy, got '$out'"

  # An idle record needs no process read: idle is never trusted as busy anyway.
  dir="$TMP_ROOT/busy-idle"; mkdir -p "$dir/responses"; resp="$dir/responses"; log="$dir/log"; : > "$log"
  printf '{"result":{"agent":{"agent":"pi","agent_status":"idle"}}}\n' > "$resp/1.out"
  fb=$(make_herdr_fakebin "$dir")
  out=$(PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_busy_state fmtest:w1:p2' "$ROOT")
  [ "$out" = idle ] || fail "an idle record should read idle without a process read, got '$out'"
  assert_not_contains "$(cat "$log")" $'pane\x1fprocess-info' "busy_state ran a process read for an idle record"
  pass "herdr stale registration: busy_state proves a working record at process level before reporting busy"
}

test_agent_state_bypasses_a_stale_client_shadowing_a_compatible_one() {
  local dir out err
  dir="$TMP_ROOT/client-pair-bypass"; make_herdr_client_pair "$dir"
  out=$(run_with_clients "$dir" "$dir/stale:$dir/current" 'fm_backend_herdr_agent_state fm-remote:wCY:p2' 2>"$dir/stderr") \
    || fail "agent-state read with a shadowing stale client should not fail"
  err=$(cat "$dir/stderr")
  [ "$out" = alive ] || fail "a live remote pane behind a stale shadowing client should read alive, got: $out (stderr: $err)"
  assert_contains "$(cat "$dir/current.log")" "pane get wCY:p2" "the compatible client should have served the pane read"
  assert_contains "$(cat "$dir/current.log")" "agent get wCY:p2" "the compatible client should have served the agent read"
  [ -z "$err" ] || fail "a successful bypass must print nothing on stderr (callers merge stderr into parsed JSON), got: $err"
  pass "herdr client selection: a live pane behind a stale shadowing client reads alive"
}

# shellcheck disable=SC2016
test_cli_caches_the_selected_client_within_a_process() {
  local dir out
  dir="$TMP_ROOT/client-pair-cache"; make_herdr_client_pair "$dir"
  out=$(run_with_clients "$dir" "$dir/stale:$dir/current" \
    'fm_backend_herdr_cli fm-remote pane get wCY:p2 >/dev/null 2>&1
     fm_backend_herdr_cli fm-remote agent get wCY:p2 >/dev/null 2>&1
     printf "%s" "${FM_BACKEND_HERDR_BIN:-unset}"')
  [ "$out" = "$dir/current/herdr" ] \
    || fail "the compatible client should be selected and exported, got: $out"
  [ "$(grep -c 'pane get\|agent get' "$dir/stale.log")" -eq 1 ] \
    || fail "after selection the stale client must not be retried in the same process, got: $(cat "$dir/stale.log")"
  assert_contains "$(cat "$dir/current.log")" "agent get wCY:p2" "the second call should go straight to the selected client"
  pass "herdr client selection: one selected client is reused per process"
}

# shellcheck disable=SC2016
test_cli_scopes_the_selected_client_to_its_session() {
  local dir out
  dir="$TMP_ROOT/client-pair-cross-session"
  mkdir -p "$dir/stale" "$dir/current" "$dir/tools"
  ln -sf "$(command -v jq)" "$dir/tools/jq"
  cat > "$dir/stale/herdr" <<'SH'
#!/usr/bin/env bash
session=${!#}
printf '%s\n' "$*" >> "${FM_HERDR_PAIR_DIR:?}/stale.log"
if [ "${1:-} ${2:-}" = "status --json" ]; then
  if [ "$session" = fresh ]; then
    printf '{"client":{"version":"0.8.2","protocol":20},"server":{"running":false}}\n'
  elif [ -e "$FM_HERDR_PAIR_DIR/switched" ]; then
    printf '{"client":{"version":"0.8.2","protocol":20},"server":{"running":true,"protocol":20,"compatible":true}}\n'
  else
    printf '{"client":{"version":"0.8.2","protocol":20},"server":{"running":true,"protocol":22,"compatible":false}}\n'
  fi
elif [ "$session" = fresh ] && [ "${1:-}" = server ]; then
  printf 'path-default-server\n'
elif [ "$session" = modern ] && [ -e "$FM_HERDR_PAIR_DIR/switched" ]; then
  printf 'legacy\n'
else
  printf '{"error":{"code":"protocol_mismatch"}}\n' >&2
  exit 1
fi
SH
  cat > "$dir/current/herdr" <<'SH'
#!/usr/bin/env bash
session=${!#}
printf '%s\n' "$*" >> "${FM_HERDR_PAIR_DIR:?}/current.log"
if [ "${1:-} ${2:-}" = "status --json" ]; then
  if [ "$session" = fresh ]; then
    printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":false}}\n'
  elif [ -e "$FM_HERDR_PAIR_DIR/switched" ]; then
    printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":true,"protocol":20,"compatible":false}}\n'
  else
    printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":true,"protocol":22,"compatible":true}}\n'
  fi
elif [ "$session" = fresh ] && [ "${1:-}" = server ]; then
  printf 'selected-server\n'
elif [ "$session" = modern ] && [ ! -e "$FM_HERDR_PAIR_DIR/switched" ]; then
  printf 'modern\n'
else
  printf '{"error":{"code":"protocol_mismatch"}}\n' >&2
  exit 1
fi
SH
  chmod +x "$dir/stale/herdr" "$dir/current/herdr"
  out=$(run_with_clients "$dir" "$dir/stale:$dir/current" \
    'fm_backend_herdr_cli modern pane get w1:p1 > "$FM_HERDR_PAIR_DIR/modern.out" || exit 1
     fm_backend_herdr_cli fresh status --json > "$FM_HERDR_PAIR_DIR/fresh-status.out" || exit 1
     fm_backend_herdr_cli fresh server > "$FM_HERDR_PAIR_DIR/server.out" || exit 1
     touch "$FM_HERDR_PAIR_DIR/switched"
     fm_backend_herdr_cli modern pane get w1:p1 > "$FM_HERDR_PAIR_DIR/legacy.out" || exit 1
     printf "%s|%s|%s|%s|%s" "$(cat "$FM_HERDR_PAIR_DIR/modern.out")" "$(jq -r .server.running "$FM_HERDR_PAIR_DIR/fresh-status.out")" "$(cat "$FM_HERDR_PAIR_DIR/server.out")" "$(cat "$FM_HERDR_PAIR_DIR/legacy.out")" "${FM_BACKEND_HERDR_BIN:-PATH-default}"')
  [ "$out" = 'modern|false|path-default-server|legacy|PATH-default' ] \
    || fail "a selected client should stay scoped to its session while forced reselection still returns to the PATH default, got: $out"
  assert_contains "$(cat "$dir/stale.log")" 'server --session fresh' "a stopped second session should start with the PATH-default client"
  assert_not_contains "$(cat "$dir/current.log")" 'server --session fresh' "another session's selected client must not start the stopped session"
  [ "$(grep -c 'pane get w1:p1' "$dir/current.log")" -eq 2 ] \
    || fail "the selected client should be retried after its own server compatibility changes: $(cat "$dir/current.log")"
  assert_contains "$(cat "$dir/stale.log")" 'pane get w1:p1' "the changed session call should retry on the newly compatible PATH-default client"
  pass "herdr client selection: selected clients remain scoped to their session"
}

# shellcheck disable=SC2016
test_cli_unrelated_failure_never_triggers_reselection() {
  local dir out rc
  dir="$TMP_ROOT/client-pair-unrelated"; make_herdr_client_pair "$dir"
  # current first: its pane_not_found refusal is an ordinary business result,
  # so the stale client behind it must never be consulted or selected.
  out=$(run_with_clients "$dir" "$dir/current:$dir/stale" \
    'fm_backend_herdr_cli fm-remote pane get wZZ:p9 2>&1; rc=$?; printf "\nrc=%s bin=%s\n" "$rc" "${FM_BACKEND_HERDR_BIN:-unset}"'); rc=$?
  assert_contains "$out" 'pane_not_found' "the ordinary refusal must be replayed to the caller verbatim"
  assert_contains "$out" 'rc=1 bin=unset' "an unrelated failure must keep the exit status and select nothing"
  [ ! -e "$dir/stale.log" ] || fail "the shadowed client must not be consulted on an unrelated failure: $(cat "$dir/stale.log")"
  pass "herdr client selection: only protocol_mismatch triggers reselection; other failures pass through untouched"
}

# shellcheck disable=SC2016
test_cli_single_client_pays_no_selection_read() {
  local dir out
  dir="$TMP_ROOT/client-single"; make_herdr_client_pair "$dir"
  out=$(run_with_clients "$dir" "$dir/current" 'fm_backend_herdr_cli fm-remote pane get wCY:p2 >/dev/null; printf "%s" "${FM_BACKEND_HERDR_BIN:-unset}"')
  [ "$out" = unset ] || fail "a single healthy client must stay the PATH default, got: $out"
  [ "$(grep -c status "$dir/current.log")" -eq 0 ] \
    || fail "a healthy call must make no status read: $(cat "$dir/current.log")"
  pass "herdr client selection: the happy path makes no extra call"
}

test_client_status_reads_both_status_shapes() {
  local dir out
  dir="$TMP_ROOT/client-status-shapes"; mkdir -p "$dir/bin" "$dir/tools"
  ln -sf "$(command -v jq)" "$dir/tools/jq"
  # An older client that reports protocols but no .server.compatible field
  # (the pre-0.8 status shape) must be judged by protocol equality.
  cat > "$dir/bin/herdr" <<'SH'
#!/usr/bin/env bash
case "${FM_HERDR_STATUS_SHAPE:?}" in
  legacy-equal) printf '{"client":{"version":"0.7.5","protocol":16},"server":{"running":true,"protocol":16}}\n' ;;
  legacy-older) printf '{"client":{"version":"0.7.5","protocol":16},"server":{"running":true,"protocol":22}}\n' ;;
  no-protocol)  printf '{"client":{"version":"0.7.1"},"server":{"running":true}}\n' ;;
  stopped)      printf '{"client":{"version":"0.9.0","protocol":22},"server":{"running":false}}\n' ;;
esac
SH
  chmod +x "$dir/bin/herdr"
  for shape in legacy-equal legacy-older no-protocol stopped; do
    out=$(FM_HERDR_STATUS_SHAPE=$shape PATH="$dir/tools:/usr/bin:/bin" \
      bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_client_status "$1" fm-remote' "$ROOT" "$dir/bin/herdr")
    case "$shape" in
      legacy-equal) [ "$out" = 'true|true' ] || fail "legacy equal protocols should read compatible, got: $out" ;;
      legacy-older) [ "$out" = 'true|false' ] || fail "legacy older client should read incompatible, got: $out" ;;
      no-protocol)  [ "$out" = 'true|' ] || fail "a client reporting no protocol must read unknown, never false, got: $out" ;;
      stopped)      [ "$out" = 'false|' ] || fail "a stopped server must read not running, got: $out" ;;
    esac
  done
  pass "herdr client status: .server.compatible, legacy protocol equality, unknown, and stopped shapes all normalize"
}

# --- launcher_identity: the exact workspace a worker must be placed in -------
#
# Herdr injects HERDR_ENV/HERDR_PANE_ID/HERDR_SESSION/HERDR_SOCKET_PATH into
# every process it manages a pane for, so a firstmate or secondmate agent's own
# tool calls carry the identity of the workspace the captain is watching it in.
# Placement resolves from that identity because workspace labels are mutable and
# non-unique, and the globally focused workspace is unrelated to the launcher.
# The refusal cases matter as much as the resolution: a broken binding must stop
# the spawn, never quietly degrade back to picking a workspace by label.

test_launcher_identity_absent_without_a_herdr_pane() {
  local dir log resp fb status
  dir="$TMP_ROOT/launcher-none"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  fb=$(make_herdr_fakebin "$dir")
  ( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_launcher_identity fmtest' "$ROOT" )
  status=$?
  expect_code 2 "$status" "a process with no herdr pane must report 'no launcher to inherit' (2), not a refusal"
  [ ! -s "$log" ] || fail "resolving an absent launcher identity must not call herdr at all"$'\n'"$(cat "$log")"
  pass "fm_backend_herdr_launcher_identity: a firstmate not running inside herdr has no launcher workspace to inherit"
}

test_launcher_identity_absent_when_herdr_env_alone_is_set() {
  local dir log resp fb status
  dir="$TMP_ROOT/launcher-env-only"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  fb=$(make_herdr_fakebin "$dir")
  ( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" HERDR_ENV=1 \
    \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_launcher_identity fmtest' "$ROOT" )
  status=$?
  expect_code 2 "$status" "HERDR_ENV=1 alone is a backend-selection marker, not a parent binding"
  pass "fm_backend_herdr_launcher_identity: HERDR_ENV=1 without a pane id selects the backend but binds no parent"
}

test_launcher_identity_resolves_the_exact_pane_tab_and_workspace() {
  local dir log resp fb out
  dir="$TMP_ROOT/launcher-ok"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  printf '{"sessions":[{"name":"fmtest","running":true,"socket_path":"/tmp/fm-herdr-unit/fmtest.sock"}]}\n' > "$resp/1.out"
  printf '{"result":{"pane":{"pane_id":"w7:p3","tab_id":"w7:t3","workspace_id":"w7"}}}\n' > "$resp/2.out"
  printf '{"result":{"tab":{"tab_id":"w7:t3","workspace_id":"w7"}}}\n' > "$resp/3.out"
  printf '{"result":{"workspaces":[{"workspace_id":"w1","label":"firstmate"},{"workspace_id":"w7","label":"firstmate"}]}}\n' > "$resp/4.out"
  fb=$(make_herdr_fakebin "$dir")
  out=$( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    HERDR_ENV=1 HERDR_PANE_ID=w7:p3 HERDR_SESSION=fmtest HERDR_SOCKET_PATH=/tmp/fm-herdr-unit/fmtest.sock \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_launcher_identity fmtest || exit 1
      printf "%s|%s|%s" "$FM_BACKEND_HERDR_LAUNCHER_PANE_ID" "$FM_BACKEND_HERDR_LAUNCHER_TAB_ID" "$FM_BACKEND_HERDR_LAUNCHER_WORKSPACE_ID"' "$ROOT" )
  [ "$out" = 'w7:p3|w7:t3|w7' ] \
    || fail "launcher_identity should resolve the launcher's own pane, tab, and workspace, got '$out'"
  assert_contains "$(cat "$log")" $'\x1f''pane'$'\x1f''get'$'\x1f''w7:p3' "launcher_identity did not read its own pane"
  assert_contains "$(cat "$log")" $'\x1f''tab'$'\x1f''get'$'\x1f''w7:t3' "launcher_identity did not cross-check the owning tab"
  pass "fm_backend_herdr_launcher_identity: resolves the launcher's exact workspace even when a same-labeled workspace sorts first"
}

test_launcher_identity_refuses_a_pane_from_another_session_name() {
  local dir log resp fb out status
  dir="$TMP_ROOT/launcher-xsession"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  fb=$(make_herdr_fakebin "$dir")
  out=$( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    HERDR_ENV=1 HERDR_PANE_ID=w7:p3 HERDR_SESSION=someother \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_launcher_identity fmtest' "$ROOT" 2>&1 )
  status=$?
  expect_code 1 "$status" "a launcher pane naming another herdr session must refuse"
  assert_contains "$out" "cross-session parent identity" "the cross-session refusal did not explain itself"
  [ ! -s "$log" ] || fail "a cross-session launcher identity must be refused before any herdr call"
  pass "fm_backend_herdr_launcher_identity: refuses a launcher pane that names a different herdr session"
}

test_launcher_identity_refuses_a_missing_server_socket() {
  local dir log resp fb out status
  dir="$TMP_ROOT/launcher-no-socket"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  fb=$(make_herdr_fakebin "$dir")
  out=$( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    HERDR_ENV=1 HERDR_PANE_ID=w7:p3 HERDR_SESSION=fmtest \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_launcher_identity fmtest' "$ROOT" 2>&1 )
  status=$?
  expect_code 1 "$status" "a launcher pane without an injected server socket must refuse"
  assert_contains "$out" "no injected socket identity" "the missing-socket refusal did not explain itself"
  [ ! -s "$log" ] || fail "a missing-socket launcher identity must be refused before any herdr call"
  pass "fm_backend_herdr_launcher_identity: refuses a claimed pane without exact server identity"
}

test_launcher_identity_refuses_a_pane_from_another_server_socket() {
  local dir log resp fb out status
  dir="$TMP_ROOT/launcher-xsocket"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  # 1: session list --json, resolving THIS session's own socket.
  printf '{"sessions":[{"name":"fmtest","running":true,"socket_path":"/tmp/fm-herdr-unit/fmtest.sock"}]}\n' > "$resp/1.out"
  fb=$(make_herdr_fakebin "$dir")
  out=$( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    HERDR_ENV=1 HERDR_PANE_ID=w7:p3 HERDR_SESSION=fmtest HERDR_SOCKET_PATH=/tmp/fm-herdr-unit/other.sock \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_launcher_identity fmtest' "$ROOT" 2>&1 )
  status=$?
  expect_code 1 "$status" "a launcher pane on a different herdr server socket must refuse"
  assert_contains "$out" "cross-session parent identity" "the cross-socket refusal did not explain itself"
  assert_not_contains "$(cat "$log")" $'\x1f''pane'$'\x1f''get' "a cross-server launcher identity must be refused before its pane is trusted"
  pass "fm_backend_herdr_launcher_identity: refuses a launcher pane whose injected socket belongs to another herdr server"
}

test_launcher_identity_refuses_an_unreadable_pane() {
  local dir log resp fb out status
  dir="$TMP_ROOT/launcher-stale"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  printf '{"sessions":[{"name":"fmtest","running":true,"socket_path":"/tmp/fm-herdr-unit/fmtest.sock"}]}\n' > "$resp/1.out"
  printf '1\n' > "$resp/2.exit"
  fb=$(make_herdr_fakebin "$dir")
  out=$( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    HERDR_ENV=1 HERDR_PANE_ID=w7:p3 HERDR_SESSION=fmtest HERDR_SOCKET_PATH=/tmp/fm-herdr-unit/fmtest.sock \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_launcher_identity fmtest' "$ROOT" 2>&1 )
  status=$?
  expect_code 1 "$status" "a launcher pane that no longer reads must refuse, not fall back to a label search"
  assert_contains "$out" "w7:p3" "the stale-pane refusal did not name the pane it could not resolve"
  pass "fm_backend_herdr_launcher_identity: refuses when the launcher's own pane no longer resolves"
}

test_launcher_identity_refuses_a_pane_and_tab_that_disagree() {
  local dir log resp fb out status
  dir="$TMP_ROOT/launcher-contradictory"; mkdir -p "$dir/responses"; log="$dir/log"; resp="$dir/responses"; : > "$log"
  printf '{"sessions":[{"name":"fmtest","running":true,"socket_path":"/tmp/fm-herdr-unit/fmtest.sock"}]}\n' > "$resp/1.out"
  printf '{"result":{"pane":{"pane_id":"w7:p3","tab_id":"w7:t3","workspace_id":"w7"}}}\n' > "$resp/2.out"
  # The tab claims a DIFFERENT owning workspace than the pane just did.
  printf '{"result":{"tab":{"tab_id":"w7:t3","workspace_id":"w9"}}}\n' > "$resp/3.out"
  fb=$(make_herdr_fakebin "$dir")
  out=$( PATH="$fb:$PATH" FM_HERDR_LOG="$log" FM_HERDR_RESPONSES="$resp" \
    HERDR_ENV=1 HERDR_PANE_ID=w7:p3 HERDR_SESSION=fmtest HERDR_SOCKET_PATH=/tmp/fm-herdr-unit/fmtest.sock \
    bash -c '. "$0/bin/backends/herdr.sh"; fm_backend_herdr_launcher_identity fmtest' "$ROOT" 2>&1 )
  status=$?
  expect_code 1 "$status" "a pane and tab that disagree about their workspace must refuse"
  assert_contains "$out" "contradictory parent identity" "the contradictory-identity refusal did not explain itself"
  pass "fm_backend_herdr_launcher_identity: refuses when the launcher's pane and tab disagree about their workspace"
}

# shellcheck source=bin/fm-backend.sh
. "$ROOT/bin/fm-backend.sh"

test_version_check_accepts_current_protocol
test_version_check_refuses_old_protocol
test_version_check_refuses_missing_herdr
test_workspace_label_primary_home_no_marker
test_workspace_label_secondmate_home_uses_marker_id
test_workspace_label_secondmate_marker_trims_whitespace
test_workspace_label_empty_marker_falls_back_to_primary
test_workspace_label_different_secondmates_get_different_labels
test_cli_helper_sets_env_and_appends_trailing_session_flag
test_agent_state_bypasses_a_stale_client_shadowing_a_compatible_one
test_recovery_grade_read_widens_only_at_its_own_boundary
test_stale_registration_over_a_shell_only_pane_is_agent_free
test_stale_registration_ignores_status_and_reads_the_process
test_pane_agent_session_ref_reports_a_resumable_reference_with_its_agent
test_pane_agent_session_ref_degrades_to_nothing_when_not_resumable
test_registered_agent_with_a_live_foreground_process_stays_alive
test_registered_agent_with_a_non_shell_foreground_process_stays_alive
test_transient_prompt_helper_settles_into_stale_agent
test_exhausted_settle_window_keeps_a_non_shell_foreground_live
test_registered_agent_with_an_agent_descendant_outside_the_foreground_stays_alive
test_agent_descendant_under_a_spaced_install_path_stays_alive
test_registered_agent_with_an_unreadable_process_view_is_unknown
test_registered_agent_with_an_empty_foreground_over_a_real_shell_settles_via_descendant_walk
test_projection_reclaim_rollback_refuses_a_stale_registration
test_busy_state_never_reports_a_shell_only_pane_busy
test_cli_caches_the_selected_client_within_a_process
test_cli_scopes_the_selected_client_to_its_session
test_cli_unrelated_failure_never_triggers_reselection
test_cli_single_client_pays_no_selection_read
test_client_status_reads_both_status_shapes
test_launcher_identity_absent_without_a_herdr_pane
test_launcher_identity_absent_when_herdr_env_alone_is_set
test_launcher_identity_resolves_the_exact_pane_tab_and_workspace
test_launcher_identity_refuses_a_pane_from_another_session_name
test_launcher_identity_refuses_a_missing_server_socket
test_launcher_identity_refuses_a_pane_from_another_server_socket
test_launcher_identity_refuses_an_unreadable_pane
test_launcher_identity_refuses_a_pane_and_tab_that_disagree
