# Memora

**The notebook that remembers.**

Memora is an iPad-first native handwriting notebook. The approved HTML in the
project brief is the visual source of truth; this implementation reproduces that
paper-first / Liquid-Glass interface with native SwiftUI and UIKit rather than a
WebView. The notebook itself is always primary. OCR and intelligence are
background, derivative services and never replace the original PencilKit ink.

## Technology

- SwiftUI for application/screen UI
- `PKCanvasView` / PencilKit for handwriting
- UIKit only where the native control is required (`PKCanvasView`, `UITextView`,
  share sheet, low-level Pencil/scroll coordination)
- Vision for on-device handwriting recognition
- SwiftData for local persistence, with optional SwiftData/CloudKit sync
- EventKit for Calendar and Reminders after explicit user confirmation
- UserNotifications for local reminder notifications
- Network + structured concurrency for non-blocking AI orchestration
- Cloudflare Worker that owns the AI provider, model and credential

There is no `WKWebView`, React Native, Flutter or JavaScript frontend.

---

## Requirements

| Requirement | Version / note |
|---|---|
| macOS | A version supported by your chosen Xcode 26 release |
| Xcode | **26 or later** for App Store submission in 2026; Xcode 26.6 is the recommended current stable baseline |
| iOS/iPadOS deployment target | 18.0 |
| Primary hardware | iPad, especially 11-inch landscape; Apple Pencil recommended |
| Secondary hardware | iPhone, including compact/narrow layouts |
| Backend runtime | Cloudflare Workers; Node.js 20+ is used only for local Wrangler/tests |

The app supports iOS 18 while using native Liquid Glass APIs on iOS 26+ when
available. Earlier systems use the approved fallback material treatment instead
of pretending unsupported APIs exist.

---

## Project layout

```text
frontend/
├── Memora.xcodeproj/
├── Config/
│   ├── Base.xcconfig
│   ├── Dev.xcconfig
│   ├── Staging.xcconfig
│   ├── Prod.xcconfig
│   └── Memora.entitlements
├── Memora/
│   ├── App/
│   ├── Core/
│   ├── DesignSystem/
│   ├── Models/
│   ├── Persistence/
│   ├── PencilKit/
│   ├── OCR/
│   ├── AI/
│   ├── Services/
│   ├── Navigation/
│   ├── Features/
│   ├── Utilities/
│   └── Resources/
├── Tests/
├── backend/
├── Scripts/
├── .env.example
├── README.md
├── UPGRADE_REPORT.md
└── VALIDATION.md
```

---

## Native notebook architecture

### Effectively infinite notebook

The HTML prototype's fixed paper ratio is **not** used. Memora represents one
continuous notebook as ordered persistent segments. The viewport only mounts a
small live window around the current scroll position. As the user approaches the
end, additional segments are appended while existing segment IDs, indices and
coordinate ranges remain stable.

This provides the experience of one continuous notebook without allocating an
absurdly large canvas.

### Stable locations

A note location contains a stable notebook document ID, segment ID and offset /
bounds within that segment. Search, Home, Timeline and Calendar carry the real
note UUID into Note Detail. `Go to this note` resolves the stored location back
through the current segment order; it does not navigate by title and does not
simply open the notebook at the top.

`Continue Writing` persists the actual most recent Pencil/shape interaction Y
coordinate. Lifecycle/virtualization saves use drawing bounds only as a fallback.
That location survives normal document growth and app restart.

### Scrollbar

The custom floating scrollbar controls the real notebook scroll position. Its
mapping uses stable document coordinates, adapts to appended segments and eases
thumb-size/position changes as the document grows instead of resetting the
thumb.

### Ink safety and autosave

- Original `PKDrawing` is the source of truth.
- Off-screen drawings are lazily decoded.
- A segment is not editable until its persisted drawing has been installed,
  preventing a fast Pencil stroke from racing an older disk snapshot.
- Dirty drawings are serialized away from the main interaction path.
- SwiftData save acknowledgement controls whether a segment is marked clean.
- A failed persistent-store write keeps the live drawing dirty and schedules a
  slower retry rather than silently discarding the unsaved state or hammering
  the store continuously.
- Background/scene lifecycle changes force a flush attempt.

---

## Writing tools and Apple Pencil

The native toolbar includes Pen, Pencil, Fountain Pen, Marker, Watercolor,
Highlighter, Eraser, Lasso, Ruler, Type and Shapes, plus ink colors, widths,
undo and redo.

- Type mode uses a real virtualized `UITextView`; text and formatting persist in
  notebook segments and participate in native undo/redo.
- Shapes supports line, rectangle, ellipse and arrow gestures and commits the
  result as PencilKit strokes, so shapes persist/export with the drawing.
- Pencil-only drawing, hover, Double Tap and Squeeze preferences are wired to
  actual interaction handling.
- Chisel-style tools opt into PencilKit content capable of barrel-roll behavior
  on supported Pencil/iPad combinations; incompatible hardware safely falls
  back.
- Haptics are restrained and reserved for meaningful tool/context actions.

Real Pencil latency, palm rejection, hover, squeeze and barrel-roll behavior
must still be signed off on compatible physical hardware before release.

---

## OCR and Daily Summary architecture

Memora is not a chat wrapper. During writing the pipeline remains completely
local:

```text
PencilKit / typed text
        ↓
Vision OCR (where applicable)
        ↓
SwiftData notes + local content revision
```

A stroke change, OCR completion, note save, edit, app open or note open does
**not** call Gemini. Each meaningful local change only advances the relevant
calendar day's `contentRevision` and marks that day's persisted `DailySummary`
stale.

At a Daily Summary opportunity (foreground activation around the evening,
next activation, connectivity recovery, or an opportunistic `BGAppRefreshTask`),
Memora collects all meaningful notes for the requested local day and creates one
request:

```text
all notes for local day
        ↓
ONE DailySummaryRequest + deterministic content hash
        ↓ HTTPS
Cloudflare Worker
        ↓
Gemini
        ↓
validated structured Daily Summary
        ↓
SwiftData
```

There is no fixed four-hour model loop and no per-note Gemini call. If five
notes were written, the normal outcome is one combined operation. If the user
writes again after a successful summary, the old result remains visible but the
record becomes stale; it can be refreshed at the next appropriate Daily Summary
opportunity. An unchanged content hash produces no new model operation.

The iOS state records the day, source hash, `contentRevision`, `summaryRevision`,
`generatedAt`, current/stale/generating/failed state and the last valid result.
Offline writing, PencilKit, OCR, search and SwiftData continue to work when the
Worker or Gemini is unavailable.

The only **new cloud-generated** AI result in this release is **Today's Summary**. The frozen Note Detail UI and legacy per-note SwiftData fields remain for compatibility with existing/seeded data, but the current network path never generates a per-note summary. There is no selected-notes summarize action, Ask AI or chat screen.

---

## Cloudflare Worker backend

The backend is a module-format Cloudflare Worker, not an always-running Express
server. It exposes:

```text
GET  /api/v1/health
POST /api/v1/ai/daily-summary
```

The Worker is a secure, stateless Gemini gateway. It is not notebook storage,
OCR storage or a second database. It validates request size/schema/content hash,
filters notes to the requested date/time zone, enforces bounded per-IP
and per-day request controls, collapses concurrent duplicates, briefly reuses
successful results in isolate memory, bounds Gemini retries/timeouts, validates
the structured response and emits metadata-only logs. It never intentionally
logs handwriting/OCR text or Daily Summary content.

The configured default model is **`gemini-3.5-flash`**. The model and API key
exist only in Worker configuration/secrets; iOS contains neither. Change
`AI_MODEL` in the Worker configuration and redeploy to change models without an
iOS rebuild.

### Model fallback chain

A free provider tier has a real quota, and hitting it would otherwise mean no
summary for the rest of the day. So the Worker keeps a short ordered list of
models and moves down it when a model says no:

```text
gemini-3.5-flash  →  llama-3.3-70b-versatile (Groq)  →  openai/gpt-oss-120b (Groq)
```

Three rules keep that from turning into three quotas spent at once:

1. **The chain is capped at three models**, including the primary one
   (`maxChainLength` in `src/providers/index.js`). `GROQ_MODELS` may therefore
   name at most two.
2. **A rate-limited model is put in a cool-down** for the `Retry-After` it
   returned and skipped entirely until then, so the next request does not spend
   another call learning the same thing. The cool-down is per-isolate and
   ephemeral by design — an optimisation, never a source of truth.
3. **Fall-over only happens for failures another model could answer**: rate
   limits, an unavailable model, a transient provider error, a timeout, a
   malformed answer. A refusal on *content* is respected rather than shopped
   around to a second provider.

The fallback is entirely opt-in: with no `GROQ_API_KEY` set, the Worker uses the
primary model alone and the chain does not exist. Set the key to enable it:

```bash
# local
echo 'GROQ_API_KEY=...' >> backend/.dev.vars
# deployed
npx wrangler secret put GROQ_API_KEY
```

Groq's model ids change as models are added and decommissioned. They are
configuration rather than code precisely so they can be corrected without a
deploy of Swift — check the current list at
<https://console.groq.com/docs/models> and set `GROQ_MODELS` accordingly. The
operator log line for a successful summary names the model that answered
(`model=groq:llama-3.3-70b-versatile`), which is how you notice the primary
quota is exhausted.

### Local development

```bash
cd backend
npm install
cp .dev.vars.example .dev.vars
# edit .dev.vars and set GEMINI_API_KEY (and optionally GROQ_API_KEY)
npm run dev
```

Wrangler serves the Worker locally (normally on `http://127.0.0.1:8787`). Check:

```bash
curl http://127.0.0.1:8787/api/v1/health
# {"status":"ok"}
```

`backend/wrangler.jsonc` is the Worker configuration source of truth. It declares
`GEMINI_API_KEY` as a required secret and sets the non-secret defaults including:

| Binding | Default | Purpose |
|---|---:|---|
| `AI_PROVIDER` | `gemini` | Provider implementation |
| `AI_MODEL` | `gemini-3.5-flash` | Backend-only model selector |
| `AI_TIMEOUT_MS` | `45000` | Hard upstream timeout per attempt |
| `AI_MAX_RETRIES` | `1` | Maximum transient retry count |
| `AI_MAX_OUTPUT_TOKENS` | `8192` | Output cap — a thinking model spends this budget on thoughts as well as on the answer, and 2048 truncated every response |
| `GROQ_MODELS` | `llama-3.3-70b-versatile,openai/gpt-oss-120b` | Fallback models, in order. Only used when `GROQ_API_KEY` is set |
| `MAX_DAILY_SUMMARY_BYTES` | `240000` | Request-size ceiling before Gemini |
| `MAX_DAILY_SUMMARY_NOTES` | `300` | Notes per daily request ceiling |
| `RATE_LIMIT_MAX_REQUESTS` | `8` | Short-window request limit |
| `DAILY_SUMMARY_MAX_PER_IP_PER_DAY` | `60` | New content revisions allowed per source IP/day |

For deployment, authenticate Wrangler, provision the secret, then deploy:

```bash
cd backend
npx wrangler secret put GEMINI_API_KEY
npm run deploy
```

Do not commit `.dev.vars`, and do not add any provider key to Swift source,
xcconfig files or Info.plist.

### iOS backend URL

Development defaults to `http://127.0.0.1:8787`. On a physical iPad using a
local Worker, set the debug `MemoraAPIBaseURL` override to the Mac's reachable
LAN address. Staging and production point at the deployed Worker,
`https://memora-api.memora-worker.workers.dev`.

`Config/LocalOverrides.xcconfig` is the place for that override, and for
anything else specific to one machine — signing team, personal bundle
identifier. It is git-ignored, and each of `Dev`/`Staging`/`Prod.xcconfig`
pulls it in last with `#include?`, so its values win and the project still
builds when the file is absent.

## Running on a physical iPhone or iPad

```bash
Scripts/run_device.sh
```

The script resolves the signing team from the Apple Development certificate in
the login keychain, finds the attached device, rewrites `MemoraAPIBaseURL` to
this Mac's current LAN address, then builds, installs and launches. Useful
flags: `--device NAME`, `--release`, `--build-only`, `--no-launch`.

Three things only a person can grant, each of which the script checks for and
explains rather than failing on:

| Prerequisite | Where |
| --- | --- |
| Apple ID added to Xcode (issues the certificate) | Xcode > Settings… > Accounts. A free Apple ID suffices for your own device |
| Developer Mode on the device | Settings > Privacy & Security > Developer Mode, then restart |
| Device unlocked and trusted | Tap Trust on the device when prompted |

With a **free** Apple ID, iCloud containers cannot be provisioned, so
`LocalOverrides.xcconfig` clears `CODE_SIGN_ENTITLEMENTS` by default. The
notebook then runs and persists locally without syncing — see the CloudKit
section below for restoring sync on a paid membership.

For the Daily Summary to reach the local Worker from the device, bind it to the
LAN rather than loopback:

```bash
cd backend && npm run dev:lan
```

## CloudKit / iCloud sync

iCloud sync is fully built but **ships off**, by a build setting rather than a
user toggle:

```text
// Config/Base.xcconfig
MemoraCloudSyncAvailable = NO
ICLOUD_CONTAINER_IDENTIFIER = iCloud.com.memora.notebook
```

With `NO`, the store never opens with CloudKit, the app is signed with
`Config/Memora.entitlements` (WeatherKit only), and Settings shows iCloud Sync
as a fixed "On this device". The sync code and the CloudKit-compatible model
(every attribute defaulted, every relationship optional, no unique
constraints) stay in place. Turning sync on:

1. In Certificates, Identifiers & Profiles, create the iCloud container
   `iCloud.com.memora.notebook`, enable **iCloud** (CloudKit) on the
   `com.memora.notebook` App ID and assign the container to it.
2. Set `MemoraCloudSyncAvailable = YES`. The build then signs with
   `Config/MemoraCloud.entitlements` (iCloud + WeatherKit). Run a development
   build once so SwiftData creates the schema.
3. In the CloudKit Console (icloud.developer.apple.com), **Deploy Schema
   Changes to Production**. A TestFlight/App Store build talks to the
   Production environment and cannot sync without this step.
4. Bump the build number, archive, upload, and test two devices on the same
   Apple Account before release.

Once available, the in-app toggle is backed by a real SwiftData CloudKit
configuration and changes take effect after restarting Memora.

If CloudKit startup fails, Memora falls back to the persistent **local** SwiftData
store. If the local persistent store itself cannot be opened, the app presents a
recovery state and blocks new writing rather than pretending an in-memory
notebook is durable.

## Weather (WeatherKit)

Home shows the current temperature beside the date, from WeatherKit and the
device's approximate location (asked for only when Home first needs it).

- The App ID needs the **WeatherKit** capability (Certificates, Identifiers &
  Profiles → Identifiers → the App ID → Capabilities *and* App Services), and
  both entitlements files carry `com.apple.developer.weatherkit`.
  New WeatherKit registrations can take up to about 30 minutes to start
  answering.
- WeatherKit's terms require the Apple Weather mark and a legal link wherever
  its data is shown. Tapping the temperature shows both, and the Privacy page
  repeats them.
- Every reading is real; no build shows a sample. Release builds use
  WeatherKit only. Debug/staging builds (`com.memora.notebook.dev`, which has
  no WeatherKit capability) fall back to Open-Meteo's free, keyless API, so the
  Simulator still shows a live temperature. Open-Meteo's free tier is
  non-commercial, so it stays out of the App Store build.

---

## Calendar, Reminders and notifications

Detected events/tasks remain suggestions until the user acts.

- Calendar confirmation exposes title, date/time, all-day, duration, location,
  notes and writable calendar selection.
- EventKit access is requested contextually when the user confirms the action.
- Batch calendar addition tracks per-event success so a partial failure cannot
  duplicate events already created.
- Reminder creation is likewise explicit.
- Completing/reopening a task cancels/reschedules Memora's local notification as
  appropriate.
- Permission denial never prevents notebook use.

---

## Search and note identity

Local search includes title, OCR text, tasks, events, people, projects, topics,
important points, dates and locations where represented in the note model. The
Daily Summary is persisted separately rather than copied into each note.
Every result retains the real note UUID.

Note-region reconciliation uses current Pencil geometry as authoritative. If the
user erases a bridge that formerly joined two handwriting regions, stale oversized
bounds are not allowed to make both physical regions resolve to one note ID.
The matching physical region retains its stable UUID while current bounds may
shrink.

---

## Export

Settings -> Export performs real local export:

- **PDF**: persisted PencilKit strokes + typed text
- **Images**: rendered notebook pages/segments as PNG
- **Text**: recognized/typed textual content

Exported files are presented with the native share sheet. No export requires the
AI backend.

---

## Privacy and security notes

- Original strokes/images are not sent to the Memora AI backend; only the recognized/typed text needed for the requested Daily Summary is sent.
- The provider credential exists only in the backend environment.
- The backend uses `store: false` for the configured Gemini interaction request.
- Full note contents are not intentionally logged by the app or backend.
- `.dev.vars`/`.env` secret files are gitignored and must never be packaged.
- The included privacy manifest declares the app's required-reason API usage,
  but **App Store privacy-label answers must be reviewed against the actual
  deployed backend/provider terms, retention and telemetry configuration**.
- Production uses the Cloudflare Worker HTTPS endpoint. Do not solve backend
  auth by embedding the Gemini credential or another reusable backend secret in
  the iOS binary.

---

## Validation commands

Source/static validation available on any compatible development machine:

```bash
./Scripts/validate_source.sh
./Scripts/release_preflight.sh
```

Backend full suite (after a clean dependency install):

```bash
cd backend
npm install
npm test
```

On macOS/Xcode, the release gate additionally requires:

```bash
xcodebuild build -scheme Memora \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M4)'

xcodebuild test -scheme Memora \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M4)'
```

Adjust the simulator name to one installed by your Xcode version.

Then complete the real-device, screenshot, accessibility, Instruments,
CloudKit, EventKit and TestFlight checks listed in `VALIDATION.md`.

---

## What has and has not been verified in this package

The source can be statically validated in a non-Xcode environment with the
repository scripts and Node syntax checks. The exact checks executed for this
refactor are recorded in `VALIDATION.md`; a clean `npm install` is required
before the Zod/Worker unit suite can run.

This environment does **not** have Xcode, an iOS SDK, Simulator, Apple signing,
CloudKit credentials or Apple Pencil hardware. Therefore this package does not
claim an Xcode compile, simulator runtime pass, pixel-perfect native screenshot
diff, EventKit system-store test or real Apple Pencil test that was not actually
performed.

**Static validation completed. Xcode compilation could not be executed in the
current environment.**

---

## Frontend freeze guarantee

This package treats the approved SwiftUI frontend as frozen. `NoteDetailView`,
`SettingsView`, `Note.swift`, `SearchService` and `RelatedNoteService` are kept
byte-for-byte from the approved frontend. All files under `Memora/Features/` are
unchanged except `HomeView.swift`; that file changes only the data source for
the existing **Today's Summary** block from stitched per-note summaries to the
persisted `DailySummary` record. No visible copy, layout, spacing, typography,
navigation, notebook, PencilKit or cosmetic behavior is changed.

The old `AIAnalysisCoordinator` name remains only as a source-compatibility alias
to `DailySummaryCoordinator`, so frozen views and notebook wiring compile without
being restructured. Its legacy per-note `enqueue` method is intentionally a
no-op and cannot issue a Gemini request.
