import assert from 'node:assert/strict';
import test from 'node:test';
import { loadConfig } from '../src/config.js';

const base = { GEMINI_API_KEY: 'secret-for-test' };

test('default model is gemini-3.5-flash and remains backend-configurable', () => {
  assert.equal(loadConfig(base).ai.model, 'gemini-3.5-flash');
  assert.equal(loadConfig({ ...base, AI_MODEL: 'future-model' }).ai.model, 'future-model');
});

test('Gemini secret is required for Gemini provider', () => {
  assert.throws(() => loadConfig({}), /GEMINI_API_KEY/);
});

test('numeric safety limits use conservative defaults and accept overrides', () => {
  const defaults = loadConfig(base);
  assert.equal(defaults.ai.maxRetries, 1);
  assert.equal(defaults.limits.maxRequestBytes, 240_000);
  assert.equal(defaults.limits.dailyMaxPerIP, 60);

  const changed = loadConfig({ ...base, AI_MAX_RETRIES: '0', DAILY_SUMMARY_MAX_PER_IP_PER_DAY: '30' });
  assert.equal(changed.ai.maxRetries, 0);
  assert.equal(changed.limits.dailyMaxPerIP, 30);
});
