'use strict';
// detect: read-only after-the-fact pass over what client-side git hooks cannot prevent (GET only, never writes to GitHub).
//   D1 unclaimed-branch: a t/<n>-* branch whose commits vs the default branch carry no "Claim-Issue: <n>".
//   D2 gate-less-merge: a PR merged in the lookback window whose head sha has no devfw/merge-gate status in state
//      success. Code repos only: plan-repo merges are lease-decided and carry no status (bin/merge, bin/new-ticket).
//   D3 direct-default-commit: a default-branch commit in the window (newest 200) that no merged PR lists.
const { claimRefs } = require('./plan-issues');

const GATE_CONTEXT = 'devfw/merge-gate';
const MAX_COMMITS = 200;
const lc = (s) => String(s || '').toLowerCase();

// The managed repos: every configured repo plus the plan repo (once, however its name is cased). The plan repo's
// default branch is plan.default, else main: the branch the pre-push hook protects (bin/git-hooks managed.tsv), not
// plan.branch, which is where the plan lives (final review M5).
function managedRepos(config) {
  const out = []; const seen = new Set();
  const add = (github, def) => { if (github && !seen.has(lc(github))) { seen.add(lc(github)); out.push({ github, default: def }); } };
  for (const r of Object.values(config.repos || {})) add(r.github, r.default);
  add(config.plan.repo, config.plan.default || 'main');
  return out;
}

// Slashes stay literal in a branch name inside the compare path.
const refPath = (ref) => ref.split('/').map(encodeURIComponent).join('/');

function claimedBy(commits, n) {
  const re = new RegExp(`^Claim-Issue:[ \t]*${n}[ \t]*$`, 'm');
  return commits.some((c) => re.test(String((c && c.commit && c.commit.message) || '').replace(/\r/g, '')));
}

function d1(gh, repo, out) {
  for (const name of claimRefs(gh, repo.github)) {
    const m = /^t\/(\d+)-/.exec(name);
    if (!m) continue;
    const cmp = gh.api('GET', `repos/${repo.github}/compare/${refPath(repo.default)}...${refPath(name)}`);
    // Nothing ahead of the default (fast-forward or rebase merged, branch not deleted): nothing left to claim.
    if (cmp && cmp.ahead_by === 0) continue;
    const commits = (cmp && Array.isArray(cmp.commits)) ? cmp.commits : [];
    if (!claimedBy(commits, m[1])) {
      out.push({ kind: 'unclaimed-branch', repo: repo.github, ref: name, detail: `${name}: no commit vs ${repo.default} carries Claim-Issue: ${m[1]} (${commits.length} commit(s) compared)` });
    }
  }
}

// Merged PRs of the window, any base (bin/merge gates every code-repo PR). Newest-updated first, and paging stops at
// the first page whose oldest row was last updated before the cutoff: merged_at <= updated_at, so nothing later can
// be in the window. Never reads the whole closed history.
function mergedInWindow(gh, repo, cutoff) {
  const prs = [];
  for (let page = 1; ; page++) {
    const rows = gh.api('GET', `repos/${repo.github}/pulls?state=closed&sort=updated&direction=desc&per_page=100&page=${page}`);
    if (!Array.isArray(rows)) throw new Error(`expected an array of pulls from ${repo.github}`);
    for (const p of rows) if (p.merged_at && Date.parse(p.merged_at) >= cutoff) prs.push(p);
    const last = rows[rows.length - 1];
    if (rows.length < 100 || (last && last.updated_at && Date.parse(last.updated_at) < cutoff)) return prs;
  }
}

function d2(gh, repo, cutoff, out) {
  const prs = mergedInWindow(gh, repo, cutoff);
  for (const p of prs) {
    const sha = p.head && p.head.sha;
    const st = gh.api('GET', `repos/${repo.github}/commits/${sha}/status`);
    const statuses = (st && Array.isArray(st.statuses)) ? st.statuses : [];
    if (!statuses.some((s) => s.context === GATE_CONTEXT && s.state === 'success')) {
      const have = statuses.filter((s) => s.context === GATE_CONTEXT).map((s) => s.state);
      out.push({ kind: 'gate-less-merge', repo: repo.github, pr: p.number, sha, detail: `PR #${p.number} merged ${p.merged_at} without a ${GATE_CONTEXT} success status on ${String(sha).slice(0, 7)}${have.length ? ` (status: ${have.join(',')})` : ' (no status)'}` });
    }
  }
}

function d3(gh, repo, sinceIso, out) {
  let commits = [];
  for (let page = 1; commits.length < MAX_COMMITS; page++) {
    const rows = gh.api('GET', `repos/${repo.github}/commits?sha=${encodeURIComponent(repo.default)}&since=${sinceIso}&per_page=100&page=${page}`);
    if (!Array.isArray(rows)) throw new Error(`expected an array of commits from ${repo.github}`);
    commits.push(...rows);
    if (rows.length < 100) break;
  }
  for (const c of commits.slice(0, MAX_COMMITS)) {
    const pulls = gh.api('GET', `repos/${repo.github}/commits/${c.sha}/pulls`);
    if (!Array.isArray(pulls)) throw new Error(`expected an array of pulls for ${repo.github}@${c.sha}`);
    if (!pulls.some((p) => p.merged_at)) {
      const first = String((c.commit && c.commit.message) || '').split('\n')[0];
      out.push({ kind: 'direct-default-commit', repo: repo.github, sha: c.sha, detail: `${String(c.sha).slice(0, 7)} on ${repo.default} is in no merged PR: ${first}` });
    }
  }
}

function run({ config, gh, now = Date.now() }) {
  const nowMs = now instanceof Date ? now.getTime() : Number(now);
  const days = (config.reconcile && config.reconcile.lookbackDays) || 14;
  const cutoff = nowMs - days * 86400000;
  const sinceIso = new Date(cutoff).toISOString().replace(/\.\d+Z$/, 'Z');
  const findings = [];
  for (const repo of managedRepos(config)) {
    d1(gh, repo, findings);
    if (lc(repo.github) !== lc(config.plan.repo)) d2(gh, repo, cutoff, findings);
    d3(gh, repo, sinceIso, findings);
  }
  return { findings };
}

module.exports = { run, GATE_CONTEXT };
