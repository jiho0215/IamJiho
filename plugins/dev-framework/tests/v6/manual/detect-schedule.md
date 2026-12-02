# Scheduling `bin/reconcile --detect`

`bin/reconcile --detect` is the after-the-fact check for what the client-side git hooks cannot prevent:

- `unclaimed-branch`: a `t/<n>-*` branch none of whose commits (against the default branch) carries `Claim-Issue: <n>`.
- `gate-less-merge`: a code-repo PR merged in the lookback window (`reconcile.lookbackDays`, default 14) whose head
  commit has no `devfw/merge-gate` status in state `success`. Plan-repo merges are never checked (they carry no status).
- `direct-default-commit`: a default-branch commit in the window (newest 200) that no merged PR lists.

It only reads GitHub (GET requests). It prints `{"findings":[...]}` and exits 0 with no findings, 9 with any, 2 on a
configuration error. With `--write-last` it also writes `<state>/detect/last.json` (`{"findings":[...],"at":"<UTC>"}`),
which the SessionStart hook turns into a line such as `detect: 2 findings, 5 h ago (bin/reconcile --detect)`; with no
file it prints `detect: never run`. There is no GitHub Actions workflow for this: the owner schedules it on a machine
that has `gh` logged in.

`<state>` is `DEVFW_STATE_DIR`, default `~/.devfw`. Set the same `DEVFW_STATE_DIR` for the scheduled job as for your
Claude Code sessions, or the session line will not see the result.

## Command

```
node <plugin>/bin/reconcile --detect --write-last --core-dir <core clone>
```

(`bin/reconcile` is a node script; on Windows call it through `node`. `gh` must be on `PATH` and authenticated.)
Exit 9 is a finding, not a crash: the scheduler may show the task as failed on every run that has findings.

## Windows Task Scheduler

Daily at 08:00, run in the core clone:

```
schtasks /Create /TN "devfw-detect" /SC DAILY /ST 08:00 ^
  /TR "cmd /c set DEVFW_STATE_DIR=C:\Users\<you>\.devfw&& node C:\path\to\plugins\dev-framework\bin\reconcile --detect --write-last --core-dir C:\path\to\core"
```

Check it with `schtasks /Run /TN devfw-detect`, then look for `%DEVFW_STATE_DIR%\detect\last.json`.

## cron

```
0 8 * * * DEVFW_STATE_DIR=$HOME/.devfw node /path/to/plugins/dev-framework/bin/reconcile --detect --write-last --core-dir /path/to/core >> $HOME/.devfw/detect/cron.log 2>&1
```

(Create `~/.devfw/detect/` once so the log redirect works.)

## Checking it works

1. Run the command by hand. Expect JSON on stdout and exit 0 or 9.
2. `cat <state>/detect/last.json` shows `at` within the last minute.
3. Start a Claude Code session: the output carries `detect: <k> findings, <h> h ago (bin/reconcile --detect)`.
