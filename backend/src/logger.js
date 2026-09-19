//
// logger.js
//
// Minimal logging, with one hard rule: note content never appears in a log.
//
// There is no `logger.debug(text)` and no request-body logging anywhere in
// this service. A note is referred to by nothing at all — not even its id,
// which is a stable identifier for a piece of the user's writing.
//

const LEVELS = { error: 0, warn: 1, info: 2 };

export function createLogger({ level = 'info', sink = console } = {}) {
  const threshold = LEVELS[level] ?? LEVELS.info;

  function emit(name, message) {
    if (LEVELS[name] > threshold) return;
    const line = `${new Date().toISOString()} ${name.toUpperCase()} ${message}`;
    if (name === 'error') sink.error(line);
    else if (name === 'warn') sink.warn(line);
    else sink.info(line);
  }

  return {
    info: (message) => emit('info', message),
    warn: (message) => emit('warn', message),
    error: (message) => emit('error', message)
  };
}
