//
// config.js
//
// Cloudflare Worker configuration. Secrets and provider/model selection live
// only in Worker environment bindings; iOS never sees them.
//

function required(env, name) {
  const value = env?.[name];
  if (value === undefined || String(value).trim() === '') {
    throw new Error(`Missing required environment binding ${name}. See .dev.vars.example.`);
  }
  return String(value).trim();
}

function optional(env, name, fallback) {
  const value = env?.[name];
  return value === undefined || String(value).trim() === '' ? fallback : String(value).trim();
}

function positiveInteger(env, name, fallback) {
  const value = Number.parseInt(optional(env, name, String(fallback)), 10);
  return Number.isFinite(value) && value > 0 ? value : fallback;
}

function nonNegativeInteger(env, name, fallback) {
  const value = Number.parseInt(optional(env, name, String(fallback)), 10);
  return Number.isFinite(value) && value >= 0 ? value : fallback;
}

function list(env, name, fallback) {
  return optional(env, name, fallback)
    .split(',')
    .map((entry) => entry.trim())
    .filter(Boolean);
}

/// Models to try when the primary one is rate-limited or unavailable, in
/// order. Capped with the primary at `maxChainLength` (three) by the provider
/// factory, so this list cannot quietly grow into three separate quotas.
///
/// Model ids are configuration, not code: an operator swaps them without an
/// iOS build and without a Worker deploy if they are set as secrets.
function fallbackChain(env) {
  const groqKey = optional(env, 'GROQ_API_KEY', '');
  if (!groqKey) return [];
  return list(env, 'GROQ_MODELS', 'llama-3.3-70b-versatile,openai/gpt-oss-120b').map((model) => ({
    provider: 'groq',
    model,
    apiKey: groqKey
  }));
}

export function loadConfig(env = {}) {
  const provider = optional(env, 'AI_PROVIDER', 'gemini');

  return {
    ai: {
      provider,
      // User-requested GA default. Operators can change this without an iOS build.
      model: optional(env, 'AI_MODEL', 'gemini-3.5-flash'),
      apiKey:
        provider === 'gemini'
          ? required(env, 'GEMINI_API_KEY')
          : optional(env, 'AI_API_KEY', ''),
      fallbacks: fallbackChain(env),
      timeoutMs: positiveInteger(env, 'AI_TIMEOUT_MS', 20_000),
      maxRetries: nonNegativeInteger(env, 'AI_MAX_RETRIES', 1),
      maxOutputTokens: positiveInteger(env, 'AI_MAX_OUTPUT_TOKENS', 2_048)
    },

    limits: {
      // Hard Worker request cap for recognized daily text. Oversize requests are
      // rejected before any model call; the notebook remains local and intact.
      maxRequestBytes: positiveInteger(env, 'MAX_DAILY_SUMMARY_BYTES', 240_000),
      maxNotes: positiveInteger(env, 'MAX_DAILY_SUMMARY_NOTES', 300),
      requestWindowMs: positiveInteger(env, 'RATE_LIMIT_WINDOW_MS', 60_000),
      requestMaxPerWindow: positiveInteger(env, 'RATE_LIMIT_MAX_REQUESTS', 8),
      dailyMaxPerIP: positiveInteger(env, 'DAILY_SUMMARY_MAX_PER_IP_PER_DAY', 60),
      maxLimiterEntries: positiveInteger(env, 'RATE_LIMIT_MAX_ENTRIES', 2_000),
      dedupeTtlMs: positiveInteger(env, 'DEDUPE_RESULT_TTL_MS', 15 * 60_000),
      maxDedupeEntries: positiveInteger(env, 'DEDUPE_MAX_ENTRIES', 500)
    }
  };
}
