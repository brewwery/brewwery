import AppKit
import BrewweryCore
import BrewweryTestSupport
import SwiftUI
import XCTest
@testable import Brewwery

@MainActor
final class SelectedUpgradeTests: XCTestCase {
    private var harness: AppTestHarness!
    private let fixtureKey = AppTestHarness.fixtureKey
    private let phaseKey = AppTestHarness.phaseKey
    private var app: AppEnvironment { harness.environment }
    private func file(_ name: String) -> URL { harness.fake.directory.appendingPathComponent(name) }

    // Same token in both namespaces on purpose. All rows start outdated and have no dependencies.
    private static let initial = """
    formula jq 1.0 false
    formula redis 1.0 false
    formula wget 1.0 false
    formula postgresql@17 1.0 true
    cask redis 1.0 false
    cask iterm2 1.0 false
    cask firefox 1.0 false
    """

    private static let withDependency = initial + "\nformula openssl@3 3.5.0 false 3.5.1"

    private static let fixture = #"""
    dir=$(/usr/bin/dirname "$0")
    inventory="$dir/inventory"
    case "$1" in
      list)
        case "$2" in
          --formula|--cask)
            [ ! -f "$dir/list-error-${2#--}" ] || exit 1
            /usr/bin/awk -v kind="${2#--}" '
              $1 == kind {
                field = kind == "formula" ? "name" : "token"
                display = $2 == "iterm2" ? ",\"name\":[\"iTerm2\"]" : ""
                rows = rows sep sprintf("{\"%s\":\"%s\",\"versions\":[\"%s\"]%s}", field, $2, $3, display)
                sep = ","
              }
              END { printf "{\"%s\":[%s]}\n", (kind == "formula" ? "formulae" : "casks"), rows }
            ' "$inventory"
            exit $?
            ;;
        esac
        ;;
      outdated)
        [ ! -f "$dir/read-error" ] || exit 1
        /usr/bin/awk '
          { latest = $5 ? $5 : "2.0" }
          $3 != latest {
            row = sprintf("{\"name\":\"%s\",\"installed_versions\":[\"%s\"],\"current_version\":\"%s\",\"pinned\":%s}", $2, $3, latest, $4)
            group[$1] = group[$1] (group[$1] ? "," : "") row
          }
          END { printf "{\"formulae\":[%s],\"casks\":[%s]}\n", group["formula"], group["cask"] }
        ' "$inventory"
        exit $?
        ;;
      upgrade)
        if [ -f "$dir/no-change" ]; then exit 0; fi
        ( printf '%s' "$1"; shift; for arg do printf '|%s' "$arg"; done; printf '\n' ) >> "$dir/upgrades"
        [ "$#" -ge 3 ] || exit 61
        case "$2" in --formula) kind=formula ;; --cask) kind=cask ;; *) exit 62 ;; esac
        shift 2
        for name do
          [ ! -f "$dir/pause" ] || /bin/sleep 30
          [ ! -f "$dir/fail-$name" ] || { echo "test failure: $name" >&2; exit 63; }
          /usr/bin/awk -v k="$kind" -v n="$name" '
            $1 == k && $2 == n && $4 != "true" { $3 = $5 ? $5 : "2.0"; found = 1 }
            k == "formula" && n == "jq" && $2 == "openssl@3" { $3 = $5 }
            { print }
            END { if (!found) exit 1 }
          ' "$inventory" > "$inventory.next" || exit 64
          /bin/mv "$inventory.next" "$inventory"
          echo "Upgraded $kind $name"
        done
        exit 0
        ;;
    esac
    """#

    override func setUp() async throws {
        if let id = ProcessInfo.processInfo.environment[fixtureKey] {
            harness = try await AppTestHarness(fake: FakeBrew(fixtureID: XCTUnwrap(UUID(uuidString: id))))
            await harness.assertUsingDouble()
            await app.prepare()
            return
        }
        harness = try await AppTestHarness(overrides: Self.fixture)
        await harness.assertUsingDouble()
        try Self.initial.write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.updates.refresh()
        XCTAssertEqual(app.updates.updates.count, 7)
    }

    override func tearDown() async throws {
        await harness?.tearDown(removeFixture: ProcessInfo.processInfo.environment[fixtureKey] == nil)
    }

    private func row(_ id: String) throws -> OutdatedPackage {
        try XCTUnwrap(app.updates.updates.first { $0.id == id })
    }

    private func select(_ ids: String...) throws {
        for id in ids { app.updates.setSelected(true, for: try row(id)) }
    }

    private func selection() throws -> UpgradeSelection { try XCTUnwrap(app.updates.selectionForConfirmation()) }

    private func commands() throws -> [String] {
        guard FileManager.default.fileExists(atPath: file("upgrades").path) else { return [] }
        return try String(contentsOf: file("upgrades"), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private func assertChangedOnly(_ ids: Set<String>, from inventory: String? = nil, line: UInt = #line) throws {
        let expected = (inventory ?? Self.initial).split(separator: "\n").map { row in
            var fields = row.split(separator: " ").map(String.init)
            if ids.contains("\(fields[0]):\(fields[1])") { fields[2] = fields.count > 4 ? fields[4] : "2.0" }
            return fields.joined(separator: " ")
        }
        let actual = try String(contentsOf: file("inventory"), encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(actual, expected, "compare every version and pin, not just argv", line: line)
    }

    func testSingleUpgradeRechecksVisibilityAndTargetsOnlyTheConfirmedKind() async throws {
        let formula = try row("formula:redis")
        let approved = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(formula))
        app.updates.setVisibility(.ignoreVersion, for: formula)
        XCTAssertNil(app.updates.singleUpgradeForConfirmation(formula))
        await app.upgradeSelected(approved)
        XCTAssertEqual(try commands(), [])
        try select("formula:jq")
        let cask = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(row("cask:redis")))
        await app.upgradeSelected(cask)
        XCTAssertEqual(try commands(), ["upgrade|--cask|redis"])
        try assertChangedOnly(["cask:redis"])
    }

    private func assertRecentUpgrade(_ expected: [String], line: UInt = #line) throws {
        let status = StatusMenu(app: app, showWindow: { XCTFail("Menu inspection must not navigate") })
        let recent = try XCTUnwrap(status.menu.item(withTitle: "Recent Activity")?.submenu)
        status.menuNeedsUpdate(recent)
        let rows = recent.items.filter { $0.image != nil }
        XCTAssertEqual(rows.count, 1, line: line)
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(row.title.hasPrefix("Upgrade: jq, redis, iTerm2"), row.title, line: line)
        let details: String
        if #available(macOS 14.4, *) { details = row.subtitle ?? "" } else { details = row.title }
        for result in expected { XCTAssertTrue(details.contains(result), details, line: line) }
    }

    func testMixedConfirmedSelectionChangesOnlyThreeOfSevenPackages() async throws {
        try select("cask:iterm2", "formula:redis", "formula:jq", "formula:jq", "formula:postgresql@17")
        let original = try selection()
        XCTAssertEqual(original.items.map(\.id), ["formula:jq", "formula:redis", "cask:iterm2"])
        XCTAssertEqual(ConfirmationRequest.upgradeSelection(original).commands,
                       ["brew upgrade --formula jq redis", "brew upgrade --cask iterm2"])
        XCTAssertEqual(try commands(), [], "showing the confirmation is read-only")
        try assertChangedOnly([])
        await app.upgradeSelected(original)
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis", "upgrade|--cask|iterm2"])
        try assertChangedOnly(["formula:jq", "formula:redis", "cask:iterm2"])
        XCTAssertEqual(Set(app.updates.updates.map(\.id)), ["formula:wget", "formula:postgresql@17", "cask:redis", "cask:firefox"])
        XCTAssertEqual(app.updates.count, 3, "the pinned row remains listed, but does not count")
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        XCTAssertEqual(app.history.entries.map(\.command), ["brew upgrade --cask iterm2", "brew upgrade --formula jq redis"])
        XCTAssertTrue(app.history.entries.allSatisfy { $0.status == .success })
        let results = try XCTUnwrap(app.operations.progress?.selectedUpgradeResults)
        XCTAssertEqual(results.map(\.id), original.items.map(\.id))
        XCTAssertTrue(results.allSatisfy { $0.outcome == .updated(from: ["1.0"], to: "2.0") })
        XCTAssertEqual(app.history.entries.map { $0.selectedUpgradeResults?.map(\.id) },
                       [["cask:iterm2"], ["formula:jq", "formula:redis"]])
        let reopened = await HistoryStore(directory: harness.directory)
        let groups = HistoryFilter().groups(in: reopened.entries)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.summary, [.updated: 3])
        XCTAssertEqual(groups.first?.receipts.map(\.entry.command), ["brew upgrade --formula jq redis", "brew upgrade --cask iterm2"])
        try assertRecentUpgrade(["Command completed", "3 updated"])
        app.state.select(.history)
        let history = try await harness.host(RootView(), settle: .milliseconds(150))
        XCTAssertTrue(try harness.snapshot(history, named: "history-mixed").hasVisibleContent)
        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertNotNil(app.operations.progress, "the final selection summary stays until dismissed")
        app.operations.clear()
        XCTAssertNil(app.operations.progress)
    }

    func testExitZeroDoesNotClaimAnUnchangedPackageWasUpgraded() async throws {
        try Data().write(to: file("no-change"))
        try select("formula:jq")
        await app.upgradeSelected(try selection())
        let stored = await HistoryStore(directory: harness.directory)
        let receipt = try XCTUnwrap(stored.entries.first)
        XCTAssertEqual(receipt.status, .success)
        XCTAssertFalse(receipt.title.contains("Upgraded jq"))
        XCTAssertEqual(receipt.selectedUpgradeResults?.first?.outcome, .unchanged(["1.0"]))
        XCTAssertEqual(receipt.selectedUpgradeResults, app.operations.progress?.selectedUpgradeResults)
        XCTAssertFalse(app.state.toasts.contains { String(localized: $0.title).contains("Upgraded jq") })
        XCTAssertEqual(receipt.upgradeImpact?.changes, [])
        XCTAssertEqual(receipt.upgradeImpact?.isIncomplete, false)
    }

    func testImpactBelongsToTheBatchNotEachCommand() async throws {
        try Self.withDependency.write(to: file("inventory"), atomically: true, encoding: .utf8)
        try select("formula:jq", "formula:redis", "cask:iterm2")
        await app.upgradeSelected(try selection())
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis", "upgrade|--cask|iterm2"])
        try assertOpenSSLImpact(app.operations.progress?.upgradeImpact)
        let entries = await HistoryStore(directory: harness.directory).entries
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.compactMap(\.upgradeImpact).count, 1)
        let groups = HistoryFilter().groups(in: entries)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.summary, [.updated: 3])
        try assertOpenSSLImpact(groups.first?.impact)
    }

    func testEmptyPinnedAndAbandonedSelectionNeverSpawnAnUpgrade() throws {
        try select("formula:postgresql@17")
        XCTAssertNil(app.updates.selectionForConfirmation())
        try select("formula:redis")
        _ = ConfirmationRequest.upgradeSelection(try selection())
        app.updates.clearSelection()
        XCTAssertNil(app.updates.selectionForConfirmation())
        XCTAssertEqual(try commands(), [])
        XCTAssertTrue(app.history.entries.isEmpty)
        try assertChangedOnly([])
    }

    func testCaskOnlyUsesTheConfirmedSnapshotNotNewCheckmarksOrItsNamesake() async throws {
        try select("cask:redis")
        let original = try selection()
        app.updates.clearSelection()
        try select("formula:redis")
        await app.upgradeSelected(original)
        XCTAssertEqual(try commands(), ["upgrade|--cask|redis"])
        try assertChangedOnly(["cask:redis"])
        XCTAssertEqual(app.updates.selectedIDs, ["formula:redis"])
        XCTAssertEqual(app.operations.progress?.selectedUpgradeResults?.map(\.id), ["cask:redis"])
    }

    func testNewPinInvalidatesTheWholeConfirmation() async throws {
        try select("formula:redis", "cask:iterm2")
        let original = try selection()
        try Self.initial.replacingOccurrences(of: "formula redis 1.0 false", with: "formula redis 1.0 true")
            .write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.upgradeSelected(original)
        XCTAssertEqual(try commands(), [])
        XCTAssertEqual(app.updates.selectedIDs, ["cask:iterm2"])
        XCTAssertTrue(app.history.entries.isEmpty)
    }

    func testPackageUpgradedElsewhereInvalidatesTheWholeConfirmation() async throws {
        try select("formula:jq", "cask:iterm2")
        let original = try selection()
        try Self.initial.replacingOccurrences(of: "formula jq 1.0", with: "formula jq 2.0")
            .write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.upgradeSelected(original)
        XCTAssertEqual(try commands(), [])
        try assertChangedOnly(["formula:jq"])
        XCTAssertEqual(app.updates.selectedIDs, ["cask:iterm2"])
    }

    func testSelectionAndConfirmationRenderInBothThemesWithoutRunningAnything() async throws {
        app.state.select(.updates)
        try select("formula:jq", "formula:redis", "cask:iterm2")
        let request = ConfirmationRequest.upgradeSelection(try selection())
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let theme = appearance == .darkAqua ? "dark" : "light"
            let window = try await harness.host(RootView(), appearance: appearance, settle: .milliseconds(150))
            XCTAssertTrue(try harness.snapshot(window, named: "updates-selected-\(theme)").hasVisibleContent)
            let dialog = try await harness.host(
                ConfirmationDialogView(request: request, onCancel: {}, onConfirm: {}).frame(width: 720, height: 420),
                size: CGSize(width: 720, height: 420), appearance: appearance, settle: .milliseconds(150)
            )
            XCTAssertTrue(try harness.snapshot(dialog, named: "confirm-selected-\(theme)").hasVisibleContent)
        }
        XCTAssertEqual(try commands(), [])
    }

    func testFiltersLimitBulkSelectionWithoutChangingTotals() async throws {
        let updates = app.updates
        XCTAssertTrue(updates.canUpgradeAll)
        updates.selectAllVisible()
        XCTAssertEqual(updates.selectedIDs.count, 6)
        XCTAssertFalse(updates.selectedIDs.contains("formula:postgresql@17"))
        updates.filter = .formulae
        XCTAssertEqual(updates.selectedIDs, ["formula:jq", "formula:redis", "formula:wget"])
        updates.query = "  ReDiS "
        XCTAssertEqual(updates.visibleUpdates.map(\.id), ["formula:redis"])
        updates.filter = .all
        XCTAssertEqual(updates.visibleUpdates.map(\.id), ["formula:redis", "cask:redis"])
        XCTAssertEqual(updates.selectedIDs, ["formula:redis"], "revealing a hidden package does not reselect it")
        updates.filter = .casks
        XCTAssertTrue(updates.selectedIDs.isEmpty)
        XCTAssertFalse(updates.canUpgradeAll)
        try select("formula:redis")
        XCTAssertNil(updates.selectionForConfirmation())
        updates.selectAllVisible()
        XCTAssertEqual(updates.count, 6)
        XCTAssertEqual(updates.formulaeCount, 3)
        XCTAssertEqual(updates.casksCount, 3)
        XCTAssertEqual(try selection().items.map(\.id), ["cask:redis"])
        app.state.select(.updates)
        let window = try await harness.host(RootView(), size: Metrics.minimumWindowSize, settle: .milliseconds(180))
        XCTAssertTrue(try harness.snapshot(window, named: "updates-filtered-compact").hasVisibleContent)
        await app.upgradeSelected(try selection())
        XCTAssertEqual(try commands(), ["upgrade|--cask|redis"])
        try assertChangedOnly(["cask:redis"])
        XCTAssertTrue(updates.visibleUpdates.isEmpty)
        updates.query = ""
        updates.filter = .pinned
        XCTAssertEqual(updates.visibleUpdates.map(\.id), ["formula:postgresql@17"])
        updates.selectAllVisible()
        XCTAssertFalse(updates.canSelectAll)
        XCTAssertNil(updates.selectionForConfirmation())
        XCTAssertFalse(updates.canUpgradeAll)
        updates.showAllUpdates()
        XCTAssertTrue(updates.canUpgradeAll)
    }

    func testFailedPreflightDoesNotUseTheCachedList() async throws {
        try select("formula:jq")
        let original = try selection()
        try Data().write(to: file("read-error"))
        await app.upgradeSelected(original)
        XCTAssertEqual(try commands(), [])
        try assertChangedOnly([])
        XCTAssertNil(app.operations.progress)
    }

    private func failAfterJQ() async throws -> RemainingUpgrade {
        try Data().write(to: file("fail-redis"))
        try select("formula:jq", "formula:redis", "cask:iterm2")
        await app.upgradeSelected(try selection())
        return try XCTUnwrap(app.operations.progress?.remainingUpgrade)
    }

    private func assertOpenSSLImpact(_ value: UpgradeImpact?, line: UInt = #line) throws {
        let impact = try XCTUnwrap(value, line: line)
        XCTAssertFalse(impact.isIncomplete, line: line)
        XCTAssertEqual(impact.changes.map(\.id), ["formula:openssl@3"], line: line)
        XCTAssertEqual(impact.changes.first?.before, ["3.5.0"], line: line)
        XCTAssertEqual(impact.changes.first?.after, ["3.5.1"], line: line)
    }

    func testPartialFailureRefreshesActualVersionsAndDoesNotStartCasks() async throws {
        // The library still holds the seven original rows. Only a fresh read sees OpenSSL.
        await app.library.loadAll()
        try Self.withDependency.write(to: file("inventory"), atomically: true, encoding: .utf8)
        let remaining = try await failAfterJQ()
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"])
        try assertChangedOnly(["formula:jq", "formula:openssl@3"], from: Self.withDependency)
        XCTAssertEqual(app.updates.selectedIDs, ["formula:redis", "cask:iterm2"])
        XCTAssertEqual(app.history.entries.map(\.status), [.failed])
        let results = try XCTUnwrap(app.operations.progress?.selectedUpgradeResults)
        XCTAssertEqual(results.map(\.id), ["formula:jq", "formula:redis", "cask:iterm2"])
        XCTAssertEqual(results.map(\.outcome), [.updated(from: ["1.0"], to: "2.0"), .unchanged(["1.0"]), .notRun])
        XCTAssertEqual(results.last?.displayName, "iTerm2")
        try assertOpenSSLImpact(app.operations.progress?.upgradeImpact)
        let stored = await HistoryStore(directory: harness.directory)
        XCTAssertEqual(stored.entries.first?.selectedUpgradeResults, results)
        try assertRecentUpgrade(["failed", "1 updated", "1 unchanged", "1 not run"])
        XCTAssertEqual(stored.entries.first?.upgradeImpact, app.operations.progress?.upgradeImpact)
        XCTAssertEqual(remaining.items.map(\.id), ["formula:redis", "cask:iterm2"])
        XCTAssertEqual(stored.entries.first?.remainingUpgrade, remaining)

        let panel = try await harness.host(OperationProgressPanel().padding(20),
                                           size: CGSize(width: 760, height: 420), settle: .milliseconds(120))
        XCTAssertTrue(try harness.snapshot(panel, named: "upgrade-selected-partial-result").hasVisibleContent)
    }

    func testHistoryMatchesOutcomeAndPackageOnSameRowAndNarrowsReview() async throws {
        _ = try await failAfterJQ()
        let stored = await HistoryStore(directory: harness.directory)
        let entries = stored.entries
        var filter = HistoryFilter(kind: .upgrade, status: .failed)
        let batch = try XCTUnwrap(filter.groups(in: entries).first)
        XCTAssertEqual(batch.summary, [.updated: 1, .unchanged: 1, .notRun: 1])
        XCTAssertEqual(batch.packageCount, 3)
        filter.outcome = .updated
        filter.query = " jq "
        let jq = try XCTUnwrap(filter.groups(in: entries).first?.receipts.first)
        XCTAssertEqual(jq.results.map(\.package.name), ["jq"])
        XCTAssertNil(jq.remaining)
        filter.query = "REDIS"
        XCTAssertTrue(filter.groups(in: entries).isEmpty, "the command includes jq and redis but only jq updated")
        filter.outcome = .unchanged
        let redis = try XCTUnwrap(filter.groups(in: entries).first?.receipts.first)
        XCTAssertEqual(redis.results.map(\.displayName), ["redis"])
        XCTAssertEqual(redis.remaining?.items.map(\.id), ["formula:redis"])
        filter.outcome = .notRun
        filter.query = "iTerm2"
        let cask = try XCTUnwrap(filter.groups(in: entries).first)
        XCTAssertEqual(cask.summary, [.notRun: 1])
        XCTAssertEqual(cask.packageCount, 3)
        XCTAssertEqual(cask.visibleCount, 1)
        XCTAssertEqual(cask.receipts.first?.results.map(\.displayName), ["iTerm2"])
        let remaining = try XCTUnwrap(cask.receipts.first?.remaining)
        XCTAssertEqual(remaining.items.map(\.id), ["cask:iterm2"])
        let view = try await harness.host(HistoryView(filter: filter), size: CGSize(width: 700, height: 780),
                                          appearance: .aqua, settle: .milliseconds(140))
        XCTAssertTrue(try harness.snapshot(view, named: "history-filtered").hasVisibleContent)
        filter.status = .success
        XCTAssertTrue(filter.groups(in: entries).isEmpty)
        filter.status = nil
        filter.kind = .install
        XCTAssertTrue(filter.groups(in: entries).isEmpty)
        await app.reviewRemaining(remaining)
        XCTAssertEqual(try selection().items.map(\.id), ["cask:iterm2"])
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"])
        try assertChangedOnly(["formula:jq"])
    }

    func testReviewExcludesNewPinsAndNeverWidensToAnotherVersion() async throws {
        let remaining = try await failAfterJQ()
        // jq is outdated again, redis was pinned outside Brewwery, only iTerm2 still matches.
        let pinned = Self.initial.replacingOccurrences(of: "formula redis 1.0 false", with: "formula redis 1.0 true")
        try pinned.write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.reviewRemaining(remaining)
        XCTAssertNil(app.operations.progress)
        XCTAssertEqual(app.updates.visibleUpdates.map(\.id), ["cask:iterm2"])
        let original = try selection()
        XCTAssertEqual(original.items.map(\.id), ["cask:iterm2"])
        try pinned.replacingOccurrences(of: "iterm2 1.0", with: "iterm2 1.1")
            .write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.upgradeSelected(original)
        XCTAssertTrue(app.updates.reviewIsEmpty)
        XCTAssertTrue(app.updates.visibleUpdates.isEmpty)
        XCTAssertFalse(app.updates.canUpgradeAll)
        app.updates.selectAllVisible()
        XCTAssertNil(app.updates.selectionForConfirmation())
        app.updates.showAllUpdates()
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        XCTAssertEqual(app.updates.visibleUpdates.count, 7)
        app.state.select(.history)
        await app.reviewRemaining(remaining)
        XCTAssertEqual(app.state.page, .history)
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"])
    }

    func testReviewRejectsFailedReadsAndDifferentHomebrewWithIdenticalRows() async throws {
        let remaining = try await failAfterJQ()
        app.state.select(.history)
        try Data().write(to: file("read-error"))
        await app.reviewRemaining(remaining)
        XCTAssertEqual(app.state.page, .history)
        XCTAssertNotNil(app.updates.error)
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        let other = try FakeBrew(overrides: Self.fixture)
        defer { other.cleanUp() }
        try FileManager.default.copyItem(at: file("inventory"), to: other.directory.appendingPathComponent("inventory"))
        let changed = await app.changeHomebrewPath(other.executable.path)
        XCTAssertTrue(changed.valid)
        XCTAssertTrue(Set(app.updates.updates).isSuperset(of: remaining.items))
        await app.reviewRemaining(remaining)
        XCTAssertEqual(app.state.page, .history)
        XCTAssertEqual(app.updates.error?.code, .homebrewChanged)
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        XCTAssertNil(app.updates.selectionForConfirmation())
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.directory.appendingPathComponent("upgrades").path))
    }

    func testReviewIsScopedToEachHistoryEntryAndOlderEntriesStayReadable() async throws {
        try Data().write(to: file("no-change"))
        try select("formula:redis", "cask:iterm2")
        await app.upgradeSelected(try selection())
        let entries = await HistoryStore(directory: harness.directory).entries
        XCTAssertEqual(entries.map { $0.remainingUpgrade?.items.map(\.id) }, [["cask:iterm2"], ["formula:redis"]])
        // Simulate a 1.4 receipt on disk with selection and review data but no impact field.
        let oldURL = harness.directory.appendingPathComponent("history-1.4.json")
        let saved = try Data(contentsOf: harness.directory.appendingPathComponent("history.json"))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [[String: Any]])
        for i in legacy.indices { legacy[i].removeValue(forKey: "upgradeImpact") }
        try JSONSerialization.data(withJSONObject: legacy).write(to: oldURL)
        let old = await HistoryStore(fileName: oldURL.lastPathComponent, directory: harness.directory)
        XCTAssertNil(old.persistenceError)
        XCTAssertEqual(old.entries.map(\.remainingUpgrade), entries.map(\.remainingUpgrade))
        XCTAssertNil(HistoryFilter().groups(in: old.entries).first?.impact)

        // Export keeps the pre-1.4 format. The executable and prefix stay on this Mac.
        struct Export: Decodable { let entries: [HistoryEntry] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let url = file("export.json")
        await app.exportHistory(to: url)
        let exported = try decoder.decode(Export.self, from: Data(contentsOf: url))
        let decoded = try XCTUnwrap(exported.entries.first)
        XCTAssertNil(decoded.remainingUpgrade)
        XCTAssertNil(decoded.upgradeGroupID)
        XCTAssertEqual(HistoryFilter().groups(in: exported.entries).count, 2, "do not guess batches in old receipts")
        XCTAssertEqual(decoded.selectedUpgradeResults?.map(\.id), ["cask:iterm2"])
        await app.reviewRemaining(try XCTUnwrap(entries.last?.remainingUpgrade))
        XCTAssertEqual(try selection().items.map(\.id), ["formula:redis"])
    }

    func testReviewRemainingFromHistoryAfterRestart() async throws {
        // No in-memory selection or OperationProgress survives between these two app processes.
        if ProcessInfo.processInfo.environment[fixtureKey] != nil {
            if FileManager.default.fileExists(atPath: file("fail-redis").path) {
                XCTAssertTrue(app.history.entries.isEmpty)
                try select("formula:jq", "formula:redis", "cask:iterm2")
                await app.upgradeSelected(try selection())
                XCTAssertEqual(app.history.entries.map(\.status), [.failed])
                try assertOpenSSLImpact(app.operations.progress?.upgradeImpact)
            } else {
                try await reviewFromHistory()
            }
            let saved = await app.flushPersistence()
            XCTAssertTrue(saved)
            return
        }

        try Self.withDependency.write(to: file("inventory"), atomically: true, encoding: .utf8)
        try Data().write(to: file("fail-redis"))
        try await harness.launchProcess(self)
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"])
        try assertChangedOnly(["formula:jq", "formula:openssl@3"], from: Self.withDependency)
        try FileManager.default.removeItem(at: file("fail-redis"))
        try await harness.launchProcess(self)
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis", "upgrade|--formula|redis", "upgrade|--cask|iterm2"])
        try assertChangedOnly(["formula:jq", "formula:redis", "cask:iterm2", "formula:openssl@3"], from: Self.withDependency)
        let stored = await HistoryStore(directory: harness.directory)
        XCTAssertEqual(stored.entries.map(\.status), [.success, .success, .failed])
        try assertOpenSSLImpact(stored.entries.last?.upgradeImpact)
        XCTAssertEqual(stored.entries.compactMap(\.upgradeImpact).flatMap(\.changes).map(\.id), ["formula:openssl@3"])
    }

    func testIgnoreEndsAtNewVersionButSnoozeLastsSevenDays() async throws {
        final class Clock { var now = Date(timeIntervalSince1970: 1_798_000_000) }
        let clock = Clock()
        let timed = try await AppTestHarness(fake: harness.fake, now: { clock.now })
        await timed.assertUsingDouble()
        let updates = timed.environment.updates
        await updates.refresh()
        updates.setVisibility(.ignoreVersion, for: try row("formula:redis"))
        updates.setVisibility(.snooze, for: try row("cask:iterm2"))
        XCTAssertEqual(updates.ignoredCount, 2)
        let deadline = clock.now.addingTimeInterval(7 * 86_400)
        clock.now = deadline.addingTimeInterval(-1)
        try Self.initial.replacingOccurrences(of: "1.0 false", with: "1.0 false 3.0")
            .write(to: file("inventory"), atomically: true, encoding: .utf8)
        await updates.refresh(silently: true)
        XCTAssertEqual(updates.visibleUpdates.first { $0.id == "formula:redis" }?.latestVersion, "3.0")
        updates.filter = .ignored
        XCTAssertEqual(updates.visibleUpdates.map(\.id), ["cask:iterm2"])
        XCTAssertEqual(updates.rule(for: try XCTUnwrap(updates.visibleUpdates.first)), .snoozed(until: deadline))
        clock.now = deadline
        await updates.refresh(silently: true)
        XCTAssertEqual(updates.count, 6)
        XCTAssertTrue(updates.visibleUpdates.isEmpty)
        XCTAssertEqual(try commands(), [])
        await timed.tearDown(removeFixture: false)
    }

    func testHidingInvalidatesPendingUpgradeAndRestoreDoesNotReselect() async throws {
        let updates = app.updates
        let all = try XCTUnwrap(updates.upgradeAllForConfirmation())
        let redis = try row("formula:redis")
        try select(redis.id)
        updates.setVisibility(.ignoreVersion, for: redis)
        await app.upgradeSelected(all)
        XCTAssertEqual(try commands(), [])
        try assertChangedOnly([])
        updates.filter = .ignored
        updates.setVisibility(.restore, for: redis)
        XCTAssertTrue(updates.visibleUpdates.isEmpty)
        updates.showAllUpdates()
        XCTAssertTrue(updates.selectedIDs.isEmpty)
        XCTAssertEqual(updates.upgradeAllForConfirmation(), all)
        XCTAssertEqual(try commands(), [])
    }

    func testReviewRemainingSkipsNewlyHiddenRows() async throws {
        let remaining = try await failAfterJQ()
        app.updates.setVisibility(.snooze, for: try row("formula:redis"))
        await app.reviewRemaining(remaining)
        XCTAssertEqual(try selection().items.map(\.id), ["cask:iterm2"])
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"])
    }

    func testRulesBelongToOneHomebrewInstallation() async throws {
        let other = try FakeBrew(overrides: Self.fixture)
        defer { other.cleanUp() }
        try FileManager.default.copyItem(at: file("inventory"), to: other.directory.appendingPathComponent("inventory"))
        let updates = app.updates
        updates.setVisibility(.ignoreVersion, for: try row("formula:redis"))
        updates.setVisibility(.snooze, for: try row("cask:iterm2"))
        let changed = await app.changeHomebrewPath(other.executable.path)
        XCTAssertTrue(changed.valid)
        XCTAssertEqual(updates.ignoredCount, 0)
        XCTAssertEqual(updates.count, 6)
        let returned = await app.changeHomebrewPath(harness.fake.executable.path)
        XCTAssertTrue(returned.valid)
        XCTAssertEqual(updates.ignoredCount, 2)
        XCTAssertEqual(updates.count, 4)
        XCTAssertEqual(try commands(), [])
    }

    func testRestoreRespectsAPinAddedOutsideBrewwery() async throws {
        let updates = app.updates
        updates.setVisibility(.ignoreVersion, for: try row("formula:redis"))
        try Self.initial.replacingOccurrences(of: "formula redis 1.0 false", with: "formula redis 1.0 true")
            .write(to: file("inventory"), atomically: true, encoding: .utf8)
        await updates.refresh()
        updates.filter = .pinned
        XCTAssertEqual(updates.visibleUpdates.map(\.id), ["formula:postgresql@17"])
        updates.filter = .ignored
        XCTAssertEqual(updates.visibleUpdates.map(\.id), ["formula:redis"])
        updates.setVisibility(.restore, for: try row("formula:redis"))
        updates.showAllUpdates()
        XCTAssertEqual(updates.pinnedCount, 2)
        XCTAssertEqual(updates.upgradeAllForConfirmation()?.items.count, 5)
        XCTAssertEqual(try commands(), [])
    }

    func testUnreadableRulesBlockBulkUpgradeUntilRecovered() async throws {
        app.updates.setVisibility(.ignoreVersion, for: try row("formula:redis"))
        let saved = await app.flushPersistence()
        XCTAssertTrue(saved)
        let url = harness.directory.appendingPathComponent("ignored-updates.json")
        let intact = try Data(contentsOf: url)
        try Data("invalid".utf8).write(to: url)
        let reopened = try await AppTestHarness(fake: harness.fake)
        await reopened.assertUsingDouble()
        let updates = reopened.environment.updates
        await updates.refresh()
        XCTAssertNotNil(reopened.environment.ignoredUpdates.persistenceError)
        let status = StatusMenu(app: reopened.environment, showWindow: {})
        status.menu.delegate?.menuNeedsUpdate?(status.menu)
        let submenu = try XCTUnwrap(status.menu.item(withTitle: "Could not verify ignored updates")?.submenu)
        submenu.delegate?.menuNeedsUpdate?(submenu)
        XCTAssertEqual(submenu.items.map(\.title), ["Show all updates"])
        XCTAssertNil(updates.upgradeAllForConfirmation())
        updates.selectAllVisible()
        XCTAssertNil(updates.selectionForConfirmation())
        try intact.write(to: url)
        await updates.retryIgnoredUpdates()
        XCTAssertEqual(updates.ignoredCount, 1)
        XCTAssertEqual(updates.upgradeAllForConfirmation()?.items.count, 5)
        XCTAssertEqual(try commands(), [])
        await reopened.tearDown(removeFixture: false)
    }

    func testIgnoredUpdatesSurviveRestartAndStayOutOfUpgradeAll() async throws {
        let env = ProcessInfo.processInfo.environment
        if env[fixtureKey] == nil {
            try await harness.launchProcess(self, phase: "hide")
            XCTAssertEqual(try commands(), [])
            try assertChangedOnly([])
            try await harness.launchProcess(self, phase: "upgrade")
            XCTAssertEqual(try commands(), ["upgrade|--formula|jq|wget", "upgrade|--cask|redis|firefox"])
            try assertChangedOnly(["formula:jq", "formula:wget", "cask:redis", "cask:firefox"])
            return
        }

        let updates = app.updates
        let redis = try row("formula:redis")
        let iterm = try row("cask:iterm2")
        if env[phaseKey] == "hide" {
            try select(redis.id, iterm.id)
            updates.setVisibility(.ignoreVersion, for: redis)
            updates.setVisibility(.snooze, for: iterm)
            XCTAssertTrue(updates.selectedIDs.isEmpty)
            let saved = await app.flushPersistence()
            XCTAssertTrue(saved)
            return
        }

        XCTAssertEqual(env[phaseKey], "upgrade")
        XCTAssertEqual(updates.rule(for: redis), .version("2.0"))
        guard case .snoozed = updates.rule(for: iterm) else { return XCTFail("Missing snooze after restart") }
        XCTAssertEqual(updates.count, 4)
        XCTAssertEqual(updates.formulaeCount, 2)
        XCTAssertEqual(updates.casksCount, 2)
        XCTAssertEqual(updates.ignoredCount, 2)
        XCTAssertEqual(updates.visibleUpdates.map(\.id), ["formula:jq", "formula:wget", "formula:postgresql@17", "cask:redis", "cask:firefox"])
        app.state.select(.updates)
        updates.filter = .ignored
        XCTAssertEqual(updates.visibleUpdates.map(\.id), [redis.id, iterm.id])
        updates.selectAllVisible()
        XCTAssertNil(updates.selectionForConfirmation())
        XCTAssertNil(updates.upgradeAllForConfirmation())
        let window = try await harness.host(RootView(), settle: .milliseconds(180))
        XCTAssertTrue(try harness.snapshot(window, named: "updates-ignored").hasVisibleContent)
        let small = try await harness.host(RootView(), size: Metrics.minimumWindowSize, settle: .milliseconds(120))
        XCTAssertTrue(try harness.snapshot(small, named: "updates-ignored-small").hasVisibleContent)

        updates.showAllUpdates()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(try harness.snapshot(small, named: "updates-active-small").hasVisibleContent)
        let confirmed = try XCTUnwrap(updates.upgradeAllForConfirmation())
        XCTAssertEqual(ConfirmationRequest.upgradeSelection(confirmed, all: true).commands,
                       ["brew upgrade --formula jq wget", "brew upgrade --cask redis firefox"])
        XCTAssertEqual(try commands(), [])
        await app.upgradeSelected(confirmed)
        XCTAssertEqual(updates.count, 0)
        XCTAssertNil(updates.upgradeAllForConfirmation())
        updates.filter = .ignored
        XCTAssertEqual(updates.visibleUpdates.map(\.id), [redis.id, iterm.id])
    }

    private func reviewFromHistory() async throws {
        app.state.select(.history)
        XCTAssertNil(app.operations.progress)
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        let entry = try XCTUnwrap(app.history.entries.first)
        XCTAssertEqual(entry.selectedUpgradeResults?.map(\.outcome), [.updated(from: ["1.0"], to: "2.0"), .unchanged(["1.0"]), .notRun])
        let group = try XCTUnwrap(HistoryFilter().groups(in: app.history.entries).first)
        XCTAssertEqual(group.summary, [.updated: 1, .unchanged: 1, .notRun: 1])
        XCTAssertEqual(group.packageCount, 3)
        try assertOpenSSLImpact(group.impact)
        let search = HistoryFilter(query: "OpenSSL@3")
        let match = try XCTUnwrap(search.groups(in: app.history.entries).first)
        try assertOpenSSLImpact(match.impact)
        XCTAssertEqual(match.visibleCount, 0)
        XCTAssertNil(match.receipts.first?.remaining)
        XCTAssertTrue(HistoryFilter(outcome: .updated, query: "openssl@3").groups(in: app.history.entries).isEmpty)
        let filter = HistoryFilter(outcome: .notRun, query: "iTerm2")
        XCTAssertEqual(filter.groups(in: app.history.entries).first?.receipts.first?.results.map(\.id), ["cask:iterm2"])
        let remaining = try XCTUnwrap(entry.remainingUpgrade)
        XCTAssertEqual(remaining.items.map(\.id), ["formula:redis", "cask:iterm2"])
        let window = try await harness.host(RootView(), size: CGSize(width: 1180, height: 960), settle: .milliseconds(180))
        XCTAssertTrue(try harness.snapshot(window, named: "history-remaining").hasVisibleContent)
        app.updates.filter = .casks
        app.updates.query = "redis"
        try select("cask:redis")
        await app.reviewRemaining(remaining)
        XCTAssertEqual(app.state.page, .updates)
        XCTAssertEqual(app.updates.visibleUpdates.map(\.id), ["formula:redis", "cask:iterm2"])
        XCTAssertEqual(app.updates.selectedIDs, ["formula:redis", "cask:iterm2"])
        XCTAssertFalse(app.updates.canUpgradeAll)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(try harness.snapshot(window, named: "updates-remaining").hasVisibleContent)
        let confirmed = try selection()
        XCTAssertEqual(ConfirmationRequest.upgradeSelection(confirmed).commands,
                       ["brew upgrade --formula redis", "brew upgrade --cask iterm2"])
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"], "review must not launch an upgrade")
        try assertChangedOnly(["formula:jq", "formula:openssl@3"], from: Self.withDependency)
        await app.upgradeSelected(confirmed)
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        XCTAssertNil(app.operations.progress?.remainingUpgrade)
    }

    func testFailedInventoryReadNeverUsesCachedVersionsOrInfersSuccessFromOutdated() async throws {
        await app.library.loadAll() // seed the old versions, then make the post-run read fail
        XCTAssertEqual(app.library.formulae.first { $0.name == "jq" }?.installedVersions, ["1.0"])
        try Data().write(to: file("list-error-formula"))
        try select("formula:jq", "cask:redis")
        await app.upgradeSelected(try selection())
        try assertChangedOnly(["formula:jq", "cask:redis"])
        let results = try XCTUnwrap(app.operations.progress?.selectedUpgradeResults)
        XCTAssertEqual(results.map(\.outcome), [.unverified, .updated(from: ["1.0"], to: "2.0")])
        let impact = try XCTUnwrap(app.operations.progress?.upgradeImpact)
        XCTAssertTrue(impact.isIncomplete)
        XCTAssertTrue(impact.changes.isEmpty)
        XCTAssertEqual(app.history.entries.last?.selectedUpgradeResults?.first?.outcome, .unverified)
        let unknown = HistoryFilter(outcome: .unverified).groups(in: app.history.entries)
        XCTAssertEqual(unknown.first?.summary, [.unverified: 1])
        XCTAssertEqual(unknown.first?.receipts.first?.results.map(\.id), ["formula:jq"])
        XCTAssertNil(unknown.first?.receipts.first?.remaining)
        XCTAssertNil(app.operations.progress?.remainingUpgrade)
        XCTAssertTrue(app.history.entries.allSatisfy { $0.remainingUpgrade == nil })
    }

    func testCancelStopsTheSelectionAndASecondRequestCannotOverlap() async throws {
        try Data().write(to: file("pause"))
        try select("formula:jq", "cask:iterm2")
        let original = try selection()
        let task = Task { await app.upgradeSelected(original) }
        let deadline = ContinuousClock.now + .seconds(5)
        while try commands().isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq"])
        XCTAssertTrue(app.operations.isRunning)
        await app.upgradeSelected(original)
        await app.operations.cancel()
        await task.value
        XCTAssertFalse(app.operations.isRunning)
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq"])
        XCTAssertEqual(app.history.entries.map(\.status), [.cancelled])
        try assertChangedOnly([])
        XCTAssertEqual(app.operations.progress?.selectedUpgradeResults?.map(\.outcome), [.unchanged(["1.0"]), .notRun])
        XCTAssertEqual(app.history.entries.first?.selectedUpgradeResults, app.operations.progress?.selectedUpgradeResults)
    }
}
