# Changelog

## 1.6.0

2026-12-30, build 160. [Release and downloads](https://github.com/brewwery/brewwery/releases/tag/v1.6.0).
See [release notes](docs/release-notes/v1.6.0.md) and [release QA](docs/QA-1.6.0.md).

- **Upgrade Preview** shows version changes, possible dependency updates, related
  running services and the exact commands before upgrading one, selected or all
  available packages on Updates. The estimate runs only when confirmation opens.
  If a later group changes while an earlier one runs, Brewwery stops before
  running the changed group. Review the remaining packages before continuing.
- **Service Health** flags running services found stopped or in error after
  an upgrade, including partial upgrades. History keeps the comparison. Restart
  requires separate confirmation and a fresh check of the installation,
  formula identity and service status. Brewwery never restarts services automatically.
- **Disk usage** lists measured package sizes and their installed dependencies.
  Select packages to see the combined size with shared dependencies counted
  once. Incomplete dependency sizes are marked unknown. This total is separate
  from Homebrew's cleanup estimate.
- **Environment snapshots** record installed package versions and service
  statuses on demand. Compare changes, additions and removals across two
  local snapshots of the same Homebrew installation, even after restarting
  Brewwery. Comparing saved snapshots does not run Homebrew.
- Cancelling a snapshot during capture discards the pending reads. Snapshot
  saves and retries preserve other changes to the same archive. Older History
  entries keep their original upgrade results without inferred service changes.

## 1.5.0

2026-12-26, build 150. [Release and downloads](https://github.com/brewwery/brewwery/releases/tag/v1.5.0).
See [release notes](docs/release-notes/v1.5.0.md) and [release QA](docs/QA-1.5.0.md).

- **Upgrade Impact** shows version changes detected outside the selection in the
  progress panel and History, even after a partial failure. These changes are
  searchable but never added to selected totals or **Review remaining**.
- Faster Dashboard startup, especially with a custom Homebrew path. Startup
  reads share one version check; changes to packages still require fresh checks.
- **Disk usage** in Cleanup scans Cellar, Caskroom and the Homebrew cache only
  on request. It shows the five largest packages and Homebrew's separate cleanup
  estimate. Scanning can be cancelled and never authorizes removal.
- The macOS menu bar shows active Homebrew updates, version changes and the
  last check time. Choose a package to filter Updates, or a running operation
  to see its progress. Opening the menu never runs brew. **Check for updates**
  opens the same confirmation as the Updates page.
- **Services** in the menu bar shows the last known status of up to ten
  services, running first. **Recent Activity** shows the last five operations,
  grouping multi-command upgrades with their package outcomes. Choose a row
  to reveal it in Services or History without repeating the operation.
- Brewwery stops a cancelled command's process group before allowing another
  change. Commands are refused if the selected Homebrew executable resolves to
  a different path or its prefix changes.
- Cleanup rechecks the approved preview before removing files. A changed plan
  needs a new preview and confirmation. A cancelled cleanup is now distinct
  from a preview error, and restarting a disk scan cannot overlap the old scan.
- The menu refreshes services after package changes and hides stale package
  actions when an update check fails. A successful Homebrew update refreshes
  the displayed Homebrew version.

## 1.4.0

2026-12-20, build 140. [Release and downloads](https://github.com/brewwery/brewwery/releases/tag/v1.4.0).
See [release notes](docs/release-notes/v1.4.0.md) and [release QA](docs/QA-1.4.0.md).

- **Review remaining** in the progress panel and History prepares a new selection for
  unchanged or skipped packages that still match the same Homebrew installation and
  versions. Nothing runs until you confirm **Upgrade selected**, even after a restart.
- Filter Updates by name, Formulae, Casks or Pinned. **Select all visible** skips pinned
  packages. Hidden rows are deselected and filtering leaves the Dock count unchanged.
- **Ignore this version** hides one offered version. **Snooze for 7 days** hides the
  package even if another version arrives. Both survive a restart, stay out of update
  counts and can be undone from **Updates → Ignored → Restore**.
- **Upgrade all** now shows and runs only the named, active formulae and casks.
  Ignored and pinned rows are excluded from bulk selections and **Review remaining**.
  These preferences do not pin packages or prevent Homebrew from updating dependencies.
- **Settings → Homebrew updates** lets you opt into one notification per check for
  newly available package versions. Ignored, snoozed and pinned packages stay silent.
  Brewwery remembers announced versions across restarts. Click the notification to
  review Updates. Nothing is upgraded automatically.
- Choose how often Brewwery checks while running: every 30 minutes (default), 1 hour,
  6 hours or 24 hours. Notifications are off by default.
- **History** groups commands from the same bulk upgrade and counts packages that
  updated, stayed unchanged, did not run or could not be verified. Each command
  keeps its own status and output.
- Search by package name or log text and filter by operation, command status and
  package result. **Review remaining** only considers the matching rows.
- Local JSON reads and History exports run in the background. Export saves the
  full history in the existing JSON format, regardless of the active filters.
- The macOS app now also speaks French, Spanish and Portuguese. Long action bars
  wrap in narrow windows and keyboard focus is visible before selecting a table row.
- A single **Upgrade** in Updates rechecks the exact package kind, version, visibility
  and Homebrew installation before running. Opening a notification clears old selections.
- History exports cannot overwrite the app's own state files.

## 1.3.0

2026-12-17, build 130. [Release and downloads](https://github.com/brewwery/brewwery/releases/tag/v1.3.0).
See [release notes](docs/release-notes/v1.3.0.md) and [release QA](docs/QA-1.3.0.md).

- **Safer confirmations.** Cleanup previews, selected upgrades and Brewfile comparisons
  belong to one Homebrew executable and prefix. If it changes or disappears, Brewwery
  stops rather than switching installations. New interrupted operations are checked
  against their original installation; older History and interruption records still load.
- Settings keeps a draft path until Save. Save and Reset are unavailable during a change
  and invalidate stale selections, previews and comparisons when applied.
- Brewfile checks every required inventory before offering an installation and checks
  again on confirmation. Failed reads are retryable, not treated as empty installations.
  Missing package identifiers and invalid tap names also block installation.
- Incomplete responses from `brew outdated` no longer clear the last successful count
  or advance the check time. Dashboard totals and previews exclude pinned packages.
- **Upgrade selected** reports Updated, Unchanged, Not run or Could not verify per
  package. History retains those observations separately from the command exit status.
- Check for updates shows both the metadata refresh and the installed-package check.
  The Actions drawer uses the available window height even for a single result.
- Older responses no longer replace newer inventory. Packages prefers linked versions
  and shows all installed versions when ambiguous. A Details failure leaves Search usable.
- **Donate** below Settings opens PayPal in your browser for optional contributions
  of any amount.

## 1.2.0

2026-12-05, build 120. [Release and downloads](https://github.com/brewwery/brewwery/releases/tag/v1.2.0).
See [release QA](docs/QA-1.2.0.md) for verification of the previous-version upgrade and the final artifact.

- **Upgrade selected:** check individual formulae and casks on Updates and confirm the exact
  named commands. Pinned or no-longer-outdated packages cannot slip into a confirmed run.
  A failed or cancelled command stops the remaining batch; the refreshed list reflects any
  partial changes. The selection is never retried automatically.
- After Force Quit, Brewwery checks for an unfinished change started by 1.2.0 before allowing
  further changes. A still-running command is left alone. If its result was not saved,
  refresh the affected data or preview cleanup again, then find the operation marked
  **Interrupted** in History. Brewwery never retries it automatically or rolls changes back.
- Cleanup consumes its preview: running it again requires a new preview and confirmation.
  See [interrupted operation QA](docs/QA-interrupted-operations.md) for the crash tests and limits.
- Upgrading from 1.1.1 keeps Settings, Favorites and History in their existing locations.
  Finish any 1.1.1 Homebrew operation before replacing the app: that version did not write
  an interruption record.

## 1.1.1

Reliability fixes after the native-app audit. No new Homebrew commands.

### Fixed
- Packaging uses SwiftPM's actual product directory, not the obsolete `.build/apple` path.
  The packaged executable reports its compiled version/build without starting the app.
  Packaging verifies these against Info.plist, both architectures, resources, signatures and
  the linked executable's Mach-O UUIDs.
- Mutating operations reserve their slot before detection starts. Metadata updates, taps and
  pin/unpin share the coordinator; the runner independently rejects overlapping mutations.
- Buffered commands now support task cancellation, process-group termination, safety
  timeouts and explicit output-size errors. Path-validation probes also have a deadline.
- Streaming pipes no longer queue unlimited chunks. Slow consumers retain the terminal
  result and bounded output; split UTF-8 characters are preserved. Cancelling the caller
  waits for the process to exit before the operation slot is released.
- Package and service lists refresh after failed or cancelled operations as well as success,
  because Homebrew may have applied part of a change.
- Option-shaped package, cask, service, tap and search arguments are rejected before spawn.
- Detail drawers ignore stale package-info responses. Failed dependent checks show a retry
  state instead of incorrectly claiming that no packages depend on a formula; Packages now
  loads dependents too.
- Sparkle appcasts use a release-specific directory containing only the current DMG,
  with delta generation disabled. Old artifacts no longer acquire the newest release URL.
  A public-key verifier checks version/build, minimum OS, enclosure URL, byte length and
  the exact DMG's EdDSA signature before copying the feed to the website.
- Favorites/History read and write failures are visible and retryable. Corrupt JSON is backed
  up before replacement. JSON encoding, backup and atomic writes now run on a serial
  background queue, with rapid changes coalesced to the latest pending snapshot per store.
  Normal quit waits for persistence, warns if saving failed and is blocked during a mutation.

### Changed
- About and Settings credit [by Made Büro](https://github.com/madeburo).
- Bundles include the project MIT license and Sparkle's third-party license notices.
- README and security documentation describe the native app, Sparkle network activity and
  local data storage. The original copyright holder is unchanged.
- Native CI runs isolated tests and universal packaging verification without signing secrets
  or release publication. The release script runs the isolated test suite before packaging.
- `--qa-profile <name>` isolates Favorites, History and app preferences for packaged-app
  clean-install/restart checks without replacing the working profile. QA disables Sparkle
  and window-frame autosaving; it does not isolate or mutate Homebrew by itself.

Local verification and remaining release gates: [1.1.1 QA](docs/QA-1.1.1.md).

## 1.1.0

Ways to act on what Brewwery shows: report a problem without leaving the app, install a
Brewfile's missing packages, hold a formula at its version — and a German interface.

### Added
- Report a problem: a report you review first, then open as a GitHub issue or an email and
  send yourself. Nothing is sent automatically. It is available from Settings, the Help menu
  and the menu bar, and for failed operations and failed History entries.
- Brewfile: compare a Brewfile with this Mac and install only what is missing. Brewwery
  writes its own install list, so Homebrew never runs Ruby from a file someone sent you.
- Pin formulae: a pinned formula keeps its version, is skipped by Upgrade all and is not
  counted as outdated.
- A Go menu: ⌘1…⌘9 switch between the first nine pages.
- German interface. French, Spanish and Portuguese are planned for the next version.

### Changed
- Page headers move their buttons onto a second row when a translation makes them too wide.

### Fixed
- Settings › About no longer lists Apple Silicon as the only primary platform.

## 1.0.1

The outdated count had no home in the app: the Dock badge ran its own `brew outdated` every
half hour, so nothing in the window explained the number, and it kept the old count after an
upgrade until the next background check. There is now one list, and everything reads it.

### Added
- The count appears next to Updates in the sidebar, in the status bar and in the menu bar,
  so the number on the Dock is visible inside the app.
- The Updates page says where the count comes from and when it was last read.
- Settings gains a Dock section: the badge can be switched off.

### Changed
- The outdated list loads at launch with the installed packages, instead of 15 seconds later
  in a separate check.
- The background refresh is silent: it no longer flashes a loading state over a page that is
  being read, and a failed background check keeps the last good list instead of blanking it.
- Page headers keep their buttons at full width; a longer subtitle wraps instead.

### Fixed
- Upgrading from inside Brewwery clears the Dock badge immediately.
- A silent refresh at launch no longer leaves the Updates page showing "Loading updates...".

## 1.0.0

Brewwery is now a native macOS application. It replaces the Electron, React and Rust build of
0.9.7 with Swift 6, SwiftUI and AppKit, and keeps the same features, Homebrew commands and
validation rules.

### Changed
- Rebuilt natively: no Electron, Node or Rust runtime is shipped.
- The title bar is gone. Search and Settings sit in each page's header, next to that page's
  actions; the search field is compact and widens while you type.
- Packages, Casks and History filter from the header instead of a second search box.
- The first-launch overlay is removed; the "Homebrew not found" panel and Settings cover the
  same ground.
- The Dashboard no longer repeats the "Homebrew not found" error inside every card.
- Brewfiles can be opened with a file picker as well as by typing a path.
- The logo is rendered from the original vector artwork.

### Fixed
- Cancelling an operation now stops Homebrew's own child processes (`git`, `curl`) as well as
  `brew` itself.
- Formula names containing a `..` path segment are rejected before Homebrew is run.
- Validating a custom Homebrew path can no longer report a broken executable as valid.

### Requirements
- macOS 14 or later, Apple Silicon or Intel.
