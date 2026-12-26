# Brewwery 1.5.0: release QA

December 26, 2026. Build 150, macOS 27.3 on Apple Silicon, Xcode 27.3.
The local checks below preceded public delivery.
See [release notes](release-notes/v1.5.0.md) and the [distribution checklist](RELEASE-CHECKLIST.md).

## Automated checks

```sh
BREWWERY_STARTUP_OPEN_MENU=1 BREWWERY_TEST_MENU_POPUP=1 BREWWERY_LIVE=0 swift test --disable-automatic-resolution --skip BrewweryLiveTests
swift Scripts/test-appcast.swift "$PWD/Scripts/verify-appcast.swift"
```

- **332 tests passed**, 176 core and 156 app, with zero failures in the final run.
  The first run had one timeout in the AppKit popup test. The test now observes
  the visible progress row inside the menu tracking loop and closes on success
  or a bounded deadline. It passed both on its own and in the full rerun.
- The actual AppKit menu and its three submenus opened without additional brew
  commands. FakeBrew checks covered stale or failed reads, live progress, changes
  to services and recent grouped activity. Startup with the menu retained the
  expected 11 automatic or 12 custom-path reads in the fallback fixture.
- Partial upgrade: jq updated, redis unchanged, iTerm2 not run. The detected
  openssl@3 change (3.5.0 to 3.5.1) remained separate in progress and History,
  including after restart. Review remaining targeted only redis and iTerm2.
- Tested scan cancellation and restart, removal-free scans, changed cleanup
  previews, installation changes, cooperative cancellation and helpers surviving
  a leader with closed output pipes. No real Homebrew installation was modified.
- Reviewed offscreen renders of compact disk usage, partial results, grouped
  History, menu navigation to Services and History, and the update confirmation.
  Compiler extraction from both targets found 781 unique keys in the 793-key
  catalog. The language and placeholder checks passed for German, Spanish, French
  and Portuguese alongside English.
- All 16 synthetic appcast verifier checks passed offline.

## Local artifact

- `bash Scripts/make-app.sh --output dist/v1.5.0-local` built an ad-hoc signed app.
  Xcode warned about x86_64 deprecation. Both the app and Sparkle 2.10.0 include
  arm64 and x86_64. Both app slices target macOS 14.0.
- `dist/v1.5.0-local/Brewwery-1.5.0-local-universal.zip`: 7,465,160 bytes, SHA-256
  `b86fda10060f79ca945ca0fbdc1aa7084f689e24f72ebb9847ea2923cb5d46a1`.
  **This is not a distribution DMG or its checksum.**
- After extraction, `Scripts/verify-app.sh` verified the build metadata, both
  Mach-O UUIDs against the linked executable, signatures, localizations and
  resources. Compared all 181 bundle entries including nine symlinks, file
  contents and executable bits. Only version and build changed in Info.plist
  relative to 140; bundle ID, Sparkle public key, feed URL and minimum OS match.

## Profile transition: 140 to 150

1. Verified the [archived 1.4.0](QA-1.4.0.md) app and DMG signatures with the
   system trust store, plus the DMG checksum and archived Sparkle signature.
   Its app executable matched the installed one. The installed executable hash
   remained unchanged after testing.
2. Used the persistence code from tag `v1.4.0` to populate an isolated QA
   profile. Launched a temporary copy of the released 140, the unzipped 150,
   then 150 again with the same profile, a read-only scripted brew and
   `-ApplePersistenceIgnoreState YES`. The harness resolved the equivalent
   /tmp and /private/tmp paths before matching the launched PID. AppKit logged
   a temporary-path sandbox extension warning; all three launches completed
   their inventory reads and quit normally (exit 0).
3. The JSON files for Favorites, History, ignored updates and notification
   receipts were byte-identical. Build 150's stores read two favorites, a Doctor
   entry and a grouped partial upgrade with no invented impact. The remaining
   items were redis and iTerm2. The gh exclusion, Firefox snooze, two notified
   versions, seven preferences including the six-hour interval, and empty
   operation journal were checked after each 150 launch.
4. This fixture returned inventory on the first read, without the two fallback
   commands in [startup QA](QA-startup.md). It logged 28 reads including 19
   exact `--version` calls on 140, versus 10 reads including one on each 150
   launch. No scan, metadata update or package mutation ran at startup.
5. A separate 150 profile with only isolation settings and the fake path started
   and restarted normally. History and Favorites stayed empty. Both tests used
   QA profiles, not the user's regular data or a fresh macOS account.

## Final signed artifacts

- Local directory: `dist/release-1.5.0-final-AhPFxqXV/`. The universal build uses
  Developer ID Application, hardened runtime and a secure timestamp.
- Apple accepted the app ZIP (`e6c6d89a-531a-4bd9-8fc0-f4593a8f8a17`) and
  signed DMG (`bd106490-0a85-436d-adc6-304b1c6c8da3`) without issues. Both
  submission hashes matched. Stapled the app before packaging, then stapled
  the DMG. Code signature, ticket, Gatekeeper and `hdiutil verify` checks passed.
- Mounted the image read-only. The Applications link pointed to `/Applications`.
  All 182 app entries matched the original, including nine symlinks, file
  contents and executable bits. Verified the packaged build as Stable 150.
- Final `Brewwery-1.5.0.dmg`: **8,313,150 bytes**. SHA-256:
  `006313eb15af7a46087de1ab0df1c5f014a3523bbbb9b30340e76a632cd3017b`.
  Use `Brewwery-1.5.0-SHA256SUMS.txt`, not the pre-stapling hash in Apple's report.
- Signed the stapled DMG for Sparkle. `Scripts/verify-appcast.swift` checked
  the staged appcast against the final file: 1.5.0 (150), macOS 14.0, GitHub
  download URL, byte length and EdDSA signature. The key matches build 140.

## Local Sparkle installation from 1.4.0

1. QA profiles disable the in-app updater. Used the official `sparkle-cli`
   with Sparkle 2.10.0 from 1.4.0. A temporary 140 copy used a separate
   `SUDefaultsDomain` and was re-signed by the same team. A test launcher
   forwarded quit and relaunch to Brewwery with the same isolated profile
   and scripted brew. Only the enclosure URL changed in the loopback feed.
2. Initial harness runs exposed a Team ID mismatch (error 4005 with an ad-hoc
   CLI) and a launcher that did not finish quitting. Signed the CLI with the
   installer's Team ID and made the launcher wait for the app's exit before
   replying. Repeated the entire test with a fresh 140 copy and profile.
   Neither the release DMG nor the packaged app was modified.
3. On the clean run, Sparkle found 1.5.0, downloaded all 8,313,150 bytes,
   extracted and installed the update, reported `Installation Finished` and
   exited 0. Both GETs returned HTTP 200. Build 140 exited normally and build
   150 started from the same path, completed its inventory and exited normally.
   The fixture logged 28 reads then 10, with no rejected commands on this run.
4. All 182 installed entries matched the signed app. Packaging, ticket and
   Gatekeeper checks passed again. All four JSON files were byte-identical.
   Build 150 read seven settings, two favorites, two History entries, three
   package results, only redis and iTerm2 remaining, both ignore/snooze rules
   and two notification receipts. No operation was pending.
5. The installed executable in `/Applications` stayed on 1.4.0 with the same
   SHA-256. Stopped the loopback server and retired the temporary profiles.

## Public delivery

- [Native CI](https://github.com/brewwery/brewwery/actions/runs/51972813116) passed for
  `45fd3ab`, the commit tagged [v1.5.0](https://github.com/brewwery/brewwery/releases/tag/v1.5.0).
  The clean local checkout passed 331 tests plus the opt-in AppKit menu
  test, all 16 appcast verifier cases and universal packaging checks.
- Published the notarized DMG and checksum file as a stable GitHub release.
  Downloaded both from their public URLs. The checksum file passed and the
  DMG matched the signed local image byte for byte.
- Deployed site `18fce7d` and docs `b71aec4` with the 1.4.0 feed still live.
  Checked home, download and changelog pages in 11 locales, the upgrade
  guide, feature docs, both changelogs and the 13-page Pagefind index.
  The mirror, header, hero and download-page links served the same DMG.
- Site `470d4c4` then promoted the [stable feed](https://www.brewwery.com/appcast.xml).
  Its SHA-256 matched the staged XML:
  `2395d47d46050fe87fd917bfd46e3f67fe68a37b4ec16629a6296e3e82cca7a9`.
  Re-downloaded the GitHub enclosure after one timeout. Both the retry
  and an independent download from the server matched the final DMG hash.
  Verified the public enclosure URL, build 150, macOS 14.0 minimum, byte
  count and EdDSA signature against that download.
- Sparkle CLI `--probe` on a temporary copy of 1.4.0, using isolated
  defaults and no feed override, changed from `No new update available!`
  to `Update available!`. The test copy remained at build 140.

## Test boundaries

The install and relaunch used a local feed. The public feed test verified
discovery and delivery, not a second install via the in-app menu.
Real Intel hardware, macOS 14, live
Homebrew changes, system notification delivery, VoiceOver and Reduce Motion
were not tested here.
