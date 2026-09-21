import { createWorker } from '../src/worker.js';
import { createDailySummaryDeduplicator } from '../src/dedupe.js';
import { createRateLimiter } from '../src/rateLimit.js';
import { computeDailySummaryHash } from '../src/schema/dailySummary.js';


export function testEnv(overrides = {}) {
  return {
    AI_PROVIDER: 'gemini',
    AI_MODEL: 'gemini-3.5-flash',
    GEMINI_API_KEY: 'test-only-key',
    AI_TIMEOUT_MS: '100',
    AI_MAX_RETRIES: '1',
    AI_MAX_OUTPUT_TOKENS: '2048',
    MAX_DAILY_SUMMARY_BYTES: '240000',
    MAX_DAILY_SUMMARY_NOTES: '300',
    RATE_LIMIT_WINDOW_MS: '60000',
    RATE_LIMIT_MAX_REQUESTS: '200',
    DAILY_SUMMARY_MAX_PER_IP_PER_DAY: '20',
    RATE_LIMIT_MAX_ENTRIES: '2000',
    DEDUPE_RESULT_TTL_MS: '900000',
    DEDUPE_MAX_ENTRIES: '500',
    ...overrides
  };
}

export function summaryResult(overrides = {}) {
  return {
    summary: 'A coherent reflection of the day.',
    key_points: [],
    note_titles: [],
    tasks: [],
    events: [],
    people: [],
    projects: [],
    topics: [],
    important_points: [],
    reflection: '',
    ...overrides
  };
}

export function recordingProvider({ result = summaryResult(), error = null, delayMs = 0 } = {}) {
  const calls = [];
  return {
    name: 'test',
    model: 'test-model',
    calls,
    async summarizeDay(input) {
      calls.push(input);
      if (delayMs) await new Promise((resolve) => setTimeout(resolve, delayMs));
      if (error) throw error;
      return result;
    }
  };
}

export function memoryLogger() {
  const lines = [];
  return {
    lines,
    info(message) { lines.push(`INFO ${message}`); },
    warn(message) { lines.push(`WARN ${message}`); },
    error(message) { lines.push(`ERROR ${message}`); }
  };
}

export function workerWith(provider, { logger = memoryLogger(), dedupeOptions, limiterOptions } = {}) {
  const worker = createWorker({
    providerFactory: () => provider,
    logger,
    deduper: createDailySummaryDeduplicator(dedupeOptions),
    limiter: createRateLimiter(limiterOptions)
  });
  return { worker, logger };
}

export function note({
  noteId = crypto.randomUUID(),
  timestamp = '2026-09-05T09:00:00.000Z',
  text = 'A notebook entry.'
} = {}) {
  return { noteId, timestamp, text };
}

export async function validBody({ notes = [note()], revision = 1, date = '2026-09-05', timeZone = 'Asia/Kolkata' } = {}) {
  const body = {
    date,
    timeZone,
    contentHash: '',
    contentRevision: revision,
    schemaVersion: 1,
    notes
  };
  body.contentHash = await computeDailySummaryHash(body);
  return body;
}

export async function callWorker(worker, {
  path = '/api/v1/ai/daily-summary',
  method = 'POST',
  body,
  headers = {},
  env = testEnv()
} = {}) {
  const requestHeaders = new Headers({
    'content-type': 'application/json',
    'cf-connecting-ip': '203.0.113.10',
    ...headers
  });
  const request = new Request(`https://memora.test${path}`, {
    method,
    headers: requestHeaders,
    ...(body === undefined ? {} : { body: typeof body === 'string' ? body : JSON.stringify(body) })
  });
  return worker.fetch(request, env, {});
}
