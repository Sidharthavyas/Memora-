# Validation record

Validation environment: Linux container, 2026-09-05. macOS/Xcode/iOS SDK,
Apple signing, Cloudflare deployment credentials, a Gemini credential, and real
iPad hardware were not available.

## Executed successfully

### Frozen frontend verification

Compared the corrected package directly with the approved original frontend.

Byte-for-byte unchanged:

- `Memora/Features/NoteDetail/NoteDetailView.swift`
- `Memora/Features/Settings/SettingsView.swift`
- `Memora/Models/Note.swift`
- `Memora/Services/SearchService.swift`
- `Memora/Services/RelatedNoteService.swift`

Across `Memora/Features/`, `Memora/DesignSystem/`, and `Memora/PencilKit/`, the
only changed feature/UI file is `Memora/Features/Home/HomeView.swift`. Its diff is
limited to a `DailySummary` SwiftData query and the implementation of the private
`todaysSummary` data source. Existing visible strings, branches, layout, spacing,
typography and navigation remain unchanged.

`NotebookEngine.swift` is byte-for-byte original. Its legacy per-note
`intelligence.enqueue(noteID:)` call remains for source compatibility, but that
method is an explicit no-op in `DailySummaryCoordinator`; source scans show the
only active `generateDailySummary` network call is inside the coordinator's
Daily Summary generation path.

### Swift source

- `swiftc -parse` passed for **77 Swift files**:
  - 70 app source files
  - 7 XCTest source files
- XCTest source currently declares **110 test methods**.
- Added Daily Summary request/hash/response/store regression coverage while
  retaining the original frontend/notebook tests.
- Native-client WebView scan passed.
- Provider-isolation scan passed: versioned Gemini model identifiers, provider
  API endpoint and Gemini key are not present in Swift source/tests.

Important: `swiftc -parse` checks syntax only. It is not an Xcode/iOS SDK compile
or SwiftData runtime migration test.

### Cloudflare Worker source

- `node --check` passed for all **16** Worker/test JavaScript files.
- Dependency-free safety subset: **9 passed, 0 failed**.
  - default `gemini-3.5-flash` and backend configurability
  - required Gemini secret behavior
  - numeric limits
  - duplicate in-flight/completed reuse
  - failed-operation non-caching
  - fail-closed dedupe capacity
  - metadata-only logger
  - fixed-window rate limiter
  - fail-closed limiter capacity
- Backend test source declares **26 tests** total.

A full `npm test` was attempted. The dependency-free files ran, but the Zod-based
Daily Summary/provider files could not load because `zod` is not installed.
`npm install --ignore-scripts --no-audit --no-fund` was then attempted and timed
out in this environment. No `node_modules` or partial lockfile is included in the
package.

Run on a networked development/CI machine:

```bash
cd backend
npm install
npm test
```

### Security / architecture scans

Verified:

- active Swift network API is only `/api/v1/ai/daily-summary`
- no active `/api/v1/ai/analyze-note` route/call site exists
- no `X-Memora-Device-ID` header or persistent backend device ID exists
- Worker duplicate key is `date + contentHash`
- short-window/daily Worker limits are IP-based
- Worker default model is `gemini-3.5-flash`
- no `gemini-3.1*` model configuration remains in backend/runtime config
- no Gemini API key exists in Swift/config shipped to iOS
- no Express server entrypoint remains
- note/summary text is not included in Worker operational log messages

`./Scripts/validate_source.sh` completed successfully.

`./Scripts/release_preflight.sh` was executed and stopped on exactly the intended
production deployment gate:

```text
ERROR: Configure the real HTTPS production MemoraAPIBaseURL in Config/Prod.xcconfig.
```

That placeholder is intentionally not replaced without the user's deployed
Worker hostname.

## Expected behavior represented in code/tests

- note/OCR/edit events update local state only and do not call Gemini
- five notes normally become one combined Daily Summary operation
- 100 repeated identical Worker requests collapse to one provider operation
  in the included full Worker test source
- notes outside the requested local day are excluded
- same content hash does not regenerate
- later edits mark the relevant original day stale
- failed refresh keeps the previous valid summary
- Worker request/retry/size/rate/dedupe controls are bounded
- no exact-time or fixed four-hour AI loop is used
- offline notebook/PencilKit/SwiftData work is not blocked by AI availability

## REQUIRES MAC/XCODE

- Build all configurations with the target Xcode/iPadOS SDK.
- Run the full XCTest target.
- Verify generated Info.plist array typing for Background Tasks.
- Exercise SwiftData migration from an existing store containing legacy
  per-note AI fields to the added `DailySummary` model.

## REQUIRES CLOUDFLARE CREDENTIALS

- Set the real production Worker URL.
- Configure `GEMINI_API_KEY` with Wrangler secrets.
- Run `wrangler deploy` and verify production routes/multi-isolate behavior.

## REQUIRES GEMINI CREDENTIALS

- Execute a live `gemini-3.5-flash` Daily Summary request.
- Verify quota, billing, 429, timeout and structured-output behavior against the
  actual Google account/project.

## REQUIRES REAL DEVICE TESTING

- Apple Pencil latency/palm rejection/hover/Double Tap/Squeeze/barrel roll.
- Real iPadOS background refresh opportunities.
- Offline-to-online Daily Summary recovery.
- Long notebook persistence/relaunch and EventKit/notification behavior.

## Build-validation statement

**Static/source validation completed. Xcode compilation, Cloudflare deployment,
and live Gemini calls are not claimed.**
