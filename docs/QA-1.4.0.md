# Brewwery 1.4.0: release QA

December 20, 2026. Build 140, macOS 27.3, Xcode 27.3. Signed and notarized.
The local checks below used isolated copies, without replacing the installed application.
See the [release checklist](RELEASE-CHECKLIST.md) for distribution gates.

## Technical audit

| Finding | Change and evidence |
| --- | --- |
| The single Upgrade button in Updates could bypass the installation and version checks used for batch upgrades. | Freeze the row and its Homebrew installation, display the exact kind-specific command, then run the same preflight as a batch. Two fake installations with identical versions received no upgrade after a path switch. A hidden formula was rejected; explicitly upgrading the cask with the same name changed only that cask, not the checked jq row. |
| Opening a notification could retain earlier checkmarks. | Clear the selection as well as filters. A click with jq already selected left it unchecked and created no command receipt. |
| A History export could replace internal JSON with a different format. | Reject destinations in the state directory, including file and parent symlinks. A fresh store read back the original receipt. Export to a separate directory and retry after an error passed. |
| Long localized actions exceeded the minimum window width. A focused table could have no visible indicator before the first arrow key. | Wrap controls, retain title and search, and draw a focus border. A sizing regression test measures the compact and wide headers. Keyboard and VoiceOver still need hands-on verification. |

**Performance follow-up:** the custom executable fixture logged 23 calls to
`brew --version` per launch in both 130 and 140. Profile custom-path startup on a real Mac
before optimizing. Preserve the executable, resolved path and prefix checks for mutations.
This count is for the scripted fixture, not a measurement of a standard installation.

## Automated checks

- `BREWWERY_LIVE=0 swift test --disable-automatic-resolution --skip BrewweryLiveTests`:
  167 core tests and 123 app tests passed, 290 total with no failures. The initial run
  flagged the changelog heading and missing notes; both were fixed before the full rerun.
- Isolated brew tests cover partial upgrades (jq updated, redis unchanged, iTerm2 not
  run), restart and Review remaining, filtered History, ignored and snoozed updates,
  pinning and explicit bulk targets. No real package mutations were requested.
- Notification driver tests cover permission, rejection, retry, version deduplication
  across restarts, QA profile isolation and skipping hidden or pinned rows. The real
  notification check is recorded separately below.
- All 758 keys identified by compiler extraction were in the 768-key catalog. Each
  non-English locale has 747 plain translations and 21 plural entries. Tested placeholder
  compatibility and nonempty translated forms. The existing English and German entries
  were preserved. Packaging checks the resources for every language in Info.plist.
- Reviewed offscreen SwiftUI renders of Updates, History and Settings at 960 x 680 in
  English, German, French, Spanish and Portuguese with a test brew. Shortened the
  Portuguese Latest column and rechecked it. The regular suite also renders every page
  in both themes. This is not a native-speaker review of every screen.
- `swift Scripts/test-appcast.swift "$PWD/Scripts/verify-appcast.swift"`: 16 offline
  verifier cases passed using synthetic input. No release key or live feed was used.

## Packaging and profile transition

- `bash Scripts/make-app.sh --output dist/v1.4.0-local` built a universal, ad-hoc
  signed app. Xcode warned that x86_64 is deprecated. Both the app and Sparkle contain
  arm64 and x86_64. Both executable slices report minimum macOS 14.0.
- Local-only ZIP: `dist/v1.4.0-local/Brewwery-1.4.0-local-universal.zip`, 7,092,803 bytes.
  SHA-256: `67e19e3b4ccedd5368feb2b4f5d8a1d1320589793b1515a13285d0bb510b7697`.
  After extraction, `Scripts/verify-app.sh` compared both Mach-O UUIDs with the original
  build and checked identity, version, resources, signature and frameworks.
- Verified the archived 1.3.0 app and DMG signatures using the system trust store.
  The archived DMG checksum matched the [1.3.0 release notes](release-notes/v1.3.0.md).
- Launched a temporary copy of 130, the unzipped 140, then 140 again with the same
  unique `--qa-profile`, `-ApplePersistenceIgnoreState YES` and a custom fake brew.
  The fixture seeded two favorites and one Doctor receipt in the legacy format.
  Each PID reached the formula, cask and outdated reads and quit normally (exit 0).
  AppKit logged a temporary-path sandbox extension warning; the three launches completed.
- Favorites and History stayed byte-for-byte identical. Light appearance, custom path,
  Dock and updater preferences were retained. After the first 140 launch the fixture set
  Ignore for jq, Snooze for redis and a six-hour interval. All survived the second launch.
  No pending operation or unreadable backup remained. This was **not** a Sparkle install.

## Real macOS notifications

- The packaged QA launch now uses the same system notification driver as an ordinary
  launch. It still uses separate preferences, rules and receipts, with Sparkle disabled.
  The switch started off. After opt-in, accepted the macOS permission prompt with the
  user's approval. System permission is shared; the regular profile's switch was not changed.
- With a test brew, the signed build showed **2 new Homebrew updates** for jq and
  firefox. Ignored redis, snoozed iterm2 and pinned postgresql@17 were absent.
  Restarting with the same versions produced no new banner or receipt. Changing
  only jq from offered version 1.1.0 to 1.2.0 produced **1 new Homebrew update** for jq.
- Clicking the notification opened Updates > All with zero selected. Upgrade selected
  was disabled. The Upgrade all preview listed only jq and firefox. Cancelled without
  running commands; History stayed empty and the fake brew logged only reads.

## Final signed artifacts

- Local directory: `dist/release-1.4.0-final-j6KpmGbq/`. The universal Developer ID build
  uses hardened runtime and a secure timestamp. Repeated the profile transition above
  with the app copied from the final image: 130, 140 and 140 all exited normally and
  the data, rules and interval checks passed again.
- Apple accepted the app ZIP (`5d1f6dc5-2126-4464-a870-a7d81c99b534`) and the
  signed DMG (`3d0498d1-257d-4e73-aae2-6d528106f4c9`) without issues. The two
  submission hashes matched the submitted files. Stapled the app before packaging,
  then stapled the DMG. Signature, ticket, Gatekeeper and `hdiutil verify` checks passed.
  Verified the app on the read-only mount, the Applications link and all 183 bundle
  entries against the signed original, including file contents, links and executable bits.
- Final `Brewwery-1.4.0.dmg`: **7,915,000 bytes**. SHA-256:
  `41c21fba1996b3b3ccb8768cbc9fb515cd5dfc767041daec88ee8920846d851e`.
  Use `Brewwery-1.4.0-SHA256SUMS.txt`, not the pre-stapling hash in Apple's report.
- Signed the final DMG for Sparkle. The staged appcast passed checks for version 1.4.0,
  build 140, minimum macOS 14.0, expected GitHub URL, size and EdDSA signature. The
  public key matched both 1.3.0 and 1.4.0. No public feed was changed.

## Local Sparkle installation from 1.3.0

1. The archived 130 executable matched the installed one. A temporary copy received a
   separate `SUDefaultsDomain` and was re-signed by the same team. The official
   `sparkle-cli` used the 1.3.0 Sparkle 2.10.0 framework. A test launcher forwarded
   quit and relaunch to the real app with a dedicated QA profile and fake brew.
   This tested the installer, not the in-app update menu.
2. Only the enclosure URL changed in the loopback feed. Both the XML and the full
   7,915,000-byte DMG returned HTTP 200. Sparkle announced 1.4.0, downloaded,
   extracted and installed it, reported `Installation Finished` and exited 0.
   Build 130 quit normally, then 140 started from the same test path.
3. Confirmed the relaunched window showed Brewwery 1.4.0 with the test brew. Cmd-8
   opened Updates. Selecting jq and switching to Casks cleared the hidden selection,
   leaving only iterm2 visible and Upgrade selected disabled. History showed the Doctor
   entry; Cmd-4 opened both favorites. Settings retained dark appearance and package
   notifications were off. Build 140 quit normally.
4. All 183 installed bundle entries matched the signed app. Gatekeeper and ticket
   validation passed. History and Favorites stayed byte-identical, five preferences
   survived, and there was no pending operation. The installed executable in
   `/Applications` was unchanged. The temporary server and test profiles were retired.

## Public delivery

- [CI](https://github.com/brewwery/brewwery/actions/runs/50608557136) passed for
  `435dece`, the commit tagged [v1.4.0](https://github.com/brewwery/brewwery/releases/tag/v1.4.0).
  An independent download from GitHub matched the final DMG and the published
  checksum file: 7,915,000 bytes, SHA-256
  `41c21fba1996b3b3ccb8768cbc9fb515cd5dfc767041daec88ee8920846d851e`.
- Deployed site `cdb9d9d` and docs `9ef2fe3` while the stable feed still offered
  1.3.0. Checked both public changelogs, the upgrade guide, the Pagefind script
  and its 13-page index. The website mirror, header and download page links
  all returned the same DMG as GitHub.
- Only then did site `ccecd5e` publish the [stable feed](https://www.brewwery.com/appcast.xml).
  The public XML matched the staged feed byte for byte. Downloaded the enclosure
  again from its published URL and verified build 140, minimum macOS 14.0, size,
  SHA-256 and EdDSA signature. Builds 130 and 140 have the same public key.
- Sparkle CLI `--probe` on a temporary copy of build 130 with isolated defaults
  and no feed override changed from `No new update available!` to `Update available!`.
  The copy stayed at 130. The separate install and relaunch test above used
  the same DMG via a local feed.

## Remaining scope

Finish hands-on keyboard, VoiceOver, Reduce Motion and translation checks. A real
Intel Mac, macOS 14, a fresh macOS account and mutations against a disposable
Homebrew installation were not part of this run.
