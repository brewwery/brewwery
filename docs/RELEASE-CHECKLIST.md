# Native Release Checklist

## 1.6.0 scope

Target **1.5.0 / 150 -> 1.6.0 / 160**. Track the local checks and pending release gates
in [release QA](QA-1.6.0.md). See [release notes](release-notes/v1.6.0.md) for user-facing
changes. Do not promote the public feed or downloads until the final DMG is verified.

## Automated gates

1. Update `Packaging/Info.plist`, `AppInfo.fallbackVersion`, `AppInfo.compiledBuild` and CHANGELOG.
2. Run `BREWWERY_LIVE=0 swift test --skip BrewweryLiveTests`.
   Run `swift Scripts/test-appcast.swift "$PWD/Scripts/verify-appcast.swift"` for offline
   appcast checks using synthetic data and a disposable signing key.
3. Run `bash Scripts/make-app.sh`. It asks SwiftPM for the output path using the same build
   arguments, then checks the packaged binary's version/build, both architectures, Mach-O
   UUIDs, licenses, translations, images, embedded Sparkle and code signature.
4. Repeat `bash Scripts/verify-app.sh dist/Brewwery.app` after copying/unzipping the bundle.
   Its `--build-info` probe does not start the GUI, Sparkle or Homebrew.

CI uses macos-26 / Xcode 26.6 from the
[runner image inventory](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-Readme.md).
Isolated tests also pass with Xcode 16.4, but its multi-architecture SwiftPM build fails
while generating the universal build graph. Use the newer toolchain for packaging;
the application's minimum macOS version remains 14.0.
It needs no signing secrets and never invokes the opt-in live tests. A successful workflow
is a build/test result, not a notarized public release.

## Manual release gates

- Launch the exact packaged app, confirm Settings/About version and build, credit link,
  licenses, English/German/French/Spanish/Portuguese and both themes.
- Verify that upgrading from 150 preserves grouped History, Upgrade Impact, Favorites,
  notification receipts and ignored/snoozed rules. Old entries have no Service Health data.
- Test upgrade previews for single, selected and all updates. Change a target
  between groups and ensure the second group cannot run on stale approval.
  Check for stopped services after a partial upgrade. Restart requires confirmation
  and must skip a recovered service or a replaced formula.
- Compare snapshots before and after an upgrade and after relaunch. Cancel a
  capture and check that nothing was saved. Check that a corrupt archive cannot
  be overwritten. Select packages sharing a dependency and verify the disk total.
- Check the menu during an operation, including Services and Recent Activity. Check
  that cancelling a scan leaves no cleanup authorization and changed previews require
  a new review. Verify startup and menu command counts against [startup QA](QA-startup.md).
- At 960 x 680, check Updates with bulk selection and History with filters. Verify the
  tab order, menu labels, keyboard focus, VoiceOver descriptions and reduced motion.
- In an isolated profile, retry only unchanged or skipped targets after a restart.
  Confirm ignored, snoozed and pinned packages are not bulk targets or notification
  candidates. Check macOS authorization, delivery, click-through and deduplication.
- Check the single-cask Actions drawer, both stages of Check for updates and the
  selected-upgrade report in History after a restart. Verify Donate below Settings
  opens the expected PayPal profile without a preset amount. Do not send payment.
- Test from a fresh ZIP/DMG, move to Applications, quit/reopen and confirm local data survives.
  Use a uniquely named copy in Applications and `--qa-profile <new-name>` with
  `-ApplePersistenceIgnoreState YES` for isolated app data. Confirm empty Favorites/History,
  change a theme, add a favorite, run read-only Doctor, quit normally and reopen with the
  same profile. Check that all three persist, including a favorite added immediately before
  quitting. This does not sandbox Homebrew or validate Gatekeeper on a fresh macOS account.
- Test on Apple Silicon and real Intel hardware. Universal linking or Rosetta alone is not
  proof of Intel/macOS 14 compatibility.
- In an explicitly approved disposable Homebrew environment, test install/uninstall,
  upgrade, cancelled/failed partial operations, services, cleanup preview/run, tap/pin and
  metadata updates. Check History, counters and error recovery afterwards.
- Test keyboard navigation and VoiceOver manually. Rendering tests only cover snapshots.
- Produce the signed/notarized DMG only with explicit release approval. Verify Developer ID,
  stapling, Gatekeeper acceptance and Sparkle update from the previous installed release.
- Inspect the publicly uploaded DMG independently; a local good build cannot validate an
  older published binary. Publish the appcast only after these checks.
- Generate the feed in a release-specific directory containing only the new DMG. Do not
  advertise old archives under the new GitHub tag or delta files that were never uploaded.
  `swift Scripts/verify-appcast.swift <appcast> <dmg> <bundle/Contents/Info.plist>` checks
  version/build, minimum OS, URL, exact byte length and EdDSA signature with the public key.
- Compare SHA-256 after downloading the uploaded GitHub artifact. Deploy and verify the
  website, DMG and docs before promoting the appcast. Recheck public URLs and record
  installed-app Sparkle QA separately from feed/signature verification.

## Remaining boundaries

- Favorites/History autosaves encode and write atomically on a serial background queue.
  Pending changes are coalesced and normal quit waits for completion. JSON loads and
  History exports run off the main actor. Power loss/force-quit can lose an unwritten
  snapshot; atomic replacement preserves the previous valid file, not unsaved memory.
- Persistence tests require six main-actor responses during off-main encoding;
  they are not real-device disk latency or throughput benchmarks.
- The mutation journal coordinates compatible processes sharing the same profile.
  Snapshot capture takes a shared read lock. It cannot block changes from Terminal
  or a different profile. Finish earlier operations first.
- Configured local bundles may check Sparkle feeds; headless verification does not.
- A toolchain path fix does not certify the existing installed app or any published DMG.
