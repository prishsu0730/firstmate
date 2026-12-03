#!/usr/bin/env bash
# Drives the real receiver scripts against a disposable FM_HOME. Oracle = python hashlib + published empty SHA-256.
W=$1; BASH_BIN=${2:-bash}
L=$(mktemp -d); export FM_HOME="$L/home"; mkdir -p "$FM_HOME/config" "$FM_HOME/data" "$FM_HOME/state/handoff"
H() { python3 -c 'import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
echo "== bash: $($BASH_BIN -c 'echo $BASH_VERSION')"
printf 'claude\n' > "$L/p"; h=$(H "$L/p"); n=$(wc -c <"$L/p"|tr -d ' ')
echo "-- inherit put, correct hash"; $BASH_BIN "$W/bin/fm-remote-inherit.sh" put config/crew-harness "$n" "$h" 1 < "$L/p"; echo "exit=$? dest=$(cat "$FM_HOME/config/crew-harness")"
echo "-- inherit put, unchanged"; $BASH_BIN "$W/bin/fm-remote-inherit.sh" put config/crew-harness "$n" "$h" 2 < "$L/p"; echo "exit=$?"
printf 'codex!\n' > "$L/q"
echo "-- inherit put, WRONG hash (adversarial)"; $BASH_BIN "$W/bin/fm-remote-inherit.sh" put config/crew-harness 7 "$h" 3 < "$L/q"; echo "exit=$? dest=$(cat "$FM_HOME/config/crew-harness")"
E=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
echo "-- inherit absent, empty sha"; $BASH_BIN "$W/bin/fm-remote-inherit.sh" absent config/crew-harness 0 "$E" 4; echo "exit=$? exists=$([ -e "$FM_HOME/config/crew-harness" ] && echo yes || echo no)"
echo "-- inherit absent, non-empty sha (adversarial)"; $BASH_BIN "$W/bin/fm-remote-inherit.sh" absent config/crew-harness 0 "$h" 5; echo "exit=$?"
printf '# handoff\nitem one\n' > "$L/o"; h=$(H "$L/o"); n=$(wc -c <"$L/o"|tr -d ' ')
echo "-- remote-file put, correct hash"; $BASH_BIN "$W/bin/fm-remote-file.sh" put state/handoff/abc.outbox.md 4096 "$n" "$h" 1 < "$L/o"; echo "exit=$?"
echo "-- remote-file get round trip"; $BASH_BIN "$W/bin/fm-remote-file.sh" get state/handoff/abc.outbox.md > "$L/back"; echo "exit=$? same=$(cmp -s "$L/o" "$L/back" && echo yes || echo no)"
echo "-- remote-file put, WRONG hash (adversarial)"; printf 'tampered\n' | $BASH_BIN "$W/bin/fm-remote-file.sh" put state/handoff/abc.outbox.md 4096 9 "$h" 2; echo "exit=$? (6 = commitment mismatch) still=$(cmp -s "$L/o" "$FM_HOME/state/handoff/abc.outbox.md" && echo original || echo changed)"
echo "-- caller stricter helper survives real pending-reply-lib re-source"
$BASH_BIN -c '. "$1/bin/fm-wake-lib.sh"; sha256_file(){ echo stricter; }; . "$1/bin/fm-pending-reply-lib.sh"; . "$1/bin/fm-wake-lib.sh"; sha256_file x' _ "$W"
echo "-- lib alone defines the helper"; $BASH_BIN -c '. "$1/bin/fm-wake-lib.sh"; sha256_file "$2"' _ "$W" "$L/o"; echo "oracle      $h"
python3 -c 'import shutil,sys;shutil.rmtree(sys.argv[1])' "$L"
