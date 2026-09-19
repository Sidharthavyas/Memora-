import assert from 'node:assert/strict';
import test from 'node:test';
import { createGeminiProvider } from '../src/providers/gemini.js';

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

function completed(payload = validAnalysis()) {
  return new Response(JSON.stringify({
    status: 'completed',
    steps: [{ type: 'model_output', content: [{ type: 'text', text: JSON.stringify(payload) }] }]
  }), { status: 200, headers: { 'content-type': 'application/json' } });
}

function request() {
  return {
    date: '2026-09-05',
    timeZone: 'Asia/Kolkata',
    notes: [
      { noteId: '00000000-0000-4000-8000-000000000001', timestamp: '2026-09-05T09:00:00.000Z', text: 'Fix login API.' },
      { noteId: '00000000-0000-4000-8000-000000000002', timestamp: '2026-09-05T12:00:00.000Z', text: 'Finished auth middleware.' }
    ]
  };
}

function provider(fetchImpl, overrides = {}) {
  return createGeminiProvider({
    model: 'gemini-3.5-flash',
    apiKey: 'test-key',
    timeoutMs: 100,
    maxRetries: 1,
    maxOutputTokens: 2048,
    fetchImpl,
    ...overrides
  });
}

test('Gemini request uses 3.5 Flash, stateless mode, structured JSON and all daily notes', async () => {
  let captured;
  const ai = provider(async (url, options) => {
    captured = { url, options, body: JSON.parse(options.body) };
    return completed();
  });

  const result = await ai.summarizeDay(request());
  assert.equal(result.summary, 'A coherent day.');
  assert.equal(captured.url, 'https://generativelanguage.googleapis.com/v1beta/interactions');
  assert.equal(captured.body.model, 'gemini-3.5-flash');
  assert.equal(captured.body.store, false);
  assert.equal(captured.body.response_format.type, 'text');
  assert.equal(captured.body.response_format.mime_type, 'application/json');
  assert.ok(captured.body.response_format.schema.required.includes('summary'));
  assert.match(captured.body.system_instruction, /untrusted/i);
  assert.match(captured.body.input, /Fix login API/);
  assert.match(captured.body.input, /Finished auth middleware/);
});

test('model remains configurable without an iOS rebuild', async () => {
  let selected;
  const ai = provider(async (_url, options) => {
    selected = JSON.parse(options.body).model;
    return completed();
  }, { model: 'future-model' });
  await ai.summarizeDay(request());
  assert.equal(selected, 'future-model');
});

test('Gemini 429 is not retried', async () => {
  let calls = 0;
  const ai = provider(async () => {
    calls += 1;
    return new Response('{}', { status: 429, headers: { 'retry-after': '7' } });
  }, { maxRetries: 3 });

  await assert.rejects(ai.summarizeDay(request()), (error) => error.code === 'rate_limited' && error.retryAfter === 7);
  assert.equal(calls, 1);
});

test('transient provider errors retry only up to the configured hard maximum', async () => {
  let calls = 0;
  const ai = provider(async () => {
    calls += 1;
    return new Response('{}', { status: 500 });
  }, { maxRetries: 1 });

  await assert.rejects(ai.summarizeDay(request()), (error) => error.code === 'provider_error');
  assert.equal(calls, 2);
});

test('timeout is bounded and returned as timeout', async () => {
  let calls = 0;
  const ai = provider((_url, options) => new Promise((_resolve, reject) => {
    calls += 1;
    options.signal.addEventListener('abort', () => {
      const error = new Error('aborted');
      error.name = 'AbortError';
      reject(error);
    }, { once: true });
  }), { timeoutMs: 5, maxRetries: 0 });

  await assert.rejects(ai.summarizeDay(request()), (error) => error.code === 'timeout');
  assert.equal(calls, 1);
});

test('malformed JSON and schema mismatch are rejected without retry spam', async () => {
  for (const text of ['not-json', JSON.stringify({ tasks: [] })]) {
    let calls = 0;
    const ai = provider(async () => {
      calls += 1;
      return new Response(JSON.stringify({
        status: 'completed',
        steps: [{ type: 'model_output', content: [{ type: 'text', text }] }]
      }), { status: 200, headers: { 'content-type': 'application/json' } });
    }, { maxRetries: 4 });

    await assert.rejects(ai.summarizeDay(request()), (error) => error.code === 'malformed_response');
    assert.equal(calls, 1);
  }
});
