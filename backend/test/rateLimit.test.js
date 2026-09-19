import assert from 'node:assert/strict';
import test from 'node:test';
import { createRateLimiter } from '../src/rateLimit.js';

test('limiter enforces a bounded fixed window', () => {
  const limiter = createRateLimiter();
  assert.equal(limiter.consume('device', { limit: 2, windowMs: 1000, now: 100 }).allowed, true);
  assert.equal(limiter.consume('device', { limit: 2, windowMs: 1000, now: 200 }).allowed, true);
  const blocked = limiter.consume('device', { limit: 2, windowMs: 1000, now: 300 });
  assert.equal(blocked.allowed, false);
  assert.equal(blocked.code, 'rate_limited');
  assert.equal(limiter.consume('device', { limit: 2, windowMs: 1000, now: 1200 }).allowed, true);
});

test('limiter state capacity fails closed', () => {
  const limiter = createRateLimiter({ maxEntries: 1 });
  assert.equal(limiter.consume('one', { limit: 2, windowMs: 1000, now: 0 }).allowed, true);
  const blocked = limiter.consume('two', { limit: 2, windowMs: 1000, now: 0 });
  assert.equal(blocked.allowed, false);
  assert.equal(blocked.code, 'rate_limit_unavailable');
});
