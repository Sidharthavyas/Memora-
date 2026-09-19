#!/bin/sh
set -eu
export TERM="${TERM:-xterm}"

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

find Memora Tests -type f -name '*.swift' -print | while IFS= read -r file; do
  swiftc -parse "$file" >/dev/null
  printf 'swift parse: %s\n' "$file"
done
swift_count=$(find Memora Tests -type f -name '*.swift' | wc -l | tr -d ' ')
printf 'Swift parser validation passed: %s files\n' "$swift_count"

find backend/src backend/test -type f -name '*.js' -print | while IFS= read -r file; do
  node --check "$file" >/dev/null
  printf 'node syntax: %s\n' "$file"
done
printf 'Node syntax validation passed.\n'

# These tests intentionally use only Node built-ins so they remain executable
# even in a source-audit environment where npm registry access is unavailable.
node --test backend/test/config.test.js backend/test/dedupe.test.js backend/test/rateLimit.test.js backend/test/logger.test.js

if command -v plutil >/dev/null 2>&1; then
  plutil -lint Memora.xcodeproj/project.pbxproj >/dev/null
  plutil -lint Config/Memora.entitlements >/dev/null
  plutil -lint Memora/Resources/PrivacyInfo.xcprivacy >/dev/null
  printf 'plist validation passed.\n'
else
  printf 'plutil unavailable; plist validation skipped.\n'
fi

python3 - <<'PY'
import json
import struct
from pathlib import Path

root = Path('.')
json_files = [p for p in root.rglob('*.json') if 'node_modules' not in p.parts]
for path in json_files:
    json.loads(path.read_text())
print(f'JSON validation passed: {len(json_files)} files')

icon = Path('Memora/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png')
data = icon.read_bytes()
if data[:8] != b'\x89PNG\r\n\x1a\n':
    raise SystemExit('App icon is not a PNG')
length = struct.unpack('>I', data[8:12])[0]
if data[12:16] != b'IHDR' or length < 13:
    raise SystemExit('App icon has invalid IHDR')
width, height, bit_depth, color_type = struct.unpack('>IIBB', data[16:26])
if (width, height) != (1024, 1024):
    raise SystemExit(f'App icon must be 1024x1024, got {width}x{height}')
# PNG colour types 4 and 6 carry an alpha channel. App Store icons must be opaque.
if color_type in (4, 6):
    raise SystemExit(f'App icon PNG contains an alpha channel (color type {color_type})')
print(f'App icon validation passed: {width}x{height}, opaque PNG color type {color_type}')
PY

if grep -RIE --include='*.swift' 'WKWebView|UIWebView|WebView' Memora Tests >/dev/null 2>&1; then
  printf 'ERROR: WebView implementation found in native client.\n' >&2
  exit 1
fi
printf 'Native-client WebView scan passed.\n'

if grep -RIE --include='*.swift' 'GEMINI_API_KEY|gemini-[0-9]|generativelanguage\.googleapis\.com' Memora Tests >/dev/null 2>&1; then
  printf 'ERROR: provider-specific AI configuration leaked into Swift source/tests.\n' >&2
  exit 1
fi
printf 'Swift provider-isolation scan passed.\n'
