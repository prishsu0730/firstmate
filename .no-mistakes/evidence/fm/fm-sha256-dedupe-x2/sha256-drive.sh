#!/usr/bin/env bash
# usage: drive.sh <bin-dir> <fresh-home>
B=$1; H=$2; W=$(dirname "$H"); mkdir -p "$H/state/handoff" "$H/config" "$H/data"
printf 'payload bytes\n' > $W/p; good=$GOOD; bad=$(printf '%064d' 0); n=$(wc -c <$W/p|tr -d ' ')
run(){ local label=$1; shift; "$@"; echo "$label -> exit $?"; }
export FM_HOME=$H
run "remote-file put good hash" bash $B/fm-remote-file.sh put state/handoff/sm1.outbox.md 1000 $n $good 1 < $W/p
run "remote-file put BAD hash" bash $B/fm-remote-file.sh put state/handoff/sm2.outbox.md 1000 $n $bad 1 < $W/p
ls $H/state/handoff | sed 's/^/  file: /'
run "remote-file get" bash $B/fm-remote-file.sh get state/handoff/sm1.outbox.md
run "remote-inherit put good hash" bash $B/fm-remote-inherit.sh put config/backend $n $good 1 < $W/p
run "remote-inherit put BAD hash" bash $B/fm-remote-inherit.sh put config/crew-harness $n $bad 1 < $W/p
empty=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
run "remote-inherit absent empty-hash" bash $B/fm-remote-inherit.sh absent config/backend 0 $empty 2 </dev/null
run "remote-inherit absent BAD empty-hash" bash $B/fm-remote-inherit.sh absent config/backend 0 $bad 3 </dev/null
ls -a $H/config | sed 's/^/  config: /'
