# Memora Daily Summary + Cloudflare upgrade report

Date: 2026-09-05

## Scope

This package applies the Daily Summary / Cloudflare backend architecture while
keeping the approved SwiftUI frontend frozen.

### Frontend freeze

The corrected package was rebuilt from the approved original frontend, then only
required integration files were layered onto it.

The following files are byte-for-byte unchanged from the approved frontend:

- `Memora/Features/NoteDetail/NoteDetailView.swift`
- `Memora/Features/Settings/SettingsView.swift`
- `Memora/Models/Note.swift`
- `Memora/Services/SearchService.swift`
- `Memora/Services/RelatedNoteService.swift`

`NotebookEngine.swift`, PencilKit files, navigation screens, design-system files,
and all other feature views are also unchanged. The **only** changed file under
`Memora/Features/` is `HomeView.swift`, where the existing **Today's Summary**
block keeps exactly the same visible UI and now reads its text from the persisted
`DailySummary` record instead of concatenating old per-note summary fields.

No redesign, layout/copy change, cosmetic cleanup, or navigation restructuring is
part of this upgrade.

## Swift integration implemented

- Added `DailySummary` as a SwiftData model containing:
  - local calendar day / timezone
  - `contentRevision`
  - `summaryRevision`
  - deterministic source content hash
  - generated/current/stale/generating/failed state
  - last valid structured Daily Summary result
- Registered `DailySummary` in the existing SwiftData container.
- Added `DailySummaryCoordinator` for automatic generation opportunities.
- Preserved the old `AIAnalysisCoordinator` source name only as a compatibility
  alias to `DailySummaryCoordinator`, avoiding changes to frozen views and the
  existing notebook initializer.
- Legacy `enqueue(noteID:)` is now an intentional no-op. Note/OCR/edit activity
  cannot make a network AI request.
- The frozen Note Detail `Try again` path only clears an obsolete local
  per-note failure state; it does not trigger Gemini.
- `NotebookStore` advances the relevant day's local Daily Summary revision when
  recognized note text is created, meaningfully changed, or removed.
- One Daily Summary request collects all meaningful notes created in the target
  local day. A note edited later remains associated with its original day.
- Unchanged content hashes produce no new generation request.
- Failed refreshes retain the previous valid Daily Summary.
- Structured tasks/events may be attached to their valid source note so the
  existing Tasks/Dates data surfaces continue working without per-note AI.
- Existing `AppSettings.periodicSummaries` is retained so `SettingsView` did not
  need to change.
- Existing app lifecycle wiring is retained; it now reaches Daily Summary
  semantics through the compatibility alias. A small non-visual lifecycle hook
  reacts to the existing summaries toggle.
- Background scheduling uses `BGAppRefreshTask`; it is opportunistic and does
  not assume exact suspended execution time.

## Backend implemented

The old always-running Express design is replaced by a module Cloudflare Worker:

```text
GET  /api/v1/health
POST /api/v1/ai/daily-summary
```

The Worker:

- validates payload/schema/date/timezone/content hash
- enforces request byte/note limits before Gemini
- filters notes to the requested local day
- uses bounded per-IP short-window and daily abuse limits
- collapses concurrent duplicate operations by `date + contentHash`
- briefly reuses successful duplicate results in isolate memory
- fails closed when limiter/dedupe state capacity is exhausted
- uses bounded Gemini timeout/retry behavior
- validates Gemini structured JSON before returning it
- logs operational metadata only, not note or summary content
- stores no notebook database/content

The iOS client sends **no persistent device identifier**. This preserves the
approved privacy UI while leaving coarse abuse protection to Cloudflare request
metadata and deterministic operation idempotency.

## Gemini model

The Worker default is:

```text
AI_MODEL=gemini-3.5-flash
```

`GEMINI_API_KEY` remains a Worker secret. No Gemini credential/model identifier
is compiled into Swift. Operators can change `AI_MODEL` without an iOS rebuild.

## Files intentionally left as compatibility surface

Legacy per-note SwiftData fields and DTO/domain types remain because the frozen
frontend can still display old/seeded note-derived data. They are not connected
to an active per-note network endpoint. There is no `/api/v1/ai/analyze-note`
Worker route and no `client.analyze(...)` call site in the app.

## Verification boundaries

See `VALIDATION.md` for exact executed checks and release gates. In particular,
this Linux environment does not justify a claim that an Xcode/iOS build,
Cloudflare deployment, or live Gemini operation succeeded.
