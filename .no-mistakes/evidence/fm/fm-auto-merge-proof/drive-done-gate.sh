#!/usr/bin/env bash
# Drives the real done gate (fm_dod_accept_merge_proof from bin/fm-dod-lib.sh)
# against briefs fm-brief.sh generated in a disposable lab home.
ROOT=$1 LAB=$2
. "$ROOT/bin/fm-dod-lib.sh"
export FM_HOME=$LAB
try() { # <mode> <label> <line>
  local out rc
  out=$(fm_dod_accept_merge_proof ship "$ROOT" "$3" "$LAB/state" "t-$1" "$LAB/state/t-$1.meta"); rc=$?
  printf '[%s] %s\n  line: %s\n  gate exit=%s %s\n' "$1" "$2" "$3" "$rc" "${out:+-> $out}"
}
for m in no-mistakes direct-PR; do
  tmpl=$(grep -o 'Then append `done \[at=<epoch>\]: PR {url}[^`]*`' "$LAB/data/t-$m/brief.md" | sed 's/^Then append `//; s/`$//')
  tier=$(grep '^Review tier:' "$LAB/data/t-$m/brief.md" | sed 's/^Review tier: //')
  line=$(printf '%s' "$tmpl" | sed "s|<epoch>|1796000000|; s|{url}|https://github.com/o/r/pull/7|; s|<the brief's Review tier value>|$tier|")
  try $m "DOD-template ready line, tier filled from brief" "$line"
done
try no-mistakes "old ready line without tier tail (adversarial)" 'done [at=1796000000]: PR https://github.com/o/r/pull/7 checks green'
try no-mistakes "tier synonym 'Base' for MEDIUM (Base)" 'done [at=1796000000]: PR https://github.com/o/r/pull/7 checks green review tier: Base'
try no-mistakes "wrong tier 'Apex' (adversarial)" 'done [at=1796000000]: PR https://github.com/o/r/pull/7 checks green review tier: Apex'
try direct-PR "direct-PR line missing tier (adversarial)" 'done [at=1796000000]: PR https://github.com/o/r/pull/7'
