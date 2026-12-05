# Brewwery 1.2.0: local release QA

Verified on Apple Silicon on 2026-12-05. Candidate: **1.2.0 / 120 / Stable**.
Baseline: the packaged **1.1.1 / 111 / Stable** release, not an earlier development
build carrying the old number. The final app and DMG were notarized. The local checks
below were run before promoting any release or public appcast.

## Build

- `BREWWERY_LIVE=0 swift test --disable-automatic-resolution --skip BrewweryLiveTests`:
  159 core and 75 app tests passed. Includes interrupted operations and selection-only
  upgrades on a fake brew.
- `Scripts/make-app.sh --output dist/v1.2.0-local`: universal app built and verified.
  Plist and executable agree on version, build and ID. The main executable and Sparkle
  contain arm64 and x86_64; minimum macOS is 14.0. Strict ad-hoc signature, resources,
  licenses and both localizations passed the bundle verifier.
- Local artifact: `dist/v1.2.0-local/Brewwery-1.2.0-local-universal.zip`,
  6,372,738 bytes, SHA-256
  `317666082e83b2f817ca74a227aeb303344822df6e2a72e725e2ec88a791acc6`.
  The extracted bundle also passed the verifier and both Mach-O UUIDs matched the build.

## Transition from 1.1.1

1. Copied the archived release app into a new temporary directory and verified its
   embedded executable was 1.1.1 / 111. Created a fresh named QA profile with Favorite,
   History and Settings stores compiled from the local `v1.1.1` tag. Seeded a formula
   (`jq`), a cask (`iterm2`), a Doctor entry with fixed ID, timestamp and output, Light
   appearance, a custom fake brew path and non-default preferences.
2. Launched that 1.1.1 app with `--qa-profile <name> -ApplePersistenceIgnoreState YES`.
   Observed fresh package and outdated reads on the fake executable; requested normal
   termination of that exact PID and verified exit status 0.
3. Moved the stopped test copy aside and extracted the candidate ZIP to the **same**
   `Brewwery.app` path. Launched 1.2.0 against the same profile and quit normally. Both
   JSON files had the same SHA-256 as after 1.1.1 quit. The 1.2.0 stores decoded the
   original Favorites, History payload and preferences without error.
4. Added a third favorite and a second History entry through the 1.2.0 stores. Reopened
   and quit the packaged 1.2.0 again, then read the stores in a fresh process. All three
   favorites, both History IDs/outputs, Light, the custom path and the Dock, prerelease
   and automatic-update preferences remained intact. The new journal had no pending
   operation; no corrupt-file backup appeared.

The packaged app was launched three times. Data was seeded and asserted via the production
store classes, not by clicking through the UI. All observed brew invocations were
read-only and reached the test executable. No replacement in `/Applications`.

## Pre-notarization DMG and Sparkle install/relaunch

Separate from the manual ZIP replacement above, a real **Sparkle 2.10.0** update passed
on a disposable 1.1.1 installation on 2026-12-05. No public download or feed was used.

- **Artifact:** `dist/v1.2.0-signed-local-OJ7OQK/Brewwery-1.2.0.dmg`, 7,068,669 bytes.
  SHA-256: `0d38dcf69daf5e61e30c7c4b8cc632ee98eccc08374b01925b3843e1fda40e65`.
  The app, nested Sparkle components and DMG are Developer ID signed (team
  `9ZD5Z98WKU`); the app uses the hardened runtime. The DMG passed strict signature
  and image checksum verification; the read-only mounted app passed the bundle verifier.
  The appcast verifier checked the signed archive against the embedded EdDSA public key.
- **Test setup:** copied the archived 1.1.1, changed only the Sparkle preference domain
  in its plist and re-signed the host with the same identity. Both executable UUIDs
  matched the archived release. The old and new apps used the same named QA profile
  and read-only fake brew. The official `sparkle-cli` source was built against the
  unmodified Sparkle framework from 1.1.1. A loopback server served the generated
  appcast with only its enclosure URL redirected to the same server.
- **Download and install:** the server observed `GET /appcast.xml` (200) followed by
  `GET /Brewwery-1.2.0.dmg` (200, 7,068,669 bytes). The client reported 100%,
  extracted the archive and finished installing with exit code 0. Sparkle performed
  the replacement; there was no manual copy into the install path.
- **Relaunch:** Sparkle's `--application` target was a disposable launcher that forwards
  quit and launch to the real binary with `--qa-profile`; this prevents a normal
  macOS relaunch without arguments from opening the user's profile. The old Brewwery
  PID **39748** exited normally; a new Brewwery PID **41268** ran from the same test
  path. The installed binary reported **1.2.0 / 120 / Stable**. All 172 bundle entries
  matched the candidate (file contents, paths and symlink targets), and strict
  signature verification passed after installation. The default production feed/key
  were unmodified in the installed candidate.
- **Data and cleanup:** the new version read both original Favorites, the original
  History entry and non-default preferences, including the fake brew path. The new
  process also quit normally. The local feed was stopped. The copy in `/Applications`
  stayed at 1.1.1 with the same executable SHA-256 before and after the test.

This verifies local delivery and the real installer for the earlier DMG only. Do not
publish that DMG, its checksum or its QA appcast.

## Final notarized artifacts

The tested, Developer ID-signed universal app was copied without recompiling.
Apple accepted both submissions with status code 0 and no reported issues:

| Submission | Apple submission ID |
| --- | --- |
| Brewwery.app (submitted as a ZIP) | `83628b20-91d3-4044-89d6-d4ab801518f0` |
| DMG containing the stapled app | `4f26f46d-dab4-4ea1-ab75-36656b747bb5` |

- Final local directory: `dist/release-1.2.0-final-yQ8fEO/`. It contains the app,
  DMG, checksum file, staged `appcast.xml` and both Apple notary reports.
- Final `Brewwery-1.2.0.dmg`: **7,071,980 bytes**. SHA-256:
  `b1a2773eb039d4a9d06cb884df50b26368ed6c8f0bd4cf0109f9c59a16a8d0b9`.
  This is the hash **after** stapling the DMG, not the hash of the Apple submission.
- Both tickets passed `stapler validate`. Gatekeeper accepted the DMG and the app
  from inside the read-only mounted DMG as `Notarized Developer ID`. The mounted app
  passed strict signature, version/build and universal-binary checks; both executable
  UUIDs matched the previously tested app.
- Sparkle signed the final stapled DMG. The release verifier checked version 1.2.0,
  build 120, minimum macOS 14.0, URL, byte count and EdDSA signature. The archived
  **1.1.1 / 111** public key independently verified the same enclosure. The local
  checksum file also passed verification.

The menu-driven update and relaunch on a fresh macOS account were **skipped by
request**. Neither the prior CLI run nor this cryptographic check is an end-to-end
runtime test of the final DMG. No public delivery, Intel/macOS 14 runtime, clean-Mac
Gatekeeper run or live Homebrew mutations were tested in this pass.

## Public delivery and update discovery (December 5, 2026)

- The [GitHub release](https://github.com/brewwery/brewwery/releases/tag/v1.2.0)
  and the [website download](https://www.brewwery.com/download/brewwery.dmg)
  both served the notarized DMG over unauthenticated HTTPS. Each download was
  7,071,980 bytes and matched the final SHA-256 above, byte for byte.
- The [website changelog](https://www.brewwery.com/changelog) and
  [documentation](https://docs.brewwery.com/changelog) were live on 1.2.0 while
  the public feed still advertised 1.1.1. Only then was the
  [stable appcast](https://www.brewwery.com/appcast.xml) switched to build 120.
  Its enclosure was downloaded again and verified against its length and EdDSA
  signature. The public key matched the one in the original 1.1.1 DMG.
- A temporary copy of the published 1.1.1 (build 111), with an isolated defaults
  domain, was probed using the same Sparkle framework as the shipped app. No
  custom feed URL was supplied. Sparkle returned `Update available!` (exit 0);
  the test copy remained on build 111. This verified discovery, not installation
  or relaunch through the app menu.
