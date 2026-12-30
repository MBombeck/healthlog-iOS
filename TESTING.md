# Testing the iOS App

Concrete steps to get HealthLog iOS running in the Simulator. **No Apple Developer Team-ID needed for Simulator builds** — only required for physical device + TestFlight.

## One-time setup

```bash
brew install xcodegen swiftformat swiftlint
```

Full Xcode 26 or later is required (not just Command Line Tools): the iOS deployment target is 26.0 and the project pins Xcode 27.2. Install from the App Store.

## Run

```bash
cd healthlog-iOS
xcodegen
open HealthLog.xcodeproj
```

In Xcode:
1. Select scheme **HealthLog**
2. Choose any iPhone Simulator (iPhone 16 Pro recommended)
3. ⌘R to build + run

There is **no default server**: `AppEnvironment.baseURL` is `nil` until you enter your own instance's address in onboarding (it is then stored in the Keychain). Until then every request fails with `HLError.serverNotConfigured` — a setup state, not a network error.

## What works against production today

| Flow | Server | iOS code | Verified |
|------|--------|----------|----------|
| Login (email + password) | ✅ PR #117 | ✅ Phase 1 | needs runtime check |
| Login (passkey) | ✅ PR #117 | ✅ Phase 1 | needs runtime check |
| Bearer-token auto-issue | ✅ PR #117 | ✅ `X-Client-Type: native` header | needs runtime check |
| Dashboard summary | ✅ `/api/dashboard/summary` | ✅ Phase 4 cards layout | needs runtime check |
| Measurements list / series | ✅ `/api/measurements/*` | ✅ Phase 5 + body water/bone mass (PR #1) | needs runtime check |
| Mood capture | ✅ `/api/mood-entries` | ✅ Phase 5 | needs runtime check |
| Medications + intake | ✅ `/api/medications/*` | ✅ Phase 5 | needs runtime check |
| Charts / Insights / Achievements | ✅ aggregator endpoints | partial Phase 6 | needs runtime check |
| Settings + Doctor Report | ✅ `/api/user/profile` + `/api/doctor-report` | partial Phase 7 | needs runtime check |
| HealthKit sync | ✅ `/api/integrations/healthkit` | ✅ Phase 3 | **Simulator can't generate HK data — needs physical device** |

## What needs additional setup before testing

### Push notifications (Phase 8 — deferred)

- Generate APNs `.p8` key in Apple Developer Portal
- Configure server-side APNs sender (HTTP/2 + key) — not implemented yet
- Add `aps-environment` capability to Xcode project (already in entitlements)

Without this, `/api/devices` registration succeeds but no pushes ever arrive. The app still works for everything else.

### Physical device + TestFlight (Phase 9 — deferred)

> **Correction, 2026-08-25 (Phase-23 legibility sweep).** The `HL_LOCAL_CONFIG` overlay described below is **not wired today**. Commit `04130697` (*"fix(release): keep distributed builds operator-neutral"*, 2026-08-12) deleted the `include: { path: Config/local.yml, enable: ${HL_LOCAL_CONFIG} }` block from `project.yml` and the automatic export from the release script. `project.yml` now contains no `include:` at all, so `HL_LOCAL_CONFIG=1 xcodegen` currently has **no effect** and `Config/local.yml` is never read. Distributed builds are operator-neutral by construction rather than by discipline. Nothing was re-wired for this correction — the mechanism was measured, not restored. If you need pinning, passkeys or universal links in your own build, inject the Info.plist keys `CertificatePinner` reads yourself.

1. Set `DEVELOPMENT_TEAM: "<your-team-id>"` in `project.yml`
2. `xcodegen` to regenerate
3. Plug in iPhone, select it as run destination
4. Apple Developer Portal: register `dev.healthlog.app` bundle ID with HealthKit + Push capabilities
5. Cert pinning (optional): extract SPKI hashes with `scripts/extract-spki.sh <host>`, paste them plus your host into `Config/local.yml` (template: `Config/local.example.yml`, gitignored), then build with `HL_LOCAL_CONFIG=1 xcodegen`

## Testing flows manually

1. **Cold-launch login** — open app, complete onboarding, login with PWA credentials. Verify Bearer token persists by killing + relaunching.
2. **Dashboard cold-load** — should show greeting, streak, compliance ring, metric cards within ~1.2s of launch.
3. **Add a measurement** — Tab → Measure → Weight → enter value → save. Verify it appears in list + on server (check the PWA of the configured host).
4. **Offline write** — turn on Airplane Mode, save a measurement, turn off Airplane Mode → verify it syncs (Outbox replay).
5. **Pull-to-refresh** on Dashboard — verify it re-fetches `/api/dashboard/summary`.
6. **Logout** — Settings → Logout → verify keychain cleared, falls back to login screen.

## Running tests

```bash
xcodebuild test \
  -project HealthLog.xcodeproj \
  -scheme HealthLog \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro,OS=latest'
```

Or in Xcode: ⌘U.

The HealthLogTests target uses Swift Testing (Xcode 16+ only). UITests use XCTest.

The suites that only touch `HealthLogCore` also run on the Mac, without a
simulator: `scripts/verify-spm-core-build.sh` builds the package and runs the
list `coreTestSources` in `Package.swift`.

### Output of a test run

Pictures and logs a test leaves behind go to `/tmp/hl-test-out/<run>/<name>`
(`HealthLogUITests/Support/TestOutput.swift`). The serialized gate names `<run>`
anew for every call and prints the folder, so two runs beside each other never
clear or read each other's files; folders older than a week are removed. Scratch
files a test only needs itself go to the temporary directory under a name with a
`UUID`. The SwiftLint rule `shared_test_folder` refuses a fixed folder.

### Waiting, and the order of things

A test waits for a condition, never for a time: `await eventually { … }` for
something that comes, `await stays { … }` for "nothing came of it"
(`HealthLogTests/Support/Eventually.swift`). The SwiftLint rule
`fixed_wait_before_expectation` refuses a sleep in front of an expectation.

A test calls what the app calls, in the app's order, and answers what the server
answers. A helper the app never calls by hand, or a stubbed count the real
server would not send, makes a test green over the fault it was written for. No
script can see that; it is the first question of a review: would this test have
been red before the fix?

### Mistakes that came back

Each of these was found by hand more than once and is now held by a check. They
need neither Xcode nor a simulator, run in CI and have a self-test.

| Mistake | Held by |
|---|---|
| A read on a view that can be empty: it never starts, or not again; the few right places stand in the script with their reason | `scripts/check-empty-view-reads.py` |
| An answer that arrives after its account signed out | `RequestOwnerBinding.requireSignedIn` in `APIClient`, `LateAnswerAfterSignOutTests` |
| An old value that looks new, because "now" was the default | lint `value_age_default`, `widget_snapshot_stamp` |
| A closure literal at a system callback that leaves the main thread | lint `system_callback_literal` |
| A dose shown, printed or announced as it is stored, in English | lint `shown_dose` |
| A word in the doctor's report in the app's language instead of the report's | lint `report_language` |
| A fixed wait, a folder two runs share | lint `fixed_wait_before_expectation`, `shared_test_folder` |

`scripts/test-lint-rules.sh` shows each of these lint rules its mistake and the
right form beside it. A new entry starts with the second time a mistake is
found, repairs every place first, and must not report code that is right.

### Reference data beside the pictures

`TEST_RUNNER_HL_SWEEP_RECORD=1` makes the QA sweep write two files beside each
picture: `<name>.tree.json`, the accessibility tree, and `<name>.http.jsonl`,
every request the app made since the picture before, with its answer. The app is
launched with `-uitest-record <folder>` for that. The Android port reads both.

### Resizing and folding

`ResizeStateUITests` changes the window under the running app. On the 13-inch
iPad the simulator must run windowed apps (Settings, Multitasking & Gestures);
the test drags the window itself. Folding the Duo needs someone, or a script,
at the Device Hub: `TEST_RUNNER_HL_GEOMETRY_DIR=<folder of this run>` makes the
test write each change it wants to `<folder>/request` and wait for the window to
show it. Without the variable the Duo cases are skipped.

### The award matrix

`scripts/award-matrix.py` photographs twelve screens on nine surfaces (iPhone,
the Duo folded, open and as a book, iPad mini, 13-inch iPad and a free window),
reads the element tree beside each picture for what breaks the layout criteria
and lays one contact sheet per surface. `list` shows the runs.

```bash
scripts/run-serialized-xcode-gate.sh award -- build-for-testing
python3 scripts/award-matrix.py run --out <dir> --suffix award --base
python3 scripts/award-matrix.py check --out <dir>
python3 scripts/award-matrix.py sheet --out <dir> --before <earlier dir>
```

The run says when the Duo has to be folded, opened or half closed in Xcode's
Device Hub, and when the iPad's window needs a hand; no command line can do
either. A case fails when it does not reach its screen, and `check` names every
picture the asked-for runs lack; both it and `fold` end with 2 when they could
not look at all they need, so 0 means checked and clean.

`award-matrix.py fold --out <dir>` answers one question on its own: does a tile
lie in the Duo's fold. The app writes where the fold is (`FoldProbe`, Debug
builds only). Without a measured fold in the book pose and tiles on both Home
and Insights it gives no verdict.

## Known gaps + roadmap

See `.planning/ROADMAP.md` for phase breakdown. Current state:

- Phases 0–7 — code complete, needs runtime verification
- Phase 8 (notifications + widgets) — deferred until APNs key + server-side sender
- Phase 9 (polish + TestFlight) — deferred until Team-ID

## CI

`.github/workflows/ci.yml` has three jobs. `changes` looks at the paths of a
change (`scripts/ci-docs-only.sh`). `app` builds and tests the app, unless only
documentation changed. `build-test` is the verdict: it always runs
`scripts/check-docs.py` (links, headings, images, media size) and
`scripts/scan-tracked-secrets.sh`, and it is green only if `app` succeeded or
the change was documentation only.

The `app` job runs the CI source-contract self-test, `swiftformat --lint`, the
fail-closed exact SwiftLint warning-baseline self-test and live gate, the i18n
and string-catalog gates, the string-reference gate, the function body ledger
and `xcodegen`. Debug is then compiled once with
`xcodebuild build-for-testing`; the unit suite and the three release UI classes
run from those products with `test-without-building`, so neither test step
compiles again. A Release build for the symbol check and the HealthLogCore SPM
build with its Mac suites (`scripts/verify-spm-core-build.sh`) follow. The
self-hosted Mac mini runner uses the exact Xcode 27.2 release/archive toolchain
pinned in `project.yml`; a GitHub-hosted runner
installs the same version, compiles with two jobs at a time and runs the unit
suite in two parts without the UI classes. While it works,
`scripts/ci-runner-stats.sh` logs load, memory, swap and disk every five
minutes, so a lost runner leaves a trace.

`.github/workflows/hygiene.yml` runs the checks that need no Xcode on a hosted
Linux runner, for every push and pull request: the workflow supply-chain
contract (`scripts/test-workflow-hygiene.sh`, actions pinned by SHA, read-only
tokens, no self-hosted runner for forks) and actionlint, the per-binary privacy
manifest gate (`scripts/check-privacy-manifests.py`), the third-party license
inventory (`scripts/third-party-licenses.py --check`), the tracked-secret scan
and gitleaks over the tree and the new commits. On `main` it also submits the
resolved Swift packages to GitHub's dependency graph. Each script has a
`--self-test` and runs locally as it does in CI. `.github/workflows/codeql.yml`
adds code scanning where the repository is public.

The release producer, which stays with the maintainer and is not part of
this repository, takes the same shape: it builds Debug once, runs both test
gates from it, archives Release once and stops before the export.
