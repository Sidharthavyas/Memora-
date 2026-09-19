import assert from 'node:assert/strict';
import test from 'node:test';
import { createDailySummaryDeduplicator } from '../src/dedupe.js';

test('concurrent and completed duplicate operations reuse one result', async () => {
  const dedupe = createDailySummaryDeduplicator({ ttlMs: 60_000 });
  let calls = 0;
  const operation = async () => {
    calls += 1;
    await new Promise((resolve) => setTimeout(resolve, 5));
    return { summary: 'once' };
  };

  const [a, b] = await Promise.all([dedupe.run('same-key', operation), dedupe.run('same-key', operation)]);
  const c = await dedupe.run('same-key', operation);

  assert.equal(calls, 1);
  assert.deepEqual(a, b);
  assert.deepEqual(b, c);
});

test('failed operations are not cached', async () => {
  const dedupe = createDailySummaryDeduplicator();
  let calls = 0;
  const operation = async () => {
    calls += 1;
    if (calls === 1) throw new Error('transient');
    return 'ok';
  };

  await assert.rejects(dedupe.run('retryable', operation));
  assert.equal(await dedupe.run('retryable', operation), 'ok');
  assert.equal(calls, 2);
});

test('capacity exhaustion fails closed instead of bypassing dedupe protection', async () => {
  const dedupe = createDailySummaryDeduplicator({ maxEntries: 1, ttlMs: 60_000 });
  await dedupe.run('first', async () => 'one');
  await assert.rejects(dedupe.run('second', async () => 'two'), (error) => error.code === 'dedupe_capacity');
});
