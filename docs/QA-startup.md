# Dashboard startup: Brewwery 1.5 development

The 1.4 fixture log counted 23 matches for the substring `--version`. The original
130 and 140 argument lists and the unoptimized 1.5 test agree: **21** standalone
`--version` commands, plus two inventory fallbacks using `--versions`.

| Dashboard path | Exact version probes (FakeBrew) | FakeBrew median | Installed Homebrew median |
| --- | ---: | ---: | ---: |
| Saved custom path | 21 to 1 | 468 to 378 ms | 2.782 to 1.581 s |
| Automatic detection | 1 to 0 | 384 to 367 ms | 1.841 to 1.527 s |

## Measurement

On macOS 27.3 arm64, host the real SwiftUI `RootView` offscreen in a debug XCTest.
Start the clock immediately before hosting; run `AppEnvironment.prepare()` from the
parent task just as the app does. Stop when preparation and the Dashboard service load
have both finished. Use fresh stores, defaults and client each run, with no updater or
notification driver. Alternate custom and automatic paths eight times per build, discarding
the first pair as warm-up. This measures time to data, not process launch or first paint.

For the local read-only timing run both paths used `/opt/homebrew/bin/brew`
(7.0.21-210-g3556b4d). All runs returned 78 formulae, 0 casks, 0 updates and 3 services.
The range for the custom path was 2.579-4.233 s before and 1.556-1.638 s after; automatic
was 1.760-3.549 s before and 1.499-1.608 s after. Cache state, system load and inventory
affect times. Only the test double logs command arguments; timings are not CI thresholds.

## Regression checks

Before the change, applying the saved path, detection, config and version accounted for
six probes. Inventory (including fallback), leaves and pins accounted for ten, services
for two, and the installation-bound outdated read for three. The client and runner
repeatedly called the same full validation.

The Dashboard now shares the initial check only while reading the same executable.
The two fresh prefix reads, fallback inventory commands and the check before writing
remain. If config lacks a version, the custom probe supplies it; automatic detection
runs one fallback. Tests cover retry, executable replacement, permissions, changes to
symlink targets during prefix lookup, and failures during buffered and streaming writes.

```sh
BREWWERY_LIVE=0 swift test --disable-automatic-resolution --filter 'StartupTests|HomebrewDetectorTests|HomebrewClientTests|InstallationSafetyTests'
```

## Disk usage regression check (1.5 development)

On the same Mac, compare the builds immediately before and after adding the
on-demand scan, both with the same FakeBrew script and isolated cache. Run the
compiled Dashboard tests in A/B/B/A order, 10 runs per path in each batch.
Discard the first run per path and batch: 80 starts, 18 samples per cell.

| Time until Dashboard data is ready | Before (median) | After (median) | Calls before / after |
| --- | ---: | ---: | ---: |
| Saved custom path | 492 ms | 485 ms | 12 / 12 |
| Automatic detection | 494 ms | 489 ms | 11 / 11 |

The earlier, separate before/after runs varied from 358 to 398 ms (custom) and
350 to 386 ms (auto). The interleaved comparison did not reproduce that slowdown.
The stable checks are the exact command list and the idle scan state, not a timing
threshold. Neither startup nor opening Cleanup launches a scan.

```sh
BREWWERY_LIVE=0 BREWWERY_STARTUP_RUNS=10 swift test --disable-automatic-resolution --filter StartupTests/testDashboard
BREWWERY_LIVE=0 swift test --disable-automatic-resolution --filter 'DiskUsageTests|InstallationSafetyTests'
```

The fixture has 7 MiB in Cellar, 6 MiB in Caskroom and 2 MiB in the cache.
Count allocated regular-file blocks, not symlink targets, mounted subtrees,
directory metadata or apps moved outside Caskroom. Count hard links once.
These are usage estimates, not a promise about free space after APFS cleanup.
Only `brew cleanup -n` supplies the separate savings estimate.

In an isolated 960 x 680 SwiftUI window, **Scan disk usage** and **Preview cleanup**
left the files and History untouched. **Run cleanup** opened the dialog; **Cancel**
restored the identical preview. Confirming a second time issued exactly one
`brew cleanup`: the double moved only its temporary old jq directory. Reusing
the preview ID did not run the command again. No live Homebrew was invoked.

## Menu bar regression check (1.5 development)

In the same offscreen Dashboard harness, start timing immediately before building
the native menu. The control uses the previous static menu extracted from
`AppDelegate`. Neither version registers a system status item or a background
timer. In C, also send the menu and submenu preparation callbacks during startup
and keep main-menu observation active until the Dashboard is ready.

| Dashboard data ready (median) | A: previous | B: dynamic, closed | C: dynamic, opening | Calls A / B / C |
| --- | ---: | ---: | ---: | ---: |
| Saved custom path | 422 ms | 411 ms | 406 ms | 12 / 12 / 12 |
| Automatic detection | 393 ms | 390 ms | 386 ms | 11 / 11 / 11 |

Six prebuilt FakeBrew batches (A/B/C/C/B/A), ten launches per path per batch:
120 launches, 18 timed samples per cell after excluding each first run. All 120
matched the expected full argument lists. No median regression was observed.
One closed-menu batch reached 1.31 s; these are local data-readiness measurements,
not a guaranteed speedup or a measurement of cold process launch.

`StatusMenuTests` also compares the command log before and after 20 opens and
submenu hovers. The optional popup test needs a macOS desktop session: it uses
real AppKit menu tracking, simulates a phase change, checks the visible item
before closing the popup and verifies that the brew log is unchanged. Separate
tests hold a FakeBrew upgrade, metadata update and outdated read in progress.

```sh
BREWWERY_LIVE=0 BREWWERY_STARTUP_RUNS=10 swift test --disable-automatic-resolution --filter StartupTests/testDashboard
BREWWERY_LIVE=0 BREWWERY_STARTUP_RUNS=10 BREWWERY_STARTUP_OPEN_MENU=1 swift test --disable-automatic-resolution --filter StartupTests/testDashboard
BREWWERY_LIVE=0 BREWWERY_TEST_MENU_POPUP=1 swift test --disable-automatic-resolution --filter 'StatusMenuTests|OutdatedCountTests|ViewportAndCheckTests'
```

### Services and Recent Activity

The timing table above predates these submenus. The startup check now prepares
all three submenus and matches the same 11 automatic or 12 custom-path calls,
including exactly one `services list --json`.

- With FakeBrew, stop redis and fail to start broken. Only startup and the two
  explicit actions should read the service list. Check started, stopped, error
  and unknown labels, plus failed, empty and invalidated snapshots.
- Compare the entire brew log before and after 20 menu openings with both
  submenus. The opt-in AppKit popup test also opens each menu natively.
- Select redis at the end of a 15-service table and an operation hidden by a
  History filter. Both must scroll into view. Removed services and cleared
  receipts must not navigate or execute commands.
- Reload History from the fixture. Verify newest-first ordering, a five-group
  limit and one row per selected upgrade. For jq, redis and iTerm2, check
  both three updates and a partial result (one updated, one unchanged, one
  not run).

```sh
BREWWERY_LIVE=0 BREWWERY_TEST_MENU_POPUP=1 BREWWERY_STARTUP_OPEN_MENU=1 swift test --disable-automatic-resolution --filter 'StatusMenuTests|StartupTests/testDashboard|SelectedUpgradeTests/testMixedConfirmed|SelectedUpgradeTests/testPartialFailure'
```
