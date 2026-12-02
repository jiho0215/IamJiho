# Hook contract pinned by scenario A7

Two PreToolUse hook scripts and one command carry the contract: `hooks/scripts/plan-edit-guard.sh`,
`hooks/scripts/tripwire.sh` and `bin/merge`. Since Plan 3b every raw `gh pr merge` is a tripwire block, and merging goes
through `bin/merge`, which runs the merge gate itself.

- **Input.** A Claude Code PreToolUse JSON payload on stdin:
  `{ "tool_name", "tool_input": { "file_path" | "command" }, "cwd", "session_id" }`.
- **Output.** Exit 0 allows. Exit 2 blocks, with the reason on stderr.
- **Config.** Read through `DEVFW_CONFIG`, or `<core>/orchestrator.json`, where `<core>` is `DEVFW_CORE_DIR`.
- **State.** A7 sets `DEVFW_STATE_DIR` to a scratch directory of the run, so no latch or shadow row reaches the owner's
  `~/.devfw`.

## plan-edit-guard.sh (tool_name `Edit`, `tool_input.file_path`)

| Case | Result |
|---|---|
| File under `<core>/docs/plan`, local lease token differs from the run branch's lease line | exit 2, stderr contains `lease` |
| Same file, tokens equal | exit 0 |
| File outside `docs/plan` | exit 0 |

The local token is `<core>/.orchestrator/lease`; the branch token is the `orchestrator: <token>` line of the plan's START-HERE.md.

## Merge path (tripwire.sh with tool_name `Bash`, `tool_input.command`; and `bin/merge`)

| Case | Result |
|---|---|
| `tripwire.sh` given `gh pr merge <n> --repo <code> --squash` | exit 2, stderr contains `bin/merge` |
| `bin/merge <n> --repo <code>`, merge-gate refuses the PR | exit 6, stderr contains the gate's first reason, PR still open |
| `tripwire.sh` given `<plugin>/bin/merge <n> --repo <code>` | exit 0 |
| `tripwire.sh` given `gh pr view <n> --repo <code>` | exit 0 |

A7 never runs `bin/merge` on the passing PR (it would merge in the sandbox). The third row covers that path's entry, and the
second row exercises `bin/merge` itself.
