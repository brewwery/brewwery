# Brewwery 1.6.0: release QA

December 30, 2026. Build 160, macOS 27.3 on Apple Silicon, Xcode 27.3,
Swift 6.4.4. See the [release notes](release-notes/v1.6.0.md)
and [distribution checklist](RELEASE-CHECKLIST.md).

## Automated checks

```sh
BREWWERY_LIVE=0 BREWWERY_STARTUP_OPEN_MENU=1 BREWWERY_TEST_MENU_POPUP=1 \
  swift test --disable-automatic-resolution --skip BrewweryLiveTests \
  --filter 'BrewweryAppTests|BrewweryCoreTests'
swift Scripts/test-appcast.swift "$PWD/Scripts/verify-appcast.swift"
```

- **378 tests passed** (192 core, 186 app), no failures or skips in those
  suites. All **16 synthetic appcast checks** passed offline. No release feed
  or signing key was used.
- Upgrade Preview: single, selected and all updates, incomplete data, dismissal,
  stale choices and changed installations. A changed iTerm2 version after the
  formula command prevented the cask command from running on the old approval.
- Service Health: a stopped redis required a second confirmation. Recovery,
  ambiguity, a replaced tap or a failed status read prevented a stale restart.
  Partial cancellation agreed with saved History and snapshot comparisons.
- Disk usage: shared dependencies counted once. The jq and redis selection
  measured 15.7 MB including 9.4 MB of dependencies in the fixture. Incomplete
  dependency data did not become zero. Scanning did not authorize deletion.
- Snapshots: compared versions and service states across relaunch, exercised
  cancellation, a concurrent mutation attempt, two writers, retry after a failed
  edit and an unreadable archive. No mutation was attempted on the user's brew.
- Startup with AppKit menu construction retained 11 automatic or 12 custom-path
  reads in the fallback fixture. AppKit menu tracking passed. Offscreen renders
  covered all 16 pages in both themes. Reviewed compact snapshot comparison,
  the shared disk total, selected and all upgrade previews, partial results
  and the redis restart action.

## Localization

Swift compiler extraction (`-emit-localized-strings`) covered all 116 Swift
source files in both production targets: **819 unique keys**, none missing
from the 830-key catalog. Checked placeholders and language coverage. Compared
the unpacked German, Spanish, French and Portuguese resources to the catalog:
809 strings and 21 plural entries per language. English literals are in the
executable, with 21 plural entries in the bundle. The seven explicit English
format strings match the source keys when placeholders are numbered.

The compact header test used the actual snapshot title and action strings
for all five languages. Launches with different language preferences below
are smoke tests, not a complete manual review of each translation.

## Local artifact

```sh
bash Scripts/make-app.sh --output dist/v1.6.0-local
ditto -c -k --sequesterRsrc --keepParent dist/v1.6.0-local/Brewwery.app \
  dist/v1.6.0-local/Brewwery-1.6.0-local-universal.zip
```

- Ad-hoc signed, **not for distribution**. ZIP: 8,030,547 bytes. SHA-256:
  `b248f1f6430517ed5405df8ab667331c0bc0c328cccfb347eb087dad8e72217b`.
  This is not a DMG checksum.
- Verified the original bundle and an independently unpacked copy with
  `Scripts/verify-app.sh`, including build metadata, Mach-O UUIDs, signature,
  licenses, images, localized resources and embedded Sparkle 2.10.0. Both
  architectures (arm64 and x86_64) are present; both app slices target macOS
  14.0. Xcode warned about x86_64 deprecation.
- All 181 entries matched after extraction, including file contents, modes and
  nine symlinks. Only the version and build fields changed in Info.plist from
  150. The bundle identifier, minimum OS, feed URL and Sparkle public key match.

## Profile transition: 150 to 160

1. Verified the archived [1.5.0](QA-1.5.0.md) app and DMG signatures using
   macOS system trust and the DMG SHA-256 against the release checksum. Used a
   temporary copy of the app. Its executable matched the installed one, whose
   hash stayed unchanged after the checks.
2. Created a unique `--qa-profile` using the persistence code from tag
   `v1.5.0` (`45fd3ab`), a read-only scripted brew and disabled updates,
   notifications and Dock badge. Ran the packaged 150 (English), followed by
   the unpacked 160 (German, French, then English) against this same profile.
   Used `-ApplePersistenceIgnoreState YES`. Checked each running executable
   path and PID before requesting normal quit. All exited 0. AppKit logged a
   temporary-path sandbox extension warning without preventing launch or quit.
3. Each launch left Favorites, History, ignored updates and notification receipts
   byte-identical. Reopened the stores with build 160's code and verified seven
   settings, two favorites, a Doctor entry, the three grouped results and only
   redis and iTerm2 remaining. The separate openssl@3 change (3.5.0 to 3.5.1)
   survived without invented Service Health data. The gh ignore rule, Firefox
   snooze and two notification receipts survived. No pending operation or
   automatically created snapshot archive.
4. Launched and restarted the unpacked 160 on a second empty QA profile
   (Spanish, then Portuguese). History and Favorites stayed empty. Each of
   the six packaged launches made ten reads, including one exact `--version`.
   This fixture needed no inventory fallback. No disk scan, snapshot capture,
   metadata update or mutation ran during startup.

## Signed local release

- Local directory: `dist/release-1.6.0-final-Uzt3srl4/`. Rebuilt the universal app
  with Developer ID Application, hardened runtime and a secure timestamp.
  Both executable UUIDs, Info.plist and bundled resources matched the local
  candidate above.
- Apple accepted the app ZIP (`5d3ed74b-69eb-4385-9fe1-0de262d6d596`)
  and signed DMG (`a62893a5-870e-4390-ad20-dcdbfc327244`) with no
  issues. The first DMG request timed out before an entry appeared in Apple's
  submission history. The retry succeeded. Verified each submission hash
  against its notary log before stapling. Stapled the app before packaging,
  then stapled the DMG. Signatures, tickets and Gatekeeper passed for both.
- `hdiutil verify` passed. Mounted the DMG read-only and verified the
  Applications link, packaged Stable 160 executable and app ticket. All 182
  entries matched, including file contents, executable bits and nine symlinks.
- Final `Brewwery-1.6.0.dmg`: **8,945,414 bytes**. SHA-256:
  `ef1389b04e8626ed0179a2b5aea6ca3f289a0a845081c11d2f46318aac4e4945`.
  Use `Brewwery-1.6.0-SHA256SUMS.txt`, not the pre-stapling submission hash.
- Signed this final file for Sparkle. The public key matches build 150.
  `Scripts/verify-appcast.swift` checked the local appcast against the DMG:
  1.6.0 (160), macOS 14.0, expected GitHub URL, length and EdDSA signature.

## Local Sparkle installation from 1.5.0

1. QA profiles disable the in-app updater. Used the official `sparkle-cli`
   with the Sparkle 2.10.0 framework from 1.5.0. A temporary copy of build
   150 used a separate `SUDefaultsDomain` and was re-signed by the same team.
   A test launcher forwarded quit and relaunch so both versions used the
   same isolated QA profile and read-only brew. Only the enclosure URL was
   replaced in the loopback feed. Neither the DMG nor build 160 was modified.
2. Sparkle reported `Update available!` on probe, then found 1.6.0,
   downloaded all 8,945,414 bytes, extracted and installed the update,
   reported `Installation Finished` and exited 0. Both feed requests and
   the DMG request returned HTTP 200. Stopped the loopback server afterwards.
3. Build 150 quit normally. Build 160 relaunched from the same path under a
   new PID, completed inventory and quit normally. Both exited 0 and made
   ten read-only calls each, with no rejected commands. The temporary-path
   sandbox extension warning did not prevent either launch.
4. All 182 installed entries matched the signed app. Packaging, ticket and
   Gatekeeper checks passed again. All four profile JSON files remained
   byte-identical. Build 160 verified seven settings, two favorites, two
   History entries, three package results, the separate openssl@3 change,
   only redis and iTerm2 remaining, both ignore/snooze rules, two notification
   receipts and an empty operation journal.
5. The executable in `/Applications` remained on 1.5.0 with unchanged SHA-256.

## Public delivery

- Published [v1.6.0](https://github.com/brewwery/brewwery/releases/tag/v1.6.0)
  at `09fd8b1` as the latest stable release. A clean local checkout of
  `649494a` passed 377 tests plus the opt-in AppKit menu test, 16 appcast
  checks and universal packaging. Only CI and documentation changed between
  those commits. [Native CI](https://github.com/brewwery/brewwery/actions/runs/52772278989)
  passed for the tagged commit on retry after GitHub could not allocate
  a runner on the first attempt.
- Downloaded the GitHub DMG and checksum file without authentication.
  The checksum passed, both files matched the local originals byte for
  byte and the independent server download matched the same SHA-256.
  The public DMG passed signature, stapled ticket and Gatekeeper checks.
- Deployed site `78d9061` and docs `5c99d25` while the feed still served
  1.5.0. Checked 33 public pages in 11 languages, the docs including the
  upgrade guide, and the 13-page Pagefind index. The unversioned mirror,
  versioned download and five download button URLs returned the same DMG.
- Site `01c3d08` then promoted the [stable feed](https://www.brewwery.com/appcast.xml).
  The public XML matched the staged SHA-256:
  `f5ade23484c70f88a7ebef629b6b41e0d9be4f6cf80b462f4e50dfbc09b33a7c`.
  Downloaded the enclosure from the public XML and verified its GitHub URL,
  build 160, minimum macOS 14.0, exact length and EdDSA signature. Its
  contents were identical to the site mirror.
- Sparkle CLI `--probe` on a temporary 1.5.0 copy with isolated defaults
  and the original feed URL changed from `No new update available!` to
  `Update available!`. Both the probe copy and the installed app stayed
  on 1.5.0.

## Test boundaries

Installation and relaunch used a local feed. The public test verified
discovery and delivery, not another installation through the app menu.
Real Intel hardware, macOS 14, a fresh macOS account, live Homebrew mutations,
system notification delivery, VoiceOver and Reduce Motion were not tested here.
