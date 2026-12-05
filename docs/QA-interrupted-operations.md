# Interrupted Homebrew operations (1.2 development)

Brewwery records a mutation locally before starting Homebrew. After Force Quit:

| What the new session finds | What you can do |
| --- | --- |
| The original process group still exists | Read package information. Wait for the group to exit; new changes are blocked. Brewwery does not send signals to a recovered PID. |
| The group is gone and no result was saved | Refresh the affected data, or choose **Preview cleanup**. After a successful read, History records **Interrupted**. Running another operation is a separate, confirmed action. |
| The outcome was already saved before the app closed | Keep that History entry. Do not create a duplicate or replace success/failure with an unknown outcome. |
| The local record cannot be verified | The record is preserved, reads remain available and mutations are blocked. Retry after resolving the local storage issue. |

The journal is specific to the Brewwery profile. It covers its own package changes, services,
taps, pin/unpin, bundle installs, metadata updates and cleanup. It is not a lock on Terminal
or other tools. Brewwery checks the boot session and the original process group's identity;
helpers that deliberately leave that group are outside this check. Output streamed after the
parent died and an unobserved exit code cannot be recovered. Partial installs and deletions
are not rolled back. Run Doctor if the refreshed state is unexpected.

## Reproduce on macOS

From the native Swift repository:

~~~sh
BREWWERY_LIVE=0 swift test --filter InterruptedOperationTests
BREWWERY_LIVE=0 swift test --skip BrewweryLiveTests
~~~

Each crash test creates a temporary executable named brew, a private settings suite and local
stores. The detector has no system candidate paths. An XCTest subprocess runs the real
AppEnvironment and Homebrew runner; the supervisor force-kills **only that subprocess** and
opens a fresh environment against the same files.

| Test | Observed |
| --- | --- |
| Install still running on reopen | A second streaming cleanup and a buffered metadata update were refused. The fake install later exited 0; without a recorded result, History said **Interrupted**, not success. |
| Cleanup exited before reopen | The fake exited 7 after the owner died. Exactly one real-mode fixture cleanup ran. Recovery requested a second dry run, never repeated cleanup and never invented the exit status. |
| Metadata command finished, History not yet written | Killing the owner in this gap left a record requiring review. |
| History written, record not yet cleared | Relaunch kept exactly one successful entry. |
| Invalid journal JSON | The file stayed untouched. Installed packages could be queried; a mutation was rejected. |

Local QA, 2026-12-05: the isolated core and app suites passed. The ad-hoc universal bundle
built and an isolated launch queried the fake brew. The Force Quit checks above are process
integration tests, not a manual click-through of the packaged UI. A manual window-based
pass, a real power failure and execution on an Intel Mac were not verified. No release,
notarization or change to the published updater was part of this check.
