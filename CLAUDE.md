# CLAUDE.md — Memora

Context for an AI coding assistant picking this project up. The human-facing
version is `HANDOVER.md`; `README.md` has the full architecture.

## Project

Memora: iPad-first native handwriting notebook (SwiftUI + UIKit where needed,
PencilKit, Vision OCR, SwiftData, EventKit, WeatherKit), also iPhone and Mac
Catalyst. iOS/iPadOS deployment target 18.0. Backend: Cloudflare Worker in
`backend/` (Gemini Daily Summary gateway, Groq fallback), deployed at
`https://memora-api.memora-worker.workers.dev`.

People: developer Sidhartha Vyas (GitHub `Sidharthavyas`, `ai@mymoonshot.in`;
Apple ID `sidnidhi2423@gmail.com`, shown as "Nidhi Vyas"). Client Uwais Lukman
Patel (`uwaispatel44@gmail.com`), Account Holder of the Apple Developer team.
The client is remote; builds reach him only through TestFlight. The developer
is new to Apple's developer program — explain Apple-side steps plainly, one
screen at a time.

## Identifiers

- Team ID `53994K4L4U`. Bundle `com.memora.notebook` (App ID has WeatherKit).
  Debug bundle `com.memora.notebook.dev` (no WeatherKit — by design).
- App Store Connect app "Memora Noter", Apple ID `6820574339`.
- App Store Connect API team key: Key ID `5CX537694B`, Issuer ID
  `4df549c9-bd56-407d-9fe1-1a66c0c5c8b1`, file
  `~/.appstoreconnect/private_keys/AuthKey_5CX537694B.p8` (secret, never in git).
- Distribution signing identity: `~/.appstoreconnect/signing/` + login keychain.
- TestFlight internal group "Testing" containing Uwais.

## State (2026-10-11) — see HANDOVER.md §2 first

- `main` holds all work (PR #2 merged 11 Oct). Uploads: GitHub Actions
  "Upload to TestFlight" (`.github/workflows/testflight.yml`, secrets set,
  verified — build 1.0 (5)); the developer's Apple ID cannot sign or use Xcode
  Cloud (Individual team; Certificates, IDs & Profiles is Account Holder only). `iphone-duo-support` holds a held-back iPhone Duo change — paid
  add-on; do not merge without the user saying the client approved.
- Builds 1.0 (1)–(3) uploaded; build 3 = tag `v1.0-build3`.
  `CURRENT_PROJECT_VERSION = 4` (dismiss × on Home, iCloud page) — not yet
  uploaded; confirm in App Store Connect before bumping again.
- Real-iPad feedback (11 Oct): recognition and summaries good. The tester's
  pages are fixtures in `Tests/Fixtures/RealHandwriting`.
- iCloud sync implemented but OFF (`MemoraCloudSyncAvailable = NO`); never turn
  it on unless the user says the client asked. Steps: `HANDOVER.md` §8.
- Pending: iPhone Duo (needs Xcode 27.1 + Duo simulator), Pencil on iPhone Duo
  (`PencilAvailability.canAttachApplePencil` is idiom-based), public App Store
  listing, remaining touch targets under 44pt (`testTouchTargetAudit`
  attachment lists them), Daily-Summary toast overlapping content at the
  largest Dynamic Type in landscape.

## Rules

- **Config lives in xcconfig.** `DEVELOPMENT_TEAM`, versions, entitlements
  switch and display names are in `Config/*.xcconfig`. The project file must not
  carry target-level copies (Xcode's Signing tab adds them: "Memora Dev" display
  name and a pinned build number both shipped that way once). After any Xcode
  GUI signing change, `git diff Memora.xcodeproj` and remove such additions.
- `Config/LocalOverrides.xcconfig` is git-ignored machine config (team, Debug
  backend URL); `Scripts/run_device.sh` rewrites its backend line.
- Entitlements follow the sync switch: `Memora.entitlements` (WeatherKit) when
  off, `MemoraCloud.entitlements` (iCloud + WeatherKit) when on.
- Uploads: `Scripts/upload_testflight.sh` (API key; creates profile per run,
  archives with manual signing, exports, `altool` upload). Command-line
  `xcodebuild -allowProvisioningUpdates` reports "No Account for Team" on these
  Macs — don't rely on it. Ask before any action that changes the client's
  Apple account (certificates, profiles, capabilities, uploads).
- Use `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if
  `xcode-select` points at Command Line Tools.
- Weather: release = WeatherKit only, with Apple attribution shown only beside
  Apple data (`WeatherSnapshot.isAppleWeather`). Debug/staging fall back to
  Open-Meteo (non-commercial free tier — never in release). No sample/fake
  readings in any build.
- Debug-only affordances are gated on `AppConfig.current.showsDebugTools`
  (page diagnostics, `-MemoraStartTab`, `-MemoraUITesting`).
- iPhone Duo guidance: lay out by size class / available space, never by idiom,
  orientation or `UIScreen.main`.
- Never commit secrets (`.p8`, `distribution.key`, `backend/.dev.vars`).
- Commit style: short sentence-case subject describing the user-visible effect,
  explanatory body, `Co-Authored-By` trailer.

## Testing

- Unit tests: `Tests/` (target MemoraTests, ~300 tests).
- UI tests: `UITests/` (target MemoraUITests). `MemoraUITestCase` launches with
  `-MemoraUITesting YES` (in-memory seeded store, no weather) and finds tabs by
  identifier `tab.<name>`. Every visited screen is attached as a screenshot —
  review them; passing ≠ looks right.
- Run: `xcodebuild test -scheme Memora -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)'`
  (also run on an iPhone simulator). Full suite ≈ 10 min.
- Backend: `cd backend && npm test`.
- Core-intelligence suites (see `TEST_REPORT.md` for baselines and the bug
  list): `SemanticUnderstandingTests` (text → meaning, fixed timezone),
  `RecognitionPipelineTests` (NotebookEngine with a scripted OCR engine —
  stale readings, undo, erase), `HandwritingCorpusTests` (real Vision on
  SYNTHETIC handwriting, CER/WER floors), `SummaryIntegrityTests` (staleness,
  failures, grounding), `EventKitIntegrationTests` (real EventKit; needs
  `simctl privacy … grant calendar/reminders`, otherwise skipped),
  `UITests/CalendarFlowUITests` (typed fixture via `-MemoraUITestNote`).
- Don't loosen a threshold in `HandwritingCorpusTests` without a measured
  reason recorded next to it. Synthetic numbers are not real-hand accuracy.

## Working without a Mac (e.g. Claude Code on Windows)

There is no iOS compiler or simulator off macOS, so never claim a change
builds or works until CI says so. The loop:

1. Make the change. Keep it small; follow the rules above.
2. Commit and push (`main`, or a branch + pull request).
3. CI runs automatically — **Build and test** (`.github/workflows/ci.yml`):
   builds the app and runs the unit tests (`MemoraTests`) on a GitHub-hosted Mac.
   - Watch: `gh run watch` (or `gh run list --workflow ci.yml -L 1`).
   - On failure: `gh run view --log-failed`, or the run's Summary, which lists
     the first compiler/test errors. Fix, push, repeat until green.
   - UI tests are not in CI; mention that they still need a Mac run before a
     public release.
4. Only when CI is green, upload: `gh workflow run testflight.yml --ref main`
   (or GitHub → Actions → Upload to TestFlight → Run workflow). The build
   number is chosen automatically. Check: `gh run watch`.
5. The user tests on the iPhone/iPad through the TestFlight app (no developer
   mode or cable — that needs Xcode on a Mac). Crash reports: App Store
   Connect → Memora Noter → TestFlight → Crashes / Feedback.

Setup on a Windows machine (once): install Git and GitHub CLI
(`winget install GitHub.cli`), run `gh auth login`, clone
`https://github.com/Sidharthavyas/Memora-.git`. No Apple keys are needed
locally — they live in GitHub Secrets (`ASC_*`, `DIST_*`).

Thresholds in `HandwritingCorpusTests` / `RealHandwritingTests` were measured
on a local iOS 26.5 simulator; if CI's simulator runtime differs and they
fail by a small margin with no code change, re-measure there rather than
weakening them blindly, and record the new baseline next to the threshold.
