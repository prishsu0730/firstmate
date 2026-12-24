# The bin/ toolbelt

The first mate drives these; interactive entrypoints work by hand too, while `*-lib.sh` files are sourced helpers.
Each row is one purpose clause only: the script's own header comment is the authoritative description of its behavior, flags, and contracts, so read the header before first use.
If you have changed away from the firstmate home in an interactive shell, invoke these scripts by absolute path through the repo's `bin/` directory; the scripts self-locate internally after they start.
The shared no-mistakes gate lifecycle boundary is summarized in [architecture.md](architecture.md#no-mistakes-gate-authority-boundary), while `docs/sessionstart-nudge.md` covers the silent session-open hook use; `fm-gate-refuse-lib.sh`'s header owns its exact contract.

| Script                   | Purpose                                                                              |
| ------------------------ | ------------------------------------------------------------------------------------ |
| `fm-session-start.sh`    | Compose lock, bootstrap, and wake drain into the single ordered session-start digest |
| `fm-sessionstart-nudge.sh` | Print the native session-start hook nudge when the primary has not already run the digest |
| `fm-sessionstart-run.sh` | Route a native session-open hook to the full digest, a context re-emit, or the nudge |
| `fm-operational-input.sh` | Construct and parse the canonical cross-language operational-input protocol |
| `fm-bootstrap.sh`        | Detect toolchain and fleet problems, run the locked session-start sweeps, and install approved tools |
| `fm-startup-network.sh`  | Run session start's network checks and inactive-outcome scan off its blocking path, retaining reports and durable findings |
| `fm-fleet-sync.sh`       | Refresh project clones with safe fast-forwards, self-heals, `STUCK:` reports, branch pruning, and bounded recovery from an orphaned `.git/packed-refs.lock` |
| `fm-fleet-snapshot.sh`   | Print structured fleet snapshot JSON and refresh only its parent-side remote-ledger cache (schema `fm-fleet-snapshot.v1`) |
| `fm-home-summary-refresh.sh` | Atomically publish this home's structured summary ledger                         |
| `fm-fleet-ledger.sh`     | Append the opt-in fleet activity ledger's records ([contract](fleet-ledger.md))      |
| `fm-fleet-view.sh`       | Render the fleet snapshot as a human Markdown view                                   |
| `fm-bearings-snapshot.sh` | Project the bounded remote-ledger fleet snapshot to compact TOON; `--include-prs` adds live GitHub enrichment |
| `fm-bearings-board.sh`   | Build and arm the stable interactive `/bearings lavish` fleet board                  |
| `fm-secondmate-reconcile.sh` | Queue Bearings reconcile requests for later supervision delivery and ask each mismatched home through its durable inbox with a per-home cooldown |
| `fm-update.sh`           | Guarded self-update of firstmate and local or remote secondmate homes, reconciling redundant divergence and classifying every live mate left on the target commit for restart or fallback nudge |
| `fm-secondmate-restart.sh` | Persist open conversational work, then restart eligible second mates or report the fallback outcome |
| `fm-secondmate-restart-lib.sh` | Shared second-mate restart capability and persistence-request contract |
| `fm-on.sh`               | Execute one tracked Firstmate command in a configured remote secondmate home, using its job worker except for the doctor bootstrap |
| `fm-remote-job-lib.sh`   | Shared bounded remote job queue, worker readiness, LaunchAgent contract, and filesystem-composed PATH |
| `fm-remote-job-worker.sh` | Long-lived remote queue worker for tracked `fm-*.sh` commands in the account runtime |
| `fm-remote-job-reap-orphans.sh` | Stop remote job workers left running by a pruned code root, never one whose checkout still exists |
| `fm-remote-doctor.sh`    | Check, and with `--fix` repair, one remote account's second-mate readiness (remote job worker, Herdr, Aqua launch agents, PATH, and required tools) |
| [`fm-backlog-handoff.sh`](../bin/fm-backlog-handoff.sh) | Move queued backlog items into a secondmate home; its header owns route-specific wake outcomes and retries |
| `fm-backlog-receive.sh`  | Idempotently ingest one confined remote handoff outbox through tasks-axi             |
| `fm-captain-hold.sh`     | Hold tasks for the captain, record the captain's answers, gate investigation completion, and report record divergence between the status log and the backlog |
| `fm-decision-hold.sh`    | One-release compatibility shim mapping the retired decision commands onto fm-captain-hold.sh |
| `fm-brief.sh`            | Scaffold ship (explicit `--mode`, plus the project's registered `--forge`), scout, secondmate-charter, and Herdr-lab briefs, with Proof, Captain's intent, Firstmate spec, and Risk and review subsections on ship/scout |
| [`fm-dod-lib.sh`](../bin/fm-dod-lib.sh) | Own ship/scout worker role scope, ship definitions of done, the named-head reachability gate, scope-map completeness gate, and merge-proof gate on ship `done:` acceptance, and the no-mistakes `--intent` contract |
| [`fm-scope-map-lib.sh`](../bin/fm-scope-map-lib.sh) | Own the scope-map contract: a ship brief's numbered and bulleted items must each map to a branch commit or changed file before its `done:` is accepted |
| `fm-scope-map.sh`        | List a brief's scope items and check a worker's scope map; the commands the brief's Scope map section hands the worker |
| [`fm-merge-proof-lib.sh`](../bin/fm-merge-proof-lib.sh) | Own how the merge gate's proof inputs are read (the brief's Type and Review tier lines, the `red-green.log` markers) and the done-time check that a bug fix's red run at an ancestor and later green run of the same test exist (the merge gate alone binds the green run to the live PR head) |
| `fm-brief-heading-lib.sh` | Single owner of reading a brief's sections, shared by the `--intent` contract, spawn and promotion validation, and `fm-dispatch-resolve.sh` |
| `fm-brief-labels-lib.sh` | Single owner of the `Review tier:` and `Type:` values a brief may carry, shared by `fm-pr-merge.sh`'s merge gates and `fm-spawn.sh`'s brief check |
| `fm-herdr-lab.sh`        | Provision and guardedly operate an isolated, never-default Herdr lab session         |
| `fm-herdr-lab-viewer.py` | The pty engine behind `fm-herdr-lab.sh viewer`: one real foreground Herdr client on a non-zero window grid |
| `fm-lab-home.sh`         | Create and tear down disposable lab homes; see its header for socket safety       |
| `fm-live-lab.sh`         | Build and operate a disposable live supervision lab; see its header for usage and readiness contract |
| `fm-install-herdr.sh`    | Install CI's exact-version Herdr pin with official asset URL, SHA-256, and protocol checks |
| `fm-install-treehouse.sh`| Install CI's exact-version Treehouse pin for real-Herdr E2E that needs spawn worktrees |
| `fm-herdr-ci-cleanup.sh` | Snapshot and tear down only job-owned `fm-lab-*` sessions in the Herdr CI lane       |
| `fm-test-run.sh`         | Behavior-test runner: selection, portable lanes, bounded concurrency, budgets, coverage guard, timing/JSON; refuses to execute in the repository primary checkout when `FM_TASK_ID` marks a task worker |
| [`fm-test-load.sh`](../bin/fm-test-load.sh) | Shared machine-load admission gate for heavy browser or simulator tests; its header owns usage, settings, wait bounds, and refusal behavior |
| [`fm-test-detached.sh`](../bin/fm-test-detached.sh) | Detached, resumable behavior-test runs; its header and `--help` own requirements, recovery, selection limits, and result records |
| `fm-test-isolation-proof.sh` | Concurrent isolation harness and portable candidate set owner |
| `fm-ensure-agents-md.sh` | Manually initialize project agent-memory files (see the helper's header and help) |
| `fm-guard.sh`            | Warn on primary-checkout tangles, main-session pending wakes, and unhealthy supervision |
| `fm-primary-scope-lib.sh` | Shared marker-or-plain-checkout primary-home predicate for tracked hooks             |
| `fm-session-lock-lib.sh` | Shared session-lock ownership from harness ancestry or a trusted Claude session id for fm-lock.sh and the Claude Stop auto-arm, plus the read-only lock inspection behind `fm-lock.sh status` and `fm-inbox.sh ready` |
| `fm-claude-stop-autoarm.sh` | Claude Stop `asyncRewake` hook owning tokenless watcher continuity with single-flight exit-2 rewake (docs/watcher-continuity.md) |
| `fm-turnend-guard.sh`    | Shared primary turn-end guard predicate so no turn ends blind (docs/turnend-guard.md) |
| `fm-turnend-guard-grok.sh` | Grok Stop-hook adapter for the primary turn-end guard                              |
| `fm-kimi-turnend-hook.sh` | Surgically install or remove Kimi's guarded global crew turn-end hook                |
| `fm-arm-pretool-check.sh` | Stable PreToolUse transport for the watcher-arm command policy (docs/arm-pretool-check.md) |
| `fm-arm-command-policy.mjs` | Semantic owner of the watcher-arm PreToolUse policy (docs/arm-pretool-check.md)   |
| `fm-subagent-pretool-check.sh` | Primary-home delegation-shape PreToolUse guard (docs/subagent-guard.md) |
| `fm-supervision-instructions.sh` | Render the session-start primary-harness supervision block or the one-line repair instruction |
| `fm-home-seed.sh`        | Transactionally provision a local secondmate home and maintain `data/secondmates.md` |
| `fm-remote-home-seed.sh` | Register and provision a whole secondmate home on an SSH-reachable host              |
| `fm-remote-readiness-lib.sh` | Shared remote second-mate readiness gate: check and, when needed, repair then re-check through `fm-remote-doctor.sh` |
| [`fm-project-origin-lib.sh`](../bin/fm-project-origin-lib.sh) | Accepted origin-form owner shared by both remote provisioning boundaries |
| `fm-spawn.sh`            | Spawn crewmates, scouts, `id=repo` batches, and secondmates on the resolved harness and runtime backend |
| [`fm-queue-pull.sh`](../bin/fm-queue-pull.sh) | Away queue intake and prepared dispatch; its header owns timer, plan, and retry mechanics |
| `fm-git-strip-ai-trailers.sh` | Strip known AI commit trailers at commit-msg time and install that hook for a fleet launch |
| `fm-backend.sh`          | Runtime-backend selection, meta helpers, selector resolution, and operation dispatch |
| `fm-backend-hometag-lib.sh` | Shared per-installation home-tag derivation for zellij tab and cmux workspace titles |
| `fm-composer-lib.sh`     | Single fleet-wide owner of composer shapes, capability-aware screen classification, and verdicts |
| `fm-agent-process-lib.sh` | Backend-neutral harness-process name classifier shared by the tmux and herdr adapters |
| `backends/tmux.sh`       | Verified tmux session-provider adapter                                               |
| `backends/herdr.sh`      | Herdr session-provider adapter with its own required CI lane                         |
| `backends/zellij.sh`     | Experimental zellij session-provider adapter                                         |
| `backends/orca.sh`       | Experimental Orca backend adapter owning both worktree and terminal                  |
| `backends/cmux.sh`       | Experimental cmux session-provider adapter                                           |
| `fm-config-push.sh`      | Push declared inherited local material to live local or remote secondmates and send the placement-specific config reread when changed |
| `fm-project-mode.sh`     | Resolve a project's registered delivery posture, forge binding, or ship-branch prefix from `data/projects.md` for fleet sync, home seeding, and the forge agreement a ship spawn or scout promotion applies |
| `fm-forge-detect.sh`     | Propose a clone's forge binding from its origin remote for project-add intake, never recording it |
| `fm-merge-local.sh`      | Fast-forward a `local-only` project's local default branch after approval            |
| `fm-review-diff.sh`      | Review a crewmate branch or resolved PR head against the authoritative base          |
| `fm-marker-lib.sh`       | Compatibility entry point for the from-firstmate carrier owned by `fm-operational-input.sh` |
| `fm-task-inbox-lib.sh`   | Single owner of durable steering-inbox records, acknowledgement, doorbells, and the delivery-attempt ladder |
| `fm-inbox-ack.sh`        | The worker's standalone command that moves a handled steering message into its own inbox's `handled/` |
| `fm-pending-reply-lib.sh` | Parent-owned secondmate pending-reply expectations, recovery, and keyed escalation lifecycle |
| `fm-secondmate-report.sh` | Optional helper that resolves the parent channel itself and appends a correlated status or document-pointer report |
| `fm-extension.mjs`       | Bind, inspect, verify, and strictly invoke trusted external process-event adapter packages |
| `fm-extension-launch-barrier.mjs` | Publish one exact static core-owned invocation group before package code runs |
| `fm-extension.sh`        | Expose extension binding commands through the tracked shell and remote-home command boundary |
| `fm-procevent.sh`        | Register, supervise, capture, classify, acknowledge, and safely retire built-in or explicitly bound process-event sources |
| `fm-procevent-remote-reply.sh` | Relay the remote-secondmate status stream through non-destructive process-event deltas |
| `fm-procevent-quota.sh`  | Wake Firstmate when tracked quota drops below a threshold, is exhausted, or cannot be polled |
| `fm-procevent-when.sh`   | Fire a trust-bound deterministic action at most once when its registered condition holds, then wake with the outcome |
| `fm-gate-refuse-lib.sh`  | Shared gate-context lifecycle boundary for real and lab homes                      |
| `fm-watch-arm.sh`        | Verified home-scoped watcher arm wrapper with loud cycle endings and bounded lifecycle ledger |
| `fm-watch-checkpoint.sh` | Run one bounded foreground watcher checkpoint for Codex-style supervision            |
| `fm-watch.sh`            | Singleton-safe watcher: absorb benign wakes, detect stalled local-secondmate wake queues, and exit on actionable ones |
| `fm-inactive-reconcile.sh` | Reconcile long-inactive direct crewmate terminal outcomes without forge access |
| `fm-afk-contract.sh`     | Own the away-or-quiet record's posture, schema, entry, read-back, archive, and cross-subsystem authority lock |
| `fm-afk-start.sh`        | Run the common sourceable away-mode daemon entry in the foreground                      |
| `fm-afk-launch.sh`       | Own away/quiet entry (same-turn record write, then read-back), exit, rollback, and any backend terminal lifecycle |
| `fm-afk-return.sh`       | Own deterministic return shutdown, the return brief, catch-up evidence, and the firstmate-actionable blocker gate |
| `fm-supervisor-target-lib.sh` | Resolve the shared supervisor target and backend for the daemon and launcher       |
| `fm-supervise-daemon.sh` | Presence-gated away-mode sub-supervisor: self-handle routine wakes, guard injection by the detected primary harness, escalate batched digests, alert on failed delivery |
| `fm-crew-state.sh`       | Print one deterministic current-state line for a crew                                |
| `fm-nm-run-lib.sh`       | Single owner of shared no-mistakes run-attribution primitives and rules             |
| `fm-pipeline-spend.sh`   | Attribute a task's no-mistakes pipeline spend to the task and keep it in the private spend ledger |
| `fm-tangle-lib.sh`       | Shared default-branch resolution and primary-checkout tangle classification          |
| `fm-timeout-lib.sh`      | Single owner of hard-bounded command execution and its fallback watchdog |
| `fm-timing-lib.sh`       | Single owner of the deferred network stage's per-step elapsed-time records, inert unless a run asks for them |
| `fm-supervision-lib.sh`  | Shared in-flight-work-without-fresh-watcher-beacon predicate                         |
| `fm-ff-lib.sh`           | Shared guarded fast-forward/reconcile helper for origin pulls and secondmate syncs, with durable divergence markers; also owns the shared default-branch and path-ancestor helpers |
| `fm-json-escape-lib.sh`  | One-line JSON string escaping shared by the PreToolUse deny messages |
| `fm-lock-lib.sh`         | Shared "is this git lock provably abandoned?" proof used by teardown and fleet-sync   |
| `fm-config-inherit-lib.sh` | Shared primary-to-secondmate inherited local-material propagation and config-reread delivery |
| `fm-tasks-axi.sh`        | Run `tasks-axi` against this home's backlog from any working directory               |
| `fm-tasks-axi-lib.sh`    | Shared backlog-backend selector, `tasks-axi` compatibility probe, and ready-task reader |
| `fm-backlog-transition-lib.sh` | Pair task-record changes with their backlog transitions and replay interrupted closes |
| `fm-quota-axi-lib.sh`    | Shared `quota-axi` compatibility floor and quota snapshot schema validation           |
| `fm-quota-choose.sh`     | Choose the first candidate with known positive quota from an ordered harness:model list |
| `fm-vendor-auth-probe.sh`| Run one hard-bounded, non-destructive authentication probe of a named vendor CLI and report the fact |
| `fm-wake-drain.sh`       | Present and acknowledge the current actor's claimed wake rows alongside status, outcome-backstop, decision, divergence, supervision-host outcome, recovery, and supervision checks |
| `fm-wake-grant.sh`       | Serialize Pi supervision-branch wake-row claim activation, publication, release, and deactivation |
| `fm-wake-lib.sh`         | Shared durable wake queue, recovery generations, portable locks, and watcher identity/health helpers |
| `fm-path-lib.sh`         | Fork-free `dirname`/`basename` equivalents with no source-time side effects             |
| `fm-classify-lib.sh`     | Shared wake classification, durable keyed-decision folds and scans, unread status selection, home-owned status-append ranges, and bounded latest-event snapshots |
| `fm-send.sh`             | Steer a task via a durable inbox record plus doorbell, or send a supported key or typed harness invocation through the recorded backend |
| `fm-branch-prompt.sh`    | Emit the shared supervision branch's byte-stable system prompt ([pi-supervision-branch.md](pi-supervision-branch.md), [supervision-host.md](supervision-host.md)) |
| `fm-branch-outcome.sh`   | Own the supervision branch's append-only outcome store, cursors, bounded status-coverage indexes, and session-start replay |
| `fm-lease.sh`            | Claim, release, inspect, and sweep per-task supervision leases                       |
| `fm-lease-lib.sh`        | One owner of the supervision lease contract and the main-only role-partition guards  |
| `fm-control.sh`          | Agent lifecycle control plane: allowlisted `interrupt`, `exit`, and transactional `relaunch` verbs for an exact task id ([agent-control.md](agent-control.md)) |
| `fm-control-lib.sh`      | One executable owner of the control-plane verb allowlist, per-harness interrupt/exit mechanics, per-backend capability, and the endpoint-absence proof both `exit` and `relaunch` read |
| `fm-busy-lib.sh`         | Single owner of the semantic busy-state contract: verdicts, source attribution, and per-harness sources |
| `fm-busy-event.sh`       | The only writer of a task's semantic busy-state record and native-harness progress marker; arms an incarnation and applies lifecycle events |
| `fm-tmux-lib.sh`         | Shared tmux pane primitives for composer capture, verified submit, and the submit-time busy check |
| `fm-peek.sh`             | Print a bounded tail of a crewmate endpoint                                          |
| `fm-check-register.sh`   | Bind an intentional custom watcher check to its current bytes                       |
| `fm-check-unregister.sh` | Retire a custom watcher check and its trust binding by validated task id            |
| `fm-check-lib.sh`        | Validate custom-check registrations and prepare private execution snapshots          |
| `fm-tool-update-check.sh` | Report watched tooling with an update available, and updates installed but left inert by PATH order |
| `fm-startup-growth-check.sh` | Daily metadata-only growth check for startup memory and tracked startup/instruction surfaces |
| `fm-pr-lib.sh`           | Own canonical task and PR validation plus private atomic PR-poll publication, merge-notification identity, and retirement |
| `fm-pr-poll.sh`          | Provide the byte-static watcher program for validated pull-request, merge-request, and Gerrit-change poll sidecars |
| `fm-contributions.sh`    | Observe owned publications, retain exact-head judgments, measure required actors, and wake on maintainer signals |
| `fm-pr-check.sh`         | Record validated task `pr=` and `pr_head=` values, then atomically arm a static merge poll; refuses to arm a GitHub draft (recording only its `pr=`) and refuses persistent secondmate records (see [architecture.md](architecture.md)) |
| `fm-pr-merge.sh`         | Record PR metadata, merge a task's canonical full GitHub or GitLab URL under the review-tier and bug-fix red/green evidence gates documented in its header, refuse a Gerrit change because firstmate never submits one, then refuse an outcome it cannot prove landed or queued |
| `fm-pr-land.sh`          | Resolve a recorded PR URL to its owning local task and enter the guarded merge; [script header](../bin/fm-pr-land.sh) owns home selection and refusal rules |
| `fm-pr-adopt.sh`         | Give a PR opened outside `fm-spawn.sh` (such as a night run's) a minimal `kind=adopted` task record so `fm-pr-land.sh` can land it through every merge gate; [script header](../bin/fm-pr-adopt.sh) owns the brief requirement and refusal rules |
| `fm-file-boundary.sh`    | Compare a task's local branch or live PR changed files with its recorded allowed-file list, naming each file outside it |
| `fm-pr-state.sh`         | Read-only: print one line per GitHub pull-request blocker it can see, reporting on checks that have reported rather than verdicting merge-readiness |
| `fm-pr-reviewers.sh`     | Read-only: suggest reviewers from GitHub's own author mapping of recent commits on a pull request's changed files, never requesting one |
| `fm-merge-outcome-lib.sh` | Publish a confirmed merge's durable, role-routed supervision outcome                 |
| `fm-merge-authority-lib.sh` | Resolve merge authority at the gate, persist it against the accepted canonical PR, and identity-check its later poll consumption |
| `fm-parent-channel-lib.sh` | Resolve a secondmate home's parent channel and append a captain-facing outcome line to it at most once |
| `fm-promote.sh`          | Promote a scout task in place to a protected ship task with an explicit delivery mode, write the ship instructions carrying that mode's definition of done, and supersede the task's brief so a later relaunch cannot revive stale scout delivery text |
| `fm-teardown.sh`         | Fail-closed teardown: return landed ship worktrees, require completed scout deliverables, retire secondmate homes, remove a merged PR's adopted record |
| `fm-harness.sh`          | Detect the running harness, resolve crew or secondmate harness, model, and effort, and validate the native-only `ultra` effort |
| `fm-lock.sh`             | Per-home firstmate session lock                                                      |
| `fm-x-lib.sh`            | Shared Relay config, relay, and reply-threading helpers                              |
| `fm-x-poll.sh`           | One bounded Relay poll: stash newly offered mentions, emit their once-only wake, and raise queued public-followup rejection wakes at least once |
| `fm-x-reply.sh`          | Post or dry-run preview a composed Relay reply or follow-up                          |
| `fm-x-dismiss.sh`        | Dismiss a skipped Relay mention at the relay without replying                        |
| `fm-x-link.sh`           | Link a spawned task to its originating Relay mention in task meta                    |
| `fm-x-followup.sh`       | Detect, post, and cap completion follow-ups for a Relay-linked task                  |
| `fm-public-followup-lib.sh` | Shared Relay gate, mirrored deliverable validation, open-loop state, locking, and private transport paths |
| `fm-public-followup.sh`  | Brief, reconcile, and deliver typed public commitments, surface refusals, then rechain or retire retained loops |
| `fm-public-followup-emit.sh` | Validate and report one typed terminal work result into its owning home, or stage it when that home is remote |
| `fm-public-followup-collect.sh` | Read and retire the typed terminal results a remote work home staged for the home that owes the public reply |
| `fm-inbox.sh`            | The captain's out-of-band capture surface: queue a note (optionally idempotent by request id), announce or repair its wake, record a durable primary reply, and emit bounded receipts and primary-readiness JSON |
| `fm-mail.sh`             | General-purpose mail plane: read unseen IMAP mail, send one SMTP message, or surface new mail as a `check` wake via `poll` (configuration in the home's gitignored `.env`) |
| `fm-mail.py`             | The IMAP/SMTP engine behind `fm-mail.sh` |
| `fm-mail-check.sh`       | Standing received-mail poll: `arm` registers a watcher check that runs `fm-mail.sh poll` on the watcher cadence (new mail still wakes via the poll; the check's own line also wakes unless the poll is a proven no-op), `disarm` removes it |
| `backends/herdr-eventwait.py` | Raw socket subscriber for Herdr's native agent-status stream, the wire half of the Herdr push-escalation path |
| `backends/herdr-workspace-move.py` | Send one narrowly scoped, non-destructive `workspace.move` request to a Herdr control socket for presentation-only ordering |
| `fm-agy-trust.sh` | Pre-register Antigravity CLI's workspace trust for the task worktree before an `agy` crewmate launches |
| `fm-claude-trust.sh` | Pre-register Claude Code's workspace trust for the directory a `claude` spawn launches into |
| `fm-devin-config.sh` | Write a private Devin worker config that keeps the user's settings and hooks |
| `fm-codex-worker.sh` | Run a Codex worker under a launch-owned process-exit proof that does not depend on busy hooks |
| `fm-cursor-lib.sh` | Sourced helper: Cursor executable resolution and process identity |
| `fm-gemini-lib.sh` | Sourced helper: Gemini process identity |
| `fm-hook-host-lib.sh` | Sourced helper: decide which harness delivered a Claude-shaped hook payload |
| `fm-sessionstart-cursor.sh` | Cursor's session-open hook adapter: run the session-start tier for Cursor Agent CLI |
| `fm-turnend-guard-cursor.sh` | Cursor `stop` hook adapter for a primary session, the park model of the turn-end guard |
| `fm-fresh-chat-check.sh` | Claude Code prompt hook that refuses new work once a chat holds too much context and asks for a fresh chat |
| `fm-cd-pretool-check.sh` | Stable PreToolUse transport for the cd-guard: block a persistent `cd` of the primary shell into a project clone |
| `fm-cd-command-policy.mjs` | Semantic policy the cd-guard applies: does a shell command persistently change the primary shell's working directory |
| `fm-branch-dispatch.mjs` | Command-line entry to supervision-branch wake dispatch for a host that is not a Pi process |
| `fm-branch-report.sh` | Report surface of the supervision branch off Pi, the command twin of the Pi branch extension's report tool |
| `fm-supervision-host.sh` | Run watcher-cycle ownership plus a headless engine session that runs the supervision branch beside a non-Pi primary |
| `fm-supervision-engine-lib.sh` | Sourced helper: which headless engine runs the supervision host's branch session and how one engine turn runs |
| `fm-host-mirror.sh` | Carry the captain's conversation to the supervision host's headless engine at the head of each attended wake |
| `fm-push-transition-lib.sh` | Sourced helper: the watcher's native push-transition escalation, shared with the event-wait smoke tests |
| `fm-transition-lib.sh` | Sourced helper: the backend-neutral agent-state transition shape and supervision policy |
| `fm-procevent-lavish.sh` | Lavish adapter for the generic process-to-event runner: arm a visual-review wait and classify its result |
| `fm-procevent-lib.sh` | Sourced helper: identity, ownership, capture, and publication rules for the process-to-event runner |
| `fm-procevent-extension-capture.pl` | Capture and hand off the output of a trusted process-event extension to the runner |
| `fm-secondmate-charter-lib.sh` | Sourced helper: extract a secondmate's registry summary and scope from its charter |
| `fm-secondmate-liveness-lib.sh` | Sourced helper: persistent-secondmate endpoint liveness probing and guarded relaunch |
| `fm-secondmate-nudge-lib.sh` | Sourced helper: durable secondmate re-read nudge markers |
| `fm-secondmate-parent-lib.sh` | Sourced helper: parse the parent binding written into a seeded secondmate home |
| `fm-secondmate-registry-lib.sh` | Sourced helper: parse `data/secondmates.md` records |
| `fm-stow-cascade.sh` | List this home's registered secondmates for the internal `/stow` cascade |
| `fm-remote-entrypoint.sh` | Fixed remote entrypoint that `fm-on.sh` runs on the remote account |
| `fm-remote-file.sh` | Path-confined remote file transfer for `fm-on.sh` |
| `fm-remote-delta-read.sh` | Blocking, non-destructive delta read of a remote secondmate's append-only log |
| `fm-remote-home-provision.sh` | Provision the `FM_HOME` the fixed remote entrypoint selects |
| `fm-remote-inherit.sh` | Apply one inherited item from the primary inside the selected remote home |
| `fm-remote-inherit-push.sh` | Push the declared inherited-material allowlist to one remote secondmate route |
| `fm-remote-secondmate-control.sh` | Host-local lifecycle control for the remote secondmate home that `fm-on.sh` selects |
| `fm-remote-secondmate-relaunch.sh` | Relaunch a remote secondmate onto a new harness, model, or effort and republish the parent's route record |
| `fm-remote-herdr-guard.sh` | launchd exec target that makes the Aqua login session own the remote Herdr server |
| `fm-remote-herdr-owner-lib.sh` | Sourced helper: who owns a Herdr session socket and whether that process was born in the Aqua login session |
| `fm-herdr-session-cleanup.sh` | Retire stale restored-shell Herdr presentation children at locked session start |
| `fm-startup-memory-budget.sh` | Read and account for the local startup-memory budget |
| `fm-startup-memory-budget-lib.sh` | Sourced helper: startup-memory budget primitives |
| `fm-startup-size.sh` | Print how big a new chat's start-up is, read-only |
| `fm-project-capacity-lib.sh` | Sourced helper: how many workers a project admits at once and whether a new spawn still fits |
| `fm-worker-account-lib.sh` | Sourced helper: the opt-in worker account pin, its parsing, and the launch-time sign-in check |
| `fm-worker-spend-lib.sh` | Sourced helper: away spawn spend accounting from the reconciled crew-state owner |
| `fm-exclude-tools-lib.sh` | Sourced helper: parse and check `config/crew-exclude-tools` for spawn and control |
| `fm-duplicate-intake.sh` | Refuse a second task for a change another open task already carries |
| `fm-trace-context-lib.sh` | Sourced helper: default-off W3C trace-context propagation for spawns |
| `fm-contributions.jq` | jq projection behind `fm-contributions.sh` |
| `fm-landed-lib.sh` | Sourced helper: the shared rule for what belongs in Recently Landed |
| `fm-line-cap-lib.sh` | Sourced helper: per-line cap for agent-facing digest lines |
| `fm-hold-reason-lib.sh` | Sourced helper: the reversible encoding of a captain-hold reason in a backlog line |
| `fm-env-lib.sh` | Sourced helper: shared `.env`-style file accessor |
| `fm-commit-address-check.sh` | Catch commit messages that address the operator before they are pushed |
| `fm-commit-address-lib.sh` | Sourced helper: the direct-address word list the commit check uses |
| `fm-lint.sh` | Single owner of firstmate's lint definition, run by CI and the no-mistakes pre-push gate |
| `fm-lint-workflows.sh` | Lint every GitHub workflow file with the pinned actionlint |
| `fm-install-actionlint.sh` | Install CI's pinned, verified actionlint build |
| `fm-install-shellcheck.sh` | Install CI's pinned, verified ShellCheck build |
| `fm-ci-plan.sh` | Decide which behavior-test lanes a CI run executes from the files a pull request changes |
| `fm-nm-test.sh` | The focused-test command the no-mistakes gate runs for this repository |
| `fm-doc-audience-check.sh` | Validate the documentation audience inventory, README setup routing, local links, and owner pointers |
| `fm-jev-mem-guard.sh` | Wrapper for the Jev memory and swap guard; the framework is in [jev-guards.md](jev-guards.md) |
| `fm-jev-mem-guard.py` | Read-only host check that turns memory and swap pressure into an audit record and a one-line verdict |
