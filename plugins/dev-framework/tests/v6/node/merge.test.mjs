import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { mkdtempSync, mkdirSync, writeFileSync, copyFileSync, readFileSync, existsSync, chmodSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

const require = createRequire(import.meta.url);
const { run } = require('../../../lib/merge.js');
const { createGh } = require('../../../lib/gh.js');
const here = dirname(fileURLToPath(import.meta.url));
const MERGE_BIN = join(here, '../../../bin/merge');

const SHA = 'f00dfeed1234';
const CFG = {
  plan: { repo: 'acme/core', path: 'docs/plan', branch: 'main' },
  repos: {
    'acme-api': { github: 'acme/api', default: 'main', ci: 'required' },
    'acme-rb': { github: 'acme/rb', default: 'main', ci: 'required', mergeMethod: 'rebase' },
  },
};
function coreDir(cfg = CFG) {
  const d = mkdtempSync(join(tmpdir(), 'devfw-merge-'));
  writeFileSync(join(d, 'orchestrator.json'), JSON.stringify(cfg));
  return d;
}

// Recording gh. state/sha: the `pr view` JSON; mergeErr: stderr text to fail `pr merge` with; statusErr: fail the POST.
function rig({ state = 'OPEN', sha = SHA, mergeErr = null, statusErr = null, viewErr = false } = {}) {
  const calls = [];
  const exec = (args, input) => {
    if (args[0] === 'api') {
      calls.push({ kind: 'api', args, body: input ? JSON.parse(input) : undefined });
      if (statusErr) { const e = new Error('gh failed'); e.stderr = statusErr; throw e; }
      return '{}';
    }
    calls.push({ kind: 'raw', args });
    if (args[0] === 'pr' && args[1] === 'view') {
      if (viewErr) { const e = new Error('Command failed: gh ' + args.join(' ')); e.stderr = 'HTTP 502'; e.status = 1; throw e; }
      return JSON.stringify({ headRefOid: sha, state });
    }
    if (args[0] === 'pr' && args[1] === 'merge' && mergeErr !== null) {
      // As execFileSync throws it: message carries the whole argv (including --match-head-commit), stderr is separate.
      const e = new Error('Command failed: gh ' + args.join(' ')); e.stderr = mergeErr; e.status = 1; throw e;
    }
    return '';
  };
  return { gh: createGh({ exec }), calls };
}
const kinds = (calls) => calls.map((c) => (c.kind === 'api' ? `api:${c.args[3]}` : `gh:${c.args[0]} ${c.args[1]}`));
const gateRun = (out, log) => ({ run: ({ argv }) => { log.push(argv); if (out instanceof Error) throw out; return out; } });
const PASS = { exitCode: 0, result: { pass: true, reasons: [] } };
const OK_EXEC = () => ({ status: 0, stdout: '', stderr: '' });

function go(argv, { env = {}, gate = PASS, exec = OK_EXEC, cfg = CFG, ...rg } = {}) {
  const core = coreDir(cfg);
  const r = rig(rg);
  const gateLog = [];
  const out = run({ argv, gh: r.gh, env: { DEVFW_CORE_DIR: core, ...env }, exec, gate: gateRun(gate, gateLog) });
  return { out, calls: r.calls, gateLog, core };
}
const ARGV = ['5', '--repo', 'acme/api'];

test('mg_usage_auto_rejected', () => {
  const { out, calls } = go([...ARGV, '--auto']);
  assert.equal(out.exitCode, 2);
  assert.equal(out.reason, 'usage: merge <pr> --repo <owner/name>');
  assert.deepEqual(calls, []);
});

test('mg_extra_args_rejected', () => {
  for (const argv of [[...ARGV, '--squash'], [...ARGV, '--admin'], ['5', '6', '--repo', 'acme/api'], ['5'], ['--repo', 'acme/api'], ['5', '--repo']]) {
    const { out, calls } = go(argv);
    assert.equal(out.exitCode, 2, argv.join(' '));
    assert.deepEqual(calls, [], argv.join(' '));
  }
});

test('mg_gate_refuses', () => {
  const { out, calls } = go(ARGV, { gate: { exitCode: 6, result: { pass: false, reasons: ['r1', 'r2'] } } });
  assert.equal(out.exitCode, 6);
  assert.match(out.reason, /r1/);
  assert.deepEqual(kinds(calls), ['gh:pr view']);
});

test('mg_gate_config_error', () => {
  const a = go(ARGV, { gate: { exitCode: 2, result: { error: 'bad config' } } });
  assert.equal(a.out.exitCode, 1);
  assert.match(a.out.reason, /merge-gate could not run: bad config/);
  assert.deepEqual(kinds(a.calls), ['gh:pr view']);
  const b = go(ARGV, { gate: new Error('boom') });
  assert.equal(b.out.exitCode, 1);
  assert.match(b.out.reason, /merge-gate could not run: boom/);
  assert.deepEqual(kinds(b.calls), ['gh:pr view']);
});

test('mg_gate_passes_order', () => {
  const { out, calls, gateLog, core } = go(ARGV);
  assert.equal(out.exitCode, 0);
  assert.deepEqual(out.result, { merged: true, sha: SHA });
  assert.deepEqual(kinds(calls), ['gh:pr view', `api:repos/acme/api/statuses/${SHA}`, 'gh:pr merge']);
  assert.deepEqual(gateLog, [['--core-dir', core, '--repo', 'acme/api', '--pr', '5']]);
  const post = calls[1];
  assert.deepEqual(post.args.slice(0, 4), ['api', '-X', 'POST', `repos/acme/api/statuses/${SHA}`]);
  assert.deepEqual(post.body, { state: 'success', context: 'devfw/merge-gate', description: 'passed by bin/merge' });
  assert.deepEqual(calls[2].args, ['pr', 'merge', '5', '--repo', 'acme/api', '--squash', '--match-head-commit', SHA]);
  assert.ok(!calls.some((c) => c.args.includes('--auto')));
});

test('mg_status_failure_blocks_merge', () => {
  const { out, calls } = go(ARGV, { statusErr: 'HTTP 403' });
  assert.equal(out.exitCode, 1);
  assert.match(out.reason, /devfw\/merge-gate/);
  assert.ok(!kinds(calls).includes('gh:pr merge'));
});

test('mg_plan_repo_no_status', () => {
  const { out, calls, gateLog } = go(['5', '--repo', 'acme/core']);
  assert.equal(out.exitCode, 0);
  assert.deepEqual(kinds(calls), ['gh:pr view', 'gh:pr merge']);
  assert.deepEqual(calls[1].args, ['pr', 'merge', '5', '--repo', 'acme/core', '--squash', '--match-head-commit', SHA]);
  assert.deepEqual(gateLog, []);
});

test('mg_method_from_config', () => {
  const { out, calls } = go(['5', '--repo', 'acme/rb']);
  assert.equal(out.exitCode, 0);
  assert.deepEqual(calls[2].args, ['pr', 'merge', '5', '--repo', 'acme/rb', '--rebase', '--match-head-commit', SHA]);
});

test('mg_plan_repo_lease_mismatch', () => {
  const execLog = [];
  const exec = (cmd, args) => { execLog.push([cmd, ...args]); return { status: 4, stdout: '', stderr: 'lease mismatch: local a, origin holds b\n' }; };
  const { out, calls, gateLog, core } = go(['5', '--repo', 'acme/core'], { exec });
  assert.equal(out.exitCode, 4);
  assert.match(out.reason, /lease mismatch/);
  assert.deepEqual(kinds(calls), ['gh:pr view']);
  assert.deepEqual(gateLog, []);
  assert.equal(execLog.length, 1);
  assert.match(execLog[0][1], /bin[\\/]lease$/);
  assert.deepEqual(execLog[0].slice(2), ['check', '--core-dir', core]);
});

test('mg_plan_repo_lease_other_failure_is_1', () => {
  const { out, calls } = go(['5', '--repo', 'acme/core'], { exec: () => ({ status: 3, stdout: '', stderr: 'no local lease token\n' }) });
  assert.equal(out.exitCode, 1);
  assert.ok(!kinds(calls).includes('gh:pr merge'));
});

test('mg_plan_repo_lease_ok', () => {
  const { out, gateLog, calls } = go(['5', '--repo', 'acme/core']);
  assert.equal(out.exitCode, 0);
  assert.deepEqual(gateLog, []);
  assert.ok(kinds(calls).includes('gh:pr merge'));
});

test('mg_unmanaged', () => {
  const { out, calls, gateLog } = go(['5', '--repo', 'acme/other']);
  assert.equal(out.exitCode, 0);
  assert.deepEqual(out.notes, ['unmanaged repo: no merge gate']);
  assert.deepEqual(kinds(calls), ['gh:pr view', 'gh:pr merge']);
  assert.deepEqual(gateLog, []);
});

test('mg_latched', () => {
  const state = mkdtempSync(join(tmpdir(), 'devfw-state-'));
  mkdirSync(join(state, 'latch'));
  writeFileSync(join(state, 'latch', 'sess-1'), '');
  const { out, calls } = go(ARGV, { env: { DEVFW_SESSION_ID: 'sess-1', DEVFW_STATE_DIR: state } });
  assert.equal(out.exitCode, 7);
  assert.deepEqual(calls, []);
  // A different session id has no latch file: not latched. No session id at all: nothing to check.
  assert.equal(go(ARGV, { env: { DEVFW_SESSION_ID: 'sess-2', DEVFW_STATE_DIR: state } }).out.exitCode, 0);
  assert.equal(go(ARGV, { env: { DEVFW_STATE_DIR: state } }).out.exitCode, 0);
});

test('mg_core_dir_required', () => {
  const r = rig();
  const out = run({ argv: ARGV, gh: r.gh, env: {}, exec: OK_EXEC, gate: gateRun(PASS, []) });
  assert.equal(out.exitCode, 2);
  assert.deepEqual(r.calls, []);
});

test('mg_head_moved', () => {
  const { out, calls } = go(ARGV, { mergeErr: 'Pull request is not mergeable: Head branch was modified. Review and try the merge again.\n' });
  assert.equal(out.exitCode, 1);
  assert.match(out.reason, /head moved since the gate ran; run bin\/merge again/);
  assert.ok(kinds(calls).includes('gh:pr merge'));
});

test('mg_other_merge_failure_first_line', () => {
  const { out } = go(ARGV, { mergeErr: 'GraphQL: Required status check is expected.\nsecond line\n' });
  assert.equal(out.exitCode, 1);
  assert.equal(out.reason, 'GraphQL: Required status check is expected.');
});

test('mg_not_open', () => {
  const { out, calls } = go(ARGV, { state: 'MERGED' });
  assert.equal(out.exitCode, 1);
  assert.deepEqual(kinds(calls), ['gh:pr view']);
});

test('mg_config_error_is_1', () => {
  const { out, calls } = go(ARGV, { cfg: { plan: { repo: 'nonsense' } } });
  assert.equal(out.exitCode, 1);
  assert.match(out.reason, /^config:/);
  assert.ok(!kinds(calls).includes('gh:pr merge'));
});

// --- the bin wrapper: stdout JSON + `devfw merge: <reason>` as stderr line 1 on a non-zero exit (no gh is reached) ---
function bin(argv, env = {}) {
  const e = { ...process.env, ...env };
  for (const k of ['DEVFW_SESSION_ID', 'DEVFW_STATE_DIR', 'DEVFW_CORE_DIR']) if (!(k in env)) delete e[k];
  return spawnSync(process.execPath, [MERGE_BIN, ...argv], { encoding: 'utf8', env: e });
}
test('mg_bin_usage_stderr_line_1', () => {
  const r = bin([...ARGV, '--auto']);
  assert.equal(r.status, 2);
  assert.equal(r.stderr.split('\n')[0], 'devfw merge: usage: merge <pr> --repo <owner/name>');
  assert.deepEqual(JSON.parse(r.stdout), { error: 'usage: merge <pr> --repo <owner/name>' });
});
test('mg_bin_latched_exit_7', () => {
  const state = mkdtempSync(join(tmpdir(), 'devfw-state-'));
  mkdirSync(join(state, 'latch'));
  writeFileSync(join(state, 'latch', 's9'), '');
  const r = bin(ARGV, { DEVFW_SESSION_ID: 's9', DEVFW_STATE_DIR: state });
  assert.equal(r.status, 7);
  assert.match(r.stderr.split('\n')[0], /^devfw merge: .*latched/);
});

// --- C-1: GitHub owner/name is case-insensitive; a different spelling must not leave the gate or the lease ---
test('mg_case_code_repo_gets_gate', () => {
  const refuse = { exitCode: 6, result: { pass: false, reasons: ['r1'] } };
  const a = go(['5', '--repo', 'ACME/api'], { gate: refuse });
  assert.equal(a.out.exitCode, 6);
  assert.deepEqual(kinds(a.calls), ['gh:pr view']);
  assert.equal(a.gateLog.length, 1);
  // Passing gate: every later call, and the gate argv, uses the config's canonical spelling.
  const b = go(['5', '--repo', 'ACME/Api']);
  assert.equal(b.out.exitCode, 0);
  assert.deepEqual(b.gateLog, [['--core-dir', b.core, '--repo', 'acme/api', '--pr', '5']]);
  assert.deepEqual(kinds(b.calls), ['gh:pr view', 'api:repos/acme/api/statuses/' + SHA, 'gh:pr merge']);
  assert.deepEqual(b.calls[2].args, ['pr', 'merge', '5', '--repo', 'acme/api', '--squash', '--match-head-commit', SHA]);
});
test('mg_case_plan_repo_gets_lease', () => {
  const execLog = [];
  const a = go(['5', '--repo', 'Acme/Core'], { exec: (c, args) => { execLog.push([c, ...args]); return { status: 4, stdout: '', stderr: 'lease mismatch\n' }; } });
  assert.equal(a.out.exitCode, 4);
  assert.equal(execLog.length, 1);
  assert.deepEqual(kinds(a.calls), ['gh:pr view']);
  const b = go(['5', '--repo', 'ACME/CORE']);
  assert.equal(b.out.exitCode, 0);
  assert.deepEqual(b.gateLog, []);
  assert.deepEqual(kinds(b.calls), ['gh:pr view', 'gh:pr merge']);
  assert.deepEqual(b.calls[1].args, ['pr', 'merge', '5', '--repo', 'acme/core', '--squash', '--match-head-commit', SHA]);
});

// --- I-1: fail-closed exits (run level) ---
test('mg_pr_view_throws', () => {
  const { out, calls } = go(ARGV, { viewErr: true });
  assert.equal(out.exitCode, 1);
  assert.match(out.reason, /cannot read PR acme\/api#5: HTTP 502/);
  assert.deepEqual(kinds(calls), ['gh:pr view']);
});
test('mg_no_head_commit', () => {
  for (const sha of ['', null, undefined]) {
    const { out, calls, gateLog } = go(ARGV, { sha: sha === undefined ? '' : sha });
    assert.equal(out.exitCode, 1, String(sha));
    assert.match(out.reason, /no head commit/);
    assert.deepEqual(kinds(calls), ['gh:pr view']);
    assert.deepEqual(gateLog, []);
  }
});

// --- I-2: "head moved" only on GitHub's own message in gh's stderr ---
test('mg_merge_failure_empty_stderr_is_not_head_moved', () => {
  const { out } = go(ARGV, { mergeErr: '' });
  assert.equal(out.exitCode, 1);
  assert.equal(out.reason, 'gh pr merge failed (exit 1)');
});
test('mg_merge_failure_other_head_sentence_is_not_head_moved', () => {
  const { out } = go(ARGV, { mergeErr: 'Pull request is not mergeable: the head branch is not up to date with the base branch.\n' });
  assert.equal(out.exitCode, 1);
  assert.equal(out.reason, 'Pull request is not mergeable: the head branch is not up to date with the base branch.');
});
test('mg_merge_failure_real_head_message_is_head_moved', () => {
  const { out } = go(ARGV, { mergeErr: 'X Pull request is not mergeable: HEAD BRANCH WAS MODIFIED. Review and try the merge again.\n' });
  assert.equal(out.exitCode, 1);
  assert.match(out.reason, /head moved since the gate ran/);
});

// --- I-1: the wrapper with a stand-in gh (a copy of node + a preload that only fires in that copy): no real gh, no network ---
function fakeGhDir(mode) {
  const dir = mkdtempSync(join(tmpdir(), 'devfw-fakegh-'));
  const exe = join(dir, process.platform === 'win32' ? 'gh.exe' : 'gh');
  copyFileSync(process.execPath, exe); chmodSync(exe, 0o755);
  const log = join(dir, 'calls.log');
  writeFileSync(join(dir, 'pre.cjs'), [
    "const path = require('path');",
    "if (!/^gh(\\.exe)?$/i.test(path.basename(process.execPath))) return;",
    "require('fs').appendFileSync(process.env.FAKE_GH_LOG, process.argv.slice(1).join(' ') + '\\n');",
    "const m = process.env.FAKE_GH_MODE;",
    "if (m === 'null') { process.stdout.write('null'); process.exit(0); }",
    "if (m === 'nohead') { process.stdout.write(JSON.stringify({ headRefOid: '', state: 'OPEN' })); process.exit(0); }",
    "process.stderr.write('HTTP 502\\n'); process.exit(1);",
  ].join('\n'));
  const pre = join(dir, 'pre.cjs').split('\\').join('/');
  return { dir, log, env: { PATH: dir, NODE_OPTIONS: '--require ' + pre, FAKE_GH_LOG: log, FAKE_GH_MODE: mode, DEVFW_CORE_DIR: dir } };
}
for (const [mode, re] of [['throw', /^devfw merge: cannot read PR acme\/api#5/], ['nohead', /^devfw merge: .*no head commit/], ['null', /^devfw merge: /]]) {
  test('mg_bin_failclosed_' + mode, () => {
    const g = fakeGhDir(mode);
    const env = { ...process.env, ...g.env };
    delete env.DEVFW_SESSION_ID;
    const r = spawnSync(process.execPath, [MERGE_BIN, ...ARGV], { encoding: 'utf8', env, cwd: g.dir });
    assert.notEqual(r.status, 0, r.stderr);
    assert.equal(r.status, 1, r.stderr);
    assert.match(r.stderr.split('\n')[0], re);
    const lines = existsSync(g.log) ? readFileSync(g.log, 'utf8').trim().split('\n') : [];
    assert.ok(lines.length >= 1, 'the stand-in gh was never reached: ' + r.stderr);
    assert.ok(lines.every((l) => /\bpr view\b/.test(l)), 'only pr view may run: ' + lines.join(' | '));
  });
}

// --- C-1 (round 2): spellings gh may resolve to a managed repo but the config lookup would not are refused up front ---
test('mg_repo_suffix_spellings_rejected', () => {
  for (const repo of ['acme/api.git', 'acme/api.', 'ACME/API.GIT', 'Acme/Core.git']) {
    const { out, calls, gateLog } = go(['5', '--repo', repo]);
    assert.equal(out.exitCode, 2, repo);
    assert.equal(out.reason, 'usage: merge <pr> --repo <owner/name>', repo);
    assert.deepEqual(calls, [], repo);
    assert.deepEqual(gateLog, [], repo);
  }
  // A name that merely contains the suffix elsewhere stays valid.
  assert.equal(go(['5', '--repo', 'acme/my.github.io']).out.exitCode, 0);
});
