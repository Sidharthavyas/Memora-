//
// providers/index.js
//
// Provider registry and the fallback chain. The iOS app never sees any of
// this: it asks Memora for a summary, not for a model.
//
// Why a chain
// -----------
// The primary model runs on a free quota. Without a fallback, hitting that
// quota means the reader gets no summary for the rest of the day — the
// feature simply stops working, and nothing in the app can fix it. So the
// Worker keeps a short ordered list of models and moves down it when a model
// says no.
//
// Three rules keep that from becoming a way to spend three quotas at once:
//
//   1. The list is capped at three models, total.
//   2. A model that reports a rate limit is put in a cool-down for the
//      Retry-After it gave us and skipped entirely until then, so the next
//      request does not spend another call learning the same thing.
//   3. Falling over only happens for failures another model could plausibly
//      answer. A refusal on content is not one of them: if a model declines
//      to summarise something, that answer is respected rather than shopped
//      around to a second provider.
//

import { createGeminiProvider } from './gemini.js';
import { createGroqProvider } from './groq.js';
import { ProviderError } from './errors.js';

const factories = {
  gemini: createGeminiProvider,
  groq: createGroqProvider
};

/// The most models the Worker will ever try for one summary.
export const maxChainLength = 3;

/// Failures where a different model is worth asking.
const failoverCodes = new Set([
  'rate_limited',
  'model_unavailable',
  'provider_error',
  'provider_unauthorized',
  'timeout',
  'malformed_response'
]);

export function createProvider(aiConfig, { fetchImpl, now = () => Date.now() } = {}) {
  const links = buildLinks(aiConfig, fetchImpl);
  if (links.length === 0) {
    throw new Error(
      `Unknown AI_PROVIDER "${aiConfig.provider}". Available: ${Object.keys(factories).join(', ')}.`
    );
  }
  if (links.length === 1) return links[0];
  return createChain(links, { now });
}

function buildLinks(aiConfig, fetchImpl) {
  const wanted = [
    { provider: aiConfig.provider, model: aiConfig.model, apiKey: aiConfig.apiKey },
    ...(aiConfig.fallbacks ?? [])
  ].slice(0, maxChainLength);

  const links = [];
  for (const candidate of wanted) {
    const factory = factories[candidate.provider];
    // A fallback with no key configured is simply absent, not a failure: an
    // operator who has not set GROQ_API_KEY gets the primary model alone.
    if (!factory || !candidate.apiKey || !candidate.model) continue;
    links.push(
      factory({
        model: candidate.model,
        apiKey: candidate.apiKey,
        timeoutMs: aiConfig.timeoutMs,
        maxRetries: aiConfig.maxRetries,
        maxOutputTokens: aiConfig.maxOutputTokens,
        ...(fetchImpl ? { fetchImpl } : {})
      })
    );
  }
  return links;
}

/// One provider that happens to be several, tried in order.
export function createChain(links, { now = () => Date.now() } = {}) {
  /// Per-isolate, keyed by "provider:model". Ephemeral by design: a cool-down
  /// is an optimisation, never a source of truth, and it must not outlive the
  /// isolate that learned it.
  const coolUntil = new Map();

  function key(link) {
    return `${link.name}:${link.model}`;
  }

  function isCooling(link) {
    const until = coolUntil.get(key(link));
    if (until === undefined) return false;
    if (until <= now()) {
      coolUntil.delete(key(link));
      return false;
    }
    return true;
  }

  function startCooldown(link, seconds) {
    const bounded = Math.min(Math.max(Number(seconds) || 30, 1), 60 * 60);
    coolUntil.set(key(link), now() + bounded * 1_000);
  }

  return {
    name: 'chain',
    model: links.map((link) => `${link.name}:${link.model}`).join(' > '),

    /// Which model answered last, for operator logging. Never sent to a client.
    lastModel: null,

    async summarizeDay(dailyRequest) {
      // Prefer models that are not already known to be rate-limited, but
      // never refuse to try: if every model is cooling down, the least-cool
      // one is still better than a guaranteed failure.
      const ready = links.filter((link) => !isCooling(link));
      const order = ready.length > 0 ? ready : links;

      let lastError;
      for (let index = 0; index < order.length; index += 1) {
        const link = order[index];
        try {
          const result = await link.summarizeDay(dailyRequest);
          this.lastModel = key(link);
          return result;
        } catch (error) {
          lastError = error;
          if (error instanceof ProviderError && error.code === 'rate_limited') {
            startCooldown(link, error.retryAfter);
          }
          const canFailOver =
            error instanceof ProviderError &&
            failoverCodes.has(error.code) &&
            index < order.length - 1;
          if (!canFailOver) throw error;
        }
      }

      throw lastError ?? new ProviderError('provider_error', 'Every model failed.', { status: 502 });
    }
  };
}

export { ProviderError } from './errors.js';
