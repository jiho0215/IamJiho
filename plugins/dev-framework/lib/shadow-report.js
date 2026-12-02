'use strict';
// Shadow period report (Plan 3b Task 10): pairs the legacy Bash guards' log (<state>/shadow/legacy.jsonl) with the
// new hooks' log (<state>/shadow/new.jsonl: tripwire rows and the git hooks' rows). Pairing never assumes an order
// (a PreToolUse hook can run before or after its sibling, and a git hook runs later still). Keys, in this order,
// each across ALL rows before the next key is tried; a row is used in at most one pair:
//   1. the same toolUseId, new row from the tripwire (both are PreToolUse hooks on one call)
//   2. the same commandSha
//   3. the same session, |new.at - legacy.at| <= window seconds (symmetric), and a family pair
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const DEFAULT_WINDOW_S = 300;
const FAMILIES = {
  'push-guard': ['pre-push', 'tripwire'],
  'claim-guard': ['reference-transaction'],
  'merge-gate-hook': ['tripwire'],
  'plan-edit-guard': ['pre-commit', 'pre-push'],
};

const ms = (row) => Date.parse(row.at);
const gap = (a, b) => Math.abs(ms(a) - ms(b));
const nonEmpty = (v) => typeof v === 'string' && v !== '';

// readJsonl <file> -> { rows, bad }: a missing file is empty; a line that is not a JSON object counts in `bad`.
function readJsonl(file) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch (e) { if (e.code === 'ENOENT') return { rows: [], bad: 0 }; throw e; }
  const rows = [];
  let bad = 0;
  for (const line of text.split('\n')) {
    const t = line.trim();
    if (!t) continue;
    try {
      const v = JSON.parse(t);
      if (v && typeof v === 'object' && !Array.isArray(v)) rows.push(v); else bad++;
    } catch { bad++; }
  }
  return { rows, bad };
}

// pair <legacy[]> <new[]> <windowSeconds> -> { matched, legacyOnly, newOnly }
function pair(legacy, news, windowSeconds = DEFAULT_WINDOW_S) {
  const usedL = new Set();
  const usedN = new Set();
  const matched = [];
  const windowMs = windowSeconds * 1000;
  // pass(by, ok): every free (legacy, new) pair the predicate accepts, closest in time first, each row used once
  const pass = (by, ok) => {
    const cands = [];
    legacy.forEach((l, i) => {
      if (usedL.has(i)) return;
      news.forEach((n, j) => {
        if (usedN.has(j) || !ok(l, n)) return;
        const g = gap(l, n);
        cands.push({ i, j, g: Number.isNaN(g) ? Infinity : g });
      });
    });
    cands.sort((x, y) => x.g - y.g || x.i - y.i || x.j - y.j);
    for (const { i, j } of cands) {
      if (usedL.has(i) || usedN.has(j)) continue;
      usedL.add(i); usedN.add(j);
      matched.push({ by, legacy: legacy[i], new: news[j] });
    }
  };
  pass('toolUseId', (l, n) => n.hook === 'tripwire' && nonEmpty(l.toolUseId) && l.toolUseId === n.toolUseId);
  pass('commandSha', (l, n) => nonEmpty(l.commandSha) && l.commandSha === n.commandSha);
  pass('session-window', (l, n) => nonEmpty(l.session) && l.session === n.session
    && (FAMILIES[l.hook] || []).includes(n.hook) && gap(l, n) <= windowMs);
  return {
    matched,
    legacyOnly: legacy.filter((_, i) => !usedL.has(i)),
    newOnly: news.filter((_, j) => !usedN.has(j)),
  };
}

function parseArgs(argv) {
  const out = { since: null, windowSeconds: DEFAULT_WINDOW_S };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--since') {
      const v = argv[++i];
      if (!v || Number.isNaN(Date.parse(v))) throw new Error(`--since needs an ISO time, got ${JSON.stringify(v)}`);
      out.since = Date.parse(v);
    } else if (a === '--window') {
      const v = argv[++i];
      if (!/^\d+$/.test(v || '')) throw new Error(`--window needs whole seconds, got ${JSON.stringify(v)}`);
      out.windowSeconds = Number(v);
    } else throw new Error(`unknown argument ${JSON.stringify(a)}`);
  }
  return out;
}

// run({argv, env}) -> { result, warnings }
function run({ argv = [], env = process.env } = {}) {
  const { since, windowSeconds } = parseArgs(argv);
  const dir = path.join(env.DEVFW_STATE_DIR || path.join(os.homedir(), '.devfw'), 'shadow');
  const l = readJsonl(path.join(dir, 'legacy.jsonl'));
  const n = readJsonl(path.join(dir, 'new.jsonl'));
  // a row with no readable time is kept when no --since is given, dropped when one is (it cannot be shown to be recent)
  const keep = (r) => since === null || (!Number.isNaN(ms(r)) && ms(r) >= since);
  const warnings = [];
  if (l.bad) warnings.push(`legacy.jsonl: ${l.bad} line(s) are not JSON objects and were ignored`);
  if (n.bad) warnings.push(`new.jsonl: ${n.bad} line(s) are not JSON objects and were ignored`);
  return { result: pair(l.rows.filter(keep), n.rows.filter(keep), windowSeconds), warnings };
}

module.exports = { run, pair, parseArgs, readJsonl, FAMILIES, DEFAULT_WINDOW_S };
