#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
failed=0

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  failed=1
}

prod_line=$(grep '^MemoraAPIBaseURL[[:space:]]*=' Config/Prod.xcconfig || true)
case "$prod_line" in
  *memora.example*|'') fail 'Configure the real HTTPS production MemoraAPIBaseURL in Config/Prod.xcconfig.' ;;
  *https:*) : ;;
  *) fail 'Production MemoraAPIBaseURL must use HTTPS.' ;;
esac

if [ -f .env ] || [ -f backend/.env ] || [ -f backend/.dev.vars ]; then
  fail 'A real .env/.dev.vars secret file is present in the source tree. Keep deployment secrets outside the archive/repository.'
fi

for forbidden in DerivedData .build node_modules __pycache__; do
  if find . -type d -name "$forbidden" -print -quit | grep -q .; then
    fail "Generated/private directory found: $forbidden"
  fi
done

if grep -RIE --exclude='*.md' --exclude='.env.example' --exclude-dir='.git' --exclude-dir='node_modules' \
  'AIza[0-9A-Za-z_-]{20,}' . >/dev/null 2>&1; then
  fail 'A string resembling a Google API key exists in source files.'
fi

if grep -RIE --include='*.swift' 'GEMINI_API_KEY|gemini-[0-9]|generativelanguage\.googleapis\.com' Memora Tests >/dev/null 2>&1; then
  fail 'Provider-specific Gemini configuration leaked into Swift source/tests.'
fi


if grep -RIE --exclude-dir='.git' --exclude-dir='node_modules' 'gemini-3\.1' backend .env.example >/dev/null 2>&1; then
  fail 'Obsolete Gemini 3.1 model configuration is still present. Use gemini-3.5-flash.'
fi

if ! grep -q '"AI_MODEL"[[:space:]]*:[[:space:]]*"gemini-3.5-flash"' backend/wrangler.jsonc; then
  fail 'Cloudflare Worker AI_MODEL must default to gemini-3.5-flash.'
fi

if ! grep -q '^ICLOUD_CONTAINER_IDENTIFIER[[:space:]]*=[[:space:]]*iCloud\.' Config/Base.xcconfig; then
  fail 'An iCloud container identifier is not configured in Config/Base.xcconfig.'
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi

printf 'Release source preflight passed.\n'
printf 'Reminder: Xcode signing, CloudKit container ownership, backend deployment, TestFlight, and real-device tests are separate release gates.\n'
