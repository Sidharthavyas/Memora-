//
// dedupe.js
//
// Ephemeral, per-isolate idempotency. This intentionally stores no note text.
// It collapses concurrent duplicates and briefly reuses successful responses so
// client retries do not multiply Gemini cost. No durable database is involved.
//

export function createDailySummaryDeduplicator({ maxEntries = 500, ttlMs = 15 * 60_000 } = {}) {
  const entries = new Map();

  function sweep(now = Date.now()) {
    for (const [key, entry] of entries) {
      if (entry.expiresAt <= now && entry.status === 'complete') entries.delete(key);
    }
  }

  async function run(key, operation) {
    const now = Date.now();
    sweep(now);

    const existing = entries.get(key);
    if (existing) {
      if (existing.status === 'in-flight') return existing.promise;
      if (existing.expiresAt > now) return existing.value;
      entries.delete(key);
    }

    if (entries.size >= maxEntries) {
      const error = new Error('dedupe state capacity exceeded');
      error.code = 'dedupe_capacity';
      throw error;
    }

    const promise = Promise.resolve().then(operation);
    entries.set(key, { status: 'in-flight', promise, expiresAt: Number.POSITIVE_INFINITY });

    try {
      const value = await promise;
      entries.set(key, { status: 'complete', value, expiresAt: Date.now() + ttlMs });
      return value;
    } catch (error) {
      entries.delete(key);
      throw error;
    }
  }

  return {
    run,
    has(key) {
      sweep(Date.now());
      return entries.has(key);
    },
    reset: () => entries.clear(),
    get size() { return entries.size; }
  };
}
