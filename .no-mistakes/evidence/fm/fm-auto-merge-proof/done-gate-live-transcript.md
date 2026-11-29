# Merge proof done gate - live lab transcript (2026-11-30)

Setup: disposable lab home from `bin/fm-lab-home.sh create` (FM_HOME), private `tmux -L fm-lab`
window `fm:fm-mp-no-mistakes` (sleep), idle busy-state written by real `bin/fm-busy-event.sh arm/apply`.
Brief scaffolded by real `bin/fm-brief.sh mp-no-mistakes alpha --mode no-mistakes`, then
`Type: bug fix` and `Review tier: MEDIUM (Base)` filled in.
Scratch git repo (shallow clone of this worktree): commit ac9534cb adds buggy `calc.sh`
(`add` subtracts); commit 831517a0 fixes it and adds `test_calc.sh`. Branch pushed to a local bare remote.

Real red/green log (written from actual runs of `bash test_calc.sh`):

```
https://github.com/o/r/pull/7|ac9534cb587809485e2ac09dfdea8d29abe04037|calc-add|red|1|bash test_calc.sh
add 2 3 = -1
FAIL
https://github.com/o/r/pull/7|831517a0b5a662acdfeeab5932ea8d05250fc86a|calc-add|green|0|bash test_calc.sh
add 2 3 = 5
PASS
```

Each case: write the status line, then run `bin/fm-crew-state.sh mp-no-mistakes` (FM_CREW_STATE_NO_FORGE=1).

| case | status line tail | log | crew-state result |
|---|---|---|---|
| bare done | `checks green` | none | blocked: merge proof missing - no readable red-green.log; review tier not stated, add 'review tier: medium (base)' |
| full proof | `checks green review tier: MEDIUM (Base)` | red+green | **state: done** |
| synonym tier | `checks green review tier: base` | red+green | **state: done** |
| no tier | `checks green` | red+green | blocked: review tier not stated |
| wrong tier | `review tier: HIGH (Plus)` / `review tier: LOW` | red+green | blocked: review tier not stated |
| red only | `review tier: MEDIUM (Base)` | red | blocked: no test that failed at an ancestor of head 831517a0... then passed |
| red at non-ancestor | `review tier: MEDIUM (Base)` | red at orphan 3339a0db + green | blocked: same as red only |
| green exit 127 | `review tier: MEDIUM (Base)` | red + green|127 | blocked: same as red only |
| tier ok, log missing | `review tier: MEDIUM (Base)` | none | blocked: no readable red-green.log |

Brief scaffolds (`bin/fm-brief.sh`): no-mistakes and direct-PR briefs carry `# Merge proof` and a ready
line with `review tier: <the brief's Review tier value>`; local-only has no section.
Copies: brief-no-mistakes.md, brief-direct-PR.md in this directory.
