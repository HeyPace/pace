import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmdirSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const summary = fileURLToPath(new URL('./audit-summary.py', import.meta.url));
const day = 86_400_000;

function fixture(context) {
  const home = mkdtempSync(join(tmpdir(), 'pace-audit-'));
  const directory = join(home, 'Library', 'Application Support', 'Pace');
  mkdirSync(directory, { recursive: true });
  const log = join(directory, 'api-audit.jsonl');
  const midnight = Math.floor((Date.now() + 19_800_000) / day) * day - 19_800_000;
  context.after(() => {
    for (const file of [log, log + '.1']) {
      try { unlinkSync(file); } catch (error) { if (error.code !== 'ENOENT') throw error; }
    }
    for (const path of [directory, join(home, 'Library', 'Application Support'), join(home, 'Library'), home]) {
      rmdirSync(path);
    }
  });
  const receipt = (offset = -1, overrides = {}) => JSON.stringify({
    at: new Date(midnight + offset).toISOString(), subsystem: 'action', operation: 'dictate',
    target: 'PRIVATE', detail: 'PRIVATE', turnId: 'PRIVATE', outcome: 'posted', ...overrides,
  }) + '\n';
  function read(...options) {
    const result = spawnSync('python3', ['-B', summary, '--dictation-posts', ...options],
      { encoding: 'utf8', env: { ...process.env, HOME: home, TZ: 'Asia/Kolkata' } });
    assert.doesNotMatch(result.stdout + result.stderr, /PRIVATE/);
    if (options.length) {
      assert.equal(result.status, 2);
      assert.equal(result.stdout, '');
      return;
    }
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(result.stdout);
  }
  return { log, receipt, read };
}

test('counts only direct OS posts across retained generations and completed local dates', context => {
  const { log, receipt, read } = fixture(context);
  writeFileSync(log + '.1', receipt(-30 * day) + receipt(-30 * day - 1));
  writeFileSync(log, receipt() + receipt() + receipt(0) + receipt(-2, { outcome: 'error' })
    + receipt(-3, { subsystem: 'timing', operation: 'turn_summary', outcome: 'completed' })
    + receipt(-4, { subsystem: 'dictation', operation: 'whisper_final_decode', outcome: 'recognized' })
    + receipt(-5, { operation: 'type' }) + receipt(-6, { subsystem: 'planner' })
    + receipt(-7, { outcome: 'cancelled' }) + receipt(-8, { at: 'invalid' }) + 'truncated');
  const result = read();
  assert.deepEqual(Object.keys(result).sort(),
    ['dates_with_posts', 'dates_with_suffix_geometry_matches', 'errors', 'local_end_exclusive', 'local_start', 'posted', 'receipts', 'scope', 'suffix_geometry_matches', 'suffix_geometry_observations']);
  assert.deepEqual([result.receipts, result.posted, result.errors, result.dates_with_posts], [4, 3, 1, 2]);
});

test('missing is unknown and confirmed errors have zero posts', context => {
  const { log, receipt, read } = fixture(context);
  assert.equal(read().posted, null);
  writeFileSync(log, receipt(-1, { outcome: 'error' }));
  assert.equal(read().posted, 0);
});

test('aggregate mode cannot emit private turn details or change its window', context => {
  const { log, receipt, read } = fixture(context);
  writeFileSync(log, receipt());
  read('--turns');
  read('--last', '20');
});

test('only observed successful posts qualify for suffix geometry counts', context => {
  const { log, receipt, read } = fixture(context);
  writeFileSync(log, receipt());
  assert.equal(read().suffix_geometry_matches, null);
  writeFileSync(log, receipt(-1, { detail: 'dictation_suffix_geometry_match' })
    + receipt(-2, { detail: 'dictation_suffix_geometry_match' })
    + receipt(-day - 1, { detail: 'dictation_suffix_geometry_inconclusive' })
    + receipt(-day - 2, { detail: 'dictation_suffix_geometry_match', outcome: 'error' })
    + receipt(-day - 3, { detail: 'dictation_suffix_geometry_match', operation: 'type' }));
  const result = read();
  assert.deepEqual([result.posted, result.suffix_geometry_observations, result.suffix_geometry_matches,
    result.dates_with_suffix_geometry_matches], [3, 3, 2, 1]);
});
