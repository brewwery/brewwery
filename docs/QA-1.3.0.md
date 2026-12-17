# Brewwery 1.3.0: release QA

December 17, 2026. Notarized build 130, Stable. Local checks preceded publication.
Test host: Apple Silicon, macOS 27.2.1, Xcode 27.3. Baseline: the archived
[1.2.0 / 120 release](QA-1.2.0.md).

## Automated checks

- `BREWWERY_LIVE=0 swift test --disable-automatic-resolution --skip BrewweryLiveTests`:
  165 core + 96 app tests passed (261 total, zero failures). No live package changes.
  This includes version/build consistency and the GitHub and Sparkle notes for 1.3.0.
- `InstallationSafetyTests` uses two independent test executables. Preview in A cannot
  authorize cleanup in B. Changing the prefix or retargeting a symlink invalidates the
  preview. Switching paths between formula and cask groups cannot redirect an upgrade.
  Save/Reset clear old state; validation alone leaves the saved choice untouched.
- Brewfile tests cover failed required reads, missing JSON keys, anonymous formulae,
  empty cask tokens, invalid tap names, a changed inventory, changed/deleted files,
  and a different installation. No bundle command starts on a mismatch. A document
  without taps does not require the tap query to succeed.
- Incomplete `brew outdated --json=v2` data preserves the last count and check time.
  An explicit pair of empty arrays clears the list. Pinned formulae remain listed
  but are excluded from the counts and the Dashboard preview.
- `InterruptedOperationTests` kills only a test owner and verifies reopening both while
  the child runs and after it exits. Recovery checks cover old records without an
  installation field and refusal to review newer records on the wrong installation.
- `SelectedUpgradeTests` verifies jq 1.0 to 2.0, redis unchanged at 1.0, iTerm2 not run,
  and the same observations after reloading History. A successful command with no
  version change is not reported as an upgraded package.
- Reordered inventory responses, a path change during reads, failed Details followed by
  another search, multiple installed versions, the Actions drawer on short/long lists
  and both phases of a manual update check are covered by regressions.
- A rendering run produced 51 snapshots. Visual spot checks included the bottom of
  the single-cask drawer, update-check progress, Donate below Settings and the
  partial-upgrade results. The URL policy accepts only the intended PayPal link for
  donations, without a preset amount. No payment was attempted.

- Two opt-in `LiveHomebrewTests` passed with automatic updates and analytics disabled:
  read-only queries and custom-path detection. No real package or service was changed.

## Earlier ZIP transition and restart

1. Verified the archived 1.2.0 app signature and build. Its executable matched the
   installed copy by SHA-256. Created a named QA profile with the v1.2.0 stores:
   two favorites (jq and iTerm2), one Doctor entry with output, a light appearance,
   a custom test brew, and three explicit update and badge preferences.
2. Started the archived app from a temporary directory with `--qa-profile` and
   `-ApplePersistenceIgnoreState YES`. Waited for formula, cask and outdated calls
   to the test executable, then requested normal termination of that PID only.
3. Replaced only the temporary app with the candidate unpacked from the local ZIP.
   `Scripts/verify-app.sh` verified the packaged build and both Mach-O UUIDs
   against the original build, arm64 and x86_64 slices, minimum macOS 14.0, Sparkle,
   resources, translations and ad-hoc signature. Xcode warned that x86_64 is deprecated.
4. Launched and quit 1.3.0 with the same profile. Both JSON files were byte-identical
   by SHA-256 and all five preferences matched. Added a third favorite and a synthetic
   failed upgrade with three per-package results using the 1.3.0 stores. After another
   packaged launch and quit, the old and new entries, outcomes and preferences survived.
   All three launches reached the test brew and exited normally. No pending operation
   or unreadable JSON backup remained. The installed executable hash did not change.

Local QA archive only: `dist/v1.3.0-qa-ehomaXUj/Brewwery-1.3.0-local-universal.zip`,
6,627,792 bytes. SHA-256: `d56fd4998e9cacce199b7812b187c4525c01df4801a6ac960b2b0901c53c81c4`.
This ZIP is not the distribution DMG. The profile test used a local replacement,
not Sparkle, and is not a clean macOS account test.

## Updater, website and documentation

- `swift Scripts/test-appcast.swift "$PWD/Scripts/verify-appcast.swift"` passed 16
  synthetic checks with a temporary key. Bundle ID, feed URL, minimum OS and public
  signing key match 1.2.0. The verifier accepted the website's local 1.2.0 appcast
  and DMG against the archived 1.2.0 plist, including the EdDSA signature and size.
- The site and docs passed `npm run build` and `npm run typecheck`. The docs search
  index covered 13 pages. Checked rendered preview content and the donation test.
  The local standalone server returned 200 for `/`, `/changelog`, `/donate`,
  `/de/donate` and `/appcast.xml`. At that point the download and feed were still at 1.2.0.

## Final signed artifacts

- Local directory: `dist/release-1.3.0-final-ddwdsqkt/`. Both architectures of the
  Developer ID app match the tested build's Mach-O UUIDs. The app uses the hardened
  runtime, a secure timestamp and the same team as 1.2.0.
- Apple accepted the app (submitted as a ZIP, `f48e1f36-5259-48c8-b4ef-104b1c154970`)
  and the signed DMG (`9b56a596-9aa8-4bfd-b59a-6f7858d39e97`) with no issues.
  Stapled the app before packaging, then stapled the DMG. Ticket validation, code
  signature checks, Gatekeeper and `hdiutil verify` passed. The app on the mounted
  image matched the signed app, including file contents, executable bits and symlinks.
- Final `Brewwery-1.3.0.dmg`: **7,368,551 bytes**. SHA-256:
  `71034c521b5de8b1915d7607f03cd83cf8b373feef207db6b6c1d344ed54f733`.
  Use the checksum file, not the pre-stapling hash in Apple's report.
- Sparkle signed the final stapled image. The staged appcast verifier checked build
  130, version 1.3.0, macOS 14.0, the planned GitHub URL, size and EdDSA signature.
  The archived 1.2.0 public key also verified the final image independently.

## Sparkle installation from 1.2.0

1. A temporary copy of 1.2.0 used a separate `SUDefaultsDomain` and was re-signed
   with the same Developer ID. Its executable matched the installed 1.2.0. The
   official `sparkle-cli` used the 1.2.0 Sparkle framework. An initial ad-hoc CLI
   failed IPC; signing the test tool with the same team fixed it without changing
   the release image. A launch helper forwarded quit and relaunch to the real app
   with `--qa-profile` and a test brew. That profile disables the in-app updater.
2. Only the enclosure URL changed in a temporary copy of the feed. The loopback
   server logged HTTP 200 for the feed and the full 7,368,551-byte DMG. Sparkle
   downloaded, extracted and installed it, reported `Installation Finished` and
   exited 0. Build 120 (PID 29417) quit normally. Build 130 (PID 29938) launched
   from the same test path and subsequently quit normally.
3. The installed app passed Gatekeeper and ticket validation. All 173 bundle entries
   matched the final app. Two favorites, one Doctor history entry including output,
   and five preferences survived. Both JSON hashes were unchanged and the operation
   journal was empty. The executable in `/Applications` was unchanged.
4. Launched the installed app with a second, empty QA profile in German. Checked
   keyboard navigation, Updates, Donate below Settings and the single-result iTerm2
   drawer. Adding a favorite immediately updated the star and Favorites list. The
   record persisted after normal quit and an English restart using the test brew.

## Public delivery and update discovery (December 17, 2026)

- [Native CI](https://github.com/brewwery/brewwery/actions/runs/50020558872)
  passed all 261 tests, the appcast checks and universal packaging for tag
  `v1.3.0` (`8d38657`). A previous run missed a timer threshold. The revised
  test waits for six main-actor responses during encoding instead of counting
  timer ticks. Only the test and its checklist changed, not the signed product.
- Downloaded the DMG and checksum from the [public release](https://github.com/brewwery/brewwery/releases/tag/v1.3.0)
  without authentication. Both matched the local originals byte for byte. The
  [website mirror](https://www.brewwery.com/download/brewwery.dmg) and the Download
  button served the same 7,368,551 bytes and SHA-256 as above.
- Site `c04ff1a` and docs `9514831` shipped on Next.js 16.5.2. Verified both public
  changelogs, the upgrade guide, the Pagefind script and localized Donate links
  while the feed still advertised build 120. No payment was made.
- Only then did site `73cae29` publish the [stable feed](https://www.brewwery.com/appcast.xml).
  The public XML matched the staged feed. Downloaded its enclosure again and verified
  its URL, build, minimum OS, size, SHA-256 and EdDSA signature. The 1.2.0 and
  1.3.0 apps carry the same public key.
- Sparkle CLI `--probe` on a temporary copy of build 120 with isolated defaults,
  the original Sparkle framework and no URL override changed from `No new update available!`
  to `Update available!`. This was discovery only: the test copy stayed at 120.
  The full install and relaunch test above used the same image via a local feed.

## Remaining scope

No menu-driven update on a fresh macOS account was tested. See the
[release checklist](RELEASE-CHECKLIST.md) for Intel and macOS 14 hardware coverage,
VoiceOver, external PayPal handoff and mutating operations in a disposable
Homebrew installation.
