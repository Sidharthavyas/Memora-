//
// worker.js
//
// Cloudflare Worker entry point. The Worker is a stateless secure Gemini
// gateway; the iPad remains the notebook/database/source of truth.
//

import { loadConfig } from './config.js';
import { createProvider, ProviderError } from './providers/index.js';
import {
  computeDailySummaryHash,
  createDailySummaryRequestSchema,
  notesForRequestedDay
} from './schema/dailySummary.js';
import { createDailySummaryDeduplicator } from './dedupe.js';
import { createRateLimiter } from './rateLimit.js';
import { createLogger } from './logger.js';


function json(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
      'referrer-policy': 'no-referrer',
      'cross-origin-resource-policy': 'same-origin',
      ...extraHeaders
    }
  });
}

function cleanPath(url) {
  return new URL(url).pathname.replace(/\/+$/, '') || '/';
}

export function createWorker({
  providerFactory = createProvider,
  logger = createLogger(),
  deduper: injectedDeduper = null,
  limiter: injectedLimiter = null
} = {}) {
  let runtimeDeduper = injectedDeduper;
  let runtimeLimiter = injectedLimiter;
  let stateSignature = null;

  function stateFor(config) {
    if (injectedDeduper && injectedLimiter) {
      return { deduper: injectedDeduper, limiter: injectedLimiter };
    }

    const signature = [
      config.limits.maxLimiterEntries,
      config.limits.dedupeTtlMs,
      config.limits.maxDedupeEntries
    ].join(':');

    if (!runtimeDeduper || !runtimeLimiter || stateSignature !== signature) {
      runtimeDeduper = injectedDeduper ?? createDailySummaryDeduplicator({
        maxEntries: config.limits.maxDedupeEntries,
        ttlMs: config.limits.dedupeTtlMs
      });
      runtimeLimiter = injectedLimiter ?? createRateLimiter({
        maxEntries: config.limits.maxLimiterEntries
      });
      stateSignature = signature;
    }
    return { deduper: runtimeDeduper, limiter: runtimeLimiter };
  }

  return {
    async fetch(request, env = {}) {
      const path = cleanPath(request.url);

      if (request.method === 'GET' && path === '/api/v1/health') {
        return json({ status: 'ok' });
      }

      if (request.method !== 'POST' || path !== '/api/v1/ai/daily-summary') {
        return json({ error: { code: 'not_found' } }, 404);
      }

      const started = Date.now();
      let parsedBody;
      let config;

      try {
        config = loadConfig(env);
        const { deduper, limiter } = stateFor(config);

        const declaredLength = Number.parseInt(request.headers.get('content-length') ?? '', 10);
        if (Number.isFinite(declaredLength) && declaredLength > config.limits.maxRequestBytes) {
          return json({ error: { code: 'request_too_large' } }, 413);
        }

        // Do not require or persist a device identifier from iOS. Cloudflare's
        // connection metadata is sufficient for coarse abuse protection, while
        // exact-operation idempotency is keyed by the deterministic content hash.
        const ip = request.headers.get('cf-connecting-ip')?.trim() || 'local';
        const window = {
          limit: config.limits.requestMaxPerWindow,
          windowMs: config.limits.requestWindowMs
        };

        const requestLimit = limiter.consume(`ip:${ip}`, window);
        if (!requestLimit.allowed) return rateLimitResponse(requestLimit);

        const raw = await request.text();
        const requestBytes = new TextEncoder().encode(raw).byteLength;
        if (requestBytes > config.limits.maxRequestBytes) {
          return json({ error: { code: 'request_too_large' } }, 413);
        }

        try {
          parsedBody = JSON.parse(raw);
        } catch {
          return json({ error: { code: 'invalid_json' } }, 400);
        }

        const schema = createDailySummaryRequestSchema({
          maxRequestBytes: config.limits.maxRequestBytes,
          maxNotes: config.limits.maxNotes
        });
        const checked = schema.safeParse(parsedBody);
        if (!checked.success) {
          const tooLarge = checked.error.issues.some((issue) => issue.message.includes('byte limit'));
          return json({ error: { code: tooLarge ? 'request_too_large' : 'invalid_request' } }, tooLarge ? 413 : 400);
        }

        const body = checked.data;
        const computedHash = await computeDailySummaryHash(body);
        if (computedHash !== body.contentHash) {
          return json({ error: { code: 'content_hash_mismatch' } }, 400);
        }

        const sameDayNotes = notesForRequestedDay(body);
        if (sameDayNotes.length === 0) {
          return json({ error: { code: 'invalid_request' } }, 400);
        }

        const operationKey = `${body.date}:${body.contentHash}`;

        // Count a new content revision against the daily generation budget, but
        // cached/in-flight retries for the identical operation do not consume it.
        if (!deduper.has(operationKey)) {
          const daily = limiter.consume(`daily-ip:${ip}:${body.date}`, {
            limit: config.limits.dailyMaxPerIP,
            windowMs: 26 * 60 * 60_000
          });
          if (!daily.allowed) return rateLimitResponse(daily);
        }

        const provider = providerFactory(config.ai);
        const providerInput = {
          date: body.date,
          timeZone: body.timeZone,
          notes: sameDayNotes
        };

        const result = await deduper.run(operationKey, () => provider.summarizeDay(providerInput));

        // Which model answered is operator information: useful for spotting
        // that the primary quota is exhausted, and never sent to the client.
        const answeredBy = provider.lastModel ?? `${provider.name}:${provider.model}`;
        logger.info(
          `daily_summary ok notes=${sameDayNotes.length} bytes=${requestBytes} ms=${Date.now() - started} model=${answeredBy}`
        );

        return json({
          schema_version: 1,
          date: body.date,
          summary: result.summary,
          key_points: result.key_points ?? [],
          note_titles: result.note_titles ?? [],
          tasks: result.tasks ?? [],
          events: result.events ?? [],
          people: result.people ?? [],
          projects: result.projects ?? [],
          topics: result.topics ?? [],
          important_points: result.important_points ?? [],
          reflection: result.reflection ?? ''
        });
      } catch (error) {
        logger.info(`daily_summary failed ms=${Date.now() - started} category=${errorCategory(error)}`);
        return mapError(error);
      }
    }
  };
}

function rateLimitResponse(result) {
  return json(
    { error: { code: result.code ?? 'rate_limited', retryAfter: result.retryAfter ?? 60 } },
    result.code === 'rate_limit_unavailable' ? 503 : 429,
    { 'retry-after': String(result.retryAfter ?? 60) }
  );
}

function errorCategory(error) {
  if (error instanceof ProviderError) return error.code;
  if (error?.code === 'dedupe_capacity') return 'dedupe_capacity';
  return 'internal_error';
}

function mapError(error) {
  if (error instanceof ProviderError) {
    const status = Number.isInteger(error.status) ? error.status : 502;
    const headers = error.retryAfter ? { 'retry-after': String(error.retryAfter) } : {};
    return json(
      {
        error: {
          code: error.code,
          ...(error.retryAfter ? { retryAfter: error.retryAfter } : {})
        }
      },
      status,
      headers
    );
  }

  if (error?.code === 'dedupe_capacity') {
    return json({ error: { code: 'service_busy' } }, 503);
  }

  return json({ error: { code: 'internal_error' } }, 500);
}

export default createWorker();
