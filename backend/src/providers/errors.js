//
// providers/errors.js
//
// One error type for everything a provider can do wrong.
//

export class ProviderError extends Error {
  /**
   * @param {string} code    Stable machine-readable code. Sent to the client.
   * @param {string} message Operator-facing message. NOT sent to the client.
   * @param {{status?: number, retryAfter?: number, upstreamStatus?: number}} [meta]
   */
  constructor(code, message, meta = {}) {
    super(message);
    this.name = 'ProviderError';
    this.code = code;
    this.status = meta.status ?? 502;
    this.retryAfter = meta.retryAfter;
    this.upstreamStatus = meta.upstreamStatus;
  }
}
