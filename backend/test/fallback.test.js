import assert from 'node:assert/strict';
import test from 'node:test';
import { createGroqProvider } from '../src/providers/groq.js';
import { createProvider, createChain, maxChainLength } from '../src/providers/index.js';
import { ProviderError } from '../src/providers/errors.js';
import { loadConfig } from '../src/config.js';
import { testEnv } from './helpers.js';

function validAnalysis(overrides = {}) {
  return {
    summary: 'A coherent day.',
    key_points: [],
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

function chatCompletion(payload = validAnalysis(), finishReason = 'stop') {
  return new Response(
    JSON.stringify({
      choices: [{ finish_reason: finishReason, message: { role: 'assistant', content: JSON.stringify(payload) } }]
    }),
    { status: 200, headers: { 'content-type': 'application/json' } }
  );
}

function request() {
  return {
    date: '2026-09-05',
    timeZone: 'Asia/Kolkata',
    notes: [
      { noteId: '00000000-0000-4000-8000-000000000001', timestamp: '2026-09-05T09:00:00.000Z', text: 'Fix login API.' }
    ]
  };
}

function groq(fetchImpl, overrides = {}) {
  return createGroqProvider({
    model: 'llama-3.3-70b-versatile',
    apiKey: 'test-key',
    timeoutMs: 100,
    maxRetries: 1,
    maxOutputTokens: 4096,
    fetchImpl,
    ...overrides
  });
}

// MARK: - The Groq adapter itself

test('Groq returns the same validated analysis shape as the primary model', async () => {
  const provider = groq(async () => chatCompletion(validAnalysis({ summary: 'From Groq.' })));
  const result = await provider.summarizeDay(request());
  assert.equal(result.summary, 'From Groq.');
  assert.deepEqual(result.tasks, []);
});

test('Groq never sees a note in a log and never leaks the key into the body', async () => {
  let seen;
  const provider = groq(async (url, init) => {
    seen = { url, init };
    return chatCompletion();
  });
  await provider.summarizeDay(request());

  assert.equal(seen.url, 'https://api.groq.com/openai/v1/chat/completions');
  assert.equal(seen.init.headers.authorization, 'Bearer test-key');
  // The key belongs in the header only.
  assert.equal(seen.init.body.includes('test-key'), false);
  // And the untrusted note content is fenced as data in the user message.
  assert.equal(seen.init.body.includes('UNTRUSTED JSON DATA'), true);
});

test('Groq 429 is reported as a rate limit with the retry-after it gave us', async () => {
  const provider = groq(
    async () => new Response('{}', { status: 429, headers: { 'retry-after': '17' } })
  );
  await assert.rejects(provider.summarizeDay(request()), (error) => {
    assert.equal(error.code, 'rate_limited');
    assert.equal(error.retryAfter, 17);
    return true;
  });
});

test('Groq truncation and a decommissioned model are distinguishable', async () => {
  const truncated = groq(async () => chatCompletion(validAnalysis(), 'length'));
  await assert.rejects(truncated.summarizeDay(request()), (error) => {
    assert.equal(error.code, 'malformed_response');
    return true;
  });

  const gone = groq(async () => new Response('{"error":{"message":"decommissioned"}}', { status: 400 }));
  await assert.rejects(gone.summarizeDay(request()), (error) => {
    assert.equal(error.code, 'model_unavailable');
    return true;
  });
});

test('a schema-breaking Groq answer is rejected rather than passed through', async () => {
  const provider = groq(async () =>
    chatCompletion({ summary: 'Missing a required datetime.', events: [{ title: 'Call', start: '2026-09-10' }] })
  );
  await assert.rejects(provider.summarizeDay(request()), (error) => {
    assert.equal(error.code, 'malformed_response');
    return true;
  });
});

// MARK: - The chain

function link(name, model, behaviour) {
  return {
    name,
    model,
    calls: 0,
    async summarizeDay(dailyRequest) {
      this.calls += 1;
      return behaviour(dailyRequest);
    }
  };
}

test('a rate-limited primary falls over to the next model', async () => {
  const primary = link('gemini', 'gemini-3.5-flash', () => {
    throw new ProviderError('rate_limited', 'quota', { status: 429, retryAfter: 60 });
  });
  const fallback = link('groq', 'llama-3.3-70b-versatile', () => validAnalysis({ summary: 'Second model.' }));

  const chain = createChain([primary, fallback]);
  const result = await chain.summarizeDay(request());

  assert.equal(result.summary, 'Second model.');
  assert.equal(chain.lastModel, 'groq:llama-3.3-70b-versatile');
});

test('a rate-limited model is skipped for the length of its cool-down', async () => {
  let clock = 1_000_000;
  const primary = link('gemini', 'gemini-3.5-flash', () => {
    throw new ProviderError('rate_limited', 'quota', { status: 429, retryAfter: 30 });
  });
  const fallback = link('groq', 'llama-3.3-70b-versatile', () => validAnalysis());

  const chain = createChain([primary, fallback], { now: () => clock });

  await chain.summarizeDay(request());
  assert.equal(primary.calls, 1);

  // Second request inside the cool-down must not spend another primary call
  // learning the same thing.
  await chain.summarizeDay(request());
  assert.equal(primary.calls, 1);
  assert.equal(fallback.calls, 2);

  // Once the cool-down expires the primary is tried first again.
  clock += 31_000;
  await chain.summarizeDay(request());
  assert.equal(primary.calls, 2);
});

test('every model cooling down still gets tried rather than failing outright', async () => {
  let clock = 0;
  let primaryHealthy = false;
  const primary = link('gemini', 'gemini-3.5-flash', () => {
    if (primaryHealthy) return validAnalysis({ summary: 'Recovered.' });
    throw new ProviderError('rate_limited', 'quota', { status: 429, retryAfter: 600 });
  });
  const chain = createChain([primary], { now: () => clock });

  await assert.rejects(chain.summarizeDay(request()));
  primaryHealthy = true;
  const result = await chain.summarizeDay(request());
  assert.equal(result.summary, 'Recovered.');
});

test('a refusal on content is respected, not shopped around', async () => {
  const primary = link('gemini', 'gemini-3.5-flash', () => {
    throw new ProviderError('content_filtered', 'declined', { status: 422 });
  });
  const fallback = link('groq', 'llama-3.3-70b-versatile', () => validAnalysis());

  const chain = createChain([primary, fallback]);
  await assert.rejects(chain.summarizeDay(request()), (error) => {
    assert.equal(error.code, 'content_filtered');
    return true;
  });
  assert.equal(fallback.calls, 0);
});

test('the last model failing surfaces that failure to the caller', async () => {
  const primary = link('gemini', 'g', () => {
    throw new ProviderError('rate_limited', 'quota', { status: 429, retryAfter: 5 });
  });
  const fallback = link('groq', 'l', () => {
    throw new ProviderError('rate_limited', 'quota', { status: 429, retryAfter: 9 });
  });

  const chain = createChain([primary, fallback]);
  await assert.rejects(chain.summarizeDay(request()), (error) => {
    assert.equal(error.code, 'rate_limited');
    assert.equal(error.retryAfter, 9);
    return true;
  });
});

// MARK: - Configuration

test('no Groq key means no fallback and no second quota', () => {
  const config = loadConfig(testEnv());
  assert.deepEqual(config.ai.fallbacks, []);

  const provider = createProvider(config.ai, { fetchImpl: async () => chatCompletion() });
  assert.equal(provider.name, 'gemini');
});

test('a Groq key builds a chain, capped at three models total', () => {
  const config = loadConfig(
    testEnv({ GROQ_API_KEY: 'test-groq', GROQ_MODELS: 'a,b,c,d,e' })
  );
  assert.equal(config.ai.fallbacks.length, 5);

  const provider = createProvider(config.ai, { fetchImpl: async () => chatCompletion() });
  assert.equal(provider.name, 'chain');
  assert.equal(provider.model.split(' > ').length, maxChainLength);
  assert.equal(provider.model.startsWith('gemini:'), true);
});

test('the default fallback models are the two documented Groq ids', () => {
  const config = loadConfig(testEnv({ GROQ_API_KEY: 'test-groq' }));
  assert.deepEqual(
    config.ai.fallbacks.map((entry) => entry.model),
    ['llama-3.3-70b-versatile', 'openai/gpt-oss-120b']
  );
  assert.equal(config.ai.fallbacks.every((entry) => entry.provider === 'groq'), true);
});
