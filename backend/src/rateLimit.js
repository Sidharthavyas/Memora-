//
// rateLimit.js
//
// Strict, bounded, per-isolate rate limiting for the stateless Worker. It does
// not require Redis/KV/DO. Cloudflare may run multiple isolates, so this is not
// a globally exact distributed counter; client-side revisions + idempotency are
// the primary Gemini call suppressors. Capacity exhaustion fails closed.
//

export function createRateLimiter({ maxEntries = 2_000 } = {}) {
  const buckets = new Map();

  function sweep(now) {
    for (const [key, bucket] of buckets) {
      if (bucket.resetAt <= now) buckets.delete(key);
    }
  }

  function consume(key, { limit, windowMs, now = Date.now() }) {
    sweep(now);
    const existing = buckets.get(key);

    if (!existing || existing.resetAt <= now) {
      if (!existing && buckets.size >= maxEntries) {
        return { allowed: false, code: 'rate_limit_unavailable', retryAfter: 60 };
      }
      buckets.set(key, { count: 1, resetAt: now + windowMs });
      return { allowed: true, remaining: Math.max(0, limit - 1) };
    }

    if (existing.count >= limit) {
      return {
        allowed: false,
        code: 'rate_limited',
        retryAfter: Math.max(1, Math.ceil((existing.resetAt - now) / 1000))
      };
    }

    existing.count += 1;
    return { allowed: true, remaining: Math.max(0, limit - existing.count) };
  }

  return {
    consume,
    reset: () => buckets.clear(),
    get size() { return buckets.size; }
  };
}
