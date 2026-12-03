import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { mkdtempSync, mkdirSync, readdirSync, writeFileSync, readFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fakeGh } from './fake-gh.mjs';

const require = createRequire(import.meta.url);
const detect = require('../../../lib/detect.js');
const { run: reconcileRun } = require('../../../lib/reconcile.js');

// plan.repo is lower case; the same repo is also listed in repos with a different case (Task 8 ruling C-1).
const CONFIG = {
  plan: { repo: 'acme/core', path: 'docs/plan', branch: 'main' },
  repos: {
    'acme-api': { github: 'acme/api', default: 'main', label: 'api', ci: 'required', tests: ['x'] },
    'acme-core': { github: 'ACME/Core', default: 'main', label: 'core', ci: 'none', tests: ['x'] },
  },
  ownerArea: 'owner',
  github: { writeDelayMs: 0 },
  reconcile: { lookbackDays: 14 },
};
const NOW = Date.parse('2026-12-01T12:00:00Z');
const SINCE = '2026-11-17T12:00:00Z'; // NOW minus 14 days
const DAY = 86400000;
const iso = (daysAgo) => new Date(NOW - daysAgo * DAY).toISOString();
const msg = (m) => ({ commit: { message: m } });
const status = (...s) => ({ statuses: s.map(([context, state]) => ({ context, state })) });
const GATE = 'devfw/merge-gate';
const mergedPr = (n, daysAgo, sha, base = 'main') => ({ number: n, merged_at: iso(daysAgo), updated_at: iso(daysAgo), base: { ref: base }, head: { sha, ref: `t/${n}-x` } });
const PULLS_API = 'GET repos/acme/api/pulls?state=closed&sort=updated&direction=desc';
const PULLS_CORE = 'GET repos/ACME/Core/pulls?state=closed&sort=updated&direction=desc';
const COMMITS_API = `GET repos/acme/api/commits?sha=main&since=${SINCE}`;
const COMMITS_CORE = `GET repos/ACME/Core/commits?sha=main&since=${SINCE}`;

// A world in which nothing is wrong, in both repos; each test spoils one thing.
function world(over = {}) {
  return {
    'GET repos/acme/api/git/matching-refs/heads/t/': [{ ref: 'refs/heads/t/1-ok' }],
    'GET repos/acme/api/compare/main...t/1-ok': { ahead_by: 2, commits: [msg('claim 1\n\nClaim-Issue: 1\nClaim-Lease: z\n'), msg('work')] },
    [PULLS_API]: [mergedPr(10, 2, 'sha10aaaa')],
    'GET repos/acme/api/commits/sha10aaaa/status': status([GATE, 'success'], ['ci/build', 'success']),
    [COMMITS_API]: [{ sha: 'c1', commit: { message: 'merge pr 10' } }],
    'GET repos/acme/api/commits/c1/pulls': [{ number: 10, merged_at: iso(2) }],
    'GET repos/ACME/Core/git/matching-refs/heads/t/': [],
    [PULLS_CORE]: [mergedPr(5, 1, 'sha5bbbbbb')], // plan repo: merged, NO status at all
    'GET repos/ACME/Core/commits/sha5bbbbbb/status': status(),
    [COMMITS_CORE]: [{ sha: 'p1', commit: { message: 'plan merge' } }],
    'GET repos/ACME/Core/commits/p1/pulls': [{ number: 5, merged_at: iso(1) }],
    ...over,
  };
}
const detectWith = (over) => detect.run({ config: CONFIG, gh: fakeGh(world(over)).gh, now: NOW }).findings;

test('dt_clean_world: the baseline world has no findings', () => {
  assert.deepEqual(detectWith({}), []);
});

test('dt_unclaimed_branch: a t/<n> branch with no Claim-Issue: <n> commit is flagged (and only that one)', () => {
  const f = detectWith({
    'GET repos/acme/api/git/matching-refs/heads/t/': [{ ref: 'refs/heads/t/1-ok' }, { ref: 'refs/heads/t/2-bad' }, { ref: 'refs/heads/t/3-empty' }, { ref: 'refs/heads/t/4-merged' }, { ref: 'refs/heads/other/9' }],
    // a claim for ANOTHER issue does not claim this branch; nor does the text mid-line
    'GET repos/acme/api/compare/main...t/2-bad': { ahead_by: 2, commits: [msg('claim\n\nClaim-Issue: 3\n'), msg('mentions Claim-Issue: 2 inline')] },
    // merged by fast-forward/rebase and not deleted: nothing ahead, so nothing to flag
    'GET repos/acme/api/compare/main...t/4-merged': { ahead_by: 0, status: 'identical', commits: [] },
    'GET repos/acme/api/compare/main...t/3-empty': { ahead_by: 1, commits: [msg('wip, no claim line')] },
  });
  assert.deepEqual(f.map((x) => [x.kind, x.repo, x.ref]), [
    ['unclaimed-branch', 'acme/api', 't/2-bad'],
    ['unclaimed-branch', 'acme/api', 't/3-empty'],
  ]); // t/4-merged (0 ahead) is absent
  assert.match(f[0].detail, /Claim-Issue: 2/);
});

test('dt_gate_less_merge: no gate status, a non-success gate status, and a different context each flag; an old merge does not; a merge into a non-default base is flagged too', () => {
  const f = detectWith({
    [PULLS_API]: [
      mergedPr(11, 2, 'sha11'), mergedPr(12, 3, 'sha12'), mergedPr(13, 4, 'sha13'),
      mergedPr(14, 30, 'sha14'), // outside the lookback
      { number: 15, merged_at: null, base: { ref: 'main' }, head: { sha: 'sha15' } }, // closed, never merged
      mergedPr(16, 2, 'sha16', 'release/1'), // a non-default base is gated too
    ],
    'GET repos/acme/api/commits/sha11/status': status(),
    'GET repos/acme/api/commits/sha12/status': status([GATE, 'failure'], ['ci/build', 'success']),
    'GET repos/acme/api/commits/sha13/status': status(['devfw/other', 'success']),
    'GET repos/acme/api/commits/sha16/status': status(),
    [COMMITS_API]: [],
  });
  assert.deepEqual(f.map((x) => [x.kind, x.pr]), [['gate-less-merge', 11], ['gate-less-merge', 12], ['gate-less-merge', 13], ['gate-less-merge', 16]]);
  assert.equal(f[1].sha, 'sha12');
  assert.match(f[1].detail, /failure/);
});

test('dt_gated_merge_clean: a success gate status means no finding', () => {
  assert.deepEqual(detectWith({ 'GET repos/acme/api/commits/sha10aaaa/status': status(['ci/x', 'failure'], [GATE, 'success']) }), []);
});

test('dt_plan_repo_merge_not_flagged: a merged plan-repo PR with no status is not flagged (any casing of the repo name)', () => {
  // the world already has plan PR 5 merged with an empty status under 'ACME/Core' while plan.repo is 'acme/core'
  const f = detectWith({});
  assert.equal(f.filter((x) => x.kind === 'gate-less-merge').length, 0);
  // control: the same shape in a code repo IS flagged
  const g = detectWith({ 'GET repos/acme/api/commits/sha10aaaa/status': status() });
  assert.deepEqual(g.map((x) => [x.kind, x.repo, x.pr]), [['gate-less-merge', 'acme/api', 10]]);
});

test('dt_direct_commit: a default-branch commit in no merged PR is flagged; one in an unmerged PR too', () => {
  const f = detectWith({
    [COMMITS_API]: [
      { sha: 'c1', commit: { message: 'merge pr 10' } },
      { sha: 'c2', commit: { message: 'oops pushed to main\n\nbody' } },
      { sha: 'c3', commit: { message: 'from an abandoned pr' } },
    ],
    'GET repos/acme/api/commits/c2/pulls': [],
    'GET repos/acme/api/commits/c3/pulls': [{ number: 99, merged_at: null }],
  });
  assert.deepEqual(f.map((x) => [x.kind, x.sha]), [['direct-default-commit', 'c2'], ['direct-default-commit', 'c3']]);
  assert.match(f[0].detail, /oops pushed to main/);
  assert.ok(!/body/.test(f[0].detail));
});

test('dt_direct_commit_cap: at most 200 commits are examined', () => {
  const rows = (a, b) => Array.from({ length: b - a }, (_, i) => ({ sha: `k${a + i}`, commit: { message: 'm' } }));
  const routes = world({ [COMMITS_API]: { pages: [rows(0, 100), rows(100, 200), rows(200, 250)] } });
  for (let i = 0; i < 250; i++) routes[`GET repos/acme/api/commits/k${i}/pulls`] = [];
  const f = detect.run({ config: CONFIG, gh: fakeGh(routes).gh, now: NOW }).findings;
  assert.equal(f.filter((x) => x.kind === 'direct-default-commit').length, 200);
});

test('dt_read_only: every call is a GET and nothing is written', () => {
  const { gh, calls } = fakeGh(world({
    'GET repos/acme/api/git/matching-refs/heads/t/': [{ ref: 'refs/heads/t/2-bad' }],
    'GET repos/acme/api/compare/main...t/2-bad': { ahead_by: 1, commits: [msg('x')] },
    'GET repos/acme/api/commits/sha10aaaa/status': status(),
  }));
  const seen = [];
  const spy = { ...gh, api: (m, p, b) => { seen.push(m); return gh.api(m, p, b); }, graphql: () => { throw new Error('graphql'); } };
  const f = detect.run({ config: CONFIG, gh: spy, now: NOW }).findings;
  assert.ok(f.length >= 2, 'the run must have found things, or this proves nothing');
  assert.ok(seen.length > 5);
  assert.deepEqual([...new Set(seen)], ['GET']);
  assert.deepEqual(calls, []);
});

function core(config = CONFIG) {
  const dir = mkdtempSync(join(tmpdir(), 'devfw-dt-'));
  writeFileSync(join(dir, 'orchestrator.json'), JSON.stringify(config));
  return dir;
}
// The CLI uses the real clock, so the since= query is normalised to the fixed one.
function cliGh(routes) {
  const { gh } = fakeGh(routes);
  return { ...gh, api: (m, p, b) => gh.api(m, p.replace(/&since=[^&]*/, `&since=${SINCE}`), b) };
}

test('dt_exit_codes: 0 with no findings, 9 with any, 2 on bad arguments', () => {
  const dir = core(); const state = mkdtempSync(join(tmpdir(), 'devfw-dts-'));
  const env = { DEVFW_STATE_DIR: state };
  const clean = reconcileRun({ argv: ['--detect', '--core-dir', dir], gh: cliGh(world()), env });
  assert.deepEqual([clean.exitCode, clean.result], [0, { findings: [] }]);
  const dirty = reconcileRun({ argv: ['--detect', '--core-dir', dir], gh: cliGh(world({ 'GET repos/acme/api/commits/sha10aaaa/status': status() })), env });
  assert.equal(dirty.exitCode, 9);
  assert.equal(dirty.result.findings.length, 1);
  assert.equal(existsSync(join(state, 'detect', 'last.json')), false, 'no --write-last, no file');
  const bad = reconcileRun({ argv: ['--write-last', '--core-dir', dir], gh: cliGh(world()), env });
  assert.equal(bad.exitCode, 2);
  assert.match(bad.result.error, /--write-last requires --detect/);
});

test('dt_write_last: --write-last records findings and an `at` timestamp under <state>/detect/last.json', () => {
  const dir = core(); const state = mkdtempSync(join(tmpdir(), 'devfw-dts-'));
  const r = reconcileRun({ argv: ['--detect', '--write-last', '--core-dir', dir], gh: cliGh(world({ 'GET repos/acme/api/commits/sha10aaaa/status': status() })), env: { DEVFW_STATE_DIR: state } });
  const last = JSON.parse(readFileSync(join(state, 'detect', 'last.json'), 'utf8'));
  assert.deepEqual(last.findings, r.result.findings);
  assert.equal(last.findings.length, 1);
  assert.match(last.at, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  assert.ok(Math.abs(Date.parse(last.at) - Date.now()) < 60000);
});

test('dt_write_last_replaces_and_leaves_no_temp: an existing last.json is replaced; the dir holds only last.json', () => {
  const dir = core(); const state = mkdtempSync(join(tmpdir(), 'devfw-dts-'));
  mkdirSync(join(state, 'detect'));
  writeFileSync(join(state, 'detect', 'last.json'), JSON.stringify({ findings: [{ kind: 'stale' }], at: '2020-01-01T00:00:00Z' }));
  reconcileRun({ argv: ['--detect', '--write-last', '--core-dir', dir], gh: cliGh(world()), env: { DEVFW_STATE_DIR: state } });
  const last = JSON.parse(readFileSync(join(state, 'detect', 'last.json'), 'utf8'));
  assert.deepEqual(last.findings, []);
  assert.notEqual(last.at, '2020-01-01T00:00:00Z');
  assert.deepEqual(readdirSync(join(state, 'detect')), ['last.json']);
});

test('dt_write_last_failure_leaves_no_partial: a failing final rename throws and removes the temp file', () => {
  const dir = core(); const state = mkdtempSync(join(tmpdir(), 'devfw-dts-'));
  mkdirSync(join(state, 'detect', 'last.json'), { recursive: true }); // a directory where the file must go
  assert.throws(() => reconcileRun({ argv: ['--detect', '--write-last', '--core-dir', dir], gh: cliGh(world()), env: { DEVFW_STATE_DIR: state } }));
  assert.deepEqual(readdirSync(join(state, 'detect')), ['last.json']); // only the obstacle, no *.tmp
});

function recorded(routes) {
  const { gh } = fakeGh(routes); const paths = [];
  return { paths, gh: { ...gh, api: (m, p, b) => { paths.push(p); return gh.api(m, p, b); } } };
}
const closedPage = (n, startNum, daysAgo) => Array.from({ length: n }, (_, i) => ({ number: startNum + i, merged_at: iso(daysAgo), updated_at: iso(daysAgo), base: { ref: 'main' }, head: { sha: 'x' + (startNum + i) } }));

test('dt_d2_stops_paging_at_the_cutoff: a page entirely older than the cutoff is never requested', () => {
  const { gh, paths } = recorded(world({
    [PULLS_API]: { pages: [closedPage(100, 1000, 2), closedPage(100, 2000, 40), closedPage(100, 3000, 41)] },
    ...Object.fromEntries(Array.from({ length: 100 }, (_, i) => [`GET repos/acme/api/commits/x${1000 + i}/status`, status([GATE, 'success'])])),
  }));
  const f = detect.run({ config: CONFIG, gh, now: NOW }).findings;
  assert.deepEqual(f, []);
  const pulls = paths.filter((p) => p.startsWith('repos/acme/api/pulls?'));
  assert.equal(pulls.length, 2, pulls.join(' | ')); // page 1 (in window) and page 2 (oldest row older than cutoff) only
  assert.ok(pulls.every((p) => /sort=updated&direction=desc/.test(p)));
  assert.ok(!paths.some((p) => /pulls\?.*page=3/.test(p)));
});

test('dt_d2_many_pages_completes: 60 all-recent pages are not a 50-page crash; a short last page ends it', () => {
  const pages = Array.from({ length: 60 }, (_, i) => (i < 59 ? closedPage(100, 10000 + i * 100, 1) : closedPage(3, 99000, 1)));
  const routes = world({ [PULLS_API]: { pages } });
  for (const pg of pages) for (const p of pg) routes[`GET repos/acme/api/commits/${p.head.sha}/status`] = status([GATE, 'success']);
  const f = detect.run({ config: CONFIG, gh: fakeGh(routes).gh, now: NOW }).findings;
  assert.deepEqual(f, []);
});

// final review M5: D1 / D3 inspect the plan repo's DEFAULT branch, the one pre-push protects (plan.default, else main;
// bin/git-hooks managed.tsv), never plan.branch. Before the fix this world queried sha=plan-work and found nothing.
test('dt_plan_repo_default_not_plan_branch', () => {
  const cfg = { ...CONFIG, plan: { repo: 'acme/plan', path: 'docs/plan', branch: 'plan-work' }, repos: { 'acme-api': CONFIG.repos['acme-api'] } };
  const routes = (def) => world({
    'GET repos/acme/plan/git/matching-refs/heads/t/': [],
    [`GET repos/acme/plan/commits?sha=${def}&since=${SINCE}`]: [{ sha: 'q1', commit: { message: 'pushed straight to the default' } }],
    'GET repos/acme/plan/commits/q1/pulls': [],
  });
  const a = detect.run({ config: cfg, gh: fakeGh(routes('main')).gh, now: NOW }).findings;
  assert.deepEqual(a.map((x) => [x.kind, x.repo, x.sha]), [['direct-default-commit', 'acme/plan', 'q1']]);
  assert.match(a[0].detail, / on main /);
  const cfg2 = { ...cfg, plan: { ...cfg.plan, default: 'trunk' } };
  const b = detect.run({ config: cfg2, gh: fakeGh(routes('trunk')).gh, now: NOW }).findings;
  assert.deepEqual(b.map((x) => [x.kind, x.sha]), [['direct-default-commit', 'q1']]);
  assert.match(b[0].detail, / on trunk /);
});
