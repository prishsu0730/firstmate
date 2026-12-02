#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables here are read by the files that source this one.
# Shared setup and helpers for tests/fm-x-mode.test.sh and its -partN siblings.
# Sourced, never executed.

set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASE_PATH=${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}
# The client under test uses the real jq; make it resolvable regardless of where
# it is installed (Homebrew, Nix profile bins, etc.), which the bare BASE_PATH may
# not include. Prepended after the fakebin so the fake curl still wins.
JQ_DIR=$(command -v jq 2>/dev/null) && JQ_DIR=$(dirname "$JQ_DIR") || JQ_DIR=
[ -n "$JQ_DIR" ] && BASE_PATH="$JQ_DIR:$BASE_PATH"
TMP_ROOT=$(fm_test_tmproot fm-x-mode-tests)

# A fakebin `curl` that mimics the relay: it reads its behavior from env
# (FAKE_POLL_CODE/FAKE_POLL_BODY/FAKE_ANSWER_CODE, and
# FAKE_REQCTX_CODE/FAKE_REQCTX_BODY for the request-context lookup), records each
# call to FAKE_CURL_LOG, writes the poll/lookup body to the script's -o file, and
# prints the HTTP code to stdout exactly as the real `-w '%{http_code}'` would.
make_fake_curl() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  cat > "$fakebin/curl" <<'SH'
#!/usr/bin/env bash
ofile="" method=GET data="" url="" auth=""
argv=$*
while [ $# -gt 0 ]; do
  case "$1" in
    -o) ofile=$2; shift 2 ;;
    -X) method=$2; shift 2 ;;
    --data) data=$2; shift 2 ;;
    --data-binary)
      case "$2" in
        @-) data=$(cat) ;;
        @*) data=$(cat -- "${2#@}") ;;
        *) data=$2 ;;
      esac
      shift 2
      ;;
    -H)
      case "$2" in
        @*) while IFS= read -r header; do case "$header" in Authorization:*) auth=$header ;; esac; done < "${2#@}" ;;
        Authorization:*) auth=$2 ;;
      esac
      shift 2
      ;;
    -m|-w) shift 2 ;;
    -s) shift ;;
    http://*|https://*) url=$1; shift ;;
    *) shift ;;
  esac
done
if [ -n "${FAKE_CURL_LOG:-}" ]; then
  { echo "argv=$argv"; echo "method=$method"; echo "url=$url"; echo "auth=$auth"; echo "data=$data"; } >> "$FAKE_CURL_LOG"
fi
case "$url" in
  */connector/poll)
    [ -n "$ofile" ] && printf '%s' "${FAKE_POLL_BODY:-}" > "$ofile"
    printf '%s' "${FAKE_POLL_CODE:-204}"
    ;;
  */connector/answer)
    [ -n "$ofile" ] && printf '%s' "${FAKE_ANSWER_BODY:-}" > "$ofile"
    printf '%s' "${FAKE_ANSWER_CODE:-200}"
    ;;
  */connector/followup)
    [ -n "$ofile" ] && printf '%s' "${FAKE_FOLLOWUP_BODY:-${FAKE_ANSWER_BODY:-}}" > "$ofile"
    [ -n "${FAKE_CURL_TOUCH_AFTER_POST:-}" ] && : > "$FAKE_CURL_TOUCH_AFTER_POST"
    printf '%s' "${FAKE_FOLLOWUP_CODE:-${FAKE_ANSWER_CODE:-200}}"
    ;;
  */connector/dismiss)
    printf '%s' "${FAKE_DISMISS_CODE:-200}"
    ;;
  */connector/request-context)
    [ -n "$ofile" ] && printf '%s' "${FAKE_REQCTX_BODY:-}" > "$ofile"
    printf '%s' "${FAKE_REQCTX_CODE:-200}"
    ;;
esac
exit 0
SH
  chmod +x "$fakebin/curl"
  printf '%s\n' "$fakebin"
}

make_sample_image() {
  local path=$1
  case "$path" in
    *.png) printf '\211PNG\r\n\032\nfirstmate-test-png' > "$path" ;;
    *.jpg|*.jpeg) printf '\377\330\377firstmate-test-jpeg' > "$path" ;;
    *.gif) printf 'GIF89afirstmate-test-gif' > "$path" ;;
    *.webp) printf 'RIFF....WEBPfirstmate-test-webp' > "$path" ;;
    *) printf 'firstmate-test-image' > "$path" ;;
  esac
}

path_mode() {
  if [ "$(uname)" = Darwin ]; then
    stat -f %Lp "$1"
  else
    stat -c %a "$1"
  fi
}

assert_no_private_artifact_temps() {
  local dir=$1 leftovers
  [ -d "$dir" ] || return 0
  leftovers=$(find "$dir" -name '*.fm-x.*' -print 2>/dev/null)
  [ -z "$leftovers" ] || fail "private artifact temp files were not cleaned up: $leftovers"
}

private_artifact_dir() {
  mkdir -p "$1"
  chmod 700 "$1"
}

private_artifact_file() {
  chmod 600 "$1"
}
