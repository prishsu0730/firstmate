#!/usr/bin/env bash
# Usage: check-defs.sh <lib> <kept-fn> <deleted-fn>...
lib=$1 keep=$2; shift 2
. "$lib" >/dev/null 2>&1
echo "$lib"
declare -F "$keep" >/dev/null && echo "  kept $keep: defined" || echo "  kept $keep: MISSING"
for g in "$@"; do declare -F "$g" >/dev/null && echo "  deleted $g: STILL DEFINED" || echo "  deleted $g: gone"; done
