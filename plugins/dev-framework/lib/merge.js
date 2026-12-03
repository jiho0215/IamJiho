'use strict';
// bin/merge: the one way to merge into a managed default branch. Reads the PR's head once (headRefOid), runs the gate
// pinned to it (--head: the gate refuses when the PR's head is any other commit, final review M11), records the
// devfw/merge-gate status on it, then merges pinned to it (--match-head-commit). Never --auto, never --admin.
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { loadConfig, ConfigError } = require('./config');

const USAGE = 'usage: merge <pr> --repo <owner/name>';
const STATUS_CONTEXT = 'devfw/merge-gate';

function defaultExec(cmd, args, opts = {}) {
  const r = spawnSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], env: opts.env });
  return { status: r.status === null ? 1 : r.status, stdout: r.stdout || '', stderr: r.stderr || '' };
}

// The env for a child that reads the config (bin/git-hooks verify, bin/lease, the gate): the caller's env with the
// install's config and core dir pinned, and command-scope git config dropped (GIT_CONFIG_PARAMETERS: `git -c` reaching
// the child's git calls). Final review C2 / carried line 30.
function childEnv(env, install) {
  const e = { ...env };
  delete e.GIT_CONFIG_PARAMETERS;
  if (install) { e.DEVFW_CONFIG = install.config; e.DEVFW_CORE_DIR = install.core; }
  return e;
}
function defaultVerify(dir, env) {
  return defaultExec('bash', [path.join(__dirname, '..', 'bin', 'git-hooks'), 'verify', '--dir', dir], { env: childEnv(env) });
}

// sameFile <a> <b>: the same existing file or dir (device + inode, so the C:/ and C:\ spellings of one path agree).
function sameFile(a, b) {
  try {
    const x = fs.statSync(a, { bigint: true }); const y = fs.statSync(b, { bigint: true });
    if (x.ino !== 0n) return x.ino === y.ino && x.dev === y.dev;
    return path.resolve(a).toLowerCase() === path.resolve(b).toLowerCase();
  } catch { return false; }
}

// sessionInstall: this session's VERIFIED git-hook install (final review C2). Managed vs unmanaged, the plan repo, the
// core dir and the config all come from it, never from DEVFW_CONFIG / DEVFW_CORE_DIR in the caller's env: the record
// <state>/sessions/<DEVFW_SESSION_ID>.json (written by git-hooks-session.sh) names the content-hashed hook dir, and
// `bin/git-hooks verify` proves that dir, the plugin files and the config file are unchanged since the session
// started. Returns { install } or { refuse: <reason> } (exit 1).
function sessionInstall(env, verify) {
  const sid = env.DEVFW_SESSION_ID || '';
  if (!/^[A-Za-z0-9_-]{1,64}$/.test(sid)) {
    return { refuse: 'no dev-framework session (DEVFW_SESSION_ID); bin/merge runs inside a session whose git hooks are installed' };
  }
  const state = env.DEVFW_STATE_DIR || path.join(os.homedir(), '.devfw');
  const recFile = path.join(state, 'sessions', `${sid}.json`);
  let rec;
  try { rec = JSON.parse(fs.readFileSync(recFile, 'utf8')); } catch {
    return { refuse: `no readable session record ${recFile}; start a new session` };
  }
  if (!rec || rec.delivery !== 'env-file' || typeof rec.dir !== 'string' || !rec.dir) {
    const why = (rec && rec.reason) || `delivery ${rec && rec.delivery}`;
    return { refuse: `this session's git hooks are not installed (${why}); start a new session` };
  }
  const v = verify(rec.dir, env);
  if (v.status !== 0) {
    let why = '';
    try { why = JSON.parse(v.stdout).reason || ''; } catch { /* not JSON */ }
    return { refuse: `the git-hook install ${rec.dir} failed verify (${why || firstLine(v.stderr) || `exit ${v.status}`}); start a new session` };
  }
  let scope; let managed;
  try {
    scope = fs.readFileSync(path.join(rec.dir, 'scope.env'), 'utf8');
    managed = fs.readFileSync(path.join(rec.dir, 'managed.tsv'), 'utf8');
  } catch (e) { return { refuse: `cannot read the git-hook install ${rec.dir}: ${e.message}` }; }
  const kv = {};
  for (const l of scope.replace(/\r/g, '').split('\n')) {
    const i = l.indexOf('=');
    if (i > 0 && !(l.slice(0, i) in kv)) kv[l.slice(0, i)] = l.slice(i + 1);
  }
  const slugs = new Set(managed.replace(/\r/g, '').split('\n').map((l) => l.split('\t')[0]).filter(Boolean));
  if (!kv.DEVFW_HK_CORE || !kv.DEVFW_HK_CONFIG) return { refuse: `the git-hook install ${rec.dir} names no core dir or config` };
  return { install: { dir: rec.dir, core: kv.DEVFW_HK_CORE, config: kv.DEVFW_HK_CONFIG, planRepo: kv.DEVFW_HK_PLAN_REPO || '', managed: slugs } };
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

function run({ argv, gh, env = process.env, exec = defaultExec, gate = require('./gate'), verify = defaultVerify }) {
  const a = parseArgs(argv);
  if (!a) return fail(2, USAGE);
  const { pr } = a;
  let repo = a.repo; // as typed until the config classifies it; then the config's canonical spelling
  if (latched(env)) return fail(7, 'this session is latched; merging is blocked');
  if (!env.DEVFW_CORE_DIR) return fail(2, 'DEVFW_CORE_DIR is required');
  const si = sessionInstall(env, verify);
  if (si.refuse) return fail(1, si.refuse);
  const inst = si.install;
  // The caller's DEVFW_CORE_DIR / DEVFW_CONFIG may not point anywhere but where the install does (an override is how
  // final review C2 merged a managed repo with no gate); they are compared, never used.
  if (!sameFile(env.DEVFW_CORE_DIR, inst.core)) {
    return fail(1, `DEVFW_CORE_DIR (${env.DEVFW_CORE_DIR}) is not this session's core dir (${inst.core}); start a new session`);
  }
  if (env.DEVFW_CONFIG && !sameFile(env.DEVFW_CONFIG, inst.config)) {
    return fail(1, `DEVFW_CONFIG (${env.DEVFW_CONFIG}) is not this session's config (${inst.config}); start a new session`);
  }
  const core = inst.core;

  let view;
  try {
    view = JSON.parse(gh.raw(['pr', 'view', pr, '--repo', repo, '--json', 'headRefOid,state,url']));
  } catch (e) {
    return fail(1, `cannot read PR ${repo}#${pr}: ${firstLine(e.stderr) || e.message}`);
  }
  if (view.state !== 'OPEN') return fail(1, `PR ${repo}#${pr} is ${view.state}, not OPEN`);
  const sha = view.headRefOid;
  if (!sha) return fail(1, `PR ${repo}#${pr} has no head commit`);
  // The canonical owner/name (final review I4): GitHub answers for a renamed or transferred repo under its OLD name
  // too, and the PR's url carries the current one. Classified by either name, so a managed repo typed by an old name
  // is still gated. No url, or not a github.com PR url: refuse (fail closed).
  const um = /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/\d+\/?$/i.exec(String(view.url || ''));
  if (!um) return fail(1, `cannot tell which repository PR ${repo}#${pr} is in (gh pr view url ${JSON.stringify(view.url)})`);
  const canonical = um[1];
  const typed = repo;

  let config;
  try { config = loadConfig({ coreDir: core, env: { DEVFW_CONFIG: inst.config } }); } catch (e) {
    if (e instanceof ConfigError) return fail(1, `config: ${e.message}`);
    throw e;
  }
  // GitHub owner/name is case-insensitive, so classify case-insensitively; otherwise `--repo ACME/api` would fall into
  // the unmanaged branch and merge with no gate. Every later gh call and the gate argv use the config's spelling.
  const same = (x, y) => String(x).toLowerCase() === String(y).toLowerCase();
  // Classified by the install's managed.tsv and plan repo (both lowercase); the config (the same file, verified
  // unchanged) supplies only the canonical spelling and the merge method. A managed slug it cannot name fails closed.
  // The typed name and the canonical one (I4) are both tried.
  const names = [typed, canonical].map((n) => String(n).toLowerCase());
  const isPlan = inst.planRepo !== '' && names.includes(inst.planRepo);
  const key = isPlan ? inst.planRepo : names.find((n) => inst.managed.has(n));
  const entry = !isPlan && key ? Object.values(config.repos || {}).find((r) => same(r.github, key)) : undefined;
  if (!isPlan && key && !entry) return fail(1, `${key} is managed by this session's install but the config has no repos entry for it; start a new session`);
  if (isPlan && !same(config.plan.repo, key)) return fail(1, `${key} is this session's plan repo but the config names ${config.plan.repo}; start a new session`);
  if (isPlan) repo = config.plan.repo; else if (entry) repo = entry.github;
  const notes = [];
  if (!same(typed, canonical)) notes.push(`${typed} is ${canonical} on GitHub (renamed or transferred)`);
  let gated = false;

  if (isPlan) {
    const lease = exec('bash', [path.join(__dirname, '..', 'bin', 'lease'), 'check', '--core-dir', core], { env: childEnv(env, inst) });
    if (lease.status === 4) return fail(4, firstLine(lease.stderr) || 'lease mismatch');
    if (lease.status !== 0) return fail(1, `lease check failed (exit ${lease.status}): ${firstLine(lease.stderr)}`);
  } else if (entry) {
    let g;
    try { g = gate.run({ argv: ['--core-dir', core, '--repo', repo, '--pr', pr, '--head', sha], gh, env: childEnv(env, inst) }); } catch (e) {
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
