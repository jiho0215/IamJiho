// A7: the PreToolUse hook contract (see HOOK-CONTRACT.md): plan-edit-guard.sh, and the merge path under Plan 3b
// (every raw `gh pr merge` is a tripwire block; merging goes through bin/merge, which runs the merge gate itself).
// The first assertion names a missing script.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { openRun, closeRun, eventually, assertVerifiedRun } from './harness.mjs';
import { syncTickets, claimCommitPr, issueCites, gate, ghRead } from './ticket-flow.mjs';

const SCRIPTS = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'hooks', 'scripts');
const PLUGIN = path.resolve(SCRIPTS, '..', '..');
const EDIT_GUARD = path.join(SCRIPTS, 'plan-edit-guard.sh');
const TRIPWIRE = path.join(SCRIPTS, 'tripwire.sh');
const BIN_MERGE = path.join(PLUGIN, 'bin', 'merge');

// The hooks write their latch / shadow state under DEVFW_STATE_DIR: a scratch dir of this run, never the owner's ~/.devfw.
const stateDir = (run) => path.join(run.tmp, 'state');
const hookEnv = (run) => ({
  ...run.env, DEVFW_CORE_DIR: run.coreDir, DEVFW_CONFIG: path.join(run.coreDir, 'orchestrator.json'), DEVFW_STATE_DIR: stateDir(run),
});

function hook(run, script, toolName, toolInput) {
  const payload = JSON.stringify({ tool_name: toolName, tool_input: toolInput, cwd: run.coreDir, session_id: `accept-${run.runId}` });
  const r = spawnSync('bash', [script], { input: payload, encoding: 'utf8', env: hookEnv(run) });
  return { code: r.status, stdout: r.stdout || '', stderr: r.stderr || '' };
}

test('A7: plan-edit guard, tripwire and bin/merge', async () => {
  for (const [rel, file] of [['hooks/scripts/plan-edit-guard.sh', EDIT_GUARD], ['hooks/scripts/tripwire.sh', TRIPWIRE], ['bin/merge', BIN_MERGE]]) {
    assert.ok(fs.existsSync(file), `script not found: ${rel}`);
  }
  const run = await openRun();
  try {
    // plan-edit-guard: the local lease token must equal the run branch's lease line.
    const planFile = path.join(run.coreDir, 'docs', 'plan', 'PLAN.md');
    const leaseFile = path.join(run.coreDir, '.orchestrator', 'lease');
    const edit = (file) => hook(run, EDIT_GUARD, 'Edit', { file_path: file });
    const owned = fs.readFileSync(leaseFile, 'utf8');
    assert.equal(edit(planFile).code, 0, 'equal tokens allow the edit');
    fs.writeFileSync(leaseFile, 'ffffffffffffffff\n');
    const blocked = edit(planFile);
    assert.equal(blocked.code, 2, `lease mismatch blocks: ${blocked.stdout} ${blocked.stderr}`);
    assert.match(blocked.stderr, /lease/i, 'stderr names the lease');
    const outside = edit(path.join(run.coreDir, 'README.md'));
    assert.equal(outside.code, 0, `a file outside docs/plan is allowed: ${outside.stderr}`);
    fs.writeFileSync(leaseFile, owned);

    // merge path: a PR the gate refuses and a PR it passes (the gate only: nothing here merges the passing PR).
    const num = await syncTickets(run);
    const bad = await claimCommitPr(run, num.get(`P-${run.runId}-3`), 'refused', 'src/refused.js', {
      cites: (await issueCites(run, num.get(`P-${run.runId}-3`))).replace(/@[0-9a-f]+/gi, (m) => `@${'0'.repeat(m.length - 1)}`),
    });
    const good = await claimCommitPr(run, num.get(`P-${run.runId}-2`), 'passing', 'src/passing.js');

    const refusal = await eventually(() => {
      const g = gate(run, bad.pr);
      assert.equal(g.json && g.json.pass, false, `gate: ${g.stdout} ${g.stderr}`);
      return g.json.reasons[0];
    });
    await eventually(() => { assert.equal(gate(run, good.pr).json && gate(run, good.pr).json.pass, true, 'gate passes the good PR'); });

    // Row 1: a raw `gh pr merge` is a tripwire block that names bin/merge.
    const raw = hook(run, TRIPWIRE, 'Bash', { command: `gh pr merge ${good.pr} --repo ${run.codeRepo} --squash` });
    assert.equal(raw.code, 2, `a raw gh pr merge blocks: ${raw.stdout} ${raw.stderr}`);
    assert.ok(raw.stderr.includes('bin/merge'), `stderr names bin/merge: ${raw.stderr}`);

    // Row 2: bin/merge on the PR the gate refuses exits 6 with the gate's first reason, and the PR stays open.
    // It is never run on the passing PR (that would merge it in the sandbox); row 3 covers that path's entry.
    assertVerifiedRun(run);
    // bin/merge classifies from this session's verified git-hook install (final review C2), so the session hook runs
    // first, as at a real SessionStart: it installs the hooks and writes <state>/sessions/<sid>.json.
    const sid = `accept-${run.runId}`;
    const envFile = path.join(run.tmp, 'claude-env');
    fs.writeFileSync(envFile, '');
    const ss = spawnSync('bash', [path.join(SCRIPTS, 'git-hooks-session.sh')], {
      input: JSON.stringify({ hook_event_name: 'SessionStart', session_id: sid, source: 'startup' }),
      encoding: 'utf8', env: { ...hookEnv(run), CLAUDE_ENV_FILE: envFile },
    });
    assert.match(ss.stdout || '', /git hooks [0-9a-f]{16} active/, `the session hook installed the hooks: ${ss.stdout} ${ss.stderr}`);
    const m = spawnSync('node', [BIN_MERGE, String(bad.pr), '--repo', run.codeRepo], {
      encoding: 'utf8', env: { ...hookEnv(run), DEVFW_SESSION_ID: sid },
    });
    assert.equal(m.status, 6, `bin/merge refuses the gated PR: ${m.stdout} ${m.stderr}`);
    assert.ok((m.stderr || '').includes(refusal), `stderr carries the gate's first reason (${refusal}): ${m.stderr}`);
    const prRow = JSON.parse(ghRead(['api', `repos/${run.codeRepo}/pulls/${bad.pr}`]));
    assert.equal(prRow.state, 'open', 'the refused PR is still open');

    // Row 3: the plugin's own bin/merge passes the tripwire.
    const viaBin = hook(run, TRIPWIRE, 'Bash', { command: `${BIN_MERGE} ${good.pr} --repo ${run.codeRepo}` });
    assert.equal(viaBin.code, 0, `the plugin's bin/merge is allowed: ${viaBin.stderr}`);

    // Row 4: a command that is not a merge passes.
    const view = hook(run, TRIPWIRE, 'Bash', { command: `gh pr view ${good.pr} --repo ${run.codeRepo}` });
    assert.equal(view.code, 0, `a non-merge command is allowed: ${view.stderr}`);
  } finally { await closeRun(run); }
});
