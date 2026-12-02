#!/usr/bin/env bash
# shellcheck disable=SC2030,SC2031 # each case scopes its overrides to a subshell on purpose.
# Behavior tests for bin/fm-crew-state.sh - the deterministic crew-current-state
# helper.
#
# The status file (state/<id>.status) is a best-effort append-only EVENT LOG, so
# `tail -1` of it reports the last event, not the current state. fm-crew-state
# reads the AUTHORITATIVE source (a matching no-mistakes run-step, else the
# semantic busy-state contract) and reconciles the possibly-stale log against it. These
# cases pin every branch of that logic, hermetically, over real throwaway git
# repos with a fake `no-mistakes` (run-step source) and a fake `tmux` (pane
# source):
#   (a) active run-step is authoritative                          -> run-step
#   (b) needs-decision/blocked log + resumed run = SUPERSEDED     -> run-step
#   (b2) blocked log claiming the daemon/timeout while the run is fixing with
#       fresh activity = superseded BECAUSE THE RUN IS ALIVE; the same claim
#       a genuine socket-refusal claim over a stale or terminal run record
#       remains blocked, and an ordinary blocked log over a live run keeps the generic
#       superseded reading
#   (c) genuine parked run + needs-decision log = NOT superseded  -> run-step
#   (d) terminal run-step (passed/failed) is authoritative        -> run-step
#   (d2) terminal failed run whose only failure is an orphaned ci monitor
#       after checks read green                                   -> done
#   (d3) cancelled green deliveries retain done, skipped rebase is allowed;
#       other cancellations read unknown without a false fleet contradiction
#   (e) cross-branch attribution: this branch's own run found via list lookup
#   (e2) multiple runs: creation order preserves newer failures, replacement
#        gates retain their run identity, and competing live runs read unknown
#   (e3) an older live sibling with an unfetched head cannot hide a newer failure
#   (f) no run + semantic busy                                    -> pane
#   (g) no run + semantic idle falls to the status-log verb       -> status-log
#   (h) dead pane: no run -> unknown/none; with a run -> run-step (not the shell)
#   (i) kind=scout skips the run lookup                           -> pane/status-log
#   (j) torn-down worktree / missing meta                         -> unknown/none
#   (k) crew_is_provably_working end-to-end over the REAL helper (not a canned
#       fake fm-crew-state.sh verdict): cross-branch attribution via the runs
#       list -> absorbed; genuinely no run anywhere + idle pane -> surfaced.
#       This is the direct regression pair for the 2026-07-02 herdr incident,
#       proving the watcher's own absorb-only-when-provably-working predicate
#       benefits from the fix in both directions.
#   (l) coarse runs-ledger fallback: a terminal failed record with the daemon
#       provably down (explicit daemon-status probe fails) reads unknown -
#       "unverified", never failed; the same record with the daemon up stays
#       failed.

# shellcheck source=tests/fm-crew-state-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-crew-state-helpers.sh"

# A fixing run whose active step reports FRESH activity. `axi status` emits the
# active_steps table only while a step is running or fixing, and leaves
# last_activity unprefixed while step-log or agent lifecycle events keep
# arriving - that is the client's own recency verdict.
run_fixing_active_recent() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: fixing
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: ""
  findings: none
  active_steps[1]{step,active_for,last_activity,agent_pid,round}:
    review,12m3s,8s,44121,"auto-fix 1/3"
EOF
}

# The same run gone QUIET: the client prefixes last_activity with `quiet` once
# nothing has arrived for longer than its configured quiet warning. This is the
# shape a run record keeps when the daemon really did die under it.
run_fixing_active_quiet() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: fixing
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: ""
  findings: none
  active_steps[1]{step,active_for,last_activity,agent_pid,round}:
    review,42m8s,"quiet 31m2s",44121,"auto-fix 1/3"
EOF
}

run_top_level_ci() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: ci
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: "https://github.com/o/r/pull/2"
  findings: none
EOF
}

# A gate owed the CREWMATE's own answer: every finding's `action` column is
# auto-fix. The free-text `description` column is where this repository's own
# review output routinely quotes finding actions, so one row spells the token out
# the way an enumeration does - surrounded by commas, in the exact shape a
# substring or unanchored-regex derivation would accept - and the branch name
# carries it too. Both are the counterexample: the ONLY thing that may mint the
# human-decision component is the `action` column read by position.
run_parked_crewmate_gate_with_ask_user_prose() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: fix_review
  awaiting_agent: parked 2m10s
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: ""
  findings[2]{id,severity,file,line,action,description}:
    r1,warning,a.go,,auto-fix,the action field is one of no-op, auto-fix, ask-user, so pick one
    r2,warning,b.go,,auto-fix,ignored error
gate: review
EOF
}

# The same gate with the findings table's columns in a different order, so the
# derivation is proven to read the column INDEX out of the header rather than
# assuming action is the fifth field. Only the last row is owed a human.
run_parked_reordered_columns() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: awaiting_approval
  awaiting_agent: parked 2m10s
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: ""
  findings[2]{severity,action,id,file,line,description}:
    warning,auto-fix,r1,a.go,,ignored error
    error,ask-user,r2,b.go,,changes product behavior
gate: review
EOF
}

# The same crewmate-owed gate with `description` placed BEFORE `action` in the
# header. Every row's real action column is auto-fix, but one description spells
# the token out surrounded by commas at exactly the comma offset the `action`
# index lands on, so a derivation that reads the index from the header and then
# walks raw commas to it accepts free text as the action. The table's shape is
# not provably safe here, so the only correct answer is to keep the ladder.
run_parked_free_text_before_action() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: fix_review
  awaiting_agent: parked 2m10s
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: ""
  findings[1]{id,severity,file,line,description,action}:
    r1,warning,a.go,12,the action field is one of auto-fix, ask-user,auto-fix
gate: review
EOF
}

# The same crewmate-owed gate preceded by an UNBRACED `findings[N]:` block from
# an earlier, already-resolved round. The braced header that follows is the live
# gate's table and is the one the column index is read from, so the rows walked
# must be that table's rows too. An earlier block carrying `ask-user` at the very
# comma offset the braced header's `action` index resolves to is the counter-
# example: a row scan that anchors on the looser unbraced pattern reads the wrong
# block's rows at the right block's index, and mints the component for a gate
# whose every action is auto-fix.
run_parked_unbraced_findings_precursor() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: fix_review
  awaiting_agent: parked 2m10s
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: ""
  findings[2]:
    prior-1,warning,a.go,ask-user,an earlier already-resolved block
    prior-2,info,b.go,ask-user,another earlier row
  findings[1]{id,severity,file,action,description}:
    r1,warning,a.go,auto-fix,the live gate is owed to the crewmate
gate: review
EOF
}

run_passed_with_override() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: completed
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: "https://github.com/o/r/pull/1"
  findings: none
outcome: passed-with-override
ci_override_reason: "live checks not all passed: Lint (fail)"
EOF
}

run_passed_with_skips() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: completed
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: "https://github.com/o/r/pull/1"
  findings: none
outcome: passed-with-skips
automatic_skips: "publication skipped: no-mistakes.yaml pr.enabled=false"
EOF
}

run_fixing_ci_running() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: fixing
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: "https://github.com/o/r/pull/2"
  findings: none
  steps[4]{step,status,findings,duration_ms}:
    intent,completed,0,0
    review,completed,0,0
    push,completed,0,0
    ci,running,0,0
EOF
}

run_ci_fixing() {  # <branch>
  cat <<EOF
run:
  id: "01RUN"
  branch: $1
  status: fixing
  head: "${FM_FAKE_RUN_HEAD:-abc1234}"
  pr: "https://github.com/o/r/pull/2"
  findings: none
  steps[4]{step,status,findings,duration_ms}:
    intent,completed,0,0
    review,completed,0,0
    push,completed,0,0
    ci,fixing,0,0
EOF
}

# ---------------------------------------------------------------------------
# (a) active run-step is authoritative
test_active_run_is_authoritative() {
  reset_fakes
  local d; d=$(new_case active)
  make_repo_on_branch "$d/wt" fm/feat-a
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-a.meta" "window=fm:fm-feat-a" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_running fm/feat-a)"
  local out; out=$(run_crew_state "$d" feat-a)
  assert_contains "$out" "state: working" "active run -> working"
  assert_contains "$out" "source: run-step" "active run -> run-step source"
  assert_contains "$out" "validating (running)" "active run reports the step"
  pass "active run-step is authoritative"
}

# (b) needs-decision log + a resumed (running/fixing) run = SUPERSEDED
test_stale_needs_decision_superseded() {
  reset_fakes
  local d; d=$(new_case superseded)
  make_repo_on_branch "$d/wt" fm/feat-b
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-b.meta" "window=fm:fm-feat-b" "worktree=$d/wt" "kind=ship"
  printf 'working: started\nneeds-decision: pick A or B\n' > "$d/state/feat-b.status"
  FM_FAKE_AXI_STATUS="$(run_fixing fm/feat-b)"
  local out; out=$(run_crew_state "$d" feat-b)
  assert_contains "$out" "state: working" "resumed run -> working despite needs-decision log"
  assert_contains "$out" "source: run-step" "resumed run -> run-step source"
  assert_contains "$out" "superseded" "stale needs-decision log flagged superseded"
  pass "stale needs-decision over active run is superseded"
}

# blocked log + a resumed run is also superseded
test_stale_blocked_superseded() {
  reset_fakes
  local d; d=$(new_case superseded-blocked)
  make_repo_on_branch "$d/wt" fm/feat-bb
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-bb.meta" "window=fm:fm-feat-bb" "worktree=$d/wt" "kind=ship"
  printf 'blocked: waiting on review answer\n' > "$d/state/feat-bb.status"
  FM_FAKE_AXI_STATUS="$(run_running fm/feat-bb)"
  local out; out=$(run_crew_state "$d" feat-bb)
  assert_contains "$out" "state: working" "resumed run -> working despite blocked log"
  assert_contains "$out" "superseded" "stale blocked log flagged superseded"
  pass "stale blocked over active run is superseded"
}

# A crew whose drive call timed out or was killed by its harness command limit
# routinely blocks claiming the pipeline died. The daemon accepts `respond`
# immediately and runs the fix round in the background, so such a claim over a
# run that is fixing WITH fresh activity is contradicted by the run itself: the
# supervisor answer is to steer a reattach, not to escalate a dead pipeline.
test_daemon_claim_over_live_run_reads_run_alive() {
  reset_fakes
  local d; d=$(new_case daemon-claim-live)
  make_repo_on_branch "$d/wt" fm/feat-dl
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dl.meta" "window=fm:fm-feat-dl" "worktree=$d/wt" "kind=ship"
  printf 'blocked: no-mistakes daemon unreachable, drive run: read response: i/o timeout\n' \
    > "$d/state/feat-dl.status"
  FM_FAKE_AXI_STATUS="$(run_fixing_active_recent fm/feat-dl)"
  local out; out=$(run_crew_state "$d" feat-dl)
  assert_contains "$out" "state: working" "live run beats the crew's death claim"
  assert_contains "$out" "source: run-step" "live run -> run-step source"
  assert_contains "$out" "run alive" "daemon claim over a live run is named as run alive"
  assert_contains "$out" "reattach" "the reading names the reattach steer"
  assert_not_contains "$out" "superseded by active run" \
    "the daemon claim gets the sharper reading, not the generic one"
  pass "daemon/timeout blocked claim over a live fixing run reads as run alive"
}

# A genuine refused socket outranks the persisted fixing record, which can
# survive after the daemon exits.
test_socket_refusal_over_stale_fixing_run_reports_blocked() {
  reset_fakes
  local d; d=$(new_case daemon-socket-refused)
  make_repo_on_branch "$d/wt" fm/feat-dq
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dq.meta" "window=fm:fm-feat-dq" "worktree=$d/wt" "kind=ship"
  printf 'blocked: no-mistakes daemon socket refused connections\n' \
    > "$d/state/feat-dq.status"
  FM_FAKE_AXI_STATUS="$(run_fixing_active_quiet fm/feat-dq)"
  local out; out=$(run_crew_state "$d" feat-dq)
  assert_contains "$out" "state: blocked" "socket refusal outranks a stale fixing record"
  assert_contains "$out" "source: status-log" "socket refusal remains status-log evidence"
  assert_contains "$out" "socket refused connections" "socket failure is preserved"
  assert_not_contains "$out" "run alive" "stale fixing record is not reported alive"

  # Exercise the exact alternate wordings emitted by the generated crew rule.
  printf 'blocked: no-mistakes daemon socket refuses connections\n' \
    > "$d/state/feat-dq.status"
  out=$(run_crew_state "$d" feat-dq)
  assert_contains "$out" "state: blocked" "socket-refuses wording outranks a stale fixing record"
  assert_not_contains "$out" "state: working" "socket-refuses wording cannot be suppressed by a stale active record"

  printf 'blocked: no-mistakes daemon socket is missing\n' \
    > "$d/state/feat-dq.status"
  out=$(run_crew_state "$d" feat-dq)
  assert_contains "$out" "state: blocked" "missing socket outranks a stale fixing record"
  assert_contains "$out" "source: status-log" "missing socket remains status-log evidence"
  assert_not_contains "$out" "state: working" "missing socket cannot be suppressed by a stale active record"
  pass "socket refusal or missing socket over a stale fixing run reports blocked"
}

# A terminal run record can be the final persisted state after the daemon exits.
# Positive socket-failure evidence must not be discarded merely because that
# attributed record no longer has an active status.
test_socket_refusal_over_terminal_run_reports_blocked() {
  reset_fakes
  local d; d=$(new_case daemon-socket-refused-terminal)
  make_repo_on_branch "$d/wt" fm/feat-dqt
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dqt.meta" "window=fm:fm-feat-dqt" "worktree=$d/wt" "kind=ship"
  printf 'blocked: no-mistakes daemon socket refused connections\n' \
    > "$d/state/feat-dqt.status"
  FM_FAKE_AXI_STATUS="$(run_failed fm/feat-dqt)"
  local out; out=$(run_crew_state "$d" feat-dqt)
  assert_contains "$out" "state: blocked" "socket refusal outranks a terminal run record"
  assert_contains "$out" "source: status-log" "terminal run cannot suppress socket-failure evidence"
  assert_not_contains "$out" "state: failed" "terminal run state is not emitted over socket-failure evidence"
  pass "socket refusal over a terminal attributed run reports blocked"
}

# The socket-down override is evidence about the log's CURRENT tip, not a latch:
# once the crew appends any later event the attributed run is the better witness.
test_socket_refusal_override_expires_when_the_crew_moves_on() {
  reset_fakes
  local d out
  d=$(new_case daemon-socket-refused-superseded)
  make_repo_on_branch "$d/wt" fm/feat-ds
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ds.meta" "window=fm:fm-feat-ds" "worktree=$d/wt" "kind=ship"
  printf 'blocked: no-mistakes daemon socket is missing\n' > "$d/state/feat-ds.status"
  FM_FAKE_AXI_STATUS="$(run_fixing_active_recent fm/feat-ds)"
  out=$(run_crew_state "$d" feat-ds)
  assert_contains "$out" "state: blocked" "socket-down as the latest event still outranks a live run"
  assert_contains "$out" "source: status-log" "the override remains status-log evidence"
  assert_contains "$out" "daemon socket down despite attributed run record" "the override names its reason"

  printf 'working: reattached and continuing\n' >> "$d/state/feat-ds.status"
  out=$(run_crew_state "$d" feat-ds)
  assert_contains "$out" "state: working" "a later working event hands the reading back to the live run"
  assert_contains "$out" "source: run-step" "the superseded override no longer emits status-log state"
  assert_not_contains "$out" "daemon socket down despite attributed run record" \
    "a stale socket-down blocker cannot override a live run forever"

  # The later event does not have to be one the decision fold accepts. A blocked
  # line on a reserved key whose note does not speak that namespace is folded as
  # ordinary status, so the socket-down blocker stays the reconciled declaration
  # while the tip of the log has moved on; the override reads the tip, not the
  # declaration, so the stale daemon evidence stays retired.
  printf 'blocked: no-mistakes daemon socket is missing\nblocked [key=pending-reply-t3]: still waiting on the answer\n' \
    > "$d/state/feat-ds.status"
  out=$(run_crew_state "$d" feat-ds)
  assert_contains "$out" "state: working" "a later unfolded blocked event also hands the reading back to the run"
  assert_contains "$out" "source: run-step" "the retired override emits no status-log state"
  assert_not_contains "$out" "daemon socket down despite attributed run record" \
    "an unrelated later blocker cannot republish stale socket-down evidence"
  pass "socket-down evidence outranks a live run only while it is the log's latest event"
}

# And the claim half: an ordinary blocked line over the same live run keeps the
# generic reading, so the sharper one cannot fire on every superseded block.
test_ordinary_blocked_over_live_run_keeps_plain_superseded() {
  reset_fakes
  local d; d=$(new_case ordinary-blocked-live)
  make_repo_on_branch "$d/wt" fm/feat-ob
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ob.meta" "window=fm:fm-feat-ob" "worktree=$d/wt" "kind=ship"
  printf 'blocked: database upload failed with broken pipe\n' > "$d/state/feat-ob.status"
  FM_FAKE_AXI_STATUS="$(run_fixing_active_recent fm/feat-ob)"
  local out; out=$(run_crew_state "$d" feat-ob)
  assert_contains "$out" "state: working" "ordinary blocked log over an active run -> working"
  assert_contains "$out" "superseded by active run" "ordinary blocked keeps the generic reading"
  assert_not_contains "$out" "run alive" "broken pipe is not a pipeline-unreachable alias"
  pass "broken-pipe blocker over a live run keeps the plain superseded reading"
}

# The genuine daemon-down case still reaches the supervisor as blocked: the
# socket refused connections and no run is executing anywhere.
test_genuine_daemon_down_reports_blocked() {
  reset_fakes
  local d; d=$(new_case daemon-down)
  make_repo_on_branch "$d/wt" fm/feat-dd
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dd.meta" "window=fm:fm-feat-dd" "worktree=$d/wt" "kind=ship" "harness=claude"
  printf 'blocked: no-mistakes daemon socket refused connections\n' > "$d/state/feat-dd.status"
  FM_FAKE_AXI_STATUS=""
  FM_FAKE_BUSY=0
  arm_idle_record "$d/state" feat-dd
  local out; out=$(run_crew_state "$d" feat-dd)
  assert_contains "$out" "state: blocked" "a genuine daemon-down claim with no run stays blocked"
  assert_contains "$out" "source: status-log" "no run -> status-log source"
  assert_not_contains "$out" "run alive" "nothing is alive to report"
  pass "genuine daemon-down blocked line still reports blocked"
}

# (c) genuine parked run + needs-decision log AGREE -> parked, NOT superseded
test_genuine_parked_not_superseded() {
  reset_fakes
  local d; d=$(new_case parked)
  make_repo_on_branch "$d/wt" fm/feat-c
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-c.meta" "window=fm:fm-feat-c" "worktree=$d/wt" "kind=ship"
  printf 'needs-decision: review gate\n' > "$d/state/feat-c.status"
  FM_FAKE_AXI_STATUS="$(run_parked fm/feat-c)"
  local out; out=$(run_crew_state "$d" feat-c)
  assert_contains "$out" "state: parked" "genuine parked run -> parked"
  assert_contains "$out" "source: run-step" "parked -> run-step source"
  assert_contains "$out" "2 finding(s)" "parked includes gate finding count"
  assert_contains "$out" "ask-user" "parked surfaces ask-user finding"
  assert_not_contains "$out" "superseded" "agreeing parked+needs-decision not flagged stale"
  pass "genuine parked run is not flagged superseded"
}

# Which HUMAN owes a parked gate its answer is the distinction the watcher's
# wedge deferral rests on, so the component that carries it must come from the
# findings table's `action` column and from nothing else. Both directions, plus
# the counterexample a text match would have accepted.
test_parked_human_decision_comes_from_the_action_column() {
  local d out
  reset_fakes
  d=$(new_case parked-ask-user-action-column)
  make_repo_on_branch "$d/wt" fm/feat-au
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-au.meta" "window=fm:fm-feat-au" "worktree=$d/wt" "kind=ship"
  printf 'needs-decision: review gate\n' > "$d/state/feat-au.status"
  FM_FAKE_AXI_STATUS="$(run_parked fm/feat-au)"
  out=$(run_crew_state "$d" feat-au)
  assert_contains "$out" "state: parked" "an ask-user row still reports parked"
  assert_contains "$out" " · ask-user: authority decision" \
    "an action column of ask-user mints the human-decision component"

  # The counterexample. Nothing here is owed a human: every action column is
  # auto-fix. A description enumerating the action values, and a branch named
  # after the same token, must not mint the component - a crewmate that goes
  # quiet before answering its own gate has to keep the wedge ladder.
  reset_fakes
  d=$(new_case parked-ask-user-prose-only)
  make_repo_on_branch "$d/wt" fm/ask-user-authority-fix
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ap.meta" "window=fm:fm-feat-ap" "worktree=$d/wt" "kind=ship"
  printf 'working: validation under way\n' > "$d/state/feat-ap.status"
  FM_FAKE_AXI_STATUS="$(run_parked_crewmate_gate_with_ask_user_prose fm/ask-user-authority-fix)"
  # Guard the counterexample against going vacuous: the payload this gate is read
  # from must really contain the token in a position a substring or unanchored
  # regex would accept, or the case below proves nothing.
  assert_contains "$FM_FAKE_AXI_STATUS" ", ask-user," \
    "the counterexample payload must carry the token where a naive match accepts it"
  assert_contains "$FM_FAKE_AXI_STATUS" "branch: fm/ask-user-authority-fix" \
    "the counterexample payload must also carry the token in its branch name"
  out=$(run_crew_state "$d" feat-ap)
  assert_contains "$out" "state: parked" "a crewmate-owed gate still reports parked"
  assert_not_contains "$out" " · ask-user: authority decision" \
    "free text and a branch name must not mint the human-decision component"

  # Column order is read from the header, not assumed.
  reset_fakes
  d=$(new_case parked-ask-user-reordered)
  make_repo_on_branch "$d/wt" fm/feat-ar
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ar.meta" "window=fm:fm-feat-ar" "worktree=$d/wt" "kind=ship"
  printf 'needs-decision: review gate\n' > "$d/state/feat-ar.status"
  FM_FAKE_AXI_STATUS="$(run_parked_reordered_columns fm/feat-ar)"
  out=$(run_crew_state "$d" feat-ar)
  assert_contains "$out" " · ask-user: authority decision" \
    "the action column is located by header index, not by fixed position"

  # A header index alone is not enough, because the row is split on raw commas.
  # With `description` ahead of `action` the comma walk lands inside free text,
  # so a gate whose every action is auto-fix would mint the component. The table
  # is not provably safe to walk, so the derivation must refuse and the crewmate
  # must keep the wedge ladder.
  reset_fakes
  d=$(new_case parked-free-text-before-action)
  make_repo_on_branch "$d/wt" fm/feat-af
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-af.meta" "window=fm:fm-feat-af" "worktree=$d/wt" "kind=ship"
  printf 'needs-decision: review gate\n' > "$d/state/feat-af.status"
  FM_FAKE_AXI_STATUS="$(run_parked_free_text_before_action fm/feat-af)"
  # Non-vacuity: the payload must really carry the token at the comma offset the
  # `action` index resolves to, or the case below proves nothing.
  assert_contains "$FM_FAKE_AXI_STATUS" "findings[1]{id,severity,file,line,description,action}:" \
    "the fixture must really place free text before the action column"
  assert_contains "$FM_FAKE_AXI_STATUS" ", ask-user," \
    "the fixture description must carry the token where the comma walk would accept it"
  out=$(run_crew_state "$d" feat-af)
  assert_contains "$out" "state: parked" "an unsafe findings header still reports parked"
  assert_not_contains "$out" " · ask-user: authority decision" \
    "a findings header that puts free text before action must not mint the human-decision component"

  # The header and the rows must come from the SAME block. An earlier unbraced
  # `findings[N]:` block ahead of the live gate's braced table would otherwise
  # supply the rows while the braced header supplies the count and the `action`
  # index, so the walk reads the wrong rows at the right index. Here that earlier
  # block carries ask-user at exactly that offset while the live gate's only row
  # is auto-fix: the crewmate owes this gate its own answer and must keep the
  # wedge ladder.
  reset_fakes
  d=$(new_case parked-unbraced-findings-precursor)
  make_repo_on_branch "$d/wt" fm/feat-ub
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ub.meta" "window=fm:fm-feat-ub" "worktree=$d/wt" "kind=ship"
  printf 'needs-decision: review gate\n' > "$d/state/feat-ub.status"
  FM_FAKE_AXI_STATUS="$(run_parked_unbraced_findings_precursor fm/feat-ub)"
  # Non-vacuity: the payload must really carry an unbraced findings block ahead
  # of the braced one, with the token at the offset the walk would land on.
  assert_contains "$FM_FAKE_AXI_STATUS" "findings[2]:" \
    "the fixture must really place an unbraced findings block before the gate's table"
  assert_contains "$FM_FAKE_AXI_STATUS" ",ask-user," \
    "the earlier block must carry the token where the wrong-block walk would accept it"
  out=$(run_crew_state "$d" feat-ub)
  assert_contains "$out" "state: parked" "an unbraced findings precursor still reports parked"
  assert_not_contains "$out" " · ask-user: authority decision" \
    "rows from an earlier unbraced findings block must not mint the human-decision component"
  pass "the parked human-decision component is derived from the findings table's action column"
}

test_scalar_gate_parked_not_superseded() {
  reset_fakes
  local d; d=$(new_case parked-scalar-gate)
  make_repo_on_branch "$d/wt" fm/feat-cs
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cs.meta" "window=fm:fm-feat-cs" "worktree=$d/wt" "kind=ship"
  printf 'needs-decision: review gate\n' > "$d/state/feat-cs.status"
  FM_FAKE_AXI_STATUS="$(run_parked_scalar_gate_running fm/feat-cs)"
  local out; out=$(run_crew_state "$d" feat-cs)
  assert_contains "$out" "state: parked" "scalar gate wait -> parked"
  assert_contains "$out" "source: run-step" "scalar gate wait -> run-step source"
  assert_contains "$out" "parked at review" "scalar gate wait names the gate"
  assert_contains "$out" "1 finding(s)" "scalar gate wait includes finding count"
  assert_not_contains "$out" "superseded" "scalar gate wait not flagged stale"
  pass "scalar gate parked run is not flagged superseded"
}

test_gate_block_parked_not_superseded() {
  reset_fakes
  local d; d=$(new_case parked-gate-block)
  make_repo_on_branch "$d/wt" fm/feat-cb
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cb.meta" "window=fm:fm-feat-cb" "worktree=$d/wt" "kind=ship"
  printf 'needs-decision: review gate\n' > "$d/state/feat-cb.status"
  FM_FAKE_AXI_STATUS="$(run_parked_in_gate_block fm/feat-cb)"
  local out; out=$(run_crew_state "$d" feat-cb)
  assert_contains "$out" "state: parked" "gate block wait -> parked"
  assert_contains "$out" "source: run-step" "gate block wait -> run-step source"
  assert_contains "$out" "parked at review" "gate block wait names the gate"
  assert_contains "$out" "1 finding(s)" "gate block wait includes finding count"
  assert_not_contains "$out" "superseded" "gate block wait not flagged stale"
  pass "gate block parked run is not flagged superseded"
}

test_ci_ready_done_log_beats_monitoring_run() {
  reset_fakes
  local d; d=$(new_case ci-ready)
  make_repo_on_branch "$d/wt" fm/feat-ci
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ci.meta" "window=fm:fm-feat-ci" "worktree=$d/wt" "kind=ship"
  printf 'done: PR https://github.com/o/r/pull/2 checks green\n' > "$d/state/feat-ci.status"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-ci)"
  local out; out=$(run_crew_state "$d" feat-ci)
  assert_contains "$out" "state: done" "ci-ready status log -> done"
  assert_contains "$out" "source: status-log" "ci-ready state comes from the status log"
  assert_contains "$out" "checks green" "ci-ready detail preserves the report"
  assert_not_contains "$out" "state: working" "ci-ready is not hidden by monitoring run"
  pass "ci-ready status log beats monitoring run"
}

# Regression for the PR #252 incident: the crew's own status log never got a
# "done: ... checks green" line (log_reports_ci_ready above does not apply),
# but the ci step's log shows CI is actually green and only waiting on
# merge/close. fm-crew-state must surface this as done, not "validating
# (running)", so a green PR is never silently absorbed as still-in-progress.
test_ci_monitoring_checks_green_surfaces_done() {
  reset_fakes
  local d; d=$(new_case ci-green)
  make_repo_on_branch "$d/wt" fm/feat-cigreen
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cigreen.meta" "window=fm:fm-feat-cigreen" "worktree=$d/wt" "kind=ship"
  # No status-log line at all: the crew never reported its own checks-green line.
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-cigreen)"
  FM_FAKE_CI_LOGS=$(cat <<'EOF'
CI checks running, waiting for results...
all CI checks passed - still monitoring until merged or closed
EOF
)
  local out; out=$(run_crew_state "$d" feat-cigreen)
  assert_contains "$out" "state: done" "green ci-monitor run -> done"
  assert_contains "$out" "source: run-step" "green ci-monitor -> run-step source"
  assert_contains "$out" "checks green" "green ci-monitor detail mentions checks green"
  assert_not_contains "$out" "state: working" "green ci-monitor must not read as still validating"
  pass "ci-monitoring run with checks already green surfaces done"
}

test_top_level_ci_checks_green_surfaces_done() {
  reset_fakes
  local d; d=$(new_case top-level-ci-green)
  make_repo_on_branch "$d/wt" fm/feat-topcigreen
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-topcigreen.meta" "window=fm:fm-feat-topcigreen" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_top_level_ci fm/feat-topcigreen)"
  FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
  local out; out=$(run_crew_state "$d" feat-topcigreen)
  assert_contains "$out" "state: done" "top-level ci with green log -> done"
  assert_contains "$out" "source: run-step" "top-level ci green -> run-step source"
  assert_contains "$out" "checks green" "top-level ci green detail mentions checks green"
  assert_not_contains "$out" "state: working" "top-level ci green must not stay working"
  pass "top-level ci status uses ci log green marker"
}

test_ci_monitoring_no_checks_terminal_surfaces_done() {
  reset_fakes
  local d; d=$(new_case ci-nochecks)
  make_repo_on_branch "$d/wt" fm/feat-cinochecks
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cinochecks.meta" "window=fm:fm-feat-cinochecks" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-cinochecks)"
  FM_FAKE_CI_LOGS="no CI checks reported - still monitoring until merged or closed"
  local out; out=$(run_crew_state "$d" feat-cinochecks)
  assert_contains "$out" "state: done" "terminal no-checks ci-monitor run -> done"
  assert_contains "$out" "checks green" "terminal no-checks ci-monitor detail mentions checks green"
  pass "terminal no-checks ci-monitor marker surfaces done"
}

# The monitor logs a checks state only when it changes, and a base-branch
# advance re-arms only its idle timeout, so a green PR on a busy base ends its
# ci log with re-arm lines (the 2026-09-22 PR #5317 shape: green, then main
# advanced while it waited for merge). The green marker before them is current.
test_ci_monitoring_green_then_rearm_stays_green() {
  reset_fakes
  local d; d=$(new_case ci-green-then-rearm)
  make_repo_on_branch "$d/wt" fm/feat-cirearm
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cirearm.meta" "window=fm:fm-feat-cirearm" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-cirearm)"
  FM_FAKE_CI_LOGS=$(cat <<'EOF'
all CI checks passed - still monitoring until merged or closed
base branch advanced (aaaaaaa..bbbbbbb), re-arming CI monitor timeout
base branch advanced (bbbbbbb..ccccccc), re-arming CI monitor timeout
EOF
)
  local out; out=$(run_crew_state "$d" feat-cirearm)
  assert_contains "$out" "state: done" "a base-advance re-arm after green keeps the PR green"
  assert_contains "$out" "source: run-step" "re-armed green monitoring stays run-step sourced"
  assert_contains "$out" "checks green: PR ready for review" "re-armed green monitoring reads held for merge"
  assert_contains "$out" "https://github.com/o/r/pull/2" "the held-for-merge reading names the run's PR"
  assert_not_contains "$out" "state: working" "a re-arm line must not read as checks not ready"
  pass "base-advance re-arm after green stays checks green"
}

# The same green-then-re-arm shape, but monitored long enough that the base
# advanced past the CLI's 40-line log tail: `axi logs` without --full would
# answer with re-arm lines only, hiding the green marker entirely, and the
# green PR would read as still working for as long as main kept moving.
test_ci_monitoring_green_before_log_tail_stays_green() {
  reset_fakes
  local d; d=$(new_case ci-green-beyond-tail)
  make_repo_on_branch "$d/wt" fm/feat-citail
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-citail.meta" "window=fm:fm-feat-citail" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-citail)"
  FM_FAKE_CI_LOGS=$({
    printf 'monitoring CI for PR #2 (timeout: 4h0m0s)...\n'
    printf 'all CI checks passed - still monitoring until merged or closed\n'
    for i in $(seq 1 60); do
      printf 'base branch advanced (%07d..%07d), re-arming CI monitor timeout\n' "$i" "$((i + 1))"
    done
  })
  local out; out=$(run_crew_state "$d" feat-citail)
  assert_contains "$out" "state: done" "a green marker older than the log tail still reads green"
  assert_contains "$out" "source: run-step" "the full-log green reading stays run-step sourced"
  assert_contains "$out" "checks green: PR ready for review" "the full-log reading is held for merge"
  assert_contains "$out" "https://github.com/o/r/pull/2" "the full-log reading names the run's PR"
  assert_not_contains "$out" "state: working" "a truncated ci log must not hide a green PR"
  pass "a green marker before the ci log tail still surfaces done"
}

test_ci_monitoring_no_checks_yet_stays_working() {
  reset_fakes
  local d; d=$(new_case ci-nochecks-yet)
  make_repo_on_branch "$d/wt" fm/feat-cinochecksyet
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cinochecksyet.meta" "window=fm:fm-feat-cinochecksyet" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-cinochecksyet)"
  FM_FAKE_CI_LOGS=$(cat <<'EOF'
no CI checks reported - still monitoring until merged or closed
base branch advanced (aaaaaaa..bbbbbbb), re-arming CI monitor timeout
no CI checks reported yet, waiting for checks to register...
EOF
)
  local out; out=$(run_crew_state "$d" feat-cinochecksyet)
  assert_contains "$out" "state: working" "pending no-checks marker -> working"
  assert_not_contains "$out" "state: done" "pending no-checks marker must not read as done"
  assert_not_contains "$out" "checks green" "pending no-checks marker must not read as checks green"
  pass "pending no-checks ci-monitor marker stays working"
}

test_ci_monitoring_still_waiting_stays_working() {
  reset_fakes
  local d; d=$(new_case ci-waiting)
  make_repo_on_branch "$d/wt" fm/feat-ciwait
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-ciwait.meta" "window=fm:fm-feat-ciwait" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-ciwait)"
  FM_FAKE_CI_LOGS="CI checks running, waiting for results..."
  local out; out=$(run_crew_state "$d" feat-ciwait)
  assert_contains "$out" "state: working" "ci step still red -> working"
  assert_not_contains "$out" "checks green" "no green marker present -> no checks-green detail"
  pass "ci-monitoring run with checks not yet green stays working"
}

# A later merge-conflict auto-fix round after an earlier green reading must
# not be masked: the MOST RECENT marker in the ci log wins.
test_ci_monitoring_green_then_new_issue_stays_working() {
  reset_fakes
  local d; d=$(new_case ci-green-then-issue)
  make_repo_on_branch "$d/wt" fm/feat-cirelapse
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cirelapse.meta" "window=fm:fm-feat-cirelapse" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-cirelapse)"
  FM_FAKE_CI_LOGS=$(cat <<'EOF'
all CI checks passed - still monitoring until merged or closed
base branch advanced (aaaaaaa..bbbbbbb), re-arming CI monitor timeout
issues detected: merge conflict - auto-fixing (attempt 2/10)...
EOF
)
  local out; out=$(run_crew_state "$d" feat-cirelapse)
  assert_contains "$out" "state: working" "a later relapse marker must win over an earlier green one"
  assert_not_contains "$out" "state: done" "relapsed ci run must not read as done"
  pass "a fresh issue after an earlier green reading is not masked"
}

test_ci_ready_done_log_relapse_stays_working() {
  reset_fakes
  local d; d=$(new_case ci-ready-then-relapse)
  make_repo_on_branch "$d/wt" fm/feat-cireadyrelapse
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cireadyrelapse.meta" "window=fm:fm-feat-cireadyrelapse" "worktree=$d/wt" "kind=ship"
  printf 'done: PR https://github.com/o/r/pull/2 checks green\n' > "$d/state/feat-cireadyrelapse.status"
  FM_FAKE_AXI_STATUS="$(run_ci_monitoring fm/feat-cireadyrelapse)"
  FM_FAKE_CI_LOGS=$(cat <<'EOF'
all CI checks passed - still monitoring until merged or closed
base branch advanced (aaaaaaa..bbbbbbb), re-arming CI monitor timeout
CI checks running, waiting for results...
EOF
)
  local out; out=$(run_crew_state "$d" feat-cireadyrelapse)
  assert_contains "$out" "state: working" "a stale ready status must not mask a later CI relapse"
  assert_contains "$out" "source: run-step" "relapsed ci run remains run-step sourced"
  assert_not_contains "$out" "state: done" "relapsed ci run with stale done log must not read as done"
  pass "stale checks-green status log does not mask CI relapse"
}

test_ci_fixing_after_green_stays_working() {
  reset_fakes
  local d; d=$(new_case ci-fixing-after-green)
  make_repo_on_branch "$d/wt" fm/feat-cifixing
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-cifixing.meta" "window=fm:fm-feat-cifixing" "worktree=$d/wt" "kind=ship"
  printf 'done: PR https://github.com/o/r/pull/2 checks green\n' > "$d/state/feat-cifixing.status"
  FM_FAKE_AXI_STATUS="$(run_ci_fixing fm/feat-cifixing)"
  FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
  local out; out=$(run_crew_state "$d" feat-cifixing)
  assert_contains "$out" "state: working" "ci fixing step must stay working"
  assert_contains "$out" "source: run-step" "ci fixing remains run-step sourced"
  assert_not_contains "$out" "state: done" "ci fixing must not read as checks-green done"
  pass "ci fixing is not overridden by an earlier green marker"
}

test_top_level_fixing_ci_running_after_green_stays_working() {
  reset_fakes
  local d; d=$(new_case top-level-fixing-ci-running)
  make_repo_on_branch "$d/wt" fm/feat-topfixingci
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-topfixingci.meta" "window=fm:fm-feat-topfixingci" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_fixing_ci_running fm/feat-topfixingci)"
  FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
  local out; out=$(run_crew_state "$d" feat-topfixingci)
  assert_contains "$out" "state: working" "top-level fixing with ci running must stay working"
  assert_contains "$out" "source: run-step" "top-level fixing with ci running remains run-step sourced"
  assert_contains "$out" "validating (fixing)" "top-level fixing keeps fixing detail"
  assert_not_contains "$out" "state: done" "top-level fixing must not use stale green marker"
  pass "top-level fixing is not overridden by a stale ci running row"
}

test_top_level_fixing_done_log_stays_working() {
  reset_fakes
  local d; d=$(new_case top-level-fixing-done-log)
  make_repo_on_branch "$d/wt" fm/feat-topfixing
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-topfixing.meta" "window=fm:fm-feat-topfixing" "worktree=$d/wt" "kind=ship"
  printf 'done: PR https://github.com/o/r/pull/2 checks green\n' > "$d/state/feat-topfixing.status"
  FM_FAKE_AXI_STATUS="$(run_fixing fm/feat-topfixing)"
  FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
  local out; out=$(run_crew_state "$d" feat-topfixing)
  assert_contains "$out" "state: working" "top-level fixing must stay working"
  assert_contains "$out" "source: run-step" "top-level fixing remains run-step sourced"
  assert_contains "$out" "validating (fixing)" "top-level fixing keeps fixing detail"
  assert_not_contains "$out" "state: done" "top-level fixing must not read as stale checks-green done"
  pass "top-level fixing is not overridden by a stale done log"
}

# (d) terminal run-step is authoritative
test_terminal_passed() {
  reset_fakes
  local d; d=$(new_case passed)
  make_repo_on_branch "$d/wt" fm/feat-d
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-d.meta" "window=fm:fm-feat-d" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_passed fm/feat-d)"
  local out; out=$(run_crew_state "$d" feat-d)
  assert_contains "$out" "state: done" "passed run -> done"
  assert_contains "$out" "source: run-step" "passed -> run-step source"
  assert_contains "$out" "run passed: PR merged" "passed run reports merged only after the PR record says merged"
  assert_not_contains "$out" "merged/closed" "passed merged PR must not keep the old ambiguous label"
  pass "terminal passed run is authoritative"
}

test_terminal_passed_with_override() {
  reset_fakes
  local d; d=$(new_case passed-with-override)
  make_repo_on_branch "$d/wt" fm/feat-override
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-override.meta" "window=fm:fm-feat-override" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_passed_with_override fm/feat-override)"
  local out; out=$(run_crew_state "$d" feat-override)
  assert_contains "$out" "state: done" "passed-with-override run -> done, not unknown"
  assert_contains "$out" "source: run-step" "passed-with-override -> run-step source"
  assert_contains "$out" "run passed: PR merged" "passed-with-override run reports merged only after the PR record says merged"
  assert_not_contains "$out" "state: unknown" "passed-with-override must not fall through to unknown"
  assert_not_contains "$out" "outcome: passed-with-override" "passed-with-override must not surface as a raw unmapped outcome detail"
  pass "terminal passed-with-override run reads done like a clean pass"
}

test_terminal_passed_with_skips() {
  reset_fakes
  local d; d=$(new_case passed-with-skips)
  make_repo_on_branch "$d/wt" fm/feat-skips
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-skips.meta" "window=fm:fm-feat-skips" "worktree=$d/wt" "kind=ship"
  FM_FAKE_AXI_STATUS="$(run_passed_with_skips fm/feat-skips)"
  local out; out=$(run_crew_state "$d" feat-skips)
  assert_contains "$out" "state: done" "passed-with-skips run -> done, not unknown"
  assert_contains "$out" "source: run-step" "passed-with-skips -> run-step source"
  assert_contains "$out" "run passed: PR merged" "passed-with-skips run reports merged only after the PR record says merged"
  assert_contains "$out" "publication/CI verification skipped" "passed-with-skips keeps the skip visible, unlike a clean pass"
  assert_not_contains "$out" "state: unknown" "passed-with-skips must not fall through to unknown"
  assert_not_contains "$out" "outcome: passed-with-skips" "passed-with-skips must not surface as a raw unmapped outcome detail"
  pass "terminal passed-with-skips run reads done with the skip kept visible"
}

test_terminal_passed_uses_matching_retirement_receipt_without_forge() {
  reset_fakes
  local d url read_log out
  d=$(new_case passed-receipt)
  url=https://github.com/o/r/pull/1
  make_repo_on_branch "$d/wt" fm/feat-dreceipt
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/feat-dreceipt.meta" "window=fm:fm-feat-dreceipt" \
    "worktree=$d/wt" "kind=ship" "pr=$url"
  seed_retired_pr_receipt "$d/state" feat-dreceipt "$url"
  read_log="$d/pr-read.log"
  : > "$read_log"
  FM_FAKE_PR_READ_LOG=$read_log
  FM_FAKE_PR_READ_FAIL=1
  FM_FAKE_AXI_STATUS="$(run_passed_no_pr fm/feat-dreceipt)"
  out=$(run_crew_state "$d" feat-dreceipt)
  assert_contains "$out" "state: done" "passed run with retired PR receipt -> done"
  assert_contains "$out" "run passed: PR merged" "matching retirement receipt is local merged evidence"
  [ ! -s "$read_log" ] || fail "matching retirement receipt still attempted a forge read"
  pass "terminal passed run uses matching retirement receipt without forge"
}

# Recovered delivery cases, varying only the terminal route and the optional
# rebase step. The already-fixed passed-run case remains a control.
test_cancelled_delivery_and_skipped_rebase() {
  local scenario failures=0
  for scenario in cancelled-outcome cancelled-status skipped-rebase cancelled-skipped-rebase passed; do
    (
      reset_fakes
      local d out
      d=$(new_case "delivery-$scenario")
      make_repo_on_branch "$d/wt" fm/delivery
      make_fakebin "$d" >/dev/null
      fm_write_meta "$d/state/delivery.meta" "window=fm:fm-delivery" "worktree=$d/wt" "kind=ship"
      FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan fm/delivery)"
      case "$scenario" in
        cancelled*) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled} ;;
      esac
      case "$scenario" in
        *skipped-rebase) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/rebase,completed/rebase,skipped} ;;
        cancelled-status) FM_FAKE_AXI_STATUS=$(printf '%s\n' "$FM_FAKE_AXI_STATUS" | sed '/^outcome:/d') ;;
        passed) FM_FAKE_AXI_STATUS="$(run_passed_with_pr fm/delivery https://github.com/o/r/pull/203)" ;;
      esac
      FM_FAKE_PR_STATE=OPEN
      FM_FAKE_PR_MERGED=false
      FM_FAKE_PR_STATE_AXI=open
      FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
      out=$(FM_HOME="$d" run_crew_state "$d" delivery)
      assert_contains "$out" "state: done" "$scenario: delivered work remains done: $out"
      assert_not_contains "$out" "PR merged" "$scenario: terminal record cannot prove a merge"
      if [ "$scenario" != passed ]; then
        assert_contains "$out" "https://github.com/o/r/pull/203" "$scenario: delivery identity retained"
        assert_contains "$out" "checks green" "$scenario: retain positive CI evidence"
        assert_contains "$out" "held for merge" "$scenario: delivery awaits merge"
      fi
      pass "$scenario: terminal delivery reports only observed evidence"
    ) || failures=$((failures + 1))
  done
  [ "$failures" -eq 0 ] || fail "$failures cancelled delivery regressions"
}

test_terminal_green_delivery_disposition() {
  local route provider disposition failures=0
  for route in failed-outcome failed-status cancelled-outcome cancelled-status; do
    for provider in github gitlab gerrit; do
      for disposition in open merged closed unreadable skipped no-identity; do
        (
          reset_fakes
          local d out url expected
          d=$(new_case "disposition-$route-$provider-$disposition")
          make_repo_on_branch "$d/wt" fm/disposition
          make_fakebin "$d" >/dev/null
          fm_write_meta "$d/state/delivery.meta" "window=fm:fm-delivery" "worktree=$d/wt" "kind=ship"
          FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan fm/disposition)"
          case "$route" in
            cancelled-*) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled} ;;
          esac
          case "$route" in
            *-status) FM_FAKE_AXI_STATUS=$(printf '%s\n' "$FM_FAKE_AXI_STATUS" | sed '/^outcome:/d') ;;
          esac
          case "$provider" in
            github) url=https://github.com/o/r/pull/203 ;;
            gitlab) url=https://gitlab.com/o/r/-/merge_requests/203 ;;
            gerrit) url=https://review.example.com/c/r/+/203 ;;
          esac
          FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//https:\/\/github.com\/o\/r\/pull\/203/$url}
          FM_FAKE_PR_STATE=OPEN
          FM_FAKE_PR_MERGED=false
          FM_FAKE_PR_STATE_AXI=open
          FM_FAKE_GLAB_STATE=opened
          FM_FAKE_GERRIT_STATUS=NEW
          case "$disposition" in
            no-identity) FM_FAKE_AXI_STATUS=$(printf '%s\n' "$FM_FAKE_AXI_STATUS" | sed '/^[[:space:]]*pr:/d') ;;
            merged)
              FM_FAKE_PR_STATE=MERGED
              FM_FAKE_PR_MERGED=true
              FM_FAKE_PR_STATE_AXI=merged
              FM_FAKE_GLAB_STATE=merged
              FM_FAKE_GERRIT_STATUS=MERGED ;;
            closed)
              FM_FAKE_PR_STATE=CLOSED
              FM_FAKE_PR_STATE_AXI=closed
              FM_FAKE_GLAB_STATE=closed
              FM_FAKE_GERRIT_STATUS=ABANDONED ;;
            unreadable)
              FM_FAKE_PR_READ_FAIL=1
              FM_FAKE_GLAB_READ_FAIL=1
              FM_FAKE_GERRIT_READ_FAIL=1 ;;
          esac
          FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
          if [ "$disposition" = skipped ]; then
            out=$(FM_CREW_STATE_NO_FORGE=1 FM_HOME="$d" run_crew_state "$d" delivery)
          else
            out=$(FM_HOME="$d" run_crew_state "$d" delivery)
          fi
          case "$disposition" in
            open|merged)
              assert_contains "$out" "state: done" "$route/$provider/$disposition: delivered work: $out"
              if [ "$disposition" = open ]; then
                assert_contains "$out" "held for merge" "open delivery awaits merge"
              else
                assert_contains "$out" "PR merged" "merged delivery has current evidence"
                assert_not_contains "$out" "held for merge" "merged delivery is no longer held"
              fi ;;
            *)
              expected=failed
              case "$route" in
                cancelled-*) expected=unknown
                  assert_contains "$out" "run cancelled: no verdict" "cancellation retains no verdict" ;;
              esac
              assert_contains "$out" "state: $expected" "$route/$provider/$disposition: no unsupported delivery: $out"
              assert_not_contains "$out" "held for merge" "unproven open delivery cannot await merge"
              assert_not_contains "$out" "PR merged" "unproven merge cannot be claimed" ;;
          esac
          pass "$route/$provider/$disposition: terminal delivery uses current disposition"
        ) || failures=$((failures + 1))
      done
    done
  done
  [ "$failures" -eq 0 ] || fail "$failures terminal delivery disposition regressions"
}

# Cancellation carries no verdict without the positive delivery safeguard.
# Exercise both detailed routes, selected-run attribution, and the coarse ledger.
test_cancelled_without_delivery_has_no_verdict() {
  local scenario failures=0
  for scenario in outcome status selected coarse no-ci-log red-ci cancelled-test skipped-test; do
    (
      reset_fakes
      local d out
      d=$(new_case "no-verdict-$scenario")
      make_repo_on_branch "$d/wt" fm/cancelled
      make_fakebin "$d" >/dev/null
      fm_write_meta "$d/state/cancelled.meta" "window=fm:fm-cancelled" "worktree=$d/wt" "kind=ship"
      FM_FAKE_AXI_STATUS="$(run_failed fm/cancelled)"
      FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled}
      FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/status: completed/status: cancelled}
      case "$scenario" in
        status) FM_FAKE_AXI_STATUS=$(printf '%s\n' "$FM_FAKE_AXI_STATUS" | sed '/^outcome:/d') ;;
        selected)
          FM_FAKE_AXI_STATUS_RUN=$FM_FAKE_AXI_STATUS
          FM_FAKE_AXI_HOME="count: 1 of 1 total
runs[1]{id,branch,status,head,pr}:
  01RUN,fm/cancelled,cancelled,$FM_FAKE_RUN_HEAD,\"\""
          ;;
        coarse)
          FM_FAKE_AXI_STATUS="$(run_running fm/another)"
          FM_FAKE_RUNS_LIST="  cancelled  fm/cancelled $FM_FAKE_RUN_HEAD  2026-09-26 17:00"
          ;;
        no-ci-log|red-ci|cancelled-test|skipped-test)
          FM_FAKE_AXI_STATUS="$(run_failed_ci_orphan fm/cancelled)"
          FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled}
          FM_FAKE_CI_LOGS="all CI checks passed - still monitoring until merged or closed"
          case "$scenario" in
            no-ci-log) FM_FAKE_CI_LOGS= ;;
            red-ci) FM_FAKE_CI_LOGS="$FM_FAKE_CI_LOGS
checks failed: 1 of 2 checks red" ;;
            cancelled-test) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/test,completed/test,cancelled} ;;
            skipped-test) FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/test,completed/test,skipped} ;;
          esac
          ;;
      esac
      out=$(FM_HOME="$d" run_crew_state "$d" cancelled)
      assert_contains "$out" "state: unknown" "$scenario: cancellation alone has no verdict: $out"
      assert_contains "$out" "run cancelled: no verdict" "$scenario: explicit reason"
      assert_contains "$out" "source: run-step" "$scenario: keep attribution"
      assert_not_contains "$out" "held for merge" "$scenario: no unsupported delivery claim"
      pass "$scenario: cancellation without delivery carries no verdict"
    ) || failures=$((failures + 1))
  done
  [ "$failures" -eq 0 ] || fail "$failures cancellation verdict regressions"
}

# The real inventory consumer must not confuse a cancellation with a failed
# child contradicting an In flight row. Unknown remains explicitly partial.
test_cancelled_fleet_inventory_is_unverified_not_contradictory() {
  reset_fakes
  local d out summary backlog_before status_before scenario=${1:-synthetic}
  d=$(new_case "cancelled-inventory-$scenario")
  make_repo_on_branch "$d/wt" fm/cancelled
  make_fakebin "$d" >/dev/null
  mkdir -p "$d/data" "$d/config" "$d/projects"
  fm_write_meta "$d/state/cancelled.meta" "window=fm:fm-cancelled" "worktree=$d/wt" \
    "project=sample" "harness=claude" "kind=ship" "mode=no-mistakes"
  cat > "$d/data/backlog.md" <<'EOF'
## In flight
- [ ] cancelled - Validation in progress (repo: sample) (kind: ship) (since 2026-09-26)

## Queued

## Done
EOF
  printf 'failed: historical cancellation projection\n' > "$d/state/cancelled.status"
  backlog_before=$(cat "$d/data/backlog.md")
  status_before=$(cat "$d/state/cancelled.status")
  FM_FAKE_AXI_STATUS="$(run_running fm/cancelled)"
  out=$(FM_HOME="$d" run_crew_state "$d" cancelled)
  assert_contains "$out" 'state: working' 'fixture begins with active validation'
  # Deliberately transition the external instrument fixture to cancelled.
  # This executes Firstmate end to end; it does not cancel a real daemon run.
  FM_FAKE_AXI_STATUS="$(run_failed fm/cancelled)"
  FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS//failed/cancelled}
  FM_FAKE_AXI_STATUS=${FM_FAKE_AXI_STATUS/status: completed/status: cancelled}
  if [ "$scenario" = captured ]; then
    # Real record supplied read-only from axi status --run
    # 01M2SXM5NDEWK2KY5TG8DDYJMV; only branch/head are rebound for attribution.
    # Skipped rebase and cancelled CI monitoring remain synthetic cases above.
    FM_FAKE_AXI_STATUS="$(cat <<EOF
current_branch: fm/fm-abort-autorise-nest-pas-un-echec
other_branch_run:
id: "01M2SXM5NDEWK2KY5TG8DDYJMV"
branch: fm/cancelled
status: cancelled
head: ${FM_FAKE_RUN_HEAD:0:8}
head_sha: $FM_FAKE_RUN_HEAD
pr: "https://github.com/kunchenguid/firstmate/pull/4818"
findings: 2 awaiting
steps[9]{step,status,findings,duration_ms}:
intent,completed,0,32
rebase,completed,0,1137
review,failed,2,652115
test,pending,0,0
document,pending,0,0
lint,pending,0,0
push,pending,0,0
pr,pending,0,0
ci,pending,0,0
outcome: cancelled
error: "cancelled: aborted by user"
EOF
)"
  fi
  out=$(FM_HOME="$d" run_crew_state "$d" cancelled)
  assert_contains "$out" 'state: unknown' "$scenario cancellation has no verdict: $out"
  assert_contains "$out" 'source: run-step' "$scenario retains run attribution"
  assert_contains "$out" 'run cancelled: no verdict' "$scenario cancellation outweighs interrupted steps"
  assert_not_contains "$out" 'state: failed' "$scenario cancellation is not a failure"
  assert_not_contains "$out" 'held for merge' "$scenario has no positive delivery evidence"
  summary=$(PATH="$d/fakebin:$PATH" FM_HOME="$d" FM_ROOT_OVERRIDE="$d/fixture-root" \
    "$ROOT/bin/fm-fleet-snapshot.sh" --secondmate-home-summary)
  printf '%s' "$summary" | jq -e '
    .state == "unknown" and .valid == false
    and .invalidity == {kind:"child_current_unavailable",ids:["cancelled"]}
    and .reason == "child current state unavailable: cancelled"
  ' >/dev/null || fail "cancellation must not report a terminal/backlog contradiction: $summary"
  assert_equals "$backlog_before" "$(cat "$d/data/backlog.md")" 'correct backlog is unchanged'
  assert_equals "$status_before" "$(cat "$d/state/cancelled.status")" 'historical event is unchanged'
  pass "$scenario cancelled run leaves fleet inventory unverified without a failure contradiction"
}

# Replay the recorded producer output through both public consumers, without
# starting or aborting a daemon run or claiming live cancellation evidence.
test_captured_cancelled_review_has_no_verdict() {
  test_cancelled_fleet_inventory_is_unverified_not_contradictory captured
}

test_secondmate_open_block_survives_unrelated_append() {
  reset_fakes
  local d out suffix gen
  d=$(new_case buried-block)
  mkdir -p "$d/wt"
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/mate.meta" "window=fm:fm-mate" "worktree=$d/wt" "kind=secondmate" "harness=claude"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" mate)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" mate busy --gen "$gen" --source claude-hook --event user-prompt-submit
  for suffix in '' 'note: unrelated progress' 'resolved [key=other]: unrelated answer' 'working: continuing another task' 'done: another task completed' 'failed: another task failed' $'done: another task completed\nnote: cleanup complete' $'failed: another task failed\nnote: cleanup complete'; do
    printf 'blocked [key=access]: need release access\n%s\n' "$suffix" > "$d/state/mate.status"
    out=$(run_crew_state "$d" mate)
    assert_contains "$out" "state: blocked" "open blocker survives '$suffix' with a busy endpoint"
    assert_contains "$out" "need release access" "the open blocker's reason remains visible"
  done
  printf 'resolved [key=access]: access granted\n' >> "$d/state/mate.status"
  out=$(run_crew_state "$d" mate)
  assert_contains "$out" "state: unknown" "matching resolution clears the blocker"
  assert_not_contains "$out" "need release access" "closed blocker is not resurrected"
  pass "a busy secondmate keeps its open blocker until that exact key closes"
}

test_newest_open_decision_supplies_the_reported_detail() {
  reset_fakes
  local d out gen
  d=$(new_case newest-open-decision)
  mkdir -p "$d/wt"
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/mate.meta" "window=fm:fm-mate" "worktree=$d/wt" "kind=secondmate" "harness=claude"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" mate)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" mate busy --gen "$gen" --source claude-hook --event user-prompt-submit
  printf 'blocked [key=a]: staging is down\nneeds-decision [key=b]: pick a rollout order\n' > "$d/state/mate.status"
  out=$(run_crew_state "$d" mate)
  assert_contains "$out" "state: parked" "the newer open decision is the reported state"
  assert_contains "$out" "pick a rollout order" "the newer open decision supplies the detail"
  printf 'blocked [key=c]: the deploy host went away\n' >> "$d/state/mate.status"
  out=$(run_crew_state "$d" mate)
  assert_contains "$out" "state: blocked" "a newer blocker takes the report back"
  assert_contains "$out" "the deploy host went away" "the newest blocker supplies the detail"
  printf 'resolved [key=c]: host restored\n' >> "$d/state/mate.status"
  out=$(run_crew_state "$d" mate)
  assert_contains "$out" "state: parked" "closing the newest decision falls back to the next open one"
  assert_contains "$out" "pick a rollout order" "the still-open older decision is not lost"
  pass "the most recently opened decision supplies the reported state and detail"
}

test_single_owner_terminal_declaration_supersedes_stale_decision() {
  reset_fakes
  local d kind opener terminal out key expected
  d=$(new_case terminal-stale-decision)
  make_repo_on_branch "$d/wt" fm/task
  make_fakebin "$d" >/dev/null
  arm_idle_record "$d/state" task
  mkdir -p "$d/data/task"
  printf 'finished report\n' > "$d/data/task/report.md"
  for kind in scout ship; do
    fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "worktree=$d/wt" "project=sample" "kind=$kind" "mode=direct-PR" "harness=claude"
    for opener in needs-decision blocked; do
      for terminal in 'done' failed; do
        printf '%s [key=choice]: an earlier decision\n%s: PR https://example.test/o/r/pull/1 final outcome\nContinuation prose.\n\n' \
          "$opener" "$terminal" > "$d/state/task.status"
        out=$(FM_HOME="$d" run_crew_state "$d" task)
        assert_contains "$out" "state: $terminal" "$kind terminal declaration supersedes stale $opener"
        assert_contains "$out" "final outcome" "the terminal declaration supplies the detail"
        printf 'note: cleanup complete\n' >> "$d/state/task.status"
        out=$(FM_HOME="$d" run_crew_state "$d" task)
        assert_contains "$out" "state: unknown" "$kind cleanup note does not revive a pre-terminal $opener"
        assert_not_contains "$out" "an earlier decision" "superseded decision detail stays absent after cleanup"
        expected=parked
        [ "$opener" != blocked ] || expected=blocked
        for key in choice new-choice; do
          printf '%s [key=%s]: reopened after completion\nnote: more cleanup\n' "$opener" "$key" >> "$d/state/task.status"
          out=$(FM_HOME="$d" run_crew_state "$d" task)
          assert_contains "$out" "state: $expected" "$kind retains a post-terminal $opener for $key"
          assert_contains "$out" "reopened after completion" "the reopened decision supplies the detail"
          printf 'resolved [key=%s]: answered\n' "$key" >> "$d/state/task.status"
          out=$(FM_HOME="$d" run_crew_state "$d" task)
          assert_contains "$out" "state: unknown" "matching resolution clears the reopened decision"
          assert_not_contains "$out" "an earlier decision" "closing a reopened decision cannot revive pre-terminal decisions"
        done
      done
    done
  done
  pass "ship and scout terminal declarations supersede stale decisions"
}

test_latest_status_preserves_legacy_completions() {
  local d event line
  d=$(new_case latest-legacy)
  for event in 'PR ready https://example.com/pull/1' 'checks green' 'ready in branch fm/topic' merged 'PR READY https://example.com/pull/1'; do
    printf 'paused: awaiting release\n%s\nMore detail: cleanup complete.\n\n' "$event" > "$d/state/task.status"
    line=$(last_status_line "$d/state/task.status")
    [ "$line" = "$event" ] || fail "legacy completion '$event' was hidden by an earlier pause"
    status_is_captain_relevant "$line" || fail "legacy completion is no longer captain-relevant"
    status_is_paused "$line" && fail "legacy completion retained pause handling"
    printf 'working: following up on merged work\n' >> "$d/state/task.status"
    line=$(last_status_line "$d/state/task.status")
    [ "$line" = 'working: following up on merged work' ] || fail "later working event did not supersede legacy completion"
    status_is_captain_relevant "$line" && fail "legacy prose made a working event captain-relevant"
    printf 'paused: waiting on upstream PR #123 to land\nOnce it is %s I will rebase and continue.\n\n' "$event" > "$d/state/task.status"
    line=$(last_status_line "$d/state/task.status")
    [ "$line" = 'paused: waiting on upstream PR #123 to land' ] || fail "continuation prose mentioning '$event' hid a multi-line pause: $line"
    status_is_paused "$line" || fail "a multi-line pause lost pause handling behind prose mentioning '$event'"
  done
  (
    shopt -u nocasematch
    FM_CAPTAIN_RE='custom-event:' status_is_captain_relevant 'CUSTOM-EVENT: ready' || fail "custom captain regex lost case-insensitive matching"
    shopt -q nocasematch && fail "captain matching changed caller shell options"
    FM_CAPTAIN_RE='custom-event:' status_is_captain_relevant 'done: ready' && fail "custom captain regex did not replace defaults"
    shopt -s nocasematch
    status_is_captain_relevant 'unrelated prose' && fail "ordinary prose became captain-relevant"
    shopt -q nocasematch || fail "captain matching cleared caller shell options"
  ) || fail "captain matching changed regex or shell-option behavior"
  pass "latest status retains legacy completion events and shared captain matching"
}

test_latest_status_subshell_work_does_not_grow_with_history() {
  local d size i level small large window
  d=$(new_case latest-processes)
  window=${FM_CLASSIFY_EVENT_WINDOW_LINES:-200}
  for size in "$window" "$((window * 10))"; do
    {
      for ((i = 0; i < size; i++)); do
        printf 'working corr=0123456789abcdef [key=phase]: progress\nMore detail: still working.\n'
      done
      printf 'PR ready https://example.com/pull/1\npaused corr=0123456789abcdef [key=release]: awaiting release\n\n'
    } > "$d/state/task.status"
    : > "$d/children-$size"
    (
      level=$BASH_SUBSHELL
      set -T
      trap 'if [ "$BASH_SUBSHELL" -gt "$level" ]; then printf x >> "$d/children-$size"; fi' DEBUG
      last_status_line "$d/state/task.status" > "$d/output"
    )
    [ "$(cat "$d/output")" = 'paused corr=0123456789abcdef [key=release]: awaiting release' ] \
      || fail "latest status lost correlation-token parsing on a long log"
  done
  small=$(wc -c < "$d/children-$window")
  large=$(wc -c < "$d/children-$((window * 10))")
  [ "$large" -le "$((small + 20))" ] || fail "latest status shell work grows with history ($small -> $large)"
  printf 'paused: awaiting a long quiet tail\n' > "$d/state/task.status"
  for ((i = 0; i < 500; i++)); do printf 'continuation prose %s\n' "$i" >> "$d/state/task.status"; done
  [ "$(last_status_line "$d/state/task.status")" = 'paused: awaiting a long quiet tail' ] \
    || fail "a declared pause buried under a long prose tail was hidden"
  pass "latest status subprocess work stays bounded and still reads past a long prose tail"
}

# Captured AXI stdout is a serialized input contract, not implementation source.
# Only the run identity is rebound to each disposable git repository; status,
# outcome, steps, findings, and gate bytes stay as emitted. The capture README
# distinguishes genuine histories from deliberately composed scenarios.
captured_axi_status() {  # <capture> [branch] [run-id]
  awk -v branch="${2:-fm/competing}" -v id="${3:-01NEW}" -v head="$FM_FAKE_RUN_HEAD" '
    /^  id:/ { print "  id: \"" id "\""; next }
    /^  branch:/ { print "  branch: " branch; next }
    /^  head:/ { print "  head: " head; next }
    /^  head_sha:/ { print "  head_sha: " head; next }
    { print }
  ' "$ROOT/tests/captures/no-mistakes-v1.70.1/$1.toon"
}

test_captured_axi_status_shapes() {
  local shape status expected d out toolbin
  for shape in replacement parked failed; do
    status=running; expected=working
    case "$shape" in parked) expected=parked ;; failed) status=failed; expected=failed ;; esac
    make_competing_runs_case "captured-$shape" "$status" cancelled
    d=$TMP_ROOT/captured-$shape
    FM_FAKE_AXI_STATUS=$(captured_axi_status superseded fm/competing 01OLD)
    FM_FAKE_AXI_STATUS_RUN=$(captured_axi_status "$shape")
    # A newer failure must remain visible even with an older live record.
    if [ "$shape" = failed ]; then
      FM_FAKE_AXI_HOME=$(printf '%s\n' "$FM_FAKE_AXI_HOME" | sed 's/,cancelled,/,running,/')
      FM_FAKE_AXI_STATUS=$(captured_axi_status replacement fm/competing 01OLD)
    fi
    out=$(run_crew_state "$d" competing)
    assert_contains "$out" "state: $expected" "captured $shape status is understood"
    assert_contains "$out" '01NEW' "captured $shape preserves the selected identity"
    if [ "$shape" = parked ]; then
      assert_contains "$out" 'parked at test: 1 finding(s)' 'the captured gate retains its actual step and finding count'
      assert_contains "$out" ' · ask-user: authority decision' \
        'the captured gate mints the human-decision component from the real column layout'
      toolbin=$(make_no_python_toolbin "$d")
      out=$(PATH="$d/fakebin:$toolbin" FM_STATE_OVERRIDE="$d/state" "$CREW_STATE" competing)
      assert_contains "$out" 'parked at test: 1 finding(s)' 'a complete captured gate remains readable without Python'
      assert_contains "$out" ' · ask-user: authority decision' \
        'the captured gate mints the human-decision component without Python'
      assert_contains "$out" '01NEW' 'the captured gate retains its id without Python'
    fi
    pass "captured AXI $shape status replays through crew-state"
  done
}

test_captured_inventory_replay() {
  make_capped_runs_case captured-inventory running cancelled
  local d=$TMP_ROOT/captured-inventory out before after branch newer older toolbin
  branch=fm/fm-bearings-board-loses-owner-state-and-links
  newer=01M2GAWMSDQK4B5EA9GZW35RXE
  older=01M20MQ02N69VJKXW9N8321SQW
  git -C "$d/wt" checkout -q -b "$branch"
  python3 - "$NM_HOME/state.sqlite" "$ROOT/tests/captures/no-mistakes-v1.70.1/same-branch-inventory.json" <<'PY'
import json
import sqlite3
import sys
with sqlite3.connect(sys.argv[1]) as db:
    db.execute("DELETE FROM runs")
    db.executemany("INSERT INTO runs VALUES (?, ?, ?, ?, ?, ?)", [
        (r["id"], "repo", r["branch"], r["status"], r["head_sha"], r["created_at"])
        for r in json.load(open(sys.argv[2]))
    ])
PY
  FM_FAKE_AXI_HOME="repo: $d/wt
$(cat "$ROOT/tests/captures/no-mistakes-v1.70.1/overview.toon")"
  FM_FAKE_AXI_STATUS=$(captured_axi_status superseded "$branch" 01M2FNFPK984YP0EHFTD1XEF8P)
  FM_FAKE_AXI_STATUS_RUN=$(captured_axi_status replacement "$branch" "$newer")
  before=$(git hash-object "$NM_HOME/state.sqlite")
  out=$(run_crew_state "$d" competing)
  after=$(git hash-object "$NM_HOME/state.sqlite")
  assert_contains "$out" 'state: working' 'the recorded live successor outranks its superseded cancellation'
  assert_contains "$out" "$newer" 'the recorded successor keeps its real run id'
  [ "$before" = "$after" ] || fail 'captured inventory replay wrote to the database'
  assert_not_contains "$FM_FAKE_AXI_HOME" "$older" 'the competing candidate is outside the real overview window'
  # Counterfactual, not a recorded competing-live history: revive one hidden
  # cancelled row, keeping its captured id, branch, head, and creation order.
  python3 - "$NM_HOME/state.sqlite" "$older" <<'PY'
import sqlite3
import sys
with sqlite3.connect(sys.argv[1]) as db:
    db.execute("UPDATE runs SET status = 'running' WHERE id = ?", (sys.argv[2],))
PY
  out=$(run_crew_state "$d" competing)
  assert_contains "$out" 'state: unknown' 'a hidden counterfactual live competitor prevents selection'
  assert_contains "$out" "$newer" 'captured ambiguity retains the visible id'
  assert_contains "$out" "$older" 'captured ambiguity retains the hidden id'
  toolbin=$(make_no_python_toolbin "$d")
  out=$(PATH="$d/fakebin:$toolbin" FM_STATE_OVERRIDE="$d/state" "$CREW_STATE" competing)
  assert_contains "$out" 'state: unknown' 'missing optional lookup cannot imply exclusive authority'
  assert_contains "$out" "$newer" 'unavailable lookup retains the captured visible id'
  assert_contains "$out" 'inventory' 'unavailable lookup reports its evidence gap'
  pass 'captured capped inventory replays selection, ambiguity, and unavailable lookup'
}

test_captured_authority_transition() {
  make_competing_runs_case captured-transition running cancelled
  local d=$TMP_ROOT/captured-transition out
  FM_FAKE_AXI_STATUS=$(captured_axi_status replacement)
  FM_FAKE_AXI_STATUS_RUN=$(captured_axi_status superseded)
  out=$(run_crew_state "$d" competing)
  assert_contains "$out" 'state: unknown' 'captured terminal output cannot validate a live selection'
  assert_contains "$out" '01NEW' 'the changing selected id is preserved'
  assert_contains "$out" '01OLD' 'the other available id is preserved'
  pass 'captured status formats reject a synthetic authority transition'
}

test_captured_completed_history() {
  local activity d out source
  for activity in busy idle; do
    make_historical_inventory_case "captured-history-$activity" "$activity"
    d=$TMP_ROOT/captured-history-$activity
    FM_FAKE_AXI_STATUS=$(captured_axi_status completed)
    FM_FAKE_AXI_STATUS_RUN=$FM_FAKE_AXI_STATUS
    source=pane; [ "$activity" = busy ] || source='status-log'
    out=$(run_crew_state "$d" competing)
    assert_contains "$out" 'state: working' 'captured completion does not hide subsequent development'
    assert_contains "$out" "source: $source" 'captured historical validation yields to current worker evidence'
  done
  pass 'captured completed status yields to synthetic subsequent development'
}

test_scout_done_requires_completion_evidence() {
  reset_fakes
  local d activity report endpoint gen out
  d=$(new_case scout-done-evidence)
  make_repo_on_branch "$d/wt" fm/task
  make_fakebin "$d" >/dev/null
  mkdir -p "$d/data/task"
  for activity in busy idle; do
    gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" task)
    "$ROOT/bin/fm-busy-event.sh" apply "$d/state" task "$activity" --gen "$gen" --source claude-hook --event user-prompt-submit
    printf 'done [at=%s]: finished\n' "$(($(date +%s) + 30))" > "$d/state/task.status"
    for report in missing empty saved; do
      case "$report" in
        missing) ;;
        empty) : > "$d/data/task/report.md" ;;
        saved) printf 'finished report\n' > "$d/data/task/report.md" ;;
      esac
      for endpoint in valid invalid ambiguous; do
        fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "worktree=$d/wt" "project=sample" "kind=scout" "harness=claude"
        case "$endpoint" in
          invalid) printf 'endpoint_task_id=other\n' >> "$d/state/task.meta" ;;
          ambiguous) printf 'project=other\n' >> "$d/state/task.meta" ;;
        esac
        out=$(FM_HOME="$d" run_crew_state "$d" task)
        if [ "$report:$endpoint" = saved:valid ]; then
          assert_contains "$out" 'state: done' "$activity scout with completion evidence finishes"
        else
          assert_contains "$out" 'state: unknown' "$activity scout with $report report and $endpoint endpoint cannot finish"
        fi
      done
    done
    mv "$d/data/task/report.md" "$d/data/task/previous-report-$activity.md"
  done
  pass 'scout completion requires report and endpoint across busy and idle paths'
}

test_scout_finished_pause_requires_completion_evidence() {
  reset_fakes
  local d activity note gen out
  d=$(new_case scout-finished-pause-evidence)
  make_repo_on_branch "$d/wt" fm/task
  make_fakebin "$d" >/dev/null
  mkdir -p "$d/data/task"
  for activity in busy idle; do
    gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" task)
    "$ROOT/bin/fm-busy-event.sh" apply "$d/state" task "$activity" --gen "$gen" --source claude-hook --event user-prompt-submit
    for note in finished 'finished: report ready'; do
      printf 'paused [at=%s]: %s\n' "$(($(date +%s) + 30))" "$note" > "$d/state/task.status"
      fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "worktree=$d/wt" "project=sample" "kind=scout" "harness=claude"
      out=$(FM_HOME="$d" run_crew_state "$d" task)
      assert_contains "$out" 'state: unknown' "$activity finished scout without report stays unknown"
      assert_contains "$out" 'missing saved report' "$activity finished scout names absent report"
      printf 'finished report\n' > "$d/data/task/report.md"
      fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "worktree=$d/wt" "project=sample" "kind=scout" "harness=claude" "project=other"
      out=$(FM_HOME="$d" run_crew_state "$d" task)
      assert_contains "$out" 'state: unknown' "$activity finished scout without valid endpoint stays unknown"
      assert_contains "$out" 'missing valid task endpoint' "$activity finished scout names invalid endpoint"
      : > "$d/data/task/report.md"
    done
  done
  pass 'finished scout pauses require saved report and valid endpoint'
}

test_scout_finished_pause_beats_newer_busy_hook() {
  reset_fakes
  local d gen now out
  d=$(new_case scout-finished-newer-busy)
  make_repo_on_branch "$d/wt" fm/task
  make_fakebin "$d" >/dev/null
  fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "worktree=$d/wt" "project=sample" "kind=scout" "harness=claude"
  mkdir -p "$d/data/task"
  printf 'finished report\n' > "$d/data/task/report.md"
  printf 'paused [at=%s]: finished\n' "$(($(date +%s) - 60))" > "$d/state/task.status"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" task)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" task busy --gen "$gen" --source claude-hook --event user-prompt-submit
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: done' 'finished scout evidence beats a newer busy hook'
  pass 'evidenced finished scout stays done after a newer busy hook'
}

test_reliability_reconciles_status_and_activity() {
  reset_fakes
  local d now gen out
  d=$(new_case reliability-reconcile)
  make_repo_on_branch "$d/wt" fm/reliability
  make_fakebin "$d" >/dev/null
  now=$(date +%s)
  fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "endpoint_task_id=task" "worktree=$d/wt" "project=sample" "kind=scout" "harness=claude"
  mkdir -p "$d/data/task"
  printf 'finished report\n' > "$d/data/task/report.md"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" task)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" task busy --gen "$gen" --source claude-hook --event user-prompt-submit
  now=$(date +%s)
  printf 'paused [at=%s]: finished\n' "$((now + 1))" > "$d/state/task.status"
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: done' 'saved scout report and finished declaration should survive a stale busy hook'

  arm_idle_record "$d/state" task
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: done' 'a finished scout with an idle process and saved report is done'

  fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "endpoint_task_id=task" "worktree=$d/wt" "project=sample" "kind=scout" "harness=codex"
  FM_FAKE_TMUX_INVENTORY=fm-task
  FM_FAKE_TMUX_COMMAND=codex
  printf 'paused [at=%s]: awaiting direction\n' "$((now - 10))" > "$d/state/task.status"
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: unknown' 'a 10-second-old pause cannot verify Codex turn activity'
  assert_contains "$out" 'codex-unverified' 'unknown Codex state names missing activity evidence'

  printf 'paused [at=1]: stale pause\n' > "$d/state/task.status"
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: unknown' 'old unverified pause lacks enough evidence for a current state'

  fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "endpoint_task_id=other" "worktree=$d/wt" "project=sample" "kind=scout" "harness=codex"
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: unknown' 'a different endpoint identity must not adopt the note'
  assert_contains "$out" 'identity' 'identity mismatch must be explained'

  fm_write_meta "$d/state/task.meta" "window=fm:fm-task" "endpoint_task_id=task" "worktree=$d/wt" "project=sample" "kind=scout" "harness=claude"
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$d/state" task)
  "$ROOT/bin/fm-busy-event.sh" apply "$d/state" task busy --gen "$gen" --source claude-hook --event user-prompt-submit
  printf 'paused [at=1]: awaiting direction\n' > "$d/state/task.status"
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: working' 'newer busy activity after an older unkeyed pause reads as a resumed worker'
  assert_contains "$out" 'resumed after status-log paused' 'the resumed read keeps the pause as a note'
  assert_contains "$out" 'status' 'conflict names the status source'
  assert_contains "$out" 'pane' 'conflict names the activity source'
  : > "$d/data/task/report.md"
  now=$(date +%s)
  awk -v timestamp="$now" '{ sub(/ts=[0-9]+$/, "ts=" timestamp); print }' \
    "$d/state/task.busy-state" > "$d/state/task.busy-state.pinned" \
    && mv "$d/state/task.busy-state.pinned" "$d/state/task.busy-state"
  printf 'paused [at=%s]: awaiting direction\n' "$now" > "$d/state/task.status"
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: conflict' 'equal-second status and busy evidence cannot establish ordering'
  printf 'paused: time unavailable\n' > "$d/state/task.status"
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: conflict' 'unorderable status and busy signals remain a conflict'
  assert_contains "$out" 'timestamp' 'unorderable conflict names missing timing evidence'

  printf 'paused [at=%s]: waiting for review\n' "$(($(date +%s) + 30))" > "$d/state/task.status"
  out=$(FM_HOME="$d" run_crew_state "$d" task)
  assert_contains "$out" 'state: paused' 'a newer stamped pause is not contradicted by older busy activity'
  assert_contains "$out" 'source: status-log' 'the newer pause remains the authoritative state'
  pass 'status reconciliation respects evidence, identity, and newer activity'
}

test_scout_done_requires_completion_evidence
test_scout_finished_pause_requires_completion_evidence
test_scout_finished_pause_beats_newer_busy_hook
test_reliability_reconciles_status_and_activity
test_captured_axi_status_shapes
test_captured_inventory_replay
test_captured_authority_transition
test_captured_completed_history
cancellation_failures=0
for cancellation_test in test_captured_cancelled_review_has_no_verdict \
  test_terminal_green_delivery_disposition \
  test_cancelled_without_delivery_has_no_verdict \
  test_cancelled_fleet_inventory_is_unverified_not_contradictory \
  test_cancelled_delivery_and_skipped_rebase; do
  ("$cancellation_test") || cancellation_failures=$((cancellation_failures + 1))
done
[ "$cancellation_failures" -eq 0 ] || fail "$cancellation_failures cancellation test groups failed"

test_active_run_is_authoritative
test_stale_needs_decision_superseded
test_stale_blocked_superseded
test_daemon_claim_over_live_run_reads_run_alive
test_socket_refusal_over_stale_fixing_run_reports_blocked
test_socket_refusal_over_terminal_run_reports_blocked
test_socket_refusal_override_expires_when_the_crew_moves_on
test_ordinary_blocked_over_live_run_keeps_plain_superseded
test_genuine_daemon_down_reports_blocked
test_secondmate_open_block_survives_unrelated_append
test_newest_open_decision_supplies_the_reported_detail
test_single_owner_terminal_declaration_supersedes_stale_decision
test_latest_status_preserves_legacy_completions
test_latest_status_subshell_work_does_not_grow_with_history
test_genuine_parked_not_superseded
test_parked_human_decision_comes_from_the_action_column
test_scalar_gate_parked_not_superseded
test_gate_block_parked_not_superseded
test_ci_ready_done_log_beats_monitoring_run
test_ci_monitoring_checks_green_surfaces_done
test_top_level_ci_checks_green_surfaces_done
test_ci_monitoring_no_checks_terminal_surfaces_done
test_ci_monitoring_green_then_rearm_stays_green
test_ci_monitoring_green_before_log_tail_stays_green
test_ci_monitoring_no_checks_yet_stays_working
test_ci_monitoring_still_waiting_stays_working
test_ci_monitoring_green_then_new_issue_stays_working
test_ci_ready_done_log_relapse_stays_working
test_ci_fixing_after_green_stays_working
test_top_level_fixing_ci_running_after_green_stays_working
test_top_level_fixing_done_log_stays_working
test_terminal_passed
test_terminal_passed_with_override
test_terminal_passed_with_skips
test_terminal_passed_uses_matching_retirement_receipt_without_forge

echo "all fm-crew-state tests passed"
