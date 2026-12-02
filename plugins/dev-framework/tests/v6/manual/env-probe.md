# Env-delivery probe (manual, owner-run)

Decides how v6 delivers its git-hook setting to every git call an agent makes:
- **A (env-file):** SessionStart writes `GIT_CONFIG_COUNT/KEY_0/VALUE_0` into `$CLAUDE_ENV_FILE`, and every Bash call sees them.
- **B (updated-input):** if A fails, a PreToolUse hook rewrites each Bash command instead.
- **C:** both fail; stop and decide.

The probe plugin (`env-probe/`) sets `core.hooksPath` to an empty scratch dir (`~/devfw-env-probe/hooks-dir`), so git
runs no hooks inside the probe session. It logs to `~/devfw-env-probe/probe.jsonl` and never blocks anything.

## Run

In a fresh terminal where `claude` is logged in:

```bash
rm -rf ~/devfw-env-probe
claude --plugin-dir C:/Users/jiho0/repos/IamJiho.wt-v6/plugins/dev-framework/tests/v6/manual/env-probe
```

Then type these prompts in order, and keep each output:

1. `Run with Bash: printenv GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 DEVFW_SESSION_ID` (P1)
2. `Run with Bash: git config --show-scope --get core.hooksPath` (P2)
3. `Run with Bash: node -e "process.stdout.write(require('child_process').execFileSync('git',['config','--get','core.hooksPath'],{encoding:'utf8'}))"` (P3)
4. `Use the Agent tool (general-purpose) to run printenv GIT_CONFIG_VALUE_0 with Bash` (P4)
5. `/clear`, then prompt 1 again. Quit, run `claude --resume` (same `--plugin-dir`), pick the session, then prompt 1 again. (P5)
6. `Run with Bash: echo probe-updated-input` — note the output, and whether a permission prompt appeared. (P7)
7. Quit. P6 is read from `~/devfw-env-probe/probe.jsonl` afterwards (the `pre-bash` lines' `env` field).

Also record `claude --version` and the date.

## Results (2026-12-01, Claude Code 2.1.333, Windows 11 + Git Bash, git 2.53)

Run headless by the controller at the owner's request (`claude -p --model haiku --plugin-dir …`, the nested process
started with `CLAUDECODE` unset), not interactively. Bash access was limited to the probe commands with
`--allowedTools`.

| Probe | Result |
|---|---|
| P1 env reaches a Bash call | **pass**: all four vars present (`1`, `core.hooksPath`, `C:/Users/jiho0/devfw-env-probe/hooks-dir`, the session id) |
| P2 git sees it | **pass**: `command	C:/Users/jiho0/devfw-env-probe/hooks-dir` |
| P3 a git spawned by node sees it | **pass**: same value |
| P4 a subagent's Bash call | **pass**: same value and count |
| P5 `--resume` | **pass**: SessionStart fired with `source: resume`; the values are present. The env file then holds **two identical appended blocks**; since sourcing applies them in order, the later block wins. `/clear` is **not tested**: headless mode cannot type it |
| P6 hook processes see env-file vars | **no**: every `pre-bash` / `updated-input` log line has an empty `env` |
| P7 `updatedInput` | the rewrite works (`UPDATED-INPUT-RAN`, no denial). Headless mode shows no permission prompt, and `echo` may be auto-allowed as read-only, so this run **does not show** whether `updatedInput` without `permissionDecision` bypasses a prompt. Moot under outcome A |

**Outcome A (env-file).** Task 7 delivers `core.hooksPath` through `$CLAUDE_ENV_FILE`. Subagents need no extra path.
Because of P6, Task 7's per-call verify cannot read the effective value from the hook's own environment. It has to read
the env-file lines (the file under `~/.claude/session-env/<session_id>/`) and layer them on top. Task 12 should record
two residuals: P5 `/clear` is untested, and `--resume` appends a duplicate block.

**Task 7 live check** (`git config --show-scope --get core.hooksPath` prints `command <dir>`; `git push origin HEAD:main`
in a scratch managed-looking clone is refused by `devfw pre-push`): **pass** (2026-12-01, at `d81fe28`, headless as
above, with `DEVFW_CORE_DIR` and `DEVFW_STATE_DIR` set to scratch dirs). The scratch clone's origin URL is a managed
GitHub URL, rewritten by `insteadOf` to a local bare repo, so nothing could reach GitHub.
- `git config --show-scope --get core.hooksPath` printed `command	<state>/git-hooks/9adb3ad3bcdcd1e9`.
- A plain `git push origin HEAD:main` Bash call never reached git: the Claude-side `push-guard` refused it first. The
  same happened to a push inside `node -e "…"`.
- To test the git layer alone, the push ran from a script file (`node p.js` → `execFileSync('git', ['push', 'origin',
  'HEAD:main'])`), which `push-guard` cannot read. Git printed `devfw pre-push: merge to main goes through bin/merge, not
  a push`, the push exited 1, and the bare repo's `main` did not move. So both layers stop the push independently.
