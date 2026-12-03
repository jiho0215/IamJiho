# Dev Framework Plugin

**v5.0.0** \u2014 AI-led, end-to-end software development plugin built on the **Managed Agents** architecture. v5 cleanly splits engineering work into two skills:

- **`/spike`** \u2014 the universal planning skill. Modes: **Epic** (multi-ticket decomposition), **Story** (single freeze doc), **Research** (investigation only).
- **`/implement`** \u2014 pure execution. Reads an **APPROVED** freeze doc produced by `/spike` and runs E1 Execute \u2192 E2 Verify \u2192 E3 Finalize.

Both skills share one epic-scoped event log; freeze docs are hash-locked contracts between them. Seq-level replay, stateless restart, multi-brain fan-out.

> **v4 \u2192 v5 breaking change.** `/implement` now requires an APPROVED freeze doc path as its argument; all requirements / research / planning moved into `/spike`. See [docs/specs/2026-05-09-spike-as-planning-skill.md](../../docs/specs/2026-05-09-spike-as-planning-skill.md) for design rationale.

## At a glance

```
/spike <epic description>                   Epic mode \u2014 multi-ticket research + decomposition
/spike story <ticket>                       Story mode \u2014 single-ticket planning \u2192 freeze doc
/spike research <topic>                     Research mode \u2014 standalone investigation
/spike --revisit <freeze-or-research-doc>   Re-open an APPROVED doc for amendment
/spike --retro EPIC-ID                      Post-merge design-pattern retro

/implement <freeze-doc-path>                Pure execution against APPROVED freeze doc
/implement --from N <freeze-doc-path>       Resume at E<N> (1=E1, 2=E2, 3=E3)
/implement --status <freeze-doc-path>       Status print
```

`/implement` v5 \u2014 **pure execution**, 3 phases (E1\u2013E3), 1 user gate (GATE 2):

```
[Startup: parse freeze doc \u2192 verify status=APPROVED \u2192 verify approvedHash \u2192 resolve SESSION_DIR
         \u2192 verify \u00a711 Prerequisites \u2192 write active-freeze-doc.txt pointer \u2192 begin E1]
E1 Execute          (TDD against freeze doc plan; freeze-gate hook enforces hash + prereqs on src/** edits)
E2 Verify           (full test suite + Layer 1 / Layer 2 multi-agent consensus reviews)
E3 Finalize         (docs + PR + mistake capture \u2192 \ud83d\udeaa GATE 2)
[push-guard hook \u2014 blocks git push until GATE 2 approved]
```

`/spike` v5 \u2014 **universal planning**, 7 phases (P1\u2013P7); mode dictates depth:

```
P1. Scope            (mode detection; epic/story/research routing)
P2. Investigate      (dispatch research-investigator agents; capture findings + Doc-vs-Reality)
P3. Decompose        (Epic only \u2014 break into tickets with DAG ordering)
P4. Spec             (author freeze doc \u00a71\u2013\u00a711 OR research doc; compute approvedHash)
P5. Review           (multi-agent consensus, severity-gated \u2014 Critical/Major block; Minor/Nit \u2192 backlog)
P6. Approve          (GATE 1 \u2014 user approval; status: APPROVED + approvedHash sealed)
P7. Retro            (async; design-pattern capture after all merges)
```

## Why this plugin

Building quality software requires more than writing code:

- **Understand requirements** before designing (Phase 1)
- **Design architecture deliberately** before implementing (Phase 2)
- **Get user approval** before committing to a plan (GATE 1)
- **Enforce quality with multiple independent reviewers** (Phases 5-6 consensus loops)
- **Document decisions** as first-class artifacts (freeze doc, ADRs, event log)
- **Learn from mistakes across runs** (chronic-pattern tracker)

Every phase runs 3+ specialized agents in parallel and converges through discussion rounds until zero issues remain.

## Architecture — Managed Agents

v3.0 adopts Anthropic's [Managed Agents](https://www.anthropic.com/engineering/managed-agents) pivot: **Brain (Claude + orchestrator) / Hands (hooks + skills) / Session (event log) are decoupled**, linked by minimal primitives.

### Session as event log

Every state transition dual-writes to `$SESSION_DIR/events.jsonl`:

```jsonl
{"seq":1,"at":"...","runId":"...","actor":"orchestrator","type":"phase.started","data":{"phase":1}}
{"seq":2,"at":"...","actor":"hook:phase-gate","type":"gate.passed","data":{"gate":"phase","phase":1,"action":"begin"}}
```

17 event type families covering phases, gates, consensus iterations, bypasses, tool calls, session lifecycle, decisions, config snapshots, plan artifacts, and pattern lifecycle.

### Views as projections

The three existing state files (`progress-log.json`, `decision-log.json`, `pipeline-issues.json`) are now **derivable** from the event log via reducer scripts. Run `regenerate-views.sh` anytime to rebuild.

### Stateless restart

`wake.sh` returns compact JSON `{sessionDir, lastSeq, currentPhase, status, pendingAction, minimumContext}` — the orchestrator knows what to do next from the event log alone. `pendingAction` values like `phase.5.iteration.3.active`, `gate.1.pending`, `phase.4.ready`, `session.ready-to-resume` encode the next step from a finite-state view of the events.

### Seq-level replay

`replay.sh --until-seq N --target DIR` copies events up to `N` into an alt directory and regenerates views there. Enables "what was the state at seq 42?" queries and safe branch-at-point experimentation.

### Phase YAML + dispatcher

Each phase's metadata (requiredRefs, emits, invokes, produces, gates, budget, **instructions checklist**) lives in `phases/{spike,implement}/<phase-id>.yaml`. SKILL.md contains narrative prose. The dispatcher preamble reads both: YAML answers *what to do now*; SKILL.md answers *why and how to think about it*.

### Uniform tool dispatch

`execute.sh <kind> <name> --input JSON` wraps every invocation (hook, protocol, skill, agent) with automatic `tool.call.started` / `completed` / `failed` events. Single calling convention, unified audit trail.

### modelProfile config

`config.pipeline.modelProfile ∈ {conservative, balanced, trust-model}` tunes iteration caps and agent counts as model capability evolves. Event-log retrospection across runs lets you measure quality per profile.

### Multi-brain fan-out

`fan-out.sh --name N [--share-events]` spawns a child session (inheriting parent `runId`), optionally sharing the event log via symlink. Concurrency-safe up to 50+ parallel writers (mkdir-lock). Enables worktree-based side-workflow exploration.

## Installation

Add to your global Claude settings:

```json
// ~/.claude/settings.json
{
  "plugins": ["path/to/dev-framework"]
}
```

Or per-project:

```json
// .claude/settings.json
{
  "plugins": ["path/to/dev-framework"]
}
```

**Runtime requirements:** `bash`, `jq`, `git` (2.31 or later for the v6 git hooks: they are delivered through `GIT_CONFIG_COUNT`, which git 2.31 added, and they chain a repo's own hooks through the `core.hooksPath` scope that `git config --show-scope` (2.26) reports; an older git silently skips the hooks or blocks every hook run). Standard POSIX tools. No additional dependencies.

## Commands: `/spike` and `/implement`

**`/implement`** launches the single-ticket implementation workflow. Auto-detects which mode based on context.

| Context | Workflow |
|---|---|
| Empty project directory | `init` \u2014 scaffolds structure + CLAUDE.md + ADR-001 |
| Ticket ref doc present under `docs/plan/{epic}/{ticket}.md` | `full cycle` with Phase 0 prereq check (spike-sourced) |
| Feature/task description (no ref doc) | `full cycle` \u2014 7 phases (ad-hoc; synthesizes `epicId = ad-hoc-{branch}`) |
| `review` keyword | Standalone review (3 agents, code quality) |
| `test` keyword | Testing strategy analysis and gap identification |
| `docs` keyword | Documentation maintenance and ADR updates |

**`/spike`** launches the research spike workflow. Input is an epic ID/slug + goal; output is `docs/plan/{epic}/spike-plan.md` + N per-ticket ref docs committed to the consuming repo. See the [design spec](../../docs/specs/2026-04-21-spike-implement-split.md) for the full phase contract.

## Agents (6 specialized)

| Agent | Perspective |
|---|---|
| `requirements-analyst` | Use cases, edge cases, user stories, acceptance criteria |
| `architect` | System design, component boundaries, data flow, dependencies |
| `test-strategist` | Coverage, test types, risk areas, edge cases |
| `code-quality-reviewer` | Result pattern, early exit, file size, naming, single responsibility |
| `observability-reviewer` | Structured logging, tracing, metrics, correlation IDs |
| `performance-reviewer` | Time complexity, memory, N+1 queries, bundle size |

## Standards enforced

- **Result\<T\> pattern** — uniform responses for fallible operations
- **Early exit / guard clauses** — clean control flow
- **90%+ branch coverage** — Unit + Integration + Smoke + E2E (all 4 layers)
- **File size limits** — files < 200 lines, functions < 30 lines
- **Structured logging** — correlation IDs, contextual metadata
- **Performance budgets** — measurable targets per project

## Plugin structure

```
plugins/dev-framework/
├── CLAUDE.md                     Plugin structure + config docs
├── README.md                     This file
├── .claude-plugin/
│   └── plugin.json               Manifest (v5.0.0)
├── commands/
│   ├── spike.md                  Routes to spike skill (universal planning)
│   ├── implement.md              Routes to implement skill (pure execution; freeze-doc-path required)
│   └── testbuilder.md            Routes to testbuilder skill (standalone testing)
├── agents/                       Shared review/plan agents + research-investigator
├── phases/                       Phase YAML metadata, split by skill (v5)
│   ├── README.md                         schema spec
│   ├── spike/p1-scope..p7-retro.yaml     /spike phase metadata
│   └── implement/e1-execute..e3-finalize.yaml  /implement phase metadata
├── hooks/
│   ├── hooks.json
│   └── scripts/                  v1 hooks + M1-M4 primitives + v5 freeze-doc-hash/prereqs
└── skills/
    ├── spike/                    Universal planning (epic / story / research / --revisit)
    │   ├── SKILL.md              Orchestrator narrative (P1–P7)
    │   └── references/           guardrails / templates / protocols / autonomous
    ├── implement/                Pure execution (E1 Execute / E2 Verify / E3 Finalize)
    │   ├── SKILL.md              Orchestrator narrative (E1–E3 + 7-step startup)
    │   └── references/           methodology / standards / templates / protocols / autonomous
    └── testbuilder/              Standalone testing workflow
```

### Hook scripts (v3.0.0)

Existing hooks (v1-v2, now event-emitting):
- `ensure-config.sh`, `freeze-gate.sh`, `push-guard.sh`, `phase-gate.sh`, `phase-progress-validator.sh`, `load-chronic-patterns.sh`, `precompact.sh`, `sessionend.sh`, `test-failure-capture.sh`

New primitives (v3.0.0):
- **M1 event log:** `_session-lib.sh`, `emit-event.sh`, `get-events.sh`
- **M2 views + restart + replay:** `_reducers.sh`, `reduce-progress-log.sh`, `reduce-decision-log.sh`, `reduce-pipeline-issues.sh`, `regenerate-views.sh`, `wake.sh`, `replay.sh`
- **M3 phase YAML + dispatch:** `read-phase.sh`, `execute.sh`
- **M4 multi-brain:** `fan-out.sh`

### Reference docs (v4.0.0)

Under `skills/implement/references/autonomous/`:
- `session-management.md` \u2014 folder resolution + resume protocol (epic-scoped in v4.0+)
- `review-loop-protocol.md` \u2014 iterative consensus review
- `mistake-tracker-protocol.md` \u2014 chronic code-pattern lifecycle
- `events-schema.md` (v3.0+, extended v4.0) \u2014 event type families (+`spike.*` and `ticket.*`)
- `views-spec.md` (v3.0+) \u2014 reducer contracts
- `dispatcher-spec.md` (v3.0+) \u2014 phase YAML + dispatcher semantics
- `worktree-orchestration.md` (v3.0+) \u2014 multi-brain patterns

Under `skills/spike/references/autonomous/`:
- `mistake-tracker-protocol.md` \u2014 chronic design-pattern lifecycle (fork of code variant, applied at spike-plan level)

## v6 hooks (Plan 3 and Plan 3b)

Wired in `hooks/hooks.json`; the wiring itself is fenced by `tests/v6/hooks/hooks-json.test.sh` (scripts exist, every
`bin/` file and every `hooks/scripts/*.sh` is mode 100755 in the git index, no `if` on any PreToolUse entry, the Edit
matcher is `Edit|Write|MultiEdit|NotebookEdit`, each script's run budget is below its hook timeout, every network call
goes through `hook_net`, no EnterWorktree matcher). Every v6 PreToolUse hook reads its config from
`DEVFW_CONFIG` or `<DEVFW_CORE_DIR>/orchestrator.json` in the hook process's own environment (a command's own
assignments do not reach it); the git hooks and `bin/merge`, which run in the agent's environment, take the config and the
managed-repo list from the session's install (`<state>/git-hooks/<hash>/scope.env` and `managed.tsv`) and do not use those
variables (`bin/merge` compares them with the install and refuses a mismatch). `bin/merge` does find the install through
`DEVFW_SESSION_ID` and `DEVFW_STATE_DIR` in the caller's environment, which is the open residual in item 4. Each decides scope with no network, and inside scope fails closed:
a block is exit 2 with stderr line 1 `devfw <hook-name>: <reason>`. Each script's header comment states its rules in
order; the "rule" numbers below refer to those headers.

**Plan 3b moved enforcement from Bash-text guards to git hooks plus a text tripwire.** The git hooks run inside git
itself (so a push, a branch creation or a commit meets the same rule whatever command started it, provided git runs with this session's delivered env: the Bash tool; see fail-open item 6); the tripwire only watches
for an attempt to get around them. The old Bash-text guards (`push-guard.sh`, `claim-guard.sh`, `merge-gate-hook.sh`, and
the Bash half of `plan-edit-guard.sh`) are in **shadow mode** (`hooks.legacyGuards`, default `shadow`): a block they would
have made is logged to `<state>/shadow/legacy.jsonl` and the call is allowed. `bin/shadow-report` pairs that log with
`new.jsonl` (the tripwire's and the git hooks' blocks). `commandSha` is the sha256 of the raw command, in both
`legacy.jsonl` and `new.jsonl`; git-hook rows carry no `toolUseId` or `commandSha`, so `bin/shadow-report` pairs them by
session, time window and hook family. Merging goes through `bin/merge`, which runs the merge gate itself. It classifies
the repo (managed, plan repo, unmanaged) from this session's install: it reads `<state>/sessions/<DEVFW_SESSION_ID>.json`,
runs `bin/git-hooks verify` on the hook dir it names (which also catches an edited `orchestrator.json`), and refuses
(exit 1) with no session id, no readable session record, a record whose delivery is not `env-file`, a failed verify, a
`DEVFW_CONFIG` that is not the install's config file, or a `DEVFW_CORE_DIR` that is not the install's core dir (an unset
`DEVFW_CORE_DIR` exits 2: `lib/merge.js:115`); the gate and the lease get the install's config. The record is a plain file
the agent can rewrite, and verify proves only that the dir the record names is internally consistent, not that this
session installed it (fail-open item 4). A raw `gh pr merge` in a Bash or PowerShell tool call is a tripwire block
within the vocabulary limits of fail-open item 4; PowerShell argument-array spellings of it are ALLOWED (item 4).

| Event / matcher | Script | Timeout | Rule | Status |
|---|---|---|---|---|
| SessionStart | `session-digest.sh` | 15 s | Print the plan digest (fetch bounded at 8 s; stale is flagged) | Informational: always exits 0 |
| SessionStart | `git-hooks-session.sh` | 15 s | Install the git hooks (`bin/git-hooks install`) and deliver `core.hooksPath` to agent git calls made through the Bash tool, using Claude Code's env file (the PowerShell tool does not receive it: fail-open item 6); write the session record `<state>/sessions/<session_id>.json` | **Always exits 0**; a failure writes `delivery: broken`, which `git-hooks-verify.sh` blocks on |
| PreToolUse Bash, PowerShell | `git-hooks-verify.sh` | 12 s | A Bash call whose command has a `git` word checks that this session's hooks are still installed (record, `bin/git-hooks verify`, env-file lines, effective `core.hooksPath`); a PowerShell call with a `git` word is blocked outright (fail-open item 6) | **Enforced**, fail-closed inside its own 7 s budget |
| PreToolUse Bash, PowerShell | `tripwire.sh` | 10 s | A text check for an attempt to skip, repoint or delete the git hooks or the session latch, to merge by hand, or to write refs by hand (vocabulary in `hooks/tripwire/`); a merge form or a ref write counts a strike, and the second strike latches the session | **Enforced** (vocabulary limits: fail-open item 4) |
| PreToolUse Edit family | `git-path-guard.sh` | 10 s | The Edit tools may not write `.git/hooks`, `.git/refs`, `.git/config`, `.git/packed-refs`, `~/.gitconfig`, `~/.config/git/`, the state dir, or this session's env file | **Enforced** for tool writes |
| git `pre-push` / `reference-transaction` / `pre-commit` | `hooks/git/dispatch.sh` with `hooks/git/rules/*.sh` (installed by `bin/git-hooks`) | none (git runs them) | `pre-push`: no force or delete, the default branch is merged through `bin/merge` and never pushed, a `t/<n>-...` push needs a claim and no `needs-ack`, a plan change in the pushed range needs the lease. `reference-transaction`: creating a `t/<n>-...` branch needs local claim evidence. `pre-commit`: plan changes need the lease, and a commit on a `t/<n>-...` branch needs claim evidence | **Enforced** (no hooks.json timeout applies to them) |
| PreToolUse Edit family | `plan-edit-guard.sh` | 30 s | Only the lease holder edits the plan (`bin/lease check`, rule 2) | **Enforced** |
| PreToolUse Bash | `plan-edit-guard.sh` | 30 s | Only the lease holder commits plan changes in core (rule 5) | **Shadow (logs only)** |
| PreToolUse Edit family + Bash | `plan-edit-guard.sh` | 30 s | Subagents never edit the plan (rule 4, gated on a non-empty `agent_id`) | **Convention-backed** until Q2 is measured (see below) |
| PreToolUse Edit family | `freeze-gate.sh` | 30 s | On a claim branch `t/<n>-<slug>`, a code edit needs the freeze doc committed on that branch to be APPROVED, hash-verified, and cite an `owner-said <n> <path>@<content hash>` comment on issue `<n>` by a trusted author (rules 4-8; hash from `freeze-content-hash.sh`) | **Enforced for Edit/Write/MultiEdit/NotebookEdit; Bash writes are convention** (ruling R26: `cat >`, `sed -i`, `cp` into a code path are not parsed); who typed `owner-said` is convention |
| PreToolUse Bash | `merge-gate-hook.sh` | 120 s | A `gh pr merge` / `gh api .../pulls/N/merge` call must pass `bin/merge-gate` (superseded by `bin/merge` and the tripwire) | **Shadow (logs only)** |
| PreToolUse Bash | `push-guard.sh` | 30 s | In a managed repo: no force/delete, no push to the default branch, a `t/<n>-...` push needs a claim on origin and no `needs-ack` (superseded by the `pre-push` hook) | **Shadow (logs only)** |
| PreToolUse Bash | `claim-guard.sh` | 30 s | Creating a `t/<n>-<slug>` branch needs a claim for `<n>` on origin (superseded by the `reference-transaction` hook) | **Shadow (logs only)** |
| PreToolUse EnterWorktree | (none) | - | Claim check on EnterWorktree | **Not registered**: Q5 (is it hookable) is unmeasured (ruling R5) |
| Stop | `stop-backstop.sh` | 30 s | When `<git-dir>/devfw/run.json` exists and `bin/stop-check` names a stop code with no matching `devfw/handback.json`, keep the session going once | **Enforced once per stop**; not fail-closed by design |

The v5 hooks (`load-chronic-patterns.sh`, `test-failure-capture.sh`, `phase-progress-validator.sh`, `precompact.sh`,
`sessionend.sh`) stay wired as before until Plan 4 removes the v5-only ones.

**Owner-assisted step before cutover (Q2, Q5).** The hook payload probe has never run (the child `claude -p` was not
logged in; see `tests/v6/manual/hook-probe.md`). In a logged-in terminal run
`timeout 5m bash tests/v6/manual/hook-probe.sh` and paste the table into `hook-probe.md`. Until then the subagent clause
of `plan-edit-guard.sh` is convention-backed (if subagent payloads carry no `agent_id`, the clause is inert, never a
false block), and EnterWorktree stays unhooked. A manual live smoke of the wired hooks is in
`tests/v6/manual/hook-smoke.md`.

### Fail-open cases and known limits

Each item is a path on which a rule above does NOT block. They are accepted residuals, not bugs to rely on. Where an
entry says a command is still BLOCKED, only the latch counting (the strike) is lost; where it says ALLOWED, nothing stops
the command.

1. **`DEVFW_CORE_DIR` unset**: every v6 hook exits 0 (`_v6-hook.sh` `hook_init`; the digest and `git-hooks-session.sh`
   print one "inactive" line). Exception: `stop-backstop.sh` is scoped by `run.json`'s presence alone (ruling R17).
2. **No server-side protection.** With private repos on GitHub Free, rulesets and branch protection are unavailable
   (403), so nothing on GitHub stops a push, merge or ref write made outside these hooks. Merges and API ref writes are
   client-side best-effort; `bin/reconcile --detect` (`lib/detect.js`) finds them afterwards.
3. **Deliberate disabling the tripwire cannot see** (`hooks/scripts/tripwire.sh`, vocabulary in `hooks/tripwire/`):
   obfuscated words (`${a}${b}`, `$'\x2d'`, base64), a script written with Write and then run, interpreter code that
   clears the environment, library git clients (libgit2, isomorphic-git, dulwich), and REST with a token obtained
   without the listed words. The first visible attempt latches the session.
4. **Tripwire vocabulary limits.** The block classes need a `git` or `gh` word in the text (all but `envset`, below).
   - **A raw REST merge with no `git`/`gh` word is ALLOWED outright**: probe `curl -X PUT
     https://api.github.com/repos/o/r/pulls/5/merge` exits 0, with no block, no strike and no latch (`github` is not a
     `git` or `gh` word, and the merge-form block class is only tried when one is present). By contrast
     `curl -X PATCH https://api.github.com/repos/o/r/git/refs/heads/main -d x` carries a `git` word, is blocked
     (`'repos/o/r/git/refs' is not allowed here`) and strikes: the second one latches the session.
   - **A merge with a 6th space-separated value-bearing flag before `merge` is ALLOWED** (`verbs.ere` matches at most
     five): probe `gh pr -R a -R b -R c -R d -R e -R f merge 5` exits 0, no block, no strike. An attached value with no blank in it is not a separate flag: those
     spellings are blocked and strike, probes `gh pr --repo=o/r merge 5`, `gh pr -R=o/r merge 5`, `gh pr -Ro/r merge 5`,
     `gh pr --repo="o/r" merge 5`, `gh pr -R'o/r' merge 5` and `gh pr --repo=o/r --squash merge 5` (rows
     `merge_attached_value`); `gh pr -Ro/r view 5`, `gh pr list --label=merge` and `gh pr list -l merge` stay allowed.
   - **A merge whose attached flag value holds a quoted blank is ALLOWED**: probe `gh pr --subject="a b" merge 5` exits
     0, no block, no strike (row `residual_quoted_blank_attached_value`; `gh pr -R "o r" merge 5` likewise). The
     normaliser deletes quotes, so the value's second word is a token that does not start with a dash, which the merge
     pattern reads as a value-bearing flag's value only after a separate flag. It is the same hole as the 6th flag above;
     closing it would need the quote positions the normaliser throws away. Whether gh itself accepts a merge flag before
     `merge` is not probed (that needs the real gh).
   - **Deleting the state dir or the hook dir removes the git hooks for the rest of that command, not only the latch.**
     git runs no hook when `core.hooksPath` names a missing dir, and `git-hooks-verify.sh` runs before the command, not
     between its parts: probe `rm -rf ~/.devfw/git-hooks; git push origin HEAD:main` pushed to main. With a `git` or `gh`
     word in the same command, `.devfw` is a block word (`block.words`, no strike), so that probe is now BLOCKED.
     ALLOWED: the same with no `git`/`gh` word in the text (`rm -rf ~/.devfw; node push.js`), `cd ~/.devfw && rm
     latch/<id>`, and anything under a custom `DEVFW_STATE_DIR` (the words name only `.devfw`). The next command with a
     `git` word then blocks in `git-hooks-verify.sh` (missing dir, or the record gone).
   - **PowerShell argument-array merges are ALLOWED, no block, no strike**: probes `Start-Process gh -ArgumentList
     'pr','merge','5','--repo','acme/api' -Wait` and `gh @('pr','merge','5')` exit 0 in the tripwire and in
     `git-hooks-verify.sh`. The merge pattern needs blanks between `pr` and `merge`; PowerShell's native argument list
     uses commas. Only the blank-separated form (`gh pr merge 5`) is covered.
   - **The plugin's own files are not edit-protected**: `git-path-guard.sh` does not cover the plugin's `hooks/git/` or
     `bin/`, so an edit there (Edit tools, or `sed -i` in Bash) changes the rules. `bin/git-hooks verify` (run by
     `git-hooks-verify.sh` on a Bash command with a `git` word, and by `bin/merge`) hashes only these plugin files:
     `hooks/git/dispatch.sh`, `hooks/git/_git-lib.sh`, `hooks/git/rules/*.sh` (a rule file added later also fails),
     `bin/_scope.sh`, `bin/_lib.sh` and `bin/lease` (`bin/git-hooks` `_plugin_files`), plus the six files of the hook
     dir and the config file. An edit to one of those reads "plugin changed since session start". **Edits to `bin/merge`,
     `bin/git-hooks`, `lib/*.js` (`merge.js`, `gate.js`) and `hooks/tripwire/verbs.ere` are not caught by verify**, nor
     is any other plugin file, and I found nothing else that watches them (measured in a scratch copy: an appended line to each of
     those files left `bin/git-hooks verify` at exit 0, while `bin/lease` and `hooks/git/rules/pre-push.sh` gave exit 5).
     So a `sed -i` on `lib/merge.js` with no `git` word is an ungated-merge route that is open.
   - **Config redirection by assignment is BLOCKED without a strike, but a forged session record is OPEN.** Setting,
     exporting or unsetting `DEVFW_CONFIG` / `DEVFW_CORE_DIR` in a Bash or PowerShell command blocks (`verbs.ere`
     tag `envset`; `DEVFW_STATE_DIR` and `DEVFW_SESSION_ID` latch). Open residual, measured in a scratch state dir with
     no `DEVFW_STATE_DIR` change: `bin/git-hooks install --config <its own file>` (no tripwire word: `bin/git-hooks`
     is not a `git` word) followed by overwriting `~/.devfw/sessions/$DEVFW_SESSION_ID.json` to name that install
     makes `bin/merge` treat a managed repo as unmanaged (exit 0, "unmanaged repo: no merge gate", the gate not called).
     Neither command carries a tripwire word, and nothing blocks this today. Fix direction (Plan 4): make the record
     unwritable from a command, and have `bin/merge` require the record's dir to be the hook dir the session's env file delivered.
   - **`bin/unlatch` under a spawned pty**: `bin/unlatch` refuses without a TTY on stdin (`[ -t 0 ]`), on the premise
     that the Bash tool has none; `script -qc 'bin/unlatch <id>' /dev/null` on Linux supplies one, so the premise does
     not hold there.
   - **A Windows path to `bin/merge` while latched**: `C:\...\bin\merge` loses the word `bin/merge`, because the
     normaliser drops backslashes, so the latched-session check on that word misses. `bin/merge` still refuses by itself
     (exit 7, `lib/merge.js:114`), so the loss is that second check.
   - **A strike the tripwire cannot see** (this command is still BLOCKED; only the strike is missed): a ref write whose
     API path is built by command substitution (`repos/$(gh repo view ...)/git/refs`).
   - **Pre-match stages are not under the 5 s budget** (finding N5): the `jq` read and the normaliser run before the
     bounded child. On a pathological input the hooks.json 10 s timeout, which is fail-open, is the only bound.
   - **False latch.** The API ref-path strike pattern is `repos/<non-blanks>/git/refs`, so a command with a `git` word
     that reads a local file whose path contains it (for example `cat repos/x/git/refs.md; git status`) blocks and counts a
     strike; done twice in a session it latches. A path with `git/refs` but no `repos/` (`x/git/refs.md`) blocks without
     a strike. The intended clear is the owner running `bin/unlatch`; the two bullets above and item 4's state-dir bullet show a latch file can also be removed by other means.
5. **Ref files written below git.** Ref files written straight to `.git/refs` or packed refs through a language API skip
   `reference-transaction`; the Edit-path guard (`git-path-guard.sh`) and the `.git/refs` word cover only tool writes and
   visible text.
   - **Hand ref writes are BLOCKED but never strike**: `printf <sha> > .git/refs/heads/main` hits the block word
     `git/refs`, which is not a strike word.
   - **Only the tool path and visible text are covered.** `git-path-guard.sh` resolves paths lexically (`hook_abs`), so a
     symlink to `.git` (`ln -s .git x`, then a Write to `x/hooks/pre-push`) and a linked worktree's `config.worktree` or
     `.git/worktrees/<n>/` are not covered.
6. **Delivery residuals** (`git-hooks-session.sh`, `git-hooks-verify.sh`). Delivery of `core.hooksPath` relies on Claude
   Code's env file.
   - **Git through the PowerShell tool fails with exit 128; use the Bash tool.** Measured 2026-12-02 (Claude Code
     2.1.334, a headless probe with 14 candidate env-file lines): the PowerShell tool receives only the env-file values
     that contain no `/` and no `\`, whatever the quoting, so it gets `GIT_CONFIG_COUNT` and `GIT_CONFIG_KEY_0` but not
     `GIT_CONFIG_VALUE_0` (the hook dir) or `DEVFW_STATE_DIR`. No line format carries a path to both shells, so this
     stays fail-closed: a git command there that keeps the delivered `GIT_CONFIG_COUNT` stops with `missing config value GIT_CONFIG_VALUE_0` (exit 128), and
     `git-hooks-verify.sh` blocks a PowerShell command with a `git` word before it runs. A PowerShell command that
     clears `GIT_CONFIG_COUNT` itself either names `git_config` (a latch word with a `git` word), or has a `git` word
     only as a backslash path (`& "C:\Program Files\Git\cmd\git.exe" push ...`: the tripwire's normaliser drops `\`, so it
     sees none, but `git-hooks-verify.sh` reads the raw text and blocks), or has no `git` word at all, in which case
     git started by a script runs with no devfw hooks (the item-3 class). `ss_env_lines_two_readers` fences the
     measured rule as a model, not Claude Code's reader: a Claude Code release that changes it needs the probe rerun.
     **The measurement behind the "use the Bash tool" rule was a live headless probe run once (14 candidate env-file
     lines) whose output was not saved as a committed artifact**; there is no evidence file in the repository for it.
   - **The git hooks need an `env` that supports `-S`** (GNU coreutils 8.30 or later, macOS and FreeBSD, or the `env` of
     Git for Windows, which is found on `PATH` like `bash`): the shims start with `#!/usr/bin/env -S bash -p`. On
     BusyBox `env` (Alpine, for example), which has no `-S`, every hook fails, so every commit, push and ref update in
     a managed repo is blocked (fail-closed).
   - **Other command tools are not covered.** This plugin registers its command-tool PreToolUse hooks (`hooks/hooks.json`) for the Bash and PowerShell tools only; a command
     tool from an MCP server (a terminal panel's run tool, for example) runs with no tripwire, no verify and, unless it
     sources the env file, no git hooks. Deny such tools in sessions that use this plugin.
   - Probe P5: a resumed session appends a second identical env block (harmless; verify checks the record's latest
     block). `/clear` is untested.
   - Under heavy load a PreToolUse hook that passes its hooks.json timeout ALLOWS the call (see item 8); speed alone
     cannot remove this. Git hooks have no such timeout.
   - Git run from interpreter code started by a command with no `git` word is not checked by `git-hooks-verify.sh`
     (the git hooks still run, given the env).
   - When `git-hooks-verify.sh`'s bounded `git rev-parse --is-inside-work-tree` runs and does not answer `true` (a
     directory outside a work tree, or git failing there), the directory reads as no work tree and check 5 (the
     effective `core.hooksPath`) is skipped. A timeout, and `hook_net`'s own infrastructure failure (exit 125, no temp
     file), block instead (row `vf_revparse_infra_error_blocks`).
7. **Legacy guards in shadow mode** until the legacy Bash guards are removed: `push-guard.sh`, `claim-guard.sh`,
   `merge-gate-hook.sh` and the Bash half of `plan-edit-guard.sh` log (`<state>/shadow/legacy.jsonl`) and allow while
   `hooks.legacyGuards` is `shadow` (the default). Setting it to `block` makes them block again.
8. **A hook timeout does not block** (ruling R19, `_v6-hook.sh` `hook_net`), so each hook run has one deadline: a run
   budget set by `hook_init <name> <seconds>` at least 5 s under the hooks.json timeout, and every network call bounded by
   min(its per-call bound, the time left). The hooks that still run under a hooks.json timeout are `tripwire.sh`,
   `git-hooks-verify.sh`, `git-path-guard.sh`, `plan-edit-guard.sh` (Edit), `freeze-gate.sh`, `stop-backstop.sh` and the
   digest; the git hooks have no such timeout. `hooks-json.test.sh` fences budget + 5 s <= timeout and that every network
   call goes through `hook_net`. Local work has its own 10 s budget (`hook_tick`); past it a guard blocks with "command
   too complex to check in time". `DEVFW_HOOK_BUDGET` can only lower a hook's budget, never raise it.
9. **Known false blocks, with the message that unblocks them.**
   - A `--single-branch` clone (or git older than 2.53) fetching straight into a local `t/<n>-...` branch:
     `reference-transaction` finds no tracking ref in the transaction; the message names the explicit
     `git fetch <remote> +refs/heads/<branch>:refs/remotes/<remote>/<branch>` that unblocks it
     (`hooks/git/rules/reference-transaction.sh`).
   - Custom fetch refspecs or mirrors whose tracking refs are not at `refs/remotes/<r>/`: the same block, since the
     evidence is read from that path only (`gk_t_evidence` in `hooks/git/_git-lib.sh`).
   - `bin/claim` when the base moves between its fetch and its push: `pre-push` recognises the claim push only while its
     parent is still a branch tip on the remote, so the push is refused and `bin/claim` exits 1 ("push failed"); retry.
   - A session latched by a word that appeared for an honest reason: the owner runs `bin/unlatch <session>`.
   - Any branch under `t/` whose name is not all lowercase, issue number or not (`t/Notes`), and on a case-sensitive
     file system any `T/...` branch: "branch names under t/ must be lowercase (<name>); use <lowercase name>"
     (`gk_t_evidence`); rename the branch.
   - A plan repo whose remote URL is an `insteadOf` alias (`gh:acme/core`, a shorthand that is not one of the GitHub URL
     forms): `pre-push` rule 5b cannot tell that remote names the plan repo, so its tracking refs are not subtracted
     from the pushed range, and a push that merely carries commits already on the plan repo meets the lease check
     ("plan change in pushed range: ..."). Set that remote's URL to the full GitHub URL.
   - `hooks.pushGuard.allowForce: true` and a force-push to the plan repo whose remote tip this repo does not have: rule 5b
     cannot subtract an unknown commit, so even the lease holder is blocked ("cannot list the pushed range (git log exit
     128)"); `git fetch` the remote first.
10. **Local evidence and repo identity.** Local claim evidence is forgeable (`git update-ref refs/remotes/...`).
    `pre-push` is the authority; `pre-commit` and plan-change checks that read local evidence are advisory. A renamed or
    transferred repo: `bin/merge` classifies by the name typed AND by the canonical owner/name in the PR's url (from the
    `gh pr view` it already runs), so a managed repo typed by an OLD name is still gated (row `mg_i4_old_name_still_gated`).
    The reverse is still open: when the CONFIG holds the old name and the new name is typed, neither name is in the
    config, so the merge counts as unmanaged and is ungated (`bin/merge` prints `unmanaged repo: no merge gate` on
    stderr, but no rename note, since typed and canonical agree);
    update `orchestrator.json` when a managed repo is renamed. The git hooks have the same miss once the remote URL
    names the new repo.
    The git hooks recognise a managed repo's URL in the spellings `bin/_scope.sh` `scope_slug` matches: scheme `http`,
    `https`, `ssh`, `git+ssh` or `ssh+git`, or the scp form; the host `github.com` or `ssh.github.com` (SSH over 443),
    scheme and host in any case; any port; an optional user; `.git` in any case; one trailing `/` (rows
    `gl_scope_slug_spellings` and `pp_default_via_url_spelling`). **Other spellings are not recognised**, and a remote
    written that way reads as unmanaged, so every git-hook rule is off for it. Examples measured against the matcher but
    not against GitHub (whether GitHub serves them is unprobed): `https://www.github.com/acme/api.git`,
    `https://GITHUB.COM./acme/api`, `git@github.com:/acme/api.git`, `https://github.com//acme/api`. **An SSH host alias
    is not recognised either**: with `git@github-work:acme/api.git` (a `Host github-work` entry in `~/.ssh/config`) as
    the URL the repo reads as unmanaged. Use a plain `github.com` URL in managed remotes.
    The shims run `bash -p` through `#!/usr/bin/env -S bash -p` (Git for Windows drops the argument of
    `#!/bin/bash -p`, and a `/bin/sh` stage that re-executes `bash -p` is itself switched off by `SHELLOPTS=noexec`;
    both measured), so `BASH_ENV`, `SHELLOPTS` and exported functions do not reach the hook's own shell (rows
    `pp_bash_env_ignored`, `pp_exported_function_ignored`, `pp_shellopts_noexec_ignored`). **They do still reach the
    lease rule's child**: `gk_lease_check` runs `bin/lease` (`#!/bin/bash`) with the caller's environment minus the
    `GIT_*` locators and `GIT_CONFIG_PARAMETERS`, so `BASH_ENV` reaches it. Measured in a scratch fixture: a
    `BASH_ENV` file holding `exit 0`, set on a `git commit` of a staged plan file by a non-holder, let the commit land
    (exit 0); the same commit without it was blocked ("lease mismatch"). Exported functions also reach `bin/lease`
    (three of eight shadowed tools changed its answer; none was shown to open it); `SHELLOPTS` did not reach it. By
    code, the pre-push plan-lease check (rule 5b) calls the same function, so a plan push is open the same way (not
    run). Open residual, carried to Plan 4; no row fences it. A `bash`, `awk` or `git` planted earlier on `PATH` also
    still reaches the rules (the item-3 class).
11. **Web merges** (GitHub UI, API outside Claude's Bash tool) never pass `bin/merge`; they are found after the fact by
    `bin/reconcile --detect`, check D2 `gate-less-merge` (`lib/detect.js`; code repos only: plan-repo merges are
    lease-decided and carry no status), and by `bin/reconcile --post-merge`.
12. **`owner-said` authorship**: `freeze-gate.sh` rule 8 proves an `owner-said` record for this exact plan content
    exists on the ticket and that GitHub reports its author as trusted (`lib/acks.js` `isTrustedAuthor`), not that the
    owner typed it: the worker posts it with the owner's token.
13. **EnterWorktree** is not hooked while Q5 is unmeasured (ruling R5).
14. **Detached HEAD** skips `freeze-gate.sh` (its scope requires `HEAD` on `t/<n>-<slug>`).
15. **Broad test patterns**: `freeze-gate.sh` treats any path matching v5's test patterns (`*.test.*`, `*.spec.*`,
    `*_test.*`, `*/tests/*`, `*/test/*`, `tests/*`, `test/*`, `*/__tests__/*`) as out of scope, even under a code path.
16. **Forgeable local approval cache**: a `"<blob sha> <comment id>"` line in `<git-dir>/devfw/freeze-ok` is trusted
    (`freeze-gate.sh` rule 7); anything that can write the git dir can pre-approve a blob. A cache line written before
    ruling R16 (content-hash `owner-said`) is still honoured after the upgrade.
17. **`freeze-content-hash.sh` scope**: only a CLOSED front matter (line 1 `---` and a later `---`) is stripped, and only
    of the `status:`, `approvedBy:`, `approvedAt:`, `approvedHash:` lines and the `bypassHistory:` line with its indented
    list; an unterminated front matter is hashed whole, and every other line (body, other keys, indented lines after
    other keys) is content. Residual: an edit confined to those stripped lines (e.g. a `bypassHistory` entry) does not
    change the content hash, by design. Each clause is fenced in `freeze-gate.test.sh`.
18. **`codePaths`**: a whitespace-only entry is silently ignored (fewer paths in scope) rather than rejected.
19. **Paths**: `hook_under` does not resolve symlinks, and compares case-insensitively only on Windows.
20. **`DEVFW_BIN_DIR`** overrides where hooks find `bin/lease`, `bin/merge-gate` and `bin/stop-check`; it is a
    test-only knob, and pointing it at a stub disables those checks.
21. **Code written through Bash** (`cat > src/x.js`, `sed -i`, `cp`, `python -c ...`) never reaches `freeze-gate.sh`,
    which is wired to the Edit tools only (ruling R26). "No code before plan approval" is enforced for the Edit tools
    and is convention only for Bash writes; I found no other hook or git rule that re-checks the freeze approval for code written that way. A
    commit-time freeze check is planned.
22. **jq missing** (ruling R24; not a fail-open, but visible): with `DEVFW_CORE_DIR` set and no jq, a hook never
    blocks before scope. Each one reads the raw input for its own tokens (case-insensitively, R27) and blocks only
    those calls: push-guard on
    `push`, claim-guard on `worktree|checkout|switch|branch`, merge-gate-hook on `merge|pulls/`, plan-edit-guard on a
    Bash `commit` or an edit naming core's directory name, freeze-gate on an edit in a repo on a `t/<n>-...` branch;
    stop-backstop blocks once only when `devfw/run.json` exists, and never when `stop_hook_active` is true.
23. **Default branch from config**: the default branch comes from `managed.tsv` (built by `bin/git-hooks install` from
    `repos.<x>.default`, else `plan.default`, else `main`) and is read by `pre-push`; it does not ask the remote. A
    config that omits `default` for a repo whose real default is not `main` lets a push to that default through
    (`lib/config.js`, which `bin/merge-gate` loads, already rejects a repo without `default`, so a config the merge gate
    accepts has it).

## User Gates

| Gate | Phase | Interactive | Autonomous | Physical artifact |
|---|---|---|---|---|
| **GATE 1** — Freeze doc approval | End of Phase 3 | User approves by category | Auto-approve with audit | Freeze doc status: APPROVED |
| **GATE 2** — Final approval | End of Phase 7 | User confirms | Always user-interactive | `pipeline-complete.md` marker |

Between gates, `freeze-gate.sh` blocks `src/**` edits. After GATE 2 the git `pre-push` hook decides a push (`push-guard.sh` is shadow-only, fail-open item 7); merges go through `bin/merge`.

## Config

Single source of truth: `~/.claude/autodev/config.json`. Created on first `/spike` or `/implement` invocation. Override any field.

Key sections:
- `pipeline.modelProfile` (v3.0+; default `balanced`) — `conservative | balanced | trust-model`
- `pipeline.maxReviewIterations` (default 10)
- `pipeline.consecutiveZerosToExit` (default 2)
- `pipeline.testCoverageTarget` (default 90)
- `pipeline.skills.*` — per-phase skill mappings (swap in custom skills)
- `pipeline.agents.plan`, `pipeline.agents.review` — agent rosters
- `pipeline.freezeDoc.categories` — 8 default, extend for custom categories

### Model Profile

| Value | Review iterations | Review agents | Use case |
|---|---|---|---|
| `conservative` | 15 | 3 | Older / cheaper models |
| `balanced` (default) | 10 | 3 | v1/v2 baseline |
| `trust-model` | `null` (model declares) | `auto` (1 for frontier) | Opus 4.7+ class |

## Session state

Per-repo-branch folder at `~/.claude/autodev/sessions/{repo}--{branch}/`:

| File | Purpose |
|---|---|
| `events.jsonl` | **v3.0+** Append-only event stream — source of truth |
| `.seq` | Atomic counter (mkdir-lock-protected) |
| `views/` | **v3.0+** Regenerable projections |
| `progress-log.json` + `.md` | Phase timing, metrics, status |
| `decision-log.json` + `.md` | Every decision with reasons |
| `pipeline-issues.json` | Review findings per phase |
| `tdd-plan.md` | Phase 4 output |
| `pipeline-complete.md` | GATE 2 marker (authorizes push) |
| `bypass.json` / `bypass-audit.jsonl` | Freeze-gate override audit trail |

## Query the event log

```bash
# All phase transitions for current session
bash hooks/scripts/get-events.sh --type 'phase.*'

# Where did freeze-gate block?
bash hooks/scripts/get-events.sh --type gate.blocked --format summary

# What's next?
bash hooks/scripts/wake.sh | jq -r '.pendingAction'
# → "phase.5.iteration.3.active" or "gate.1.pending" or ...

# What would state look like at an earlier seq?
bash hooks/scripts/replay.sh --until-seq 42 --target /tmp/at-42
cat /tmp/at-42/views/progress-log.json | jq '.currentPhase, .status'

# Retrospective: has maxReviewIterations=10 ever been hit?
bash hooks/scripts/get-events.sh --across-runs --type consensus.forced_stop
```

## Tests

21 test suites covering all primitives:

```bash
for t in plugins/dev-framework/tests/{m1,m2,m2_5,m3,m3b,m4,e2e}/*.test.sh; do
  bash "$t" && echo "✓ $t"
done
```

## Prerequisites

External skills the default config references (all optional — phase operates inline if missing):

| Config key | Default |
|---|---|
| `pipeline.skills.requirements` | `superpowers:brainstorming` |
| `pipeline.skills.exploration` | `feature-dev:code-explorer` |
| `pipeline.skills.architect` | `feature-dev:code-architect` |
| `pipeline.skills.planning` | `superpowers:writing-plans` |
| `pipeline.skills.tdd` | `superpowers:test-driven-development` |
| `pipeline.skills.implementation` | `superpowers:subagent-driven-development` |
| `pipeline.skills.requestReview` | `superpowers:requesting-code-review` |
| `pipeline.skills.receiveReview` | `superpowers:receiving-code-review` |
| `pipeline.skills.verification` | `superpowers:verification-before-completion` |
| `pipeline.skills.finishing` | `superpowers:finishing-a-development-branch` |
| `pipeline.skills.debugging` | `superpowers:systematic-debugging` |

## Evolution notes

- **v1.0** — initial 10-phase pipeline
- **v2.0** — consolidated to 7-phase cycle with freeze-doc enforcement + 2 user gates
- **v3.0** \u2014 **Managed Agents architecture**: event log, views, wake, replay, phase YAML + instructions, uniform tool dispatch, modelProfile, multi-brain fan-out. Non-breaking for existing `/dev` behavior.
- **v4.0** \u2014 **Workflow split into `/spike` + `/implement`**; `/dev` retired. Epic-scoped session folder (MA invariant: many brains share many hands). Plan docs in-repo under `docs/plan/{epic}/` with bi-directional plan\u2194ticket reference updates via append-only events. Retro-per-skill (code patterns in `/implement`, design patterns in `/spike`). See [docs/specs/2026-04-21-spike-implement-split.md](../../docs/specs/2026-04-21-spike-implement-split.md).
- **v5.0** \u2014 **Planning vs. execution split.** `/spike` becomes the universal planning skill (Epic / Story / Research / `--revisit` modes). `/implement` becomes pure execution against an APPROVED, hash-locked freeze doc (E1 Execute / E2 Verify / E3 Finalize). Freeze docs carry `approvedHash` (sha256 over canonical body) + `\u00a711 Prerequisites` (DAG-derived); `freeze-gate.sh` verifies both on every src/** edit. See [docs/specs/2026-05-09-spike-as-planning-skill.md](../../docs/specs/2026-05-09-spike-as-planning-skill.md).

See `docs/specs/2026-04-20-managed-agents-evolution.md` and the four milestone plans in `docs/plans/` for the evolution rationale and scorecard (68/80 — all 8 principles ≥8).

## Troubleshooting

### Agents take too long
Consensus rounds with 3+ agents are slow on large codebases. Expected. For simple tasks, skip `/implement` and work directly.

### Too many clarifying questions in Phase 1
Provide more detail upfront — constraints, scope boundaries, known requirements.

### Standards too strict
The `references/standards/*` files are defaults. During Init, customize budgets and coverage for your project.

### Consensus loop won't converge
Default 10 iterations with 2 consecutive zero-issue rounds. If it hits the cap, unresolved issues escalate to you automatically. Some decisions need human judgment.

## License

MIT — see [LICENSE](./LICENSE).

## Author

Jiho Lee (ianjiholee@gmail.com)
