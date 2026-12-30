# Brewwery

Homebrew, without the terminal. A native macOS Homebrew GUI built with Swift 6, SwiftUI and
AppKit. No Electron, Node, Rust runtime, WebView or JavaScript bridge.

**Brewwery 1.6.0 (build 160)** for Apple Silicon and Intel, macOS 14 or later.
[Download the signed, notarized DMG](https://github.com/brewwery/brewwery/releases/download/v1.6.0/Brewwery-1.6.0.dmg)
or [verify its SHA-256](https://github.com/brewwery/brewwery/releases/download/v1.6.0/Brewwery-1.6.0-SHA256SUMS.txt).
See the [1.6.0 release notes](docs/release-notes/v1.6.0.md), [release QA](docs/QA-1.6.0.md)
and [changelog](CHANGELOG.md).

- On **Updates**, **Upgrade Preview** shows version changes, possible dependency
  updates, related running services and exact commands for one package, a selection
  or all available updates. The preview is an estimate, not a guarantee. Brewwery
  rechecks each group before running it. The progress panel and History show
  what happened to each package, including any that didn't run. **Other detected
  changes** lists version changes outside the selection without adding those packages
  to **Review remaining**.
- **Service Health** flags a previously running service that is stopped or in
  error after an upgrade. Restart from the progress panel requires confirmation
  and a fresh check. History records the observation, not a restart command.
- **Cleanup > Scan disk usage** measures Cellar, Caskroom and the Homebrew cache
  on demand. Select packages to see their total size with shared dependencies
  counted once. Unknown sizes stay unknown, and the cleanup estimate is separate.
  A scan never deletes files. Cleanup rechecks the preview before deleting
  anything and requires a new confirmation if the plan changes.
- The **menu bar** shows updates, live progress, services and recent activity.
  Open a row to see details in Brewwery. Opening the menu never runs Homebrew.
- Dashboard startup reuses a single version check for a custom path. Before making
  changes Brewwery checks the selected Homebrew installation again. An incomplete
  Brewfile comparison blocks installation.
- If Brewwery closes during a change started in 1.2.0 or later, reopening shows whether Homebrew
  is still running. Once it stops, refresh the affected data or preview cleanup again.
  An unknown result is marked **Interrupted** in History, never retried or rolled back.

[by Made Büro](https://github.com/madeburo) · [Website](https://www.brewwery.com) ·
[Releases](https://github.com/brewwery/brewwery/releases) · [Documentation](https://docs.brewwery.com)

## Features

* Packages and casks: search, inspect, install, uninstall and upgrade with confirmation.
* Discover collections, local Favorites, leaves, installed dependents and formula pinning.
* Services, taps, cleanup preview and Doctor.
* **System > Snapshots**: take a snapshot before and after an upgrade to compare
  installed formula and cask versions and service statuses. The two most recent
  snapshots of the same installation are compared by default. Choose an earlier
  baseline, choose **No comparison** to inspect one snapshot, or switch to
  **All** to include unchanged items. Comparing snapshots runs no Homebrew
  commands. Snapshots are local records, not backups or rollback points.
* Filter updates, ignore a version or snooze a package for seven days. Upgrade all
  lists the active targets before confirmation. Ignored and pinned rows are excluded.
* Opt into macOS notifications for newly available package versions while Brewwery runs.
* Search History by package or log text, inspect grouped results, review remaining
  packages after a restart and export the full operation log as JSON.
* Read/export Brewfiles and install missing supported entries from a validated install list.
* Live progress and cancellation, Dock update count and dark/light/system themes.
* English, German, French, Spanish and Portuguese in packaged builds.
* Report a problem with a preview you review before opening an email or GitHub issue.

## Install

Download a published DMG from [GitHub Releases](https://github.com/brewwery/brewwery/releases),
open it, and move Brewwery to Applications. Homebrew must already be installed; Brewwery
does not install it automatically. Custom executable paths can be validated in Settings.

The local build below is ad-hoc signed, **not notarized**. It is not a public-release artifact.
Do not disable Gatekeeper globally. Only approve a downloaded app after verifying its source.

## Support Brewwery

Brewwery is free and open source. Donations are entirely optional. **Donate** below
Settings opens [PayPal](https://paypal.me/UmidM) in your browser. You choose the
amount there. Brewwery does not collect payment details.

## Requirements

* macOS 14 or later, Apple Silicon or Intel (see `docs/ARCHITECTURE-DECISIONS.md` §2)
* Xcode 26.6 or later for universal packaging (Swift 6; isolated tests also pass with Xcode 16.4)
* Homebrew, for the app to manage — Apple Silicon and Intel prefixes are both supported

## Build and run

```bash
swift build          # compile
swift run Brewwery   # run without packaging
BREWWERY_LIVE=0 swift test --skip BrewweryLiveTests  # isolated tests, no real Homebrew
```

Build a local application bundle (ad-hoc signed, launchable, not distributable):

```bash
Scripts/make-app.sh
bash Scripts/verify-app.sh dist/Brewwery.app
open dist/Brewwery.app
```

For an isolated first-launch/restart check of that exact bundle:

```bash
dist/Brewwery.app/Contents/MacOS/Brewwery --qa-profile clean-160 -ApplePersistenceIgnoreState YES
```

Use a new profile name for each clean-install pass. QA profiles keep Favorites/History in
`~/Library/Application Support/Brewwery QA/<name>/` and preferences in
`com.brewwery.qa.<name>`. The window title identifies the QA profile, window-frame autosaving
is disabled and Sparkle is not started. Quit and repeat the command with the same name to
check persistence. Package notifications are off by default. Each profile has its own
preference and delivery records. macOS authorization and Notification Center belong to the app,
not the profile. Ordinary launches still use your normal profile. QA profiles do **not**
sandbox Homebrew: do not run install, uninstall or other mutations against your working
installation. They also do not replace a fresh macOS account or Gatekeeper test.

## Tests

| Suite | What it covers | Real Homebrew |
| --- | --- | --- |
| `BrewweryCoreTests` | parsers (legacy Rust fixtures), validation, detection, streaming, process-group cancellation | no — a scripted `brew` double |
| `BrewweryAppTests` | operation history and toasts, search debounce, table navigation and column layout, every page rendered in both themes, icon-button accessibility lint | no |
| `BrewweryLiveTests` | every read, install/uninstall, cancelling a real download, service start/stop, tap add/remove, custom path, offline failure | **yes**, opt-in |

Run the live suite deliberately — it installs and removes `hello`, `go` and `etcd`, and
adds and removes the `teamookla/speedtest` tap:

```bash
BREWWERY_LIVE=1 swift test --filter BrewweryLiveTests
BREWWERY_LIVE=1 BREWWERY_LIVE_UPGRADE=<outdated-formula> swift test --filter testUpgradeOneOutdatedFormula
```

Review every screen after a UI change:

```bash
BREWWERY_SNAPSHOT_DIR=/tmp/brewwery-snapshots swift test --filter RenderingTests
```

## Releasing

```bash
Scripts/release.sh --sign "Developer ID Application: …"   # notarises with the "Brewwery" notarytool profile
```

This first runs the isolated test suite, builds a universal app, signs it inside-out with the hardened runtime, notarises and
staples it, wraps it in a signed DMG, notarises and staples that, and regenerates
`dist/appcast/appcast.xml`.

The appcast is generated from the current DMG only, with embedded release notes and no
delta files. `Scripts/verify-appcast.swift` checks its version/build, minimum OS, download
URL, byte length and EdDSA signature against the bundle's public key. Then:

1. upload `dist/appcast/Brewwery-<version>.dmg` to the GitHub release for the matching source tag;
2. download that public file and compare its SHA-256 with the signed local artifact;
3. deploy and verify the matching website, DMG and docs while the old feed remains live;
4. publish the feed at the `SUFeedURL` in `Packaging/Info.plist` only after verifying the
   public enclosure, then check the feed and test Sparkle installation/relaunch separately.

Pass `--site-public "<website>/public"` to also copy the DMG to `download/brewwery.dmg` and the
appcast to `appcast.xml` in the website, ready to deploy.

Website and documentation screenshots come from the app itself, in demo mode against a scripted
Homebrew, so they never show a real machine's data:

```bash
Scripts/screenshots.sh dist/screenshots
```

Sparkle signs updates with the EdDSA key stored in the login keychain under the account
`brewwery`. Keep a secure offline backup outside the checkout; never commit or upload keys.
Packaging verification does not replace clean-install, Intel hardware or notarization QA.
See [the release checklist](docs/RELEASE-CHECKLIST.md).

Native 1.x users update through **Settings > Application updates > Check for updates now**.
Finish Homebrew operations before installing and relaunching. Settings, Favorites and
History keep their existing locations. Electron 0.9.x has no Sparkle updater and requires
the DMG; its app data is not automatically migrated.

## Brand assets

The wordmark and the menu-bar icon are authored as SVG in `Packaging/Logo/`. macOS cannot load
SVG into `NSImage` outside an asset catalog, so they are rasterised once into
`Sources/Brewwery/Resources`:

```bash
LOGO=Packaging/Logo
swift Scripts/render-svg.swift "$LOGO/Brewwery-Logotype.svg" Sources/Brewwery/Resources/WordmarkDark.png  962 305
swift Scripts/render-svg.swift "$LOGO/Brewwery.svg"          Sources/Brewwery/Resources/WordmarkLight.png 962 305
swift Scripts/render-svg.swift "$LOGO/menu-bar-icon.svg"     Sources/Brewwery/Resources/MenuBarIcon.png   256 256
```

The renderer draws through WebKit — the same engine the Electron build used — so the output is
identical to 0.9.7, at 2× with a real alpha channel. Re-run it whenever a logo changes.

## Layout

```text
Sources/
├── BrewweryCore/          # no UI — testable on its own
│   ├── Homebrew/          # detection, typed commands, validation, runner, coordinator
│   ├── Models/            # Formula, Cask, OutdatedPackage, BrewService, …
│   ├── Parsers/           # ports of the Rust parsers, fixture-tested
│   ├── Persistence/       # settings, history, favourites
│   ├── Errors/  Logging/  Utilities/
│
└── Brewwery/              # the app
    ├── App/               # entry point, delegate, environment, commands, operations
    ├── DesignSystem/      # palette, metrics, components, tables, state panels
    ├── Features/          # Shell (sidebar, status bar, global search) + one per screen
    ├── Models/            # @Observable feature models
    └── Catalogs/          # the bundled Discover / command / Brewfile data

Tests/                     # core, app, live and shared test-support targets
Packaging/                 # Info.plist and entitlements
Scripts/make-app.sh        # builds and optionally signs Brewwery.app
docs/                      # audit, legacy→native map, architecture decisions
```

## How a command reaches Homebrew

```text
SwiftUI view
  → feature model (@Observable, @MainActor)
    → HomebrewClient (actor)
      → HomebrewCommand — validates its arguments, produces argv
        → HomebrewRunner (actor)
          → ChildProcess — posix_spawn, own process group, no shell
            → brew
```

The UI cannot construct a command line. `HomebrewCommand` is a closed enum with no case that
accepts free-form arguments, every dynamic component is validated before argv exists, and no
shell is involved at any point. Cancelling an operation signals the child's whole process
group, so `brew`'s own `git` and `curl` children go with it.

## Security

* no generic shell execution, no `sudo`, no telemetry or cloud sync in the desktop app;
* mutating operations are allowlisted and confirmation-gated, cleanup additionally
  preview-gated;
* package, cask, service and tap names, search queries and Brewfile paths are validated;
  option-shaped names and traversal segments are rejected;
* external links open only against the allowlist in `ExternalLinkPolicy`;
* only `HOMEBREW_NO_AUTO_UPDATE` and `HOMEBREW_NO_ANALYTICS` are injected into Homebrew's
  environment;
* one mutating operation at a time, including metadata, tap and pin/unpin operations;
* cancellation terminates the process group; reads have a 60-second safety timeout, short
  mutations 5 minutes and path probes 10 seconds. Streaming operations have their own limits;
* buffered stdout/stderr are capped at 16 MB per pipe with an explicit error, not silently
  truncated JSON. Live output and pending UI events are bounded.

**Network activity:** Homebrew downloads metadata and packages. Configured app bundles use
Sparkle to check the Brewwery appcast and download app updates; automatic checks can be
disabled in Settings. Opening homepages, the website, GitHub or email is user-initiated.
The website has its own analytics policy, separate from the desktop application.

**Local data:** settings use UserDefaults. Favorites, History, environment snapshots,
ignored and snoozed updates and the record of notified versions are stored locally under
`~/Library/Application Support/Brewwery/`. They are not uploaded. JSON reads, encoding, recovery
copies and atomic writes use a serial utility queue. Environment snapshots load
on demand. Saves and retries apply individual edits to the latest locked archive,
so concurrent edits in the same profile are preserved. Normal quit waits for pending writes.
Write errors retain changes in memory and show Retry; quitting after a failed save requires an explicit choice
to discard them. Unreadable JSON is copied to an `.unreadable-<UUID>.bak` file before a later
save replaces it. An unreadable environment snapshot archive blocks further captures
until it can be loaded. Force-quit or power loss can still lose changes not yet written.
History export runs separately in the background and includes all entries, even when the
view is filtered. Review command output for private information before sharing it.

## Credits and License

Brewwery is maintained by [Made Büro](https://github.com/madeburo). Source is available under
the [MIT license](LICENSE); its existing copyright notice remains unchanged.
[Sparkle](https://sparkle-project.org/) provides app updates. The packaged About panel links
to both the project license and Sparkle's bundled third-party notices.

## Documentation

* [1.6.0 release QA](docs/QA-1.6.0.md) - preview, service health, shared dependencies, snapshots and upgrading from 1.5.0
* [1.5.0 release QA](docs/QA-1.5.0.md) - upgrade impact, disk usage, menu bar and upgrading from 1.4.0
* [Startup measurements](docs/QA-startup.md) - command counts and time to Dashboard data
* [1.4.0 release QA](docs/QA-1.4.0.md) - Smart Updates, notifications, localization and upgrading from 1.3.0
* [1.3.0 release QA](docs/QA-1.3.0.md) - installation safety, partial upgrades, public downloads and Sparkle discovery
* [1.1.1 local QA](docs/QA-1.1.1.md) - verified results and remaining manual checks
* [1.2.0 local QA](docs/QA-1.2.0.md) - packaged 1.1.1-to-1.2.0 replacement, restart and updater limits
* [Native release checklist](docs/RELEASE-CHECKLIST.md) - packaging and publication gates
* `docs/MIGRATION-AUDIT.md` — the Phase 0 audit of the legacy app
* `docs/LEGACY-TO-NATIVE-MAP.md` — every legacy module and its replacement
* `docs/ARCHITECTURE-DECISIONS.md` — every deliberate departure, with reasons
