#!/usr/bin/env bash
# Behavior tests for X mode: the relay poll client (fm-x-poll.sh), the answer
# poster (fm-x-reply.sh), and bootstrap's .env-presence activation.
#
# X mode must be INERT by default (no token -> the poll is a hard no-op and
# bootstrap writes/prints nothing) and additive when on (a check shim + a 30s
# cadence config, both idempotent). The network is stubbed with a fakebin `curl`
# so these stay hermetic: no ports, no server, deterministic in CI. jq stays the
# real tool. End-to-end verification against a real HTTP relay is done out of
# band; this suite pins the client logic and the activation contract.

# shellcheck source=tests/fm-x-mode-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/fm-x-mode-helpers.sh"

assert_no_private_artifact_temps() {
  local dir=$1 leftovers
  [ -d "$dir" ] || return 0
  leftovers=$(find "$dir" -name '*.fm-x.*' -print 2>/dev/null)
  [ -z "$leftovers" ] || fail "private artifact temp files were not cleaned up: $leftovers"
}

# ---------------------------------------------------------------------------

test_poll_no_token_is_hard_noop() {
  local home fakebin out rc
  home="$TMP_ROOT/poll-noop"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  # No .env, no FMX_PAIRING_TOKEN: must exit 0 with no output and touch nothing.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_PAIRING_TOKEN='' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll no-token exit"
  [ -z "$out" ] || fail "poll no-token must be silent (got: $out)"
  assert_absent "$home/state/x-inbox" "poll no-token must not create an inbox"
  pass "fm-x-poll is a hard no-op without a token (inert default)"
}

test_poll_empty_env_token_overrides_env_file() {
  local home fakebin log out rc
  home="$TMP_ROOT/poll-empty-env-token"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-dotenv\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_PAIRING_TOKEN='' \
    FAKE_CURL_LOG="$log" FAKE_POLL_CODE=204 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll empty-env-token exit"
  [ -z "$out" ] || fail "empty env token must disable X mode despite .env token (got: $out)"
  [ ! -f "$log" ] || fail "empty env token must not call the relay"
  assert_absent "$home/state/x-inbox" "empty env token must not create an inbox"
  pass "fm-x-poll treats an explicitly empty env token as configured"
}

test_poll_204_is_silent() {
  local home fakebin log out rc
  home="$TMP_ROOT/poll-204"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-204\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_POLL_CODE=204 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll 204 exit"
  [ -z "$out" ] || fail "poll 204 must be silent (got: $out)"
  assert_grep "auth=Authorization: Bearer tok-204" "$log" "poll must send the bearer token"
  grep '^argv=' "$log" | grep -F 'tok-204' >/dev/null 2>&1 \
    && fail "poll must not expose the bearer token in curl argv"
  assert_grep "url=https://relay.test/connector/poll" "$log" "poll must hit /connector/poll"
  ls "$home/state/x-inbox/"*.json >/dev/null 2>&1 && fail "poll 204 must not stash an inbox file"
  pass "fm-x-poll stays silent on HTTP 204 (the common case)"
}

test_poll_empty_env_relay_overrides_env_file() {
  local home fakebin log out rc
  home="$TMP_ROOT/poll-empty-env-relay"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-relay\nFMX_RELAY_URL=https://dotenv-relay.test/\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL='' \
    FAKE_CURL_LOG="$log" FAKE_POLL_CODE=204 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll empty-env-relay exit"
  [ -z "$out" ] || fail "poll 204 with empty env relay must be silent (got: $out)"
  assert_grep "url=https://myfirstmate.io/connector/poll" "$log" \
    "empty env relay must override .env and fall back to the default relay"
  pass "fm-x-poll lets an explicitly empty relay env override .env"
}

test_poll_auth_error_reports_once() {
  local home fakebin out rc
  home="$TMP_ROOT/poll-auth"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-auth\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=401 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll auth error exit"
  [ "$out" = "x-mode-error relay returned HTTP 401" ] \
    || fail "poll auth error must emit one visible diagnostic (got: $out)"
  assert_present "$home/state/x-poll.error" "poll auth error must write a dedupe marker"
  [ "$(path_mode "$home/state")" = 700 ] || fail "poll auth error must create private state"
  [ "$(path_mode "$home/state/x-poll.error")" = 600 ] || fail "poll auth error marker must be private"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=401 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll repeated auth error exit"
  [ -z "$out" ] || fail "repeated poll auth error must be quiet after the first diagnostic (got: $out)"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=204 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll recovered auth error exit"
  [ -z "$out" ] || fail "poll recovery 204 must stay silent (got: $out)"
  assert_absent "$home/state/x-poll.error" "poll 204 must clear the auth diagnostic marker"
  pass "fm-x-poll surfaces auth/config errors once and clears on recovery"
}

test_poll_error_private_publication_rejects_unsafe_paths() {
  local home fakebin out rc target marker hardlink

  home="$TMP_ROOT/poll-error-linked-state"; mkdir -p "$home/external-state"
  fakebin=$(make_fake_curl "$home")
  ln -s "$home/external-state" "$home/state"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-linked-state FAKE_POLL_CODE=401 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll linked state diagnostic exit"
  [ "$out" = "x-mode-error relay returned HTTP 401" ] \
    || fail "poll must still emit a diagnostic when the marker cannot be safely stored (got: $out)"
  assert_absent "$home/external-state/x-poll.error" "poll must not write the diagnostic through a linked state directory"
  [ -L "$home/state" ] || fail "poll must leave a rejected linked state directory in place"

  home="$TMP_ROOT/poll-error-linked-marker"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  chmod 700 "$home/state"
  target="$home/external-error"
  printf 'relay returned HTTP 401\n' > "$target"
  ln -s "$target" "$home/state/x-poll.error"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-linked-marker FAKE_POLL_CODE=401 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll linked marker diagnostic exit"
  [ "$out" = "x-mode-error relay returned HTTP 401" ] \
    || fail "poll must not dedupe through a linked diagnostic marker (got: $out)"
  [ "$(cat "$target")" = "relay returned HTTP 401" ] \
    || fail "poll must not write through a linked diagnostic marker"
  [ -L "$home/state/x-poll.error" ] || fail "poll must not replace a rejected linked diagnostic marker"

  home="$TMP_ROOT/poll-error-hardlink-marker"; mkdir -p "$home/state"
  fakebin=$(make_fake_curl "$home")
  chmod 700 "$home/state"
  marker="$home/state/x-poll.error"
  hardlink="$home/state/x-poll.alias"
  printf 'relay returned HTTP 401\n' > "$marker"
  chmod 600 "$marker"
  ln "$marker" "$hardlink"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-hard-marker FAKE_POLL_CODE=401 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll hardlinked marker diagnostic exit"
  [ "$out" = "x-mode-error relay returned HTTP 401" ] \
    || fail "poll must not dedupe through a hardlinked diagnostic marker (got: $out)"
  [ "$(cat "$marker")" = "relay returned HTTP 401" ] || fail "poll must preserve the hardlinked marker"
  [ "$(cat "$hardlink")" = "relay returned HTTP 401" ] || fail "poll must preserve the marker hardlink peer"
  assert_no_private_artifact_temps "$home/state"
  pass "fm-x-poll diagnostic markers use private guarded publication"
}

test_poll_question_stashes_and_marks() {
  local home fakebin out rc body
  home="$TMP_ROOT/poll-q"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-q\n' > "$home/.env"
  body='{"request_id":"req-7","tweet_id":"555","author_id":"42","text":"what are you building?"}'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll question exit"
  [ "$out" = "x-mention req-7" ] || fail "poll must print compact marker (got: $out)"
  assert_present "$home/state/x-inbox/req-7.json" "poll must stash the question"
  [ "$(jq -r .text "$home/state/x-inbox/req-7.json")" = "what are you building?" ] \
    || fail "stashed inbox must preserve the question text"
  [ "$(jq -r .tweet_id "$home/state/x-inbox/req-7.json")" = "555" ] \
    || fail "stashed inbox must preserve the full object"
  pass "fm-x-poll stashes the question and prints the compact marker"
}

test_poll_mentions_wake_once_per_durable_offer() {
  local home fakebin out rc body marker
  home="$TMP_ROOT/poll-offer-dedupe"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-offer\n' > "$home/.env"
  body='{"request_id":"req-repeat","platform":"discord","reply_max_chars":1900,"text":"status?"}'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000000 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "first offered mention poll exit"
  [ "$out" = "x-mention req-repeat" ] \
    || fail "a newly offered mention must wake once (got: $out)"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000030 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "repeated pending mention poll exit"
  [ -z "$out" ] || fail "an already offered pending mention must stay silent (got: $out)"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_DISMISS_CODE=200 "$ROOT/bin/fm-x-dismiss.sh" req-repeat); rc=$?
  expect_code 0 "$rc" "successful dismiss before relay re-offer exit"
  [ "$out" = "req-repeat" ] || fail "the dismiss fixture must succeed before the re-offer"
  rm -f "$home/state/x-inbox/req-repeat.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000060 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "post-answer re-offer poll exit"
  [ -z "$out" ] || fail "a relay re-offer after inbox cleanup must stay silent (got: $out)"
  assert_absent "$home/state/x-inbox/req-repeat.json" \
    "a suppressed post-answer re-offer must not recreate the drained inbox"
  marker="$home/state/x-context/req-repeat.offered.json"
  assert_present "$marker" "the durable offer marker must survive inbox cleanup"
  rm -f "$marker"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000090 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "mention re-offer after local marker loss exit"
  [ "$out" = "x-mention req-repeat" ] \
    || fail "a re-offer after local marker loss must wake once (got: $out)"
  body='{"request_id":"req-new","platform":"discord","reply_max_chars":1900,"text":"new status?"}'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700000120 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "genuinely new mention poll exit"
  [ "$out" = "x-mention req-new" ] \
    || fail "a genuinely new request_id must wake once (got: $out)"
  marker="$home/state/x-context/req-new.offered.json"
  [ "$(path_mode "$marker")" = 600 ] \
    || fail "the durable offer marker must be a private file"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_NOW_OVERRIDE=1700604921 \
    FMX_RELAY_URL="https://relay.test" FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "mention re-offer after marker expiry exit"
  [ "$out" = "x-mention req-new" ] \
    || fail "a re-offer after the bounded marker expiry must wake once (got: $out)"
  pass "fm-x-poll wakes once per durable request offer across inbox cleanup"
}

test_poll_offer_claim_failure_reports_once() {
  local home fakebin out rc body
  home="$TMP_ROOT/poll-offer-claim-failure"; mkdir -p "$home/state" "$home/external-context"
  fakebin=$(make_fake_curl "$home")
  chmod 700 "$home/state"
  ln -s "$home/external-context" "$home/state/x-context"
  body='{"request_id":"req-claim-failure","text":"status?"}'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-claim-failure FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "first offer claim failure poll exit"
  [ "$out" = "x-mode-error cannot record mention offer" ] \
    || fail "an offer claim failure must emit one diagnostic (got: $out)"
  assert_present "$home/state/x-poll.claim-error" "offer claim failure must write a dedupe marker"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-claim-failure FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "repeated offer claim failure poll exit"
  [ -z "$out" ] || fail "a repeated offer claim failure must stay silent (got: $out)"
  assert_present "$home/state/x-poll.claim-error" "a repeated offer claim failure must retain its dedupe marker"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-claim-failure FAKE_POLL_CODE=204 \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "no-pending poll after offer claim failure exit"
  [ -z "$out" ] || fail "a no-pending poll must stay silent after an offer claim failure (got: $out)"
  assert_present "$home/state/x-poll.claim-error" \
    "a no-pending poll must retain the offer claim dedupe marker"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-claim-failure FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "re-offered claim failure poll exit"
  [ -z "$out" ] || fail "a re-offered claim failure must stay silent (got: $out)"
  rm "$home/state/x-context"
  mkdir "$home/state/x-context"
  chmod 700 "$home/state/x-context"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-claim-failure FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "recovered offer claim poll exit"
  [ "$out" = "x-mention req-claim-failure" ] \
    || fail "a recovered offer claim must emit the mention wake (got: $out)"
  assert_absent "$home/state/x-poll.claim-error" "a successful offer claim must clear the diagnostic marker"
  pass "fm-x-poll retains offer claim diagnostics until recovery"
}

test_poll_preserves_conversation_context() {
  local home fakebin out rc body f
  home="$TMP_ROOT/poll-ctx"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-c\n' > "$home/.env"
  # A follow-up reply: the relay includes in_reply_to with the parent tweet.
  body='{"request_id":"req-c","tweet_id":"9","author_id":"42","text":"and then what?","in_reply_to":{"author_handle":"@asker","text":"are you shipping today?"}}'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll conversation exit"
  [ "$out" = "x-mention req-c" ] || fail "poll must mark the follow-up mention (got: $out)"
  f="$home/state/x-inbox/req-c.json"
  assert_present "$f" "poll must stash the follow-up"
  [ "$(jq -r '.in_reply_to.author_handle' "$f")" = "@asker" ] \
    || fail "inbox must preserve in_reply_to.author_handle for continuity"
  [ "$(jq -r '.in_reply_to.text' "$f")" = "are you shipping today?" ] \
    || fail "inbox must preserve in_reply_to.text for continuity"
  # A fresh, standalone mention: in_reply_to is null and round-trips as null.
  home="$TMP_ROOT/poll-ctx-fresh"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-c\n' > "$home/.env"
  body='{"request_id":"req-f","tweet_id":"10","author_id":"42","text":"what are you up to?","in_reply_to":null}'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll fresh-mention exit"
  [ "$(jq -r '.in_reply_to' "$home/state/x-inbox/req-f.json")" = "null" ] \
    || fail "a fresh mention must round-trip in_reply_to as null"
  pass "fm-x-poll preserves in_reply_to conversation context in the inbox"
}

# The Discord support-thread shape from the inbound-screenshot incident: the
# mention itself carries no media while the thread starter holds the reporter's
# screenshots. The responder can only look at what the stash keeps, so every
# inbound media URL has to survive the poll, and the poll itself must leave the
# fetching to the agent rather than pulling third-party bytes on the poll path.
test_poll_preserves_inbound_attachment_urls() {
  local home fakebin log out rc body f img1 img2 doc urls
  home="$TMP_ROOT/poll-inbound-urls"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-inbound\n' > "$home/.env"
  img1="https://cdn.discordapp.com/attachments/1012345678900020080/1234567891233211234/IMG_2718.png?ex=65d903de&is=65c68ede&hm=2481f30d"
  img2="https://cdn.discordapp.com/attachments/1012345678900020080/1234567891233211235/IMG_2717.png?ex=65d903de&is=65c68ede&hm=2481f30e"
  doc="https://cdn.discordapp.com/attachments/1012345678900020080/1234567891233211236/trace.log"
  body=$(jq -cn --arg u1 "$img1" --arg u2 "$img2" --arg doc "$doc" '{
    request_id: "req-inbound",
    tweet_id: "discord:1",
    author_id: "42",
    text: "any idea what is going on here?",
    images: [],
    attachments: [],
    in_reply_to: {author_handle: "@reporter", text: "the upload keeps failing"},
    in_reply_to_chain: [
      {
        author_handle: "@reporter",
        kind: "thread_starter",
        text: "the upload keeps failing",
        images: [{type: "photo", url: $u1}, {type: "photo", url: $u2}],
        attachments: [{filename: "trace.log", content_type: "text/plain", url: $doc}]
      }
    ]
  }')
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll inbound-attachment exit"
  [ "$out" = "x-mention req-inbound" ] \
    || fail "an attachment-bearing mention must wake once (got: $out)"
  f="$home/state/x-inbox/req-inbound.json"
  assert_present "$f" "poll must stash the attachment-bearing mention"
  # Whole-payload completeness: the responder reads the stash, so anything the
  # relay sent and the stash dropped would be invisible to it.
  [ "$(jq -S . "$f")" = "$(printf '%s' "$body" | jq -S .)" ] \
    || fail "the stashed mention must preserve the relay payload in full"
  [ "$(jq -r '.images | length' "$f")" = 0 ] \
    || fail "an empty top-level image list must survive as empty"
  [ "$(jq -r '.in_reply_to_chain[0].kind' "$f")" = "thread_starter" ] \
    || fail "the thread-starter chain entry must survive the poll"
  [ "$(jq -r '.in_reply_to_chain[0].images[0].url' "$f")" = "$img1" ] \
    || fail "the first thread-starter screenshot URL must survive intact"
  [ "$(jq -r '.in_reply_to_chain[0].images[1].url' "$f")" = "$img2" ] \
    || fail "the second thread-starter screenshot URL must survive intact"
  [ "$(jq -r '.in_reply_to_chain[0].attachments[0].url' "$f")" = "$doc" ] \
    || fail "a non-image chain attachment must survive the poll"
  [ "$(jq -r '.in_reply_to_chain[0].attachments[0].filename' "$f")" = "trace.log" ] \
    || fail "a chain attachment must keep its filename"
  urls=$(grep '^url=' "$log" 2>/dev/null || true)
  [ "$urls" = "url=https://relay.test/connector/poll" ] \
    || fail "the poll must be the only fetched URL (got: $urls)"
  pass "fm-x-poll preserves inbound attachment URLs for the responder"
}

test_poll_inbox_commit_failure_reports_error() {
  local home fakebin out rc body
  home="$TMP_ROOT/poll-mv-fail"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  cat > "$fakebin/mv" <<'SH'
#!/usr/bin/env bash
dest=
for arg in "$@"; do
  dest=$arg
done
case "$dest" in
  */x-inbox/*) exit 1 ;;
esac
exec /bin/mv "$@"
SH
  chmod +x "$fakebin/mv"
  printf 'FMX_PAIRING_TOKEN=tok-q\n' > "$home/.env"
  body='{"request_id":"req-rename","tweet_id":"555","author_id":"42","text":"what are you building?"}'
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll inbox commit failure exit"
  [ "$out" = "x-mode-error cannot write inbox" ] \
    || fail "poll inbox commit failure must emit an error, not a wake marker (got: $out)"
  assert_absent "$home/state/x-inbox/req-rename.json" "poll must not report a committed inbox file that was not created"
  assert_absent "$home/state/x-inbox/req-rename.json.tmp" "poll must clean up the failed inbox temp file"
  assert_present "$home/state/x-poll.error" "poll inbox commit failure must write a dedupe marker"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll repeated inbox commit failure exit"
  [ -z "$out" ] || fail "repeated poll inbox commit failure must be quiet after the first diagnostic (got: $out)"
  rm -f "$fakebin/mv"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll recovered inbox commit failure exit"
  [ "$out" = "x-mention req-rename" ] \
    || fail "poll must emit the mention marker once the inbox write succeeds (got: $out)"
  assert_absent "$home/state/x-poll.error" "successful inbox write must clear the diagnostic marker"
  pass "fm-x-poll reports inbox commit failures without emitting a mention wake"
}

test_poll_inbox_private_publication_rejects_unsafe_paths() {
  local home fakebin out rc body target dir dest hardlink
  body='{"request_id":"req-x","tweet_id":"555","author_id":"42","text":"what are you building?"}'

  home="$TMP_ROOT/poll-inbox-linked-dir"; mkdir -p "$home/state" "$home/external"
  fakebin=$(make_fake_curl "$home")
  ln -s "$home/external" "$home/state/x-inbox"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-linked FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll linked inbox dir exit"
  [ "$out" = "x-mode-error cannot write inbox" ] \
    || fail "poll must report a linked inbox directory as a write failure (got: $out)"
  assert_absent "$home/external/req-x.json" "poll must not write through a linked inbox directory"
  [ -L "$home/state/x-inbox" ] || fail "poll must leave the rejected inbox symlink in place"

  home="$TMP_ROOT/poll-inbox-public-dir"; mkdir -p "$home/state/x-inbox"
  fakebin=$(make_fake_curl "$home")
  chmod 755 "$home/state/x-inbox"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-public FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll public inbox dir exit"
  [ "$out" = "x-mode-error cannot write inbox" ] \
    || fail "poll must reject a nonprivate inbox directory (got: $out)"
  assert_absent "$home/state/x-inbox/req-x.json" "poll must not publish into a nonprivate inbox directory"
  assert_no_private_artifact_temps "$home/state/x-inbox"

  home="$TMP_ROOT/poll-inbox-linked-dest"; mkdir -p "$home/state/x-inbox"
  fakebin=$(make_fake_curl "$home")
  chmod 700 "$home/state/x-inbox"
  target="$home/external-target.json"
  printf 'external sentinel\n' > "$target"
  ln -s "$target" "$home/state/x-inbox/req-x.json"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-linkdest FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll linked inbox destination exit"
  [ "$out" = "x-mode-error cannot write inbox" ] \
    || fail "poll must reject a linked inbox destination (got: $out)"
  [ "$(cat "$target")" = "external sentinel" ] || fail "poll must not write through a linked inbox destination"
  [ -L "$home/state/x-inbox/req-x.json" ] || fail "poll must not replace a rejected linked destination"
  assert_no_private_artifact_temps "$home/state/x-inbox"

  home="$TMP_ROOT/poll-inbox-hardlink-dest"; mkdir -p "$home/state/x-inbox"
  fakebin=$(make_fake_curl "$home")
  chmod 700 "$home/state/x-inbox"
  dest="$home/state/x-inbox/req-x.json"
  hardlink="$home/state/x-inbox/req-x.alias"
  printf '{"request_id":"req-x","text":"old"}\n' > "$dest"
  chmod 600 "$dest"
  ln "$dest" "$hardlink"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-hard FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll hardlinked inbox destination exit"
  [ "$out" = "x-mode-error cannot write inbox" ] \
    || fail "poll must reject a hardlinked inbox destination (got: $out)"
  [ "$(jq -r .text "$dest")" = "old" ] || fail "poll must preserve a rejected hardlinked destination"
  [ "$(jq -r .text "$hardlink")" = "old" ] || fail "poll must preserve the hardlink peer"
  assert_no_private_artifact_temps "$home/state/x-inbox"

  home="$TMP_ROOT/poll-inbox-private-success"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_PAIRING_TOKEN=tok-ok FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll private inbox success exit"
  [ "$out" = "x-mention req-x" ] || fail "poll must still emit a wake after private publication (got: $out)"
  dir="$home/state/x-inbox"
  [ "$(path_mode "$dir")" = 700 ] || fail "poll must create the inbox directory as private"
  [ "$(path_mode "$dir/req-x.json")" = 600 ] || fail "poll must publish the inbox file as private"
  assert_no_private_artifact_temps "$dir"
  pass "fm-x-poll publishes inbox records only through private guarded artifacts"
}

test_poll_rejects_unsafe_request_id() {
  local home fakebin out rc
  home="$TMP_ROOT/poll-evil"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-e\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY='{"request_id":"../../etc/x","text":"hi"}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll unsafe id exit"
  [ -z "$out" ] || fail "poll must not emit a marker for an unsafe request_id (got: $out)"
  assert_absent "$home/state/x-inbox/../../etc/x.json" "poll must not write outside the inbox"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY='{"request_id":".hidden","text":"hi"}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll hidden id exit"
  [ -z "$out" ] || fail "poll must not emit a marker for a hidden request_id (got: $out)"
  assert_absent "$home/state/x-inbox/.hidden.json" "poll must not stash a hidden inbox file"
  pass "fm-x-poll rejects an unsafe request_id (path-traversal guard)"
}

test_reply_success_posts_request_bound_only() {
  local home fakebin log out rc keys
  home="$TMP_ROOT/reply-ok"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-r\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-7" "Aye, charting a couple of fixes."); rc=$?
  expect_code 0 "$rc" "reply success exit"
  [ "$out" = "req-7" ] || fail "reply must echo only the request_id (got: $out)"
  assert_grep "url=https://relay.test/connector/answer" "$log" "reply must POST /connector/answer"
  assert_grep "method=POST" "$log" "reply must use POST"
  assert_grep "auth=Authorization: Bearer tok-r" "$log" "reply must send the bearer token"
  grep '^argv=' "$log" | grep -F 'tok-r' >/dev/null 2>&1 \
    && fail "reply must not expose the bearer token in curl argv"
  # The body must be exactly {request_id, text} - never a tweet id.
  local data
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  [ "$(printf '%s' "$data" | jq -r .request_id)" = "req-7" ] || fail "reply body request_id"
  [ "$(printf '%s' "$data" | jq -r .text)" = "Aye, charting a couple of fixes." ] || fail "reply body text"
  keys=$(printf '%s' "$data" | jq -r 'keys|join(",")')
  [ "$keys" = "request_id,text" ] || fail "reply body must carry only request_id,text (got: $keys)"
  pass "fm-x-reply posts a request-bound answer and echoes only the request_id"
}

test_reply_non_2xx_fails() {
  local home fakebin out rc err
  home="$TMP_ROOT/reply-500"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  err="$home/err.txt"
  printf 'FMX_PAIRING_TOKEN=tok-r\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_ANSWER_CODE=500 \
    "$ROOT/bin/fm-x-reply.sh" "req-7" "hi" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "reply must exit non-zero on a non-2xx response"
  assert_grep "HTTP 500" "$err" "reply must report the failing status"
  pass "fm-x-reply exits non-zero on a non-2xx relay response"
}

test_reply_auth_header_tempfile_cleans_up_on_interrupted_post() {
  local home fakebin log out rc auth_file
  home="$TMP_ROOT/reply-auth-interrupt"; mkdir -p "$home"
  fakebin=$(fm_fakebin "$home")
  log="$home/auth-file.txt"
  cat > "$fakebin/curl" <<'SH'
#!/usr/bin/env bash
auth_file=
while [ $# -gt 0 ]; do
  case "$1" in
    -H)
      case "$2" in @*) auth_file=${2#@} ;; esac
      shift 2
      ;;
    -o|-w|-X|-m|--data|--data-binary) shift 2 ;;
    -s) shift ;;
    *) shift ;;
  esac
done
printf '%s\n' "$auth_file" > "$FAKE_AUTH_FILE_LOG"
kill -TERM "$PPID"
exit 143
SH
  chmod +x "$fakebin/curl"
  printf 'FMX_PAIRING_TOKEN=tok-clean\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_AUTH_FILE_LOG="$log" \
    "$ROOT/bin/fm-x-reply.sh" "req-clean" "Hello." 2>"$home/err"); rc=$?
  [ "$rc" -ne 0 ] || fail "interrupted relay post must fail"
  [ -z "$out" ] || fail "interrupted relay post must not echo the request_id (got: $out)"
  auth_file=$(cat "$log")
  [ -n "$auth_file" ] || fail "fake curl must record the auth header temp file"
  [ ! -e "$auth_file" ] || fail "auth header temp file must be removed after an interrupted post"
  pass "fm-x-reply cleans up auth header temp files on interrupted posts"
}

test_reply_usage_error() {
  local home rc err
  home="$TMP_ROOT/reply-usage"; mkdir -p "$home"
  err="$home/err.txt"
  PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-reply.sh" "only-one" >/dev/null 2>"$err"; rc=$?
  expect_code 2 "$rc" "reply usage error exit"
  assert_grep "--image <path>" "$err" "reply usage must mention --image"
  pass "fm-x-reply rejects missing arguments with a usage error"
}

test_reply_help_mentions_image() {
  local home out rc
  home="$TMP_ROOT/reply-help"; mkdir -p "$home"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" "$ROOT/bin/fm-x-reply.sh" --help); rc=$?
  expect_code 0 "$rc" "reply --help exit"
  assert_contains "$out" "--image <path>" "reply help must mention --image"
  assert_contains "$out" "threaded replies attach it to the opener tweet" \
    "reply help must document thread image placement"
  pass "fm-x-reply --help makes image support discoverable"
}

test_reply_whitespace_text_rejected() {
  local home out rc err
  home="$TMP_ROOT/reply-whitespace"; mkdir -p "$home"
  err="$home/err.txt"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" "req-space" "   " 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply whitespace text exit"
  [ -z "$out" ] || fail "whitespace-only reply must not echo the request_id (got: $out)"
  assert_grep "empty reply text" "$err" "reply must reject whitespace-only text"
  assert_absent "$home/state/x-outbox/req-space.json" "whitespace-only dry-run must not record an outbox preview"
  pass "fm-x-reply rejects whitespace-only reply text"
}

# A mistyped flag must never become the posted text: `fm-x-reply.sh <id>
# --followup --final <text>` once posted the literal string "--final" publicly.
# Every refused form below must exit non-zero with a usage error and leave the
# dry-run outbox untouched; reply text starting with '-' stays possible only
# through --text-file or stdin.
test_reply_rejects_flag_like_arguments() {
  local home out rc err
  home="$TMP_ROOT/reply-arg-guard"; mkdir -p "$home"
  err="$home/err.txt"

  # The incident invocation: --final belongs to fm-x-followup.sh, not here.
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    "$ROOT/bin/fm-x-reply.sh" req-guard --followup --final "the real completion text" 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply --final-as-flag exit"
  assert_grep "unknown option '--final'" "$err" "reply must name the unknown option it refused"
  [ -z "$out" ] || fail "a refused reply must not echo the request_id (got: $out)"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-guard --bogus "hi" 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply unknown flag exit"
  assert_grep "unknown option '--bogus'" "$err" "reply must name the unknown flag it refused"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" --bogus "hi" 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply dash-leading request_id exit"
  assert_grep "unknown option '--bogus'" "$err" "reply must refuse a dash-leading request_id"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-guard "one" "two" 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply surplus positional exit"
  assert_grep "unexpected extra arguments" "$err" "reply must refuse extra positional arguments"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-guard --text-file /dev/null extra 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply --text-file with extra positional exit"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-guard - extra </dev/null 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply stdin marker with extra positional exit"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-guard "-leading dash text" 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply dash-leading positional text exit"
  assert_grep "unknown option '-leading dash text'" "$err" \
    "reply must refuse dash-leading positional text"

  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-guard --image --followup "text" 2>"$err"); rc=$?
  expect_code 2 "$rc" "reply flag-swallowing --image value exit"
  assert_grep "missing --image path" "$err" "reply must refuse a dash-leading --image value"

  # A dash-leading --text-file operand is refused whether or not a file by that
  # name exists, so an option can never be read as the reply text's source.
  local cwd="$home/cwd" operand
  mkdir -p "$cwd"
  for operand in --final --text-file -; do
    rm -f -- "$cwd/--final" "$cwd/--text-file"
    out=$(cd "$cwd" && PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
      "$ROOT/bin/fm-x-reply.sh" req-guard --text-file "$operand" </dev/null 2>"$err"); rc=$?
    expect_code 2 "$rc" "reply --text-file $operand exit (no such file)"
    assert_grep "missing --text-file path" "$err" "reply must refuse --text-file $operand with no such file"
    printf 'file named like an option\n' > "$cwd/--final"
    printf 'file named like an option\n' > "$cwd/--text-file"
    out=$(cd "$cwd" && PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
      "$ROOT/bin/fm-x-reply.sh" req-guard --text-file "$operand" </dev/null 2>"$err"); rc=$?
    expect_code 2 "$rc" "reply --text-file $operand exit (file present)"
    assert_grep "missing --text-file path" "$err" "reply must refuse --text-file $operand even when that file exists"
    [ -z "$out" ] || fail "a refused reply must not echo the request_id (got: $out)"
  done

  assert_absent "$home/state/x-outbox" "refused invocations must never write a dry-run outbox"

  # Text that legitimately starts with '-' still goes through --text-file or
  # stdin, and only there.
  printf -- '-leading dash text\n' > "$home/reply.txt"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-dash-file --text-file "$home/reply.txt" 2>"$err"); rc=$?
  expect_code 0 "$rc" "reply dash text via --text-file exit"
  [ "$(jq -r .text "$home/state/x-outbox/req-dash-file.json")" = "-leading dash text" ] \
    || fail "--text-file must accept text that starts with '-'"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" req-dash-stdin - <<<"-stdin dash text" 2>"$err"); rc=$?
  expect_code 0 "$rc" "reply dash text via stdin exit"
  [ "$(jq -r .text "$home/state/x-outbox/req-dash-stdin.json")" = "-stdin dash text" ] \
    || fail "stdin must accept text that starts with '-'"
  pass "fm-x-reply refuses unknown options and surplus positionals before recording anything"
}

test_poll_empty_text_is_silent() {
  local home fakebin out rc
  home="$TMP_ROOT/poll-empty-text"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-t\n' > "$home/.env"
  # A 200 with a request_id but an empty .text is not an actionable question.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY='{"request_id":"req-9","text":""}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll empty-text exit"
  [ -z "$out" ] || fail "poll must not emit a marker for an empty question (got: $out)"
  assert_absent "$home/state/x-inbox/req-9.json" "poll must not stash an empty question"
  # Same when .text is missing entirely.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY='{"request_id":"req-10"}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll missing-text exit"
  [ -z "$out" ] || fail "poll must not emit a marker when .text is absent (got: $out)"
  assert_absent "$home/state/x-inbox/req-10.json" "poll must not stash when .text is absent"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY='{"request_id":"req-11","text":" \n\t "}' \
    "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll whitespace-text exit"
  [ -z "$out" ] || fail "poll must not emit a marker for a whitespace-only question (got: $out)"
  assert_absent "$home/state/x-inbox/req-11.json" "poll must not stash a whitespace-only question"
  pass "fm-x-poll requires a non-empty question before waking"
}

test_reply_text_file_and_stdin() {
  local home fakebin log data rc out
  home="$TMP_ROOT/reply-input"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-r\n' > "$home/.env"
  # --text-file: text with shell metacharacters must survive verbatim (no shell
  # expansion) because it never touches a shell command line.
  log="$home/file.log"
  # shellcheck disable=SC2016  # single quotes are deliberate: the metacharacters must stay literal
  printf '%s' 'Aye $(whoami) & "fixes" `now`' > "$home/reply.txt"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-1" --text-file "$home/reply.txt"); rc=$?
  expect_code 0 "$rc" "reply --text-file exit"
  [ "$out" = "req-1" ] || fail "reply --text-file must echo only the request_id (got: $out)"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  # shellcheck disable=SC2016  # single quotes are deliberate: comparing against the literal text
  [ "$(printf '%s' "$data" | jq -r .text)" = 'Aye $(whoami) & "fixes" `now`' ] \
    || fail "reply --text-file must send the text verbatim, unexpanded"
  # stdin form.
  log="$home/stdin.log"
  out=$(printf '%s' 'reply via stdin' | PATH="$fakebin:$BASE_PATH" FM_HOME="$home" \
    FMX_RELAY_URL="https://relay.test" FAKE_CURL_LOG="$log" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-2" -); rc=$?
  expect_code 0 "$rc" "reply stdin exit"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  [ "$(printf '%s' "$data" | jq -r .text)" = 'reply via stdin' ] \
    || fail "reply via stdin must send the piped text"
  pass "fm-x-reply accepts the reply via --text-file and stdin (safe, unexpanded)"
}

test_reply_dry_run_records_not_posts() {
  local home fakebin log out rc
  home="$TMP_ROOT/reply-dry"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-d\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_DRY_RUN=1 FAKE_CURL_LOG="$log" \
    "$ROOT/bin/fm-x-reply.sh" "req-1" "Aye, a couple of fixes underway." 2>"$home/err"); rc=$?
  expect_code 0 "$rc" "dry-run reply exit"
  [ "$out" = "req-1" ] || fail "dry-run must still echo the request_id (got: $out)"
  # It must NOT have posted: the fake curl is never invoked, so no POST is logged.
  [ -f "$log" ] && grep -q "method=POST" "$log" && fail "dry-run must not POST to the relay"
  assert_present "$home/state/x-outbox/req-1.json" "dry-run must record the would-be reply"
  [ "$(jq -r .text "$home/state/x-outbox/req-1.json")" = "Aye, a couple of fixes underway." ] \
    || fail "outbox record must hold the would-be reply text"
  [ "$(jq -r .request_id "$home/state/x-outbox/req-1.json")" = "req-1" ] \
    || fail "outbox record must hold the request_id"
  assert_grep "DRY RUN" "$home/err" "dry-run must surface a DRY RUN summary on stderr"
  pass "fm-x-reply dry-run records the would-be reply and never posts"
}

test_reply_dry_run_needs_no_token() {
  local home out rc
  home="$TMP_ROOT/reply-dry-notoken"; mkdir -p "$home"
  # No token at all: dry-run still previews (it neither authenticates nor posts).
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" "req-2" "preview without creds" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "dry-run no-token exit"
  [ "$out" = "req-2" ] || fail "dry-run without a token must still echo the request_id (got: $out)"
  assert_present "$home/state/x-outbox/req-2.json" "dry-run without a token must still record the preview"
  pass "fm-x-reply dry-run works without a token"
}

test_reply_dry_run_from_env_file() {
  local home fakebin log out rc
  home="$TMP_ROOT/reply-dry-env"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  # FMX_DRY_RUN read from .env (not just the environment).
  printf 'FMX_PAIRING_TOKEN=tok-d\nFMX_DRY_RUN=1\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" "$ROOT/bin/fm-x-reply.sh" "req-3" "from dotenv" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "dry-run-from-.env exit"
  [ "$out" = "req-3" ] || fail "dry-run from .env must echo the request_id (got: $out)"
  [ -f "$log" ] && grep -q "method=POST" "$log" && fail "dry-run from .env must not POST"
  assert_present "$home/state/x-outbox/req-3.json" "dry-run from .env must record the preview"
  pass "fm-x-reply honors FMX_DRY_RUN from .env"
}

test_reply_empty_env_dry_run_overrides_env_file() {
  local home fakebin log out rc
  home="$TMP_ROOT/reply-dry-empty-env"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-d\nFMX_DRY_RUN=1\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_DRY_RUN='' FAKE_CURL_LOG="$log" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-5" "empty env disables dry run" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "dry-run empty-env override exit"
  [ "$out" = "req-5" ] || fail "empty dry-run env override must still echo the request_id (got: $out)"
  assert_grep "method=POST" "$log" "empty dry-run env override must post instead of previewing"
  assert_absent "$home/state/x-outbox/req-5.json" "empty dry-run env override must not record an outbox preview"
  pass "fm-x-reply lets an explicitly empty dry-run env override .env"
}

test_reply_dry_run_fails_when_outbox_unwritable() {
  local home err out rc
  home="$TMP_ROOT/reply-dry-unwritable"; mkdir -p "$home/state"
  err="$home/err.txt"
  printf '%s\n' 'not a directory' > "$home/state/x-outbox"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" "req-4" "preview text" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "dry-run must fail when it cannot record the preview"
  [ -z "$out" ] || fail "dry-run record failure must not echo the request_id (got: $out)"
  assert_grep "cannot write dry-run outbox" "$err" "dry-run must explain the outbox failure"
  pass "fm-x-reply dry-run fails when it cannot record the preview"
}

test_reply_dry_run_outbox_private_publication_rejects_unsafe_paths() {
  local home out rc err target dest hardlink

  home="$TMP_ROOT/reply-outbox-linked-dir"; mkdir -p "$home/state" "$home/external"
  err="$home/err.txt"
  ln -s "$home/external" "$home/state/x-outbox"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-x "preview text" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "reply dry-run must reject a linked outbox directory"
  [ -z "$out" ] || fail "rejected linked outbox must not echo the request_id (got: $out)"
  assert_grep "cannot write dry-run outbox" "$err" "reply dry-run must report the linked outbox write failure"
  assert_absent "$home/external/req-x.json" "reply dry-run must not write through a linked outbox directory"

  home="$TMP_ROOT/reply-outbox-linked-dest"; mkdir -p "$home/state/x-outbox"
  err="$home/err.txt"
  chmod 700 "$home/state/x-outbox"
  target="$home/external-target.json"
  printf 'external sentinel\n' > "$target"
  ln -s "$target" "$home/state/x-outbox/req-x.json"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-x "preview text" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "reply dry-run must reject a linked outbox destination"
  [ "$(cat "$target")" = "external sentinel" ] || fail "reply dry-run must not write through a linked outbox destination"
  [ -L "$home/state/x-outbox/req-x.json" ] || fail "reply dry-run must not replace a rejected linked destination"
  assert_no_private_artifact_temps "$home/state/x-outbox"

  home="$TMP_ROOT/reply-outbox-hardlink-dest"; mkdir -p "$home/state/x-outbox"
  err="$home/err.txt"
  chmod 700 "$home/state/x-outbox"
  dest="$home/state/x-outbox/req-x.json"
  hardlink="$home/state/x-outbox/req-x.alias"
  printf '{"request_id":"req-x","text":"old"}\n' > "$dest"
  chmod 600 "$dest"
  ln "$dest" "$hardlink"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-x "preview text" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "reply dry-run must reject a hardlinked outbox destination"
  [ "$(jq -r .text "$dest")" = "old" ] || fail "reply dry-run must preserve a rejected hardlinked destination"
  [ "$(jq -r .text "$hardlink")" = "old" ] || fail "reply dry-run must preserve the hardlink peer"
  assert_no_private_artifact_temps "$home/state/x-outbox"

  home="$TMP_ROOT/reply-outbox-wrong-mode-dest"; mkdir -p "$home/state/x-outbox"
  err="$home/err.txt"
  chmod 700 "$home/state/x-outbox"
  dest="$home/state/x-outbox/req-x.json"
  printf '{"request_id":"req-x","text":"old"}\n' > "$dest"
  chmod 644 "$dest"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-x "preview text" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "reply dry-run must reject a wrong-mode outbox destination"
  [ "$(jq -r .text "$dest")" = "old" ] || fail "reply dry-run must preserve a rejected wrong-mode destination"
  [ "$(path_mode "$dest")" = 644 ] || fail "reply dry-run must leave a rejected wrong-mode destination unchanged"
  assert_no_private_artifact_temps "$home/state/x-outbox"

  home="$TMP_ROOT/reply-outbox-private-success"; mkdir -p "$home"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-x "preview text" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "reply private outbox success exit"
  [ "$out" = "req-x" ] || fail "reply dry-run must still echo the request_id after private publication (got: $out)"
  [ "$(path_mode "$home/state/x-outbox")" = 700 ] || fail "reply dry-run must create the outbox directory as private"
  [ "$(path_mode "$home/state/x-outbox/req-x.json")" = 600 ] || fail "reply dry-run must publish the outbox file as private"
  assert_no_private_artifact_temps "$home/state/x-outbox"
  pass "fm-x-reply dry-run publishes outbox records only through private guarded artifacts"
}

test_split_thread_lib() {
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-x-lib.sh"
  local out n last rejoin maxlen txt
  # A reply that fits one tweet stays a single, UNNUMBERED chunk.
  out=$(printf 'Aye, all shipshape.' | fmx_split_thread 280 25)
  [ "$(printf '%s' "$out" | jq 'length')" = "1" ] || fail "short reply must be one chunk"
  [ "$(printf '%s' "$out" | jq -r '.[0]')" = "Aye, all shipshape." ] || fail "short reply must be verbatim and unnumbered"
  # A long reply splits on word boundaries; every chunk within the limit; lossless.
  txt="alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november"
  out=$(printf '%s' "$txt" | fmx_split_thread 30 25)
  n=$(printf '%s' "$out" | jq 'length')
  [ "$n" -gt 1 ] || fail "a long reply must split into more than one chunk"
  maxlen=$(printf '%s' "$out" | jq 'map(length)|max')
  [ "$maxlen" -le 30 ] || fail "every thread chunk must be within the limit (got max $maxlen)"
  last=$(printf '%s' "$out" | jq -r '.[0]')
  case "$last" in *" (1/$n)") : ;; *) fail "chunks must be numbered (k/n): $last" ;; esac
  rejoin=$(printf '%s' "$out" | jq -r 'map(sub(" \\([0-9]+/[0-9]+\\)$";""))|join(" ")')
  [ "$rejoin" = "$txt" ] || fail "thread must rejoin losslessly (got: $rejoin)"
  # A single over-long word is hard-split so no chunk exceeds the limit.
  out=$(printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' | fmx_split_thread 20 25)
  [ "$(printf '%s' "$out" | jq 'map(length)|max')" -le 20 ] || fail "over-long word must hard-split within the limit"
  # The cap bounds the thread; a truncated thread is marked with an ellipsis.
  out=$(printf 'one two three four five six seven eight nine ten' | fmx_split_thread 20 2)
  [ "$(printf '%s' "$out" | jq 'length')" -le 2 ] || fail "thread must respect the cap"
  case "$(printf '%s' "$out" | jq -r '.[-1]')" in *…*) : ;; *) fail "a capped thread must mark truncation" ;; esac
  txt=$(cat <<'TXT'
Intro paragraph has enough words to make the reply split before the fenced block.

```bash
printf '%s\n' "hello from a fenced block"
printf '%s\n' "the marker must not land in here"
```

Final paragraph also has enough words to make the reply split after the fenced block.
TXT
)
  out=$(printf '%s' "$txt" | fmx_split_thread 120 25)
  [ "$(printf '%s' "$out" | jq 'length')" -gt 1 ] || fail "fenced markdown reply must split"
  printf '%s' "$out" | jq -e \
    'all(.[]; (((gsub(" \\([0-9]+/[0-9]+\\)$"; "") | split("```") | length) - 1) % 2) == 0)' \
    >/dev/null || fail "thread chunks must not leave an open code fence"
  printf '%s' "$out" | jq -e \
    'any(.[]; contains("```bash\nprintf") and contains("marker must not land in here\"") and contains("\n```"))' \
    >/dev/null || fail "the fenced code block must stay in one chunk"
  printf '%s' "$out" | jq -e \
    'all(.[] | split("\n")[]; (test("^[[:space:]]*```.* \\([0-9]+/[0-9]+\\)$") | not))' \
    >/dev/null || fail "numbering markers must not be appended to fenced-code boundary lines"
  pass "fmx_split_thread: word-boundary, fence-aware, within-limit, numbered, lossless, capped"
}

test_reply_single_no_texts() {
  local home out
  home="$TMP_ROOT/reply-single"; mkdir -p "$home"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-s "Short and sweet." 2>/dev/null)
  [ "$out" = "req-s" ] || fail "single dry-run must echo the request_id (got: $out)"
  jq -e 'has("texts")|not' "$home/state/x-outbox/req-s.json" >/dev/null || fail "a one-tweet reply must not include texts"
  [ "$(jq -r '.text' "$home/state/x-outbox/req-s.json")" = "Short and sweet." ] || fail "single reply text must be verbatim and unnumbered"
  pass "fm-x-reply keeps a concise reply as a single unnumbered tweet"
}

test_reply_thread_dry_run() {
  local home out long
  home="$TMP_ROOT/reply-thread"; mkdir -p "$home"
  long="The captain has me on a sign-in redirect fix, a docs tidy, and keeping the build green while other jobs run in the background today."
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_X_REPLY_MAX_CHARS=50 \
    "$ROOT/bin/fm-x-reply.sh" req-t "$long" 2>/dev/null)
  [ "$out" = "req-t" ] || fail "thread dry-run must echo the request_id (got: $out)"
  assert_present "$home/state/x-outbox/req-t.json" "thread dry-run must record the outbox preview"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-t.json" >/dev/null || fail "a long reply must record a texts[] thread"
  [ "$(jq '.texts|map(length)|max' "$home/state/x-outbox/req-t.json")" -le 50 ] || fail "each thread tweet must be within the limit"
  [ "$(jq -r '.text' "$home/state/x-outbox/req-t.json")" = "$(jq -r '.texts[0]' "$home/state/x-outbox/req-t.json")" ] || fail "text must equal the first chunk"
  pass "fm-x-reply auto-splits a long reply into a numbered thread (texts[])"
}

test_reply_discord_inbox_uses_discord_budget() {
  local home out reply
  home="$TMP_ROOT/reply-discord-budget"; private_artifact_dir "$home/state/x-inbox"
  jq -cn '{request_id:"req-discord",tweet_id:"discord:channel:message",text:"question"}' \
    > "$home/state/x-inbox/req-discord.json"
  private_artifact_file "$home/state/x-inbox/req-discord.json"
  reply=$(cat <<'TXT'
First paragraph stays intact in a single Discord reply even though it is comfortably over the X tweet budget.

```bash
printf '%s\n' "the code fence must remain intact"
printf '%s\n' "no numbering marker belongs here"
```

Final paragraph also remains in the same public Discord message because the total is far below the 1900 character split budget.
TXT
)
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-discord "$reply" 2>/dev/null)
  [ "$out" = "req-discord" ] || fail "Discord dry-run must echo the request_id (got: $out)"
  jq -e 'has("texts")|not' "$home/state/x-outbox/req-discord.json" >/dev/null \
    || fail "Discord reply below its message budget must not be split into texts[]"
  assert_contains "$(jq -r '.text' "$home/state/x-outbox/req-discord.json")" '```bash' \
    "Discord reply must preserve the fenced code block"
  pass "fm-x-reply uses the Discord inbox platform budget instead of the X tweet budget"
}

test_reply_x_inbox_still_uses_x_budget() {
  local home out long
  home="$TMP_ROOT/reply-x-budget"; private_artifact_dir "$home/state/x-inbox"
  jq -cn '{request_id:"req-x",tweet_id:"1234567890",text:"question"}' > "$home/state/x-inbox/req-x.json"
  private_artifact_file "$home/state/x-inbox/req-x.json"
  long="This X reply intentionally runs beyond the default tweet budget so it still needs a numbered thread on X. It has enough plain words to cross the limit while staying easy to split at word boundaries without code fences or platform ambiguity. The old default must remain intact for numeric tweet ids."
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-x "$long" 2>/dev/null)
  [ "$out" = "req-x" ] || fail "X dry-run must echo the request_id (got: $out)"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-x.json" >/dev/null \
    || fail "X reply over 280 characters must still split into texts[]"
  [ "$(jq '.texts|map(length)|max' "$home/state/x-outbox/req-x.json")" -le 280 ] \
    || fail "X reply chunks must stay within the default X budget"
  pass "fm-x-reply keeps numeric X requests on the X tweet budget"
}

test_reply_inbox_explicit_limit_wins() {
  local home out long
  home="$TMP_ROOT/reply-explicit-limit"; private_artifact_dir "$home/state/x-inbox"
  jq -cn '{request_id:"req-limit",platform:"discord",reply_max_chars:90,text:"question"}' \
    > "$home/state/x-inbox/req-limit.json"
  private_artifact_file "$home/state/x-inbox/req-limit.json"
  long="Discord normally has a much larger budget, but an explicit relay-provided reply_max_chars value must be honored when the payload carries one."
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-limit "$long" 2>/dev/null)
  [ "$out" = "req-limit" ] || fail "explicit-limit dry-run must echo the request_id (got: $out)"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-limit.json" >/dev/null \
    || fail "explicit reply_max_chars must force a split even on Discord"
  [ "$(jq '.texts|map(length)|max' "$home/state/x-outbox/req-limit.json")" -le 90 ] \
    || fail "explicit-limit chunks must stay within the relay-provided budget"
  pass "fm-x-reply prefers an explicit relay-provided reply limit"
}

test_reply_rejects_unsafe_inbox_context_reads() {
  local home out rc reply target dest hardlink
  reply="This reply is intentionally longer than a single X tweet, but shorter than a Discord message. If an unsafe inbox artifact is trusted it will stay one message; if it is rejected it will split at the default X budget, which is the fail-closed behavior for a local lookalike context record."

  home="$TMP_ROOT/reply-inbox-linked-dir"; mkdir -p "$home/state" "$home/external-inbox"
  jq -cn '{request_id:"req-linked-dir",platform:"discord",reply_max_chars:1900,text:"question"}' \
    > "$home/external-inbox/req-linked-dir.json"
  chmod 600 "$home/external-inbox/req-linked-dir.json"
  ln -s "$home/external-inbox" "$home/state/x-inbox"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-linked-dir "$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "reply linked inbox dir read exit"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-linked-dir.json" >/dev/null \
    || fail "reply must not trust a linked inbox directory for Discord budget context"

  home="$TMP_ROOT/reply-inbox-linked-file"; private_artifact_dir "$home/state/x-inbox"
  target="$home/external-inbox-record.json"
  jq -cn '{request_id:"req-linked-file",platform:"discord",reply_max_chars:1900,text:"question"}' > "$target"
  ln -s "$target" "$home/state/x-inbox/req-linked-file.json"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-linked-file "$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "reply linked inbox file read exit"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-linked-file.json" >/dev/null \
    || fail "reply must not trust a linked inbox file for Discord budget context"

  home="$TMP_ROOT/reply-inbox-hardlink-file"; private_artifact_dir "$home/state/x-inbox"
  dest="$home/state/x-inbox/req-hardlink.json"
  hardlink="$home/state/x-inbox/req-hardlink.alias"
  jq -cn '{request_id:"req-hardlink",platform:"discord",reply_max_chars:1900,text:"question"}' > "$dest"
  private_artifact_file "$dest"
  ln "$dest" "$hardlink"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-hardlink "$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "reply hardlinked inbox file read exit"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-hardlink.json" >/dev/null \
    || fail "reply must not trust a hardlinked inbox file for Discord budget context"
  [ "$(jq -r .platform "$dest")" = "discord" ] || fail "reply must leave a hardlinked inbox lookalike unchanged"

  home="$TMP_ROOT/reply-inbox-public-dir"; mkdir -p "$home/state/x-inbox"
  chmod 755 "$home/state/x-inbox"
  jq -cn '{request_id:"req-public-dir",platform:"discord",reply_max_chars:1900,text:"question"}' \
    > "$home/state/x-inbox/req-public-dir.json"
  private_artifact_file "$home/state/x-inbox/req-public-dir.json"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" req-public-dir "$reply" 2>/dev/null); rc=$?
  expect_code 0 "$rc" "reply public inbox dir read exit"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-public-dir.json" >/dev/null \
    || fail "reply must not trust a nonprivate inbox directory for Discord budget context"
  pass "fm-x-reply rejects unsafe inbox context artifacts"
}

test_reply_max_chars_floor_clamps_to_minimum() {
  local home out long
  home="$TMP_ROOT/reply-max-floor"; mkdir -p "$home"
  long="alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_X_REPLY_MAX_CHARS=49 \
    "$ROOT/bin/fm-x-reply.sh" req-floor "$long" 2>/dev/null)
  [ "$out" = "req-floor" ] || fail "reply max floor dry-run must echo the request_id (got: $out)"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-floor.json" >/dev/null || fail "a below-floor max must clamp to 50 and still split"
  [ "$(jq '.texts|map(length)|max' "$home/state/x-outbox/req-floor.json")" -le 50 ] || fail "clamped thread tweets must be within the 50 character floor"
  pass "fm-x-reply clamps a below-floor max to 50 characters"
}

test_reply_thread_live_posts_texts() {
  local home fakebin log out data
  home="$TMP_ROOT/reply-thread-live"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-th\n' > "$home/.env"
  # 50 is the configured minimum per-tweet budget; the text is well over it so it
  # must split into a multi-tweet thread.
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_X_REPLY_MAX_CHARS=50 FAKE_CURL_LOG="$log" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" req-l "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo")
  [ "$out" = "req-l" ] || fail "live thread must echo the request_id (got: $out)"
  assert_grep "method=POST" "$log" "live thread must POST"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  printf '%s' "$data" | jq -e '.texts and (.texts|length>1)' >/dev/null || fail "live thread POST body must carry texts[]"
  printf '%s' "$data" | jq -e '.text == .texts[0]' >/dev/null || fail "live thread text must equal the first chunk"
  pass "fm-x-reply posts a thread payload (texts[]) to the relay"
}

test_reply_image_live_posts_image_object() {
  local home fakebin log out rc data img expected
  home="$TMP_ROOT/reply-image-live"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  img="$home/diagram.png"
  make_sample_image "$img"
  expected=$(base64 < "$img" | tr -d '\n\r')
  printf 'FMX_PAIRING_TOKEN=tok-img\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-img" --image "$img" "Here is the illustration."); rc=$?
  expect_code 0 "$rc" "reply image live exit"
  [ "$out" = "req-img" ] || fail "image reply must echo only the request_id (got: $out)"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  [ "$(printf '%s' "$data" | jq -r '.image.media_type')" = "image/png" ] \
    || fail "image reply must detect PNG media_type"
  [ "$(printf '%s' "$data" | jq -r '.image.data_base64')" = "$expected" ] \
    || fail "image reply must include base64 image bytes"
  [ "$(printf '%s' "$data" | jq -r '.text')" = "Here is the illustration." ] \
    || fail "image reply must preserve text"
  pass "fm-x-reply --image posts an image object on answer"
}

test_reply_image_live_streams_payload_file() {
  local home fakebin log out rc data img i
  home="$TMP_ROOT/reply-image-stream"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  img="$home/large.png"
  make_sample_image "$img"
  i=0
  while [ "$i" -lt 4096 ]; do
    printf '0123456789abcdef0123456789abcdef' >> "$img"
    i=$((i + 1))
  done
  printf 'FMX_PAIRING_TOKEN=tok-img-stream\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-img-stream" --image "$img" "Here is the illustration."); rc=$?
  expect_code 0 "$rc" "streamed image reply exit"
  [ "$out" = "req-img-stream" ] || fail "streamed image reply must echo only the request_id (got: $out)"
  assert_grep "--data-binary @" "$log" "image reply must stream the POST body from a file"
  grep '^argv=' "$log" | tail -1 | grep -F 'data_base64' >/dev/null 2>&1 \
    && fail "image reply must not place image JSON in curl argv"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  printf '%s' "$data" | jq -e '.image.media_type == "image/png" and (.image.data_base64 | length > 100000)' >/dev/null \
    || fail "streamed image reply must still send the base64 image body"
  pass "fm-x-reply streams large image payloads outside curl argv"
}

test_reply_image_thread_dry_run_records_compact_marker() {
  local home fakebin log out rc img bytes
  home="$TMP_ROOT/reply-image-thread-dry"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  img="$home/illustration.webp"
  make_sample_image "$img"
  bytes=$(wc -c < "$img" | tr -d '[:space:]')
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 FMX_X_REPLY_MAX_CHARS=50 \
    FAKE_CURL_LOG="$log" \
    "$ROOT/bin/fm-x-reply.sh" "req-img-dry" --image "$img" \
    "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november" \
    2>"$home/err"); rc=$?
  expect_code 0 "$rc" "reply image dry-run exit"
  [ "$out" = "req-img-dry" ] || fail "image dry-run must echo the request_id (got: $out)"
  [ -f "$log" ] && grep -q "method=POST" "$log" && fail "image dry-run must not POST"
  assert_present "$home/state/x-outbox/req-img-dry.json" "image dry-run must record the preview"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-img-dry.json" >/dev/null \
    || fail "image dry-run thread must keep texts[]"
  [ "$(jq -r '.image.media_type' "$home/state/x-outbox/req-img-dry.json")" = "image/webp" ] \
    || fail "image dry-run marker must hold media_type"
  [ "$(jq -r '.image.bytes' "$home/state/x-outbox/req-img-dry.json")" = "$bytes" ] \
    || fail "image dry-run marker must hold byte count"
  [ "$(jq -r '.image.source_path' "$home/state/x-outbox/req-img-dry.json")" = "$img" ] \
    || fail "image dry-run marker must hold source_path"
  jq -e '.image | has("data_base64") | not' "$home/state/x-outbox/req-img-dry.json" >/dev/null \
    || fail "image dry-run marker must not include base64 bytes"
  pass "fm-x-reply dry-run records compact image metadata for threaded replies"
}

test_reply_image_dry_run_cleans_payload_temp_files() {
  local home tmpdir img out rc leftovers
  home="$TMP_ROOT/reply-image-temp-clean"; mkdir -p "$home"
  tmpdir="$home/tmp"; mkdir -p "$tmpdir"
  img="$home/preview.png"
  make_sample_image "$img"
  out=$(PATH="$BASE_PATH" TMPDIR="$tmpdir" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" "req-img-temp-clean" --image "$img" "Here is the image." \
    2>"$home/err"); rc=$?
  expect_code 0 "$rc" "reply image temp cleanup exit"
  [ "$out" = "req-img-temp-clean" ] || fail "image dry-run temp cleanup must echo the request_id (got: $out)"
  leftovers=$(find "$tmpdir" -type f -name 'fm-x-reply.*' -print)
  [ -z "$leftovers" ] || fail "reply temp files must be cleaned (left: $leftovers)"
  pass "fm-x-reply cleans image and payload temp files"
}

test_reply_image_path_errors_are_clear() {
  local home out rc err img
  home="$TMP_ROOT/reply-image-errors"; mkdir -p "$home"
  err="$home/err.txt"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" "req-missing" --image "$home/missing.png" "text" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "missing image path must fail"
  [ -z "$out" ] || fail "missing image path must not echo the request_id (got: $out)"
  assert_grep "image file does not exist" "$err" "missing image path must explain the error"
  img="$home/not-image.txt"
  printf 'not an image' > "$img"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" "req-badtype" --image "$img" "text" 2>"$err"); rc=$?
  [ "$rc" -ne 0 ] || fail "unsupported image path must fail"
  assert_grep "unsupported image media type" "$err" "unsupported image path must explain the error"
  out=$(PATH="$BASE_PATH" FM_HOME="$home" FMX_DRY_RUN=1 \
    "$ROOT/bin/fm-x-reply.sh" "req-noarg" --image 2>"$err"); rc=$?
  expect_code 2 "$rc" "missing --image argument exit"
  assert_grep "missing --image path" "$err" "missing --image argument must explain the error"
  pass "fm-x-reply --image rejects missing and unsupported image paths clearly"
}

# --- follow-up reply mode (--followup -> /connector/followup) ----------------

test_reply_followup_live_posts_to_followup_endpoint() {
  local home fakebin log out rc data keys
  home="$TMP_ROOT/reply-followup-live"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    FAKE_CURL_LOG="$log" FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-7" --followup "Done, captain - the fix has shipped."); rc=$?
  expect_code 0 "$rc" "followup live exit"
  [ "$out" = "req-7" ] || fail "followup must echo only the request_id (got: $out)"
  assert_grep "url=https://relay.test/connector/followup" "$log" "followup must POST /connector/followup"
  assert_grep "method=POST" "$log" "followup must use POST"
  assert_grep "auth=Authorization: Bearer tok-fu" "$log" "followup must send the bearer token"
  # The live body is identical to an answer: {request_id, text}, never a marker.
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  keys=$(printf '%s' "$data" | jq -r 'keys|join(",")')
  [ "$keys" = "request_id,text" ] || fail "followup live body must carry only request_id,text (got: $keys)"
  [ "$(printf '%s' "$data" | jq -r .request_id)" = "req-7" ] || fail "followup body request_id"
  pass "fm-x-reply --followup posts to /connector/followup with the same request-bound body"
}

test_reply_followup_409_marker_exits_distinctly() {
  local home fakebin out rc err
  home="$TMP_ROOT/reply-followup-409-marker"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  err="$home/err.txt"
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    FAKE_FOLLOWUP_CODE=409 FAKE_FOLLOWUP_BODY='{"error":"followup_unavailable"}' \
    "$ROOT/bin/fm-x-reply.sh" "req-409-marker" --followup "Late follow-up." 2>"$err"); rc=$?
  expect_code 9 "$rc" "followup 409 marker exit"
  [ -z "$out" ] || fail "followup 409 marker must not echo the request_id (got: $out)"
  assert_grep "confirmed followup_unavailable marker" "$err" \
    "followup 409 marker must be reflected in diagnostics"
  pass "fm-x-reply maps a followup_unavailable follow-up 409 to exit 9"
}

test_reply_followup_409_without_marker_still_exits_distinctly() {
  local home fakebin out rc err
  home="$TMP_ROOT/reply-followup-409-fallback"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  err="$home/err.txt"
  printf 'FMX_PAIRING_TOKEN=tok-fu\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    FAKE_FOLLOWUP_CODE=409 \
    "$ROOT/bin/fm-x-reply.sh" "req-409-bare" --followup "Late follow-up." 2>"$err"); rc=$?
  expect_code 9 "$rc" "followup bare 409 exit"
  [ -z "$out" ] || fail "followup bare 409 must not echo the request_id (got: $out)"
  assert_grep "marker absent" "$err" "bare followup 409 must use the fallback diagnostic"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    FAKE_FOLLOWUP_CODE=409 FAKE_FOLLOWUP_BODY='{"error":"some_other_conflict"}' \
    "$ROOT/bin/fm-x-reply.sh" "req-409-other" --followup "Late follow-up." 2>"$err"); rc=$?
  expect_code 9 "$rc" "followup unrelated-body 409 exit"
  [ -z "$out" ] || fail "followup unrelated-body 409 must not echo the request_id (got: $out)"
  assert_grep "marker absent" "$err" \
    "unrelated followup 409 body must still use the fallback diagnostic"
  pass "fm-x-reply maps every follow-up 409 to exit 9 even without the marker"
}

test_reply_answer_409_is_generic_failure() {
  local home fakebin out rc err
  home="$TMP_ROOT/reply-answer-409"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  err="$home/err.txt"
  printf 'FMX_PAIRING_TOKEN=tok-answer\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_ANSWER_CODE=409 FAKE_ANSWER_BODY='{"error":"followup_unavailable"}' \
    "$ROOT/bin/fm-x-reply.sh" "req-answer-409" "Normal answer." 2>"$err"); rc=$?
  expect_code 1 "$rc" "answer 409 exit"
  [ -z "$out" ] || fail "answer 409 must not echo the request_id (got: $out)"
  assert_grep "relay returned HTTP 409" "$err" "answer 409 must stay on the generic failure path"
  pass "fm-x-reply treats answer-endpoint 409 as a generic failure"
}

test_reply_followup_image_live_posts_image_object() {
  local home fakebin log out rc data img expected
  home="$TMP_ROOT/reply-followup-image-live"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  log="$home/curl.log"
  img="$home/result.jpg"
  make_sample_image "$img"
  expected=$(base64 < "$img" | tr -d '\n\r')
  printf 'FMX_PAIRING_TOKEN=tok-fu-img\n' > "$home/.env"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    FAKE_CURL_LOG="$log" FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-fu-img" --followup --image "$img" \
    "Done - here is the generated image."); rc=$?
  expect_code 0 "$rc" "followup image live exit"
  [ "$out" = "req-fu-img" ] || fail "followup image must echo only the request_id (got: $out)"
  assert_grep "url=https://relay.test/connector/followup" "$log" "image followup must hit followup endpoint"
  data=$(grep '^data=' "$log" | tail -1 | sed 's/^data=//')
  [ "$(printf '%s' "$data" | jq -r '.image.media_type')" = "image/jpeg" ] \
    || fail "image followup must detect JPEG media_type"
  [ "$(printf '%s' "$data" | jq -r '.image.data_base64')" = "$expected" ] \
    || fail "image followup must include base64 image bytes"
  pass "fm-x-reply --followup --image posts an image object"
}

test_reply_followup_flag_position_is_flexible() {
  local home fakebin log rc out
  home="$TMP_ROOT/reply-followup-pos"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-fp\n' > "$home/.env"
  printf '%s' 'done via file' > "$home/reply.txt"
  # --followup AFTER the text source must still select the followup endpoint.
  log="$home/after.log"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    FAKE_CURL_LOG="$log" FAKE_FOLLOWUP_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-a" --text-file "$home/reply.txt" --followup); rc=$?
  expect_code 0 "$rc" "followup-after-textfile exit"
  assert_grep "url=https://relay.test/connector/followup" "$log" "--followup after --text-file must still hit followup"
  # Without --followup, the answer endpoint is unchanged.
  log="$home/answer.log"
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_CURL_LOG="$log" FAKE_ANSWER_CODE=200 \
    "$ROOT/bin/fm-x-reply.sh" "req-a" --text-file "$home/reply.txt"); rc=$?
  expect_code 0 "$rc" "answer-still-default exit"
  assert_grep "url=https://relay.test/connector/answer" "$log" "no flag must keep the answer endpoint"
  pass "fm-x-reply --followup is accepted in any position and leaves the answer path default"
}

test_reply_followup_dry_run_marks_endpoint() {
  local home out rc
  home="$TMP_ROOT/reply-followup-dry"; mkdir -p "$home"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    "$ROOT/bin/fm-x-reply.sh" "req-d" --followup "Shipped - all green." 2>"$home/err"); rc=$?
  expect_code 0 "$rc" "followup dry-run exit"
  [ "$out" = "req-d" ] || fail "followup dry-run must echo the request_id (got: $out)"
  assert_present "$home/state/x-outbox/req-d.json" "followup dry-run must record the preview"
  [ "$(jq -r '.endpoint' "$home/state/x-outbox/req-d.json")" = "followup" ] \
    || fail "followup dry-run preview must carry the endpoint marker"
  [ "$(jq -r '.text' "$home/state/x-outbox/req-d.json")" = "Shipped - all green." ] \
    || fail "followup dry-run preview must hold the reply text"
  assert_grep "/connector/followup" "$home/err" "followup dry-run summary must name the followup endpoint"
  # An answer dry-run must remain unchanged: no endpoint marker.
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 "$ROOT/bin/fm-x-reply.sh" "req-ans" "Aye." 2>/dev/null)
  jq -e 'has("endpoint")|not' "$home/state/x-outbox/req-ans.json" >/dev/null \
    || fail "an answer dry-run preview must not gain an endpoint marker"
  pass "fm-x-reply --followup dry-run marks the endpoint without changing the answer path"
}

test_reply_followup_thread_dry_run() {
  local home out long
  home="$TMP_ROOT/reply-followup-thread"; mkdir -p "$home"
  long="The captain has me on a sign-in redirect fix, a docs tidy, and keeping the build green while other jobs run in the background today."
  # This test exercises follow-up thread-split + endpoint-marker mechanics for a
  # fully resolved X follow-up.
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_X_REPLY_MAX_CHARS=50 \
    FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=50 \
    "$ROOT/bin/fm-x-reply.sh" req-ft --followup "$long" 2>/dev/null)
  [ "$out" = "req-ft" ] || fail "followup thread dry-run must echo the request_id (got: $out)"
  jq -e '.texts and (.texts|length>1)' "$home/state/x-outbox/req-ft.json" >/dev/null \
    || fail "a long followup must record a texts[] thread"
  [ "$(jq -r '.endpoint' "$home/state/x-outbox/req-ft.json")" = "followup" ] \
    || fail "followup thread preview must carry the endpoint marker"
  [ "$(jq -r '.text' "$home/state/x-outbox/req-ft.json")" = "$(jq -r '.texts[0]' "$home/state/x-outbox/req-ft.json")" ] \
    || fail "followup thread text must equal the first chunk"
  pass "fm-x-reply --followup auto-splits a long follow-up into a marked thread"
}

test_reply_followup_image_dry_run_marks_endpoint_and_compacts_image() {
  local home out rc img
  home="$TMP_ROOT/reply-followup-image-dry"; mkdir -p "$home"
  img="$home/result.gif"
  make_sample_image "$img"
  out=$(FM_HOME="$home" FMX_DRY_RUN=1 FMX_REPLY_PLATFORM=x FMX_REPLY_MAX_CHARS=280 \
    "$ROOT/bin/fm-x-reply.sh" "req-fu-img-dry" --followup --image "$img" "Done with art." \
    2>"$home/err"); rc=$?
  expect_code 0 "$rc" "followup image dry-run exit"
  [ "$out" = "req-fu-img-dry" ] || fail "followup image dry-run must echo the request_id (got: $out)"
  [ "$(jq -r '.endpoint' "$home/state/x-outbox/req-fu-img-dry.json")" = "followup" ] \
    || fail "followup image dry-run must carry endpoint marker"
  [ "$(jq -r '.image.media_type' "$home/state/x-outbox/req-fu-img-dry.json")" = "image/gif" ] \
    || fail "followup image dry-run must detect GIF media_type"
  jq -e '.image | has("data_base64") | not' "$home/state/x-outbox/req-fu-img-dry.json" >/dev/null \
    || fail "followup image dry-run must omit base64 bytes"
  pass "fm-x-reply followup dry-run keeps endpoint marker and compact image metadata"
}

# --- durable per-request context registry + follow-up platform fail-safe ------
# Regression: a Discord milestone follow-up posted DIRECTLY by request_id (no task
# link, because one persistent secondmate's single x_request slot was already
# taken by a concurrent request) AFTER the inbox was drained silently defaulted to
# the X 280-char budget and threaded a >280 Discord reply as "(1/2)". The fix: the
# poll records a durable per-request reply-context registry, fm-x-reply resolves
# platform/budget through registry -> inbox -> relay, and refuses to split an
# unresolved follow-up.

test_poll_records_context_registry_from_relay_platform() {
  local home fakebin out rc body reg
  home="$TMP_ROOT/poll-registry"; mkdir -p "$home"
  fakebin=$(make_fake_curl "$home")
  printf 'FMX_PAIRING_TOKEN=tok-reg\n' > "$home/.env"
  # An explicit Discord mention: the registry must capture platform=discord.
  body=$(jq -cn '{request_id:"req-disc",platform:"discord",reply_max_chars:1900,text:"question from discord"}')
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FMX_NOW_OVERRIDE=1700000000 \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll discord registry exit"
  [ "$out" = "x-mention req-disc" ] || fail "poll must still print the wake marker (got: $out)"
  reg="$home/state/x-context/req-disc.json"
  assert_present "$reg" "poll must record the durable per-request context"
  [ "$(jq -r .platform "$reg")" = "discord" ] || fail "registry must capture the Discord platform"
  [ "$(jq -r .reply_max_chars "$reg")" = "1900" ] || fail "registry must capture the Discord reply budget"
  [ "$(jq -r .recorded_at "$reg")" = "1700000000" ] || fail "registry must timestamp the context locally"
  # A numeric-tweet_id X mention: the registry must capture platform=x.
  body=$(jq -cn '{request_id:"req-x",tweet_id:"1234567890",reply_max_chars:280,text:"question from x"}')
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll x registry exit"
  [ "$(jq -r .platform "$home/state/x-context/req-x.json")" = "x" ] \
    || fail "registry must capture the X platform from a numeric tweet_id"
  # A mention with no platform signal at all: no useless empty record is written.
  body=$(jq -cn '{request_id:"req-unk",text:"platformless question"}')
  out=$(PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FMX_RELAY_URL="https://relay.test" \
    FAKE_POLL_CODE=200 FAKE_POLL_BODY="$body" "$ROOT/bin/fm-x-poll.sh"); rc=$?
  expect_code 0 "$rc" "poll unknown-platform exit"
  assert_present "$home/state/x-inbox/req-unk.json" "an unknown-platform mention is still stashed"
  assert_absent "$home/state/x-context/req-unk.json" \
    "no registry record is written when the platform is unknown (no dead entry)"
  pass "fm-x-poll records the durable per-request reply context from the relay payload"
}

test_context_registry_private_publication_rejects_unsafe_paths() {
  local home rc dest hardlink target out
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-x-lib.sh"

  home="$TMP_ROOT/context-linked-dir"; mkdir -p "$home/state" "$home/external"
  ln -s "$home/external" "$home/state/x-context"
  fmx_context_registry_set "$home/state" req-x x 280; rc=$?
  [ "$rc" -ne 0 ] || fail "context registry must reject a linked context directory"
  assert_absent "$home/external/req-x.json" "context registry must not write through a linked context directory"
  [ -L "$home/state/x-context" ] || fail "context registry must leave the rejected directory symlink in place"

  home="$TMP_ROOT/context-public-dir"; mkdir -p "$home/state/x-context"
  chmod 755 "$home/state/x-context"
  fmx_context_registry_set "$home/state" req-x x 280; rc=$?
  [ "$rc" -ne 0 ] || fail "context registry must reject a nonprivate context directory"
  assert_absent "$home/state/x-context/req-x.json" "context registry must not publish into a nonprivate context directory"
  assert_no_private_artifact_temps "$home/state/x-context"

  home="$TMP_ROOT/context-linked-dest"; mkdir -p "$home/state/x-context"
  chmod 700 "$home/state/x-context"
  target="$home/external-target.json"
  printf 'external sentinel\n' > "$target"
  ln -s "$target" "$home/state/x-context/req-x.json"
  fmx_context_registry_set "$home/state" req-x x 280; rc=$?
  [ "$rc" -ne 0 ] || fail "context registry must reject a linked destination"
  [ "$(cat "$target")" = "external sentinel" ] || fail "context registry must not write through a linked destination"
  [ -L "$home/state/x-context/req-x.json" ] || fail "context registry must not replace a rejected linked destination"
  assert_no_private_artifact_temps "$home/state/x-context"

  home="$TMP_ROOT/context-hardlink-dest"; mkdir -p "$home/state/x-context"
  chmod 700 "$home/state/x-context"
  dest="$home/state/x-context/req-x.json"
  hardlink="$home/state/x-context/req-x.alias"
  jq -cn '{request_id:"req-x",platform:"x",reply_max_chars:"280",recorded_at:1700000000}' > "$dest"
  chmod 600 "$dest"
  ln "$dest" "$hardlink"
  fmx_context_registry_set "$home/state" req-x discord 1900; rc=$?
  [ "$rc" -ne 0 ] || fail "context registry must reject a hardlinked destination"
  [ "$(jq -r .platform "$dest")" = "x" ] || fail "context registry must preserve a rejected hardlinked destination"
  [ "$(jq -r .platform "$hardlink")" = "x" ] || fail "context registry must preserve the hardlink peer"
  assert_no_private_artifact_temps "$home/state/x-context"

  home="$TMP_ROOT/context-wrong-mode-dest"; mkdir -p "$home/state/x-context"
  chmod 700 "$home/state/x-context"
  dest="$home/state/x-context/req-x.json"
  jq -cn '{request_id:"req-x",platform:"x",reply_max_chars:"280",recorded_at:1700000000}' > "$dest"
  chmod 644 "$dest"
  fmx_context_registry_set "$home/state" req-x discord 1900; rc=$?
  [ "$rc" -ne 0 ] || fail "context registry must reject a wrong-mode destination"
  [ "$(jq -r .platform "$dest")" = "x" ] || fail "context registry must preserve a rejected wrong-mode destination"
  [ "$(path_mode "$dest")" = 644 ] || fail "context registry must leave a rejected wrong-mode destination unchanged"
  assert_no_private_artifact_temps "$home/state/x-context"

  home="$TMP_ROOT/context-private-success"; mkdir -p "$home"
  out=$(FMX_NOW_OVERRIDE=1700000000 bash -c '. "$1/bin/fm-x-lib.sh"; fmx_context_registry_set "$2/state" req-x x 280' _ "$ROOT" "$home")
  rc=$?
  expect_code 0 "$rc" "context private publication success"
  [ -z "$out" ] || fail "context registry setter must stay silent on success"
  [ "$(path_mode "$home/state/x-context")" = 700 ] || fail "context registry must create the context directory as private"
  [ "$(path_mode "$home/state/x-context/req-x.json")" = 600 ] || fail "context registry must publish the context file as private"
  assert_no_private_artifact_temps "$home/state/x-context"
  pass "context registry publishes records only through private guarded artifacts"
}

test_context_registry_rejects_unsafe_reads() {
  local home out target dest hardlink
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-x-lib.sh"

  home="$TMP_ROOT/context-read-linked-dir"; mkdir -p "$home/state" "$home/external-context"
  jq -cn '{request_id:"req-linked-dir",platform:"discord",reply_max_chars:"1900",recorded_at:1700000000}' \
    > "$home/external-context/req-linked-dir.json"
  chmod 600 "$home/external-context/req-linked-dir.json"
  ln -s "$home/external-context" "$home/state/x-context"
  out=$(fmx_context_registry_get "$home/state" req-linked-dir)
  [ "$(printf '%s' "$out" | jq -r .platform)" = "" ] \
    || fail "context registry must not read through a linked context directory"

  home="$TMP_ROOT/context-read-linked-file"; private_artifact_dir "$home/state/x-context"
  target="$home/external-context-record.json"
  jq -cn '{request_id:"req-linked-file",platform:"discord",reply_max_chars:"1900",recorded_at:1700000000}' > "$target"
  ln -s "$target" "$home/state/x-context/req-linked-file.json"
  out=$(fmx_context_registry_get "$home/state" req-linked-file)
  [ "$(printf '%s' "$out" | jq -r .platform)" = "" ] \
    || fail "context registry must not read through a linked context file"
  [ -L "$home/state/x-context/req-linked-file.json" ] \
    || fail "context registry must not replace a rejected linked context file"

  home="$TMP_ROOT/context-read-hardlink-file"; private_artifact_dir "$home/state/x-context"
  dest="$home/state/x-context/req-hardlink.json"
  hardlink="$home/state/x-context/req-hardlink.alias"
  jq -cn '{request_id:"req-hardlink",platform:"discord",reply_max_chars:"1900",recorded_at:1700000000}' > "$dest"
  private_artifact_file "$dest"
  ln "$dest" "$hardlink"
  out=$(fmx_context_registry_get "$home/state" req-hardlink)
  [ "$(printf '%s' "$out" | jq -r .platform)" = "" ] \
    || fail "context registry must not read a hardlinked context file"
  [ "$(jq -r .platform "$hardlink")" = "discord" ] \
    || fail "context registry must not rewrite a hardlink peer when rejecting the local record"

  home="$TMP_ROOT/context-read-wrong-mode-file"; private_artifact_dir "$home/state/x-context"
  dest="$home/state/x-context/req-mode.json"
  jq -cn '{request_id:"req-mode",platform:"discord",reply_max_chars:"1900",recorded_at:1700000000}' > "$dest"
  chmod 644 "$dest"
  out=$(fmx_context_registry_get "$home/state" req-mode)
  [ "$(printf '%s' "$out" | jq -r .platform)" = "" ] \
    || fail "context registry must not read a wrong-mode context file"
  pass "context registry reads only private single-link artifacts"
}

test_private_artifact_publisher_runs_under_system_bash() {
  local home out rc
  home="$TMP_ROOT/private-publisher-system-bash"; mkdir -p "$home"
  [ -x /bin/bash ] || { pass "private artifact publisher compatibility check skipped without /bin/bash"; return 0; }
  out=$(/bin/bash -c \
    '. "$1/bin/fm-x-lib.sh"; printf "%s\n" "{\"request_id\":\"req-bash\"}" | fmx_private_artifact_publish_stdin "$2/state/x-outbox" req-bash.json 600' \
    _ "$ROOT" "$home"); rc=$?
  expect_code 0 "$rc" "private artifact publisher under /bin/bash"
  [ -z "$out" ] || fail "private artifact publisher must stay silent under /bin/bash"
  assert_present "$home/state/x-outbox/req-bash.json" "private artifact publisher must create the artifact under /bin/bash"
  [ "$(path_mode "$home/state/x-outbox/req-bash.json")" = 600 ] \
    || fail "private artifact publisher must preserve private file mode under /bin/bash"
  pass "private artifact publisher is compatible with the system bash path"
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

test_poll_no_token_is_hard_noop
test_poll_empty_env_token_overrides_env_file
test_poll_204_is_silent
test_poll_empty_env_relay_overrides_env_file
test_poll_auth_error_reports_once
test_poll_error_private_publication_rejects_unsafe_paths
test_poll_question_stashes_and_marks
test_poll_mentions_wake_once_per_durable_offer
test_poll_offer_claim_failure_reports_once
test_poll_preserves_conversation_context
test_poll_preserves_inbound_attachment_urls
test_poll_inbox_commit_failure_reports_error
test_poll_inbox_private_publication_rejects_unsafe_paths
test_poll_empty_text_is_silent
test_poll_rejects_unsafe_request_id
test_reply_success_posts_request_bound_only
test_reply_text_file_and_stdin
test_reply_non_2xx_fails
test_reply_auth_header_tempfile_cleans_up_on_interrupted_post
test_reply_usage_error
test_reply_help_mentions_image
test_reply_whitespace_text_rejected
test_reply_rejects_flag_like_arguments
test_reply_dry_run_records_not_posts
test_reply_dry_run_needs_no_token
test_reply_dry_run_from_env_file
test_reply_empty_env_dry_run_overrides_env_file
test_reply_dry_run_fails_when_outbox_unwritable
test_reply_dry_run_outbox_private_publication_rejects_unsafe_paths
test_split_thread_lib
test_reply_single_no_texts
test_reply_thread_dry_run
test_reply_discord_inbox_uses_discord_budget
test_reply_x_inbox_still_uses_x_budget
test_reply_inbox_explicit_limit_wins
test_reply_rejects_unsafe_inbox_context_reads
test_reply_max_chars_floor_clamps_to_minimum
test_reply_thread_live_posts_texts
test_reply_image_live_posts_image_object
test_reply_image_live_streams_payload_file
test_reply_image_thread_dry_run_records_compact_marker
test_reply_image_dry_run_cleans_payload_temp_files
test_reply_image_path_errors_are_clear
test_reply_followup_live_posts_to_followup_endpoint
test_reply_followup_409_marker_exits_distinctly
test_reply_followup_409_without_marker_still_exits_distinctly
test_reply_answer_409_is_generic_failure
test_reply_followup_image_live_posts_image_object
test_reply_followup_flag_position_is_flexible
test_reply_followup_dry_run_marks_endpoint
test_reply_followup_thread_dry_run
test_reply_followup_image_dry_run_marks_endpoint_and_compacts_image
test_poll_records_context_registry_from_relay_platform
test_context_registry_private_publication_rejects_unsafe_paths
test_context_registry_rejects_unsafe_reads
test_private_artifact_publisher_runs_under_system_bash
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
