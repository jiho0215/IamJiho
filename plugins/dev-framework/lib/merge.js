'use strict';
// bin/merge: the one way to merge into a managed default branch. Runs the gate, records the devfw/merge-gate
// status on the head it judged, then merges pinned to that head (--match-head-commit). Never --auto, never --admin.
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { loadConfig, ConfigError } = require('./config');

const USAGE = 'usage: merge <pr> --repo <owner/name>';
const STATUS_CONTEXT = 'devfw/merge-gate';

function defaultExec(cmd, args) {
  const r = spawnSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  return { status: r.status === null ? 1 : r.status, stdout: r.stdout || '', stderr: r.stderr || '' };
}

// Exactly `<pr> --repo <owner/name>`, in either order. Anything else (--auto, --squash, --admin, a 2nd PR) is a usage error.
function parseArgs(argv) {
  let repo = null; let pr = null;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--repo') {
      if (repo !== null || i + 1 >= argv.length) return null;
      repo = argv[++i];
    } else if (/^[1-9]\d*$/.test(a) && pr === null) pr = a;
    else return null;
  }
  if (pr === null || repo === null || !/^[\w.-]+\/[\w.-]+$/.test(repo)) return null;
  // gh may resolve acme/api.git or acme/api. to the managed repo while the config lookup would not: refuse those spellings.
  if (/(\.git|\.)$/i.test(repo)) return null;
  return { pr, repo };
}

const fail = (exitCode, reason, extra = {}) => ({ exitCode, result: { error: reason }, reason, ...extra });
const firstLine = (s) => String(s || '').split(/\r?\n/).map((l) => l.trim()).find(Boolean) || '';

function latched(env) {
  const sid = env.DEVFW_SESSION_ID;
  if (!sid) return false; // no session id: nothing to check
  const state = env.DEVFW_STATE_DIR || path.join(os.homedir(), '.devfw');
  return fs.existsSync(path.join(state, 'latch', sid));
}

function run({ argv, gh, env = process.env, exec = defaultExec, gate = require('./gate') }) {
  const a = parseArgs(argv);
  if (!a) return fail(2, USAGE);
  const { pr } = a;
  let repo = a.repo; // as typed until the config classifies it; then the config's canonical spelling
  if (latched(env)) return fail(7, 'this session is latched; merging is blocked');
  const core = env.DEVFW_CORE_DIR;
  if (!core) return fail(2, 'DEVFW_CORE_DIR is required');

  let view;
  try {
    view = JSON.parse(gh.raw(['pr', 'view', pr, '--repo', repo, '--json', 'headRefOid,state']));
  } catch (e) {
    return fail(1, `cannot read PR ${repo}#${pr}: ${firstLine(e.stderr) || e.message}`);
  }
  if (view.state !== 'OPEN') return fail(1, `PR ${repo}#${pr} is ${view.state}, not OPEN`);
  const sha = view.headRefOid;
  if (!sha) return fail(1, `PR ${repo}#${pr} has no head commit`);

  let config;
  try { config = loadConfig({ coreDir: core, env }); } catch (e) {
    if (e instanceof ConfigError) return fail(1, `config: ${e.message}`);
    throw e;
  }
  // GitHub owner/name is case-insensitive, so classify case-insensitively; otherwise `--repo ACME/api` would fall into
  // the unmanaged branch and merge with no gate. Every later gh call and the gate argv use the config's spelling.
  const same = (x, y) => String(x).toLowerCase() === String(y).toLowerCase();
  const entry = Object.values(config.repos || {}).find((r) => same(r.github, repo));
  const isPlan = same(repo, config.plan.repo);
  if (isPlan) repo = config.plan.repo; else if (entry) repo = entry.github;
  const notes = [];
  let gated = false;

  if (isPlan) {
    const lease = exec('bash', [path.join(__dirname, '..', 'bin', 'lease'), 'check', '--core-dir', core]);
    if (lease.status === 4) return fail(4, firstLine(lease.stderr) || 'lease mismatch');
    if (lease.status !== 0) return fail(1, `lease check failed (exit ${lease.status}): ${firstLine(lease.stderr)}`);
  } else if (entry) {
    let g;
    try { g = gate.run({ argv: ['--core-dir', core, '--repo', repo, '--pr', pr], gh, env }); } catch (e) {
      return fail(1, `merge-gate could not run: ${e.message}`);
    }
    if (g.exitCode === 6) {
      const reasons = (g.result && g.result.reasons) || [];
      return { exitCode: 6, result: g.result, reason: reasons[0] || 'gate refused' };
    }
    if (g.exitCode !== 0) return fail(1, `merge-gate could not run: ${(g.result && g.result.error) || `exit ${g.exitCode}`}`);
    gated = true;
  } else {
    notes.push('unmanaged repo: no merge gate');
  }

  if (gated) {
    try {
      gh.api('POST', `repos/${repo}/statuses/${sha}`, { state: 'success', context: STATUS_CONTEXT, description: 'passed by bin/merge' });
    } catch (e) {
      return fail(1, `could not record ${STATUS_CONTEXT}: ${firstLine(e.stderr) || e.message}`);
    }
  }
  const method = (!isPlan && entry && entry.mergeMethod) || 'squash';
  try {
    gh.raw(['pr', 'merge', pr, '--repo', repo, `--${method}`, '--match-head-commit', sha]);
  } catch (e) {
    // Only gh's stderr is evidence: e.message carries the argv, which contains --match-head-commit.
    const stderr = String(e.stderr || '');
    if (/Head branch was modified/i.test(stderr)) return fail(1, 'head moved since the gate ran; run bin/merge again');
    return fail(1, firstLine(stderr) || `gh pr merge failed (exit ${e.status == null ? '?' : e.status})`);
  }
  return { exitCode: 0, result: { merged: true, sha }, notes };
}

module.exports = { run, parseArgs, USAGE, STATUS_CONTEXT };
