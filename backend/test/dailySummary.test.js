import assert from 'node:assert/strict';
import test from 'node:test';
import { ProviderError } from '../src/providers/errors.js';
import {
  callWorker,
  memoryLogger,
  note,
  recordingProvider,
  summaryResult,
  testEnv,
  validBody,
  workerWith
} from './helpers.js';

test('five notes create one combined provider operation', async () => {
  const provider = recordingProvider();
  const { worker } = workerWith(provider);
  const notes = Array.from({ length: 5 }, (_, i) => note({ text: `Note ${i + 1}` }));
  const response = await callWorker(worker, { body: await validBody({ notes }) });

  assert.equal(response.status, 200);
  assert.equal(provider.calls.length, 1);
  assert.equal(provider.calls[0].notes.length, 5);
});

test('notes outside the requested local day are excluded before Gemini', async () => {
  const provider = recordingProvider();
  const { worker } = workerWith(provider);
  const body = await validBody({
    notes: [
      note({ timestamp: '2026-09-05T09:00:00.000Z', text: 'Today' }),
      note({ timestamp: '2026-09-03T09:00:00.000Z', text: 'Another day' })
    ]
  });
  const response = await callWorker(worker, { body });

  assert.equal(response.status, 200);
  assert.equal(provider.calls.length, 1);
  assert.deepEqual(provider.calls[0].notes.map((item) => item.text), ['Today']);
});

test('same content hash is idempotent and does not call Gemini twice', async () => {
  const provider = recordingProvider();
  const { worker } = workerWith(provider);
  const body = await validBody({ notes: [note({ text: 'Unchanged' })] });

  const first = await callWorker(worker, { body });
  const second = await callWorker(worker, { body });

  assert.equal(first.status, 200);
  assert.equal(second.status, 200);
  assert.equal(provider.calls.length, 1);
  assert.deepEqual(await first.json(), await second.json());
});

test('concurrent duplicate requests collapse to one Gemini call', async () => {
  const provider = recordingProvider({ delayMs: 20 });
  const { worker } = workerWith(provider);
  const body = await validBody({ notes: [note({ text: 'One operation' })] });

  const responses = await Promise.all(Array.from({ length: 5 }, () => callWorker(worker, { body })));
  assert.ok(responses.every((response) => response.status === 200));
  assert.equal(provider.calls.length, 1);
});

test('100 identical client retries cannot become 100 Gemini calls', async () => {
  const provider = recordingProvider({ delayMs: 5 });
  const { worker } = workerWith(provider);
  const body = await validBody({ notes: [note({ text: 'Revision 100, one daily operation' })] });
  const env = testEnv({ RATE_LIMIT_MAX_REQUESTS: '200' });

  const responses = await Promise.all(
    Array.from({ length: 100 }, () => callWorker(worker, { body, env }))
  );
  assert.ok(responses.every((response) => response.status === 200));
  assert.equal(provider.calls.length, 1);
});

test('changed content permits a new operation but remains daily-budget bounded', async () => {
  const provider = recordingProvider();
  const { worker } = workerWith(provider);
  const env = testEnv({ DAILY_SUMMARY_MAX_PER_IP_PER_DAY: '2' });

  for (let revision = 1; revision <= 3; revision += 1) {
    const body = await validBody({ notes: [note({ text: `revision ${revision}` })], revision });
    const response = await callWorker(worker, { body, env });
    assert.equal(response.status, revision <= 2 ? 200 : 429);
  }
  assert.equal(provider.calls.length, 2);
});

test('content hash mismatch is rejected before provider work', async () => {
  const provider = recordingProvider();
  const { worker } = workerWith(provider);
  const body = await validBody();
  body.notes[0].text = 'tampered after hashing';

  const response = await callWorker(worker, { body });
  assert.equal(response.status, 400);
  assert.equal((await response.json()).error.code, 'content_hash_mismatch');
  assert.equal(provider.calls.length, 0);
});

test('payload limit is enforced before provider work', async () => {
  const provider = recordingProvider();
  const { worker } = workerWith(provider);
  const body = await validBody({ notes: [note({ text: 'x'.repeat(5000) })] });
  const response = await callWorker(worker, {
    body,
    env: testEnv({ MAX_DAILY_SUMMARY_BYTES: '1000' })
  });
  assert.equal(response.status, 413);
  assert.equal(provider.calls.length, 0);
});

test('health endpoint works without a Gemini secret', async () => {
  const provider = recordingProvider();
  const { worker } = workerWith(provider);
  const response = await callWorker(worker, {
    path: '/api/v1/health',
    method: 'GET',
    env: {}
  });
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { status: 'ok' });
  assert.equal(provider.calls.length, 0);
});

test('provider 429 and timeout are returned as stable bounded errors', async () => {
  for (const error of [
    new ProviderError('rate_limited', 'upstream detail', { status: 429, retryAfter: 11 }),
    new ProviderError('timeout', 'upstream detail', { status: 504 })
  ]) {
    const provider = recordingProvider({ error });
    const { worker } = workerWith(provider);
    const response = await callWorker(worker, { body: await validBody() });
    const payload = await response.json();
    assert.equal(payload.error.code, error.code);
    assert.equal(response.status, error.status);
    assert.equal(provider.calls.length, 1);
  }
});

test('Worker logs operational metadata but never note or summary content', async () => {
  const secretNote = 'PRIVATE-NOTE-CONTENT-DO-NOT-LOG';
  const secretSummary = 'PRIVATE-SUMMARY-CONTENT-DO-NOT-LOG';
  const logger = memoryLogger();
  const provider = recordingProvider({ result: summaryResult({ summary: secretSummary }) });
  const { worker } = workerWith(provider, { logger });
  const response = await callWorker(worker, {
    body: await validBody({ notes: [note({ text: secretNote })] })
  });
  assert.equal(response.status, 200);

  const logs = logger.lines.join('\n');
  assert.equal(logs.includes(secretNote), false);
  assert.equal(logs.includes(secretSummary), false);
  assert.match(logs, /daily_summary ok/);
});

test('a title the model gave a note reaches the client', async () => {
  // The name a note is shown under in Recent Notes rides along with the day's
  // summary rather than costing a second request per note.
  const entry = note({ text: '12 Sept 10am meeting with OS' });
  const provider = recordingProvider({
    result: summaryResult({
      note_titles: [{ note_id: entry.noteId, title: 'Meeting with OS' }]
    })
  });
  const { worker } = workerWith(provider);
  const response = await callWorker(worker, { body: await validBody({ notes: [entry] }) });

  assert.equal(response.status, 200);
  const body = await response.json();
  assert.deepEqual(body.note_titles, [{ note_id: entry.noteId, title: 'Meeting with OS' }]);
});

test('a response with no titles still answers with the field', async () => {
  // The client decodes a missing field as "no titles", but an older worker
  // answering a newer app should not be the thing that proves it.
  const provider = recordingProvider();
  const { worker } = workerWith(provider);
  const response = await callWorker(worker, { body: await validBody({ notes: [note()] }) });

  const body = await response.json();
  assert.deepEqual(body.note_titles, []);
});
