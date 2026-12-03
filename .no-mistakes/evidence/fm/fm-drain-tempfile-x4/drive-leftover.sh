#!/usr/bin/env bash
# Drives the real bin/fm-wake-drain.sh against a disposable state dir.
# usage: drive-leftover.sh <repo-root-with-bin> <label> <scratch-dir>
set -u
ROOT=$1; LABEL=$2; BASE=$3
DRAIN="$ROOT/bin/fm-wake-drain.sh"
real_mv=$(command -v mv); real_mktemp=$(command -v mktemp)
run() { # <fault>
  local fault=$1 dir="$BASE/$1" state rc
  state="$dir/state"; mkdir -p "$state" "$dir/fakebin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/fakebin/tmux"
  printf 'needs-decision [key=only]: just one\n' > "$state/task1.status"
  case "$fault" in
    write) cat > "$dir/fakebin/mktemp" <<SH
#!/usr/bin/env bash
path=\$("$real_mktemp" "\$@") || exit 1
case "\$path" in */.open-decisions-presented.*) chmod 0400 "\$path" ;; esac
printf '%s\n' "\$path"
SH
    ;;
    later|commit) cat > "$dir/fakebin/mv" <<SH
#!/usr/bin/env bash
case "$fault:\${!#}" in
  later:*/.status-presentation-cursor|commit:*/.open-decisions-presented) exit 1 ;;
esac
exec "$real_mv" "\$@"
SH
    ;;
  esac
  chmod +x "$dir/fakebin/"*
  if [ "$fault" = closed-stdout ]; then
    env -u TMUX PATH="$dir/fakebin:$PATH" FM_STATE_OVERRIDE="$state" "$DRAIN" >&- 2>"$dir/err"; rc=$?
  else
    env -u TMUX PATH="$dir/fakebin:$PATH" FM_STATE_OVERRIDE="$state" "$DRAIN" >"$dir/out" 2>&1; rc=$?
  fi
  echo "=== [$LABEL] fault=$fault exit=$rc"
  [ -f "$dir/out" ] && grep -m1 'OPEN DECISIONS' "$dir/out" | sed 's/^/  stdout: /'
  echo "  receipt .open-decisions-presented: $([ -e "$state/.open-decisions-presented" ] && echo committed || echo absent)"
  echo "  leftover temp files: $(ls -A "$state" | grep '^\.open-decisions-presented\.' | tr '\n' ' ' || true)"
  env -u TMUX PATH="$BASE/none/fakebin:$PATH" FM_STATE_OVERRIDE="$state" "$DRAIN" >"$dir/out2" 2>&1
  echo "  next clean drain shows: $(grep -m1 -o 'only.*just one\|unchanged, already shown' "$dir/out2" || echo '(nothing)')"
}
for f in none write later commit closed-stdout; do run "$f"; done
