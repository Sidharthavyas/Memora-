# Memora — Handover Guide

**Read this first when you sit down at a new Mac.** It tells you, step by step,
how to get back to exactly where work stopped on **9 October 2026**, when the
rented MacBook Air was returned.

The diagrams below render on GitHub. In a plain text editor they show as text,
and the steps under each one say the same thing in words.

---

## 1. Who and what

| | |
|---|---|
| **App** | Memora — an iPad-first handwriting notebook (also iPhone and Mac) |
| **Developer** | Sidhartha Vyas — GitHub `Sidharthavyas`, email `ai@mymoonshot.in` |
| **Apple ID used for development** | `sidnidhi2423@gmail.com` (shows as **Nidhi Vyas**) |
| **Client** | **Uwais Lukman Patel** — `uwaispatel44@gmail.com` |
| **Apple Developer team** | Uwais Lukman Patel, **Team ID `53994K4L4U`**. Uwais is Account Holder; `sidnidhi2423@gmail.com` is **Admin** |
| **App Store Connect app** | **Memora Noter** · Apple ID `6820574339` · SKU `Memora-IOS-01` · English (U.K.) |
| **Bundle ID (App Store / TestFlight)** | `com.memora.notebook` (capabilities: WeatherKit, In-App Purchase default) |
| **Bundle ID (your Xcode builds)** | `com.memora.notebook.dev` (no WeatherKit — that is expected) |
| **Code** | <https://github.com/Sidharthavyas/Memora-> |
| **Backend** | Cloudflare Worker `memora-api` → <https://memora-api.memora-worker.workers.dev> (health: `/api/v1/health`) |
| **TestFlight** | Internal group **"Testing"**, tester **Uwais Patel** |

---

## 2. Where the project stands — START HERE (11 Oct 2026)

**Latest state**

- **TestFlight:** builds 1.0 (1), (2) and (3) uploaded. Build **3** carries the
  fixes from live iPad testing. The source for build 3 is git tag
  **`v1.0-build3`**; the zip is `Memora-1.0-build3-source.zip`.
- **Build 4 is uploaded too** (App Store Connect's highest build was 4 on
  11 Oct). The GitHub workflow picks the next number by itself. When uploading
  from a Mac, set `CURRENT_PROJECT_VERSION` above the highest build first.
- Build 4 was set in
  `Config/Base.xcconfig`. It adds what came after build 3: a dismiss **×** for
  suggested dates on Home, and the iCloud row in Settings opening a page.
  Upload it with `Scripts/upload_testflight.sh` (§6) and add it to the Testing
  group.
- **Testers:** internal group **Testing** (Uwais, Nidhi). External group
  **testers** (Madhura; public link `https://testflight.apple.com/join/DmrZhq9K`)
  submitted to Beta App Review on 11 Oct with build 2.
- **Tested on a real iPad (11 Oct):** handwriting recognition and the AI summary
  work well. The tester's own pages are now test fixtures
  (`Tests/Fixtures/RealHandwriting`).
- **Tests:** about 390 unit + UI tests, all passing on the iPad Pro 13-inch
  simulator. Measured baselines and the full bug history are in
  **`TEST_REPORT.md`**.
- All work is merged into **`main`** (pull request #2, 11 Oct).
- **Uploading needs no Mac:** GitHub → Actions → **Upload to TestFlight** → Run
  workflow. First run 11 Oct uploaded build **1.0 (5)** in ~2 minutes and it
  landed in the Testing group automatically (§6b).

**What works (delivered)**

- Handwriting → text (Apple Vision with language correction and the reader's
  own vocabulary) → tasks, reminders and calendar suggestions → Daily Summary
  (Cloudflare Worker → Gemini, Groq fallback).
- Weather beside the date: Apple **WeatherKit** in the App Store build, with
  Apple's logo and legal link (tap the temperature). Xcode/simulator builds use
  **Open-Meteo** instead, because WeatherKit cannot work for the `.dev` app.
- "Add as task" is offered only after writing settles. Swipe a margin chip
  left to keep it in Today's Tasks. Dismiss a suggested date with × on Home.
- Calendar tab shows detected dates and dated tasks.
- iCloud sync is **built but switched OFF** (client decides — see §8). The
  Settings → iCloud page explains that the notebook is saved on the device.

**Waiting on the client**

- **iPhone Duo support** — paid extra. Started on branch `iphone-duo-support`
  (see §9). Needs Xcode 27.1.
- **iCloud sync** — only if Uwais asks.
- **Public App Store release** — screenshots, description, privacy policy URL,
  App Privacy answers, age rating, EU trader status (Uwais must do the trader
  status himself under *Business*).

**Known, accepted**

- Very messy handwriting will still be misread sometimes. That is expected;
  more tuning has diminishing returns.
- Pen options stay limited for now (tester's decision, 11 Oct).

---

## 3. How it fits together

```mermaid
flowchart LR
    subgraph Device["iPad / iPhone / Mac"]
        Pencil["PencilKit ink<br/>(the original, never replaced)"] --> OCR["Vision OCR<br/>on device"]
        OCR --> Store[("SwiftData<br/>local notebook")]
        Store -.->|"optional, OFF"| iCloud[("iCloud / CloudKit")]
        Home["Home screen"] --> Weather["WeatherKit<br/>(Open-Meteo in dev)"]
    end
    Store -->|"once a day: the day's<br/>recognised text only"| Worker["Cloudflare Worker<br/>memora-api"]
    Worker --> Gemini["Gemini 3.5 Flash<br/>→ Groq fallback"]
    Worker -->|"Daily Summary"| Store
```

In words: you write with Pencil → the iPad reads it on the device → it is
saved locally → once a day the text (never the ink) goes to the Cloudflare
Worker, which asks Gemini for a Daily Summary. The API keys live only in
Cloudflare, never in the app.

---

## 4. Setting up a new Mac (once)

```mermaid
flowchart TD
    A["Install Xcode<br/>(27.1 or newer for iPhone Duo)"] --> B["sudo xcode-select -s<br/>/Applications/Xcode.app/Contents/Developer"]
    B --> C["git clone the repo,<br/>checkout the work branch"]
    C --> D["Recreate Config/LocalOverrides.xcconfig"]
    D --> E["Restore ~/.appstoreconnect<br/>(API key + signing) from your private backup"]
    E --> F["Xcode → Settings → Apple Accounts:<br/>sign in sidnidhi2423@gmail.com"]
    F --> G["Backend: Node 20+, npm install,<br/>restore backend/.dev.vars"]
    G --> H["Run tests: ⌘U in Xcode"]
    H --> I["Run the app on the iPad simulator ⌘R"]
    I --> J(["Ready — continue with §2 'Check first'"])
```

### Step by step

1. **Install Xcode** from the Mac App Store. For iPhone Duo work you need
   **Xcode 27.1 or newer** (it includes the iPhone Duo simulator). Open it once
   and let it install components.
2. **Point the command line at Xcode** (asks for your Mac password):
   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```
3. **Get the code**:
   ```bash
   cd ~/Desktop
   git clone https://github.com/Sidharthavyas/Memora-.git frontend
   cd frontend
   git checkout manual-task-fallback-and-recognition-hardening
   ```
   (Or unzip your backup zip to `~/Desktop/frontend` — it already contains
   everything, including the git history.)
4. **Recreate `Config/LocalOverrides.xcconfig`** (it is git-ignored, so it is
   not in the clone). Create the file with exactly this:
   ```
   // Machine-local settings. Git-ignored.
   DEVELOPMENT_TEAM = 53994K4L4U
   CODE_SIGN_STYLE = Automatic
   MemoraAPIBaseURL[config=Debug] = https:/$()/memora-api.memora-worker.workers.dev
   ```
5. **Restore your private Apple keys** into your home folder (from the private
   backup you made before returning the Mac — see §10):
   ```
   ~/.appstoreconnect/private_keys/AuthKey_5CX537694B.p8   ← API key (secret)
   ~/.appstoreconnect/signing/distribution.key              ← signing key (secret)
   ~/.appstoreconnect/signing/distribution.cer
   ```
   Then lock them down:
   ```bash
   chmod 700 ~/.appstoreconnect ~/.appstoreconnect/*
   chmod 600 ~/.appstoreconnect/private_keys/* ~/.appstoreconnect/signing/*
   ```
   *Lost them?* See §11 — both can be recreated.
6. **Sign in to Xcode** (Xcode → Settings → Apple Accounts → +) with
   `sidnidhi2423@gmail.com`. You should see **Uwais Lukman Patel — Admin**.
   *Do not* pick a team in the target's Signing & Capabilities tab (see §12).
7. **Backend (only if you will change it)**:
   ```bash
   cd backend
   npm install
   ```
   Restore `backend/.dev.vars` from your private backup (it holds
   `GEMINI_API_KEY` and `GROQ_API_KEY`). Run `npx wrangler login` with the
   Cloudflare account that owns `memora-worker`.
8. **Check everything works**: open `Memora.xcodeproj`, pick an iPad simulator,
   press **⌘U** (all tests) then **⌘R** (run). Weather should show a real
   temperature from Open-Meteo after a few seconds.

---

## 5. Branches

| Branch | What it is |
|---|---|
| `main` | **Current.** Everything delivered to the client; the TestFlight workflow runs from here. |
| `manual-task-fallback-and-recognition-hardening` | Merged into `main` (PR #2). New work: branch from `main`. |
| `iphone-duo-support` | Held for the paid iPhone Duo job (one small change so far). Do not merge until the client approves. |

---

## 6. Releasing a new build to the client

```mermaid
flowchart TD
    A["Make the change"] --> B["⌘U — all tests pass?"]
    B -->|no| A
    B -->|yes| C["Config/Base.xcconfig:<br/>CURRENT_PROJECT_VERSION + 1"]
    C --> D["git commit && git push"]
    D --> E["Scripts/upload_testflight.sh"]
    E --> F["Wait for Apple's email<br/>(10–30 min)"]
    F --> G["App Store Connect → Memora Noter → TestFlight<br/>→ Testing → Builds → + → add the new build"]
    G --> H(["Uwais gets the update in TestFlight"])
```

1. Make and test the change (**⌘U**).
2. Raise the build number in `Config/Base.xcconfig`, e.g.
   `CURRENT_PROJECT_VERSION = 3`. Apple refuses a number it has seen before.
   *Only change it there* — the project file must not have its own copy.
3. Commit and push.
4. Upload:
   ```bash
   cd ~/Desktop/frontend && Scripts/upload_testflight.sh
   ```
   It signs with the API key, archives, uploads, and keeps a copy of the
   `.ipa` in `~/Desktop/Memora-builds/`. Quit Xcode first (it can delete the
   fresh provisioning profile while running).
5. After Apple's processing email: TestFlight → **Testing** → **Builds** → **+**.
   If it says "Missing Compliance", choose "None of the algorithms".

---

## 6b. Uploading without a Mac (GitHub Actions)

Your Apple ID cannot manage signing on Uwais's team (Xcode shows a red ⊗ next
to "Certificates, Identifiers & Profiles" — an Individual membership allows
that only for the Account Holder), so Xcode Cloud cannot be set up from your
account. The team API key can sign, so the upload script runs on a Mac in
GitHub's cloud instead.

**Use it:** GitHub → `Sidharthavyas/Memora-` → **Actions** → **Upload to
TestFlight** → **Run workflow** (branch `main`). Verified 11 Oct 2026: build
1.0 (5) uploaded in ~2 min, secrets all set. About 10–15 minutes; the
build number is chosen automatically. Then add the build to the Testing group
as usual. The `.ipa` is kept as a downloadable artifact for 30 days.

**Secrets it needs** (repo → Settings → Secrets and variables → Actions → New
repository secret), set once:

| Name | Value |
|---|---|
| `ASC_KEY_ID` | `5CX537694B` |
| `ASC_ISSUER_ID` | `4df549c9-bd56-407d-9fe1-1a66c0c5c8b1` |
| `ASC_KEY_P8_BASE64` | `base64 -i ~/.appstoreconnect/private_keys/AuthKey_5CX537694B.p8 \| pbcopy` |
| `DIST_KEY_BASE64` | `base64 -i ~/.appstoreconnect/signing/distribution.key \| pbcopy` |
| `DIST_CER_BASE64` | `base64 -i ~/.appstoreconnect/signing/distribution.cer \| pbcopy` |

(Each `pbcopy` command puts the value on the clipboard — paste it into GitHub.)

**If it fails:** open the run's log. "Secret … is not set" → add it. An Xcode
or SDK error → GitHub's macOS image may be too old; run again with a newer
image name in the **runner** box (see GitHub's list of macOS runner images).
Private repositories pay for macOS minutes beyond GitHub's free allowance.

## 6c. Working from Windows with Claude Code

1. Install Git, GitHub CLI (`winget install GitHub.cli`) and Claude Code. Run
   `gh auth login`, then clone the repo.
2. Tell Claude Code the problem. It changes the code and pushes.
3. **Build and test** runs on GitHub's Mac automatically and tells it whether
   the app still builds and the unit tests pass; it reads failures itself
   (`gh run view --log-failed`) and fixes them.
4. When it's green: **Actions → Upload to TestFlight → Run workflow**.
5. Test on the iPhone/iPad from the **TestFlight app** (no cable or developer
   mode — those need a Mac).

`CLAUDE.md` tells Claude Code this loop, so you don't have to.

## 7. Everyday development

| Task | How |
|---|---|
| Run the app | Xcode → iPad simulator → **⌘R** |
| All tests (unit + UI) | **⌘U**, or `xcodebuild test -scheme Memora -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)'` |
| Only UI tests | add `-only-testing:MemoraUITests` |
| See UI test screenshots | Xcode → Report navigator (⌘9) → the test run → attachments |
| Clean build | **⇧⌘K** |
| Run on a real iPad | `Scripts/run_device.sh` |
| Backend locally | `cd backend && npm run dev` |
| Deploy backend | `cd backend && npm run deploy` |

UI tests start the app with `-MemoraUITesting YES`: a fresh in-memory notebook
with sample notes and no weather. `-MemoraUITestNote "Call Rahul tomorrow at 5
pm"` types one line onto page 1 instead of the sample notes. Both only work in
development builds.

The handwriting-intelligence tests and their measured baselines are in
**`TEST_REPORT.md`**. Calendar tests need the simulator's calendar access
granted first (commands at the top of that file).

**Optional Claude Code skills for Apple work** (testing, App Store, SwiftUI
guidance). The marketplace is named `indie-apple-stack`, and the testing skills
are inside its `apple-skills` plugin (there is no `ios-testing` plugin):

```bash
claude plugin marketplace add rshankras/claude-code-apple-skills
claude plugin install apple-skills@indie-apple-stack
```

---

## 8. Turning on iCloud sync (only when the client asks)

1. developer.apple.com → Identifiers → **iCloud Containers** → + →
   `iCloud.com.memora.notebook`.
2. Identifiers → `com.memora.notebook` → tick **iCloud** (CloudKit) → assign
   that container → Save.
3. `Config/Base.xcconfig`: `MemoraCloudSyncAvailable = YES` (this also switches
   signing to `Config/MemoraCloud.entitlements`).
4. Run a development build once so the data layout reaches CloudKit, then in
   the **CloudKit Console** → **Deploy Schema Changes to Production**.
5. Raise the build number, upload, test on two devices with the same Apple ID.

---

## 9. iPhone Duo (paid add-on, not started properly)

- Apple's guide: <https://developer.apple.com/iphone-duo/prepare/>
- The app already follows Apple's rules (no orientation or device-type
  layout). One fix is waiting on `iphone-duo-support` (render scale from the
  view instead of `UIScreen.main`).
- To do: install **Xcode 27.1**, merge `iphone-duo-support`, test folded / open
  / rotated / Split View in the **iPhone Duo simulator**, fix what looks wrong,
  App Store screenshots for Duo. Apple Pencil on Duo arrives "later this year"
  (USB-C Pencil) — then the Pencil settings must be enabled for it
  (`Memora/Core/PencilAvailability.swift`).

---

## 10. Before returning a Mac — backup checklist

- [ ] `git status` is clean, then `git push` **all** branches
      (`git push --all origin`).
- [ ] Zip the project folder (includes git history and `LocalOverrides.xcconfig`).
- [ ] Copy **privately** (password manager, encrypted drive — *not* GitHub,
      *not* the zip you share):
  - `~/.appstoreconnect/` (API key + signing key)
  - `backend/.dev.vars` (Gemini/Groq keys)
- [ ] Delete those secrets from the rented Mac afterwards, and sign out of
      Xcode, App Store Connect, GitHub and Cloudflare.
- [ ] Delete the `.p8` key from the WhatsApp chat on both phones.

---

## 11. If something is lost or broken

| Problem | Fix |
|---|---|
| Lost the API key `.p8` | App Store Connect → Users and Access → Integrations → Team Keys → revoke `5CX537694B`, generate a new **Admin** key, download it, then run the script with `ASC_KEY_ID=<new id>` (Issuer ID stays `4df549c9-bd56-407d-9fe1-1a66c0c5c8b1`). |
| Lost the signing key | Delete `~/.appstoreconnect/signing/`; the upload script creates a new distribution certificate on its next run. If Apple says the limit is reached, revoke the old one in Certificates. |
| "No Account for Team" in Xcode | Expected on that Mac — that is why the upload script uses the API key. Use the script. |
| "bundle version must be higher" | Raise `CURRENT_PROJECT_VERSION` in `Config/Base.xcconfig`. |
| "Access Unavailable" on developer.apple.com | Uwais must give your Apple ID developer access (Users and Access), or he does the portal step himself. |
| Weather missing in simulator | Simulator menu → Features → Location → pick a city. |
| Weather missing on Uwais's iPad | He must allow Location; WeatherKit is on the App ID. |

---

## 12. Things that will bite you

- **Never pick the Team in Xcode's Signing & Capabilities tab.** Xcode then
  copies settings into the project file — once it set the App Store name to
  "Memora Dev" and pinned the build number at 1. The team lives in
  `Config/Base.xcconfig`.
- Keep version numbers only in `Config/Base.xcconfig`.
- Secrets never go in git: `.p8`, `distribution.key`, `.dev.vars`.
- The App Store build never shows sample/fake data; the `.dev` build uses
  Open-Meteo for weather. Check real WeatherKit only on TestFlight.

---

## 12b. Developing on Windows or Linux (xtool) — checked 11 Oct 2026

**Short answer: not for Memora as a full replacement. Use a cloud Mac.**

[xtool](https://github.com/xtool-org/xtool) builds, signs and installs iOS
apps from a **SwiftPM package** on Linux/WSL, using an iOS SDK it extracts from
an `Xcode.xip` you download yourself. It does not cover what Memora needs:

| Memora needs | xtool |
|---|---|
| SwiftData (`@Model` macros) — the whole notebook store | Apple-only macros don't build on Linux without reverse engineering |
| Xcode project (`Memora.xcodeproj`, xcconfigs) | SwiftPM packages only — would need restructuring |
| App icon / asset catalog | Not supported (raw image files only) |
| Simulator, UI tests, Vision tests | No simulator — it's macOS-only |
| Archive + upload to TestFlight (`upload_testflight.sh`) | Device install only; no App Store upload |
| Debugging | Limited on iOS 17+ |

**What works instead from a Windows PC:**

1. **GitHub Actions macOS runner (recommended).** Edit code anywhere and push.
   A workflow on a hosted Mac runs the tests and `Scripts/upload_testflight.sh`
   with the API key stored as a GitHub secret. Builds reach TestFlight without
   you owning a Mac. Private repos use paid macOS minutes, so check pricing.
2. **Xcode Cloud** (App Store Connect → Xcode Cloud). Apple's own CI; the
   Developer Program includes free compute hours each month. Set up once from
   a Mac.
3. **Rent a cloud Mac** (MacinCloud, AWS EC2 Mac) and use this guide as-is.

xtool is fine for small SwiftPM experiments installed on your own device; just
not for this app.

## 13. For an AI assistant

Point Claude Code (or any coding agent) at **`CLAUDE.md`** in the project root —
it has the same facts in a form an assistant can act on, including the rules
it must follow.
