import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';

const require = createRequire(import.meta.url);
const { pair } = require('../../../lib/shadow-report.js');
const BIN = join(import.meta.dirname, '..', '..', '..', 'bin', 'shadow-report');

const T0 = Date.parse('2026-12-01T10:00:00Z');
const at = (offsetS) => new Date(T0 + offsetS * 1000).toISOString().replace('.000Z', 'Z');
const legacy = (o = {}) => ({ at: at(0), session: 's1', toolUseId: 'tu1', hook: 'push-guard', reason: 'r', commandSha: 'sha-L', ...o });
const tripwire = (o = {}) => ({ at: at(0), session: 's1', toolUseId: 'tu1', hook: 'tripwire', reason: 'r', commandSha: 'sha-N', ...o });
const gitHook = (o = {}) => ({ at: at(0), session: 's1', hook: 'pre-push', reason: 'r', repo: 'acme/api', ref: 'refs/heads/main', ...o });
const sizes = (r) => [r.matched.length, r.legacyOnly.length, r.newOnly.length];

test('sr_pairs_by_tool_use_id: a tripwire row 2 s BEFORE the legacy row still matches', () => {
  // different command sha and a different session: only the toolUseId can pair them
  const r = pair([legacy({ commandSha: 'a', session: 'x' })], [tripwire({ at: at(-2), commandSha: 'b', session: 'y' })]);
  assert.deepEqual(sizes(r), [1, 0, 0]);
  assert.equal(r.matched[0].by, 'toolUseId');
  // a git-hook row never pairs by toolUseId (only the tripwire shares the PreToolUse call)
  const g = pair([legacy({ session: 'x' })], [gitHook({ session: 'y', toolUseId: 'tu1' })]);
  assert.deepEqual(sizes(g), [0, 1, 1]);
  // an empty toolUseId on both sides pairs nothing
  const e = pair([legacy({ toolUseId: '', commandSha: 'a', session: 'x' })], [tripwire({ toolUseId: '', commandSha: 'b', session: 'y' })]);
  assert.deepEqual(sizes(e), [0, 1, 1]);
});

test('sr_pairs_by_command_sha: no toolUseId, no session, no family needed', () => {
  const r = pair([legacy({ toolUseId: 'u1', session: 'x', commandSha: 'same' })],
    [tripwire({ toolUseId: 'u2', session: 'y', commandSha: 'same', at: at(9000) })]);
  assert.deepEqual(sizes(r), [1, 0, 0]);
  assert.equal(r.matched[0].by, 'commandSha');
  const n = pair([legacy({ toolUseId: 'u1', session: 'x', commandSha: 'a' })], [tripwire({ toolUseId: 'u2', session: 'y', commandSha: 'b' })]);
  assert.deepEqual(sizes(n), [0, 1, 1]);
  assert.deepEqual(sizes(pair([legacy({ commandSha: '', toolUseId: 'u1', session: 'x' })], [tripwire({ commandSha: '', toolUseId: 'u2', session: 'y' })])), [0, 1, 1]);
});

test('sr_time_window_symmetric: 30 s either side matches, 300 s is the edge, 301 s does not', () => {
  const one = (offset) => pair([legacy({ toolUseId: '', commandSha: 'a' })], [gitHook({ at: at(offset) })]);
  for (const o of [-30, 30, -300, 300]) { const r = one(o); assert.deepEqual(sizes(r), [1, 0, 0], `offset ${o}`); assert.equal(r.matched[0].by, 'session-window'); }
  for (const o of [-301, 301]) assert.deepEqual(sizes(one(o)), [0, 1, 1], `offset ${o}`);
  // --window moves the edge
  assert.deepEqual(sizes(pair([legacy({ toolUseId: '', commandSha: 'a' })], [gitHook({ at: at(-30) })], 29)), [0, 1, 1]);
  assert.deepEqual(sizes(pair([legacy({ toolUseId: '', commandSha: 'a' })], [gitHook({ at: at(-30) })], 30)), [1, 0, 0]);
  // another session never pairs on the window
  assert.deepEqual(sizes(pair([legacy({ toolUseId: '', commandSha: 'a' })], [gitHook({ at: at(5), session: 's2' })])), [0, 1, 1]);
});

test('sr_legacy_only_listed: a legacy block nothing new matches is in legacyOnly, and a lone new row in newOnly', () => {
  const l = legacy({ toolUseId: 'only', commandSha: 'only', session: 'only' });
  const n = gitHook({ session: 'elsewhere' });
  const r = pair([l], [n]);
  assert.deepEqual(r, { matched: [], legacyOnly: [l], newOnly: [n] });
  assert.deepEqual(pair([], []), { matched: [], legacyOnly: [], newOnly: [] });
});

test('sr_family_mismatch_unmatched: same session and 5 s apart, wrong family, stays apart', () => {
  const cases = [['push-guard', 'reference-transaction'], ['push-guard', 'pre-commit'], ['claim-guard', 'pre-push'], ['claim-guard', 'tripwire'],
    ['merge-gate-hook', 'pre-push'], ['merge-gate-hook', 'reference-transaction'], ['plan-edit-guard', 'tripwire'], ['plan-edit-guard', 'reference-transaction']];
  for (const [lh, nh] of cases) {
    const r = pair([legacy({ hook: lh, toolUseId: '', commandSha: '' })], [gitHook({ hook: nh, at: at(5) })]);
    assert.deepEqual(sizes(r), [0, 1, 1], `${lh} x ${nh}`);
  }
  const ok = [['push-guard', 'pre-push'], ['push-guard', 'tripwire'], ['claim-guard', 'reference-transaction'], ['merge-gate-hook', 'tripwire'],
    ['plan-edit-guard', 'pre-commit'], ['plan-edit-guard', 'pre-push']];
  for (const [lh, nh] of ok) {
    const r = pair([legacy({ hook: lh, toolUseId: '', commandSha: '' })], [gitHook({ hook: nh, at: at(5) })]);
    assert.deepEqual(sizes(r), [1, 0, 0], `${lh} x ${nh}`);
  }
});

test('sr_row_used_once: a new row pairs with one legacy row only, and the key order decides who', () => {
  // two legacy rows, one new row, both eligible by the window: exactly one pair
  const r = pair([legacy({ toolUseId: '', commandSha: '1', at: at(0) }), legacy({ toolUseId: '', commandSha: '2', at: at(10) })], [gitHook({ at: at(8) })]);
  assert.deepEqual(sizes(r), [1, 1, 0]);
  assert.equal(r.matched[0].legacy.commandSha, '2', 'the closest in time wins');
  // one legacy row, two new rows
  const r2 = pair([legacy({ toolUseId: '', commandSha: '1' })], [gitHook({ at: at(-20) }), gitHook({ at: at(-3) })]);
  assert.deepEqual(sizes(r2), [1, 0, 1]);
  assert.equal(r2.matched[0].new.at, at(-3));
  // the toolUseId pass runs before the window pass: the window-eligible row is not stolen from its exact partner
  const exact = tripwire({ at: at(200), session: 'zzz' });
  const near = gitHook({ at: at(1), hook: 'pre-push' });
  const r3 = pair([legacy({ commandSha: 'q' })], [near, exact]);
  assert.equal(r3.matched[0].new, exact);
  assert.equal(r3.newOnly[0], near);
});

test('bin/shadow-report reads <state>/shadow, honours --since and --window, exits 0', () => {
  const state = mkdtempSync(join(tmpdir(), 'devfw-sr-'));
  mkdirSync(join(state, 'shadow'));
  const lines = (rows) => rows.map((r) => JSON.stringify(r)).join('\n') + '\n';
  writeFileSync(join(state, 'shadow', 'legacy.jsonl'), lines([legacy({ at: at(-86400), toolUseId: 'old', commandSha: 'old', session: 'old' }), legacy()]) + 'not json\n');
  writeFileSync(join(state, 'shadow', 'new.jsonl'), lines([tripwire({ at: at(-2) })]));
  const run = (...args) => spawnSync(process.execPath, [BIN, ...args], { env: { ...process.env, DEVFW_STATE_DIR: state }, encoding: 'utf8' });
  const all = run();
  assert.equal(all.status, 0);
  assert.match(all.stderr, /1 line\(s\) are not JSON/);
  const out = JSON.parse(all.stdout);
  assert.deepEqual([out.matched.length, out.legacyOnly.length, out.newOnly.length], [1, 1, 0]);
  const recent = JSON.parse(run('--since', at(-3600)).stdout);
  assert.deepEqual([recent.matched.length, recent.legacyOnly.length, recent.newOnly.length], [1, 0, 0]);
  assert.equal(run('--window', 'x').status, 1);
  // no state dir at all: empty report, still exit 0
  const none = spawnSync(process.execPath, [BIN], { env: { ...process.env, DEVFW_STATE_DIR: join(state, 'nope') }, encoding: 'utf8' });
  assert.equal(none.status, 0);
  assert.deepEqual(JSON.parse(none.stdout), { matched: [], legacyOnly: [], newOnly: [] });
});

test('sr_key_order: each adjacent swap of toolUseId > commandSha > window pairs differently', () => {
  // toolUseId vs commandSha. L has toolUseId U and sha S. T1 shares only the toolUseId; T2 shares only the sha.
  // toolUseId first: L-T1 (by toolUseId), T2 stays new. sha first would give L-T2 and leave T1 over.
  const L = legacy({ toolUseId: 'U', commandSha: 'S', session: 'x' });
  const T1 = tripwire({ toolUseId: 'U', commandSha: 'other', session: 'y', at: at(500) });
  const T2 = tripwire({ toolUseId: 'V', commandSha: 'S', session: 'z', at: at(0) });
  const r = pair([L], [T2, T1]);
  assert.equal(r.matched.length, 1);
  assert.equal(r.matched[0].by, 'toolUseId');
  assert.equal(r.matched[0].new, T1);
  assert.deepEqual(r.newOnly, [T2]);
  // commandSha vs window. L (push-guard, session s1, sha S). T shares the sha, 100 s away, another toolUseId.
  // G is a pre-push row in the same session 1 s away. sha first: L-T, G left over. Window first would give L-G.
  const L2 = legacy({ toolUseId: '', commandSha: 'S', session: 's1' });
  const T = tripwire({ toolUseId: 'w', commandSha: 'S', session: 'other', at: at(100) });
  const G = gitHook({ session: 's1', at: at(1) });
  const r2 = pair([L2], [G, T]);
  assert.equal(r2.matched.length, 1);
  assert.equal(r2.matched[0].by, 'commandSha');
  assert.equal(r2.matched[0].new, T);
  assert.deepEqual(r2.newOnly, [G]);
});
