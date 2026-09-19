import assert from 'node:assert/strict';
import test from 'node:test';
import { createLogger } from '../src/logger.js';

test('logger emits only the message it is explicitly given', () => {
  const output = [];
  const logger = createLogger({
    sink: {
      info: (line) => output.push(line),
      warn: (line) => output.push(line),
      error: (line) => output.push(line)
    }
  });
  logger.info('daily_summary ok notes=5 bytes=1200 ms=42');
  assert.equal(output.length, 1);
  assert.match(output[0], /daily_summary ok/);
  assert.equal(output[0].includes('handwriting'), false);
});
