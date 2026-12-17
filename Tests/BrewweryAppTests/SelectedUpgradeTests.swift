import AppKit
import BrewweryCore
import SwiftUI
import XCTest
@testable import Brewwery

@MainActor
final class SelectedUpgradeTests: XCTestCase {
    private var harness: AppTestHarness!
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
          $3 != "2.0" {
            row = sprintf("{\"name\":\"%s\",\"installed_versions\":[\"%s\"],\"current_version\":\"2.0\",\"pinned\":%s}", $2, $3, $4)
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
            $1 == k && $2 == n && $4 != "true" { $3 = "2.0"; found = 1 }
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
        harness = try AppTestHarness(overrides: Self.fixture)
        await harness.assertUsingDouble()
        try Self.initial.write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.updates.refresh()
        XCTAssertEqual(app.updates.updates.count, 7)
    }

    override func tearDown() async throws { await harness?.tearDown() }

    private func select(_ ids: String...) throws {
        for id in ids {
            let row = try XCTUnwrap(app.updates.updates.first { $0.id == id })
            app.updates.setSelected(true, for: row)
        }
    }

    private func selection() throws -> UpgradeSelection { try XCTUnwrap(app.updates.selectionForConfirmation()) }

    private func commands() throws -> [String] {
        guard FileManager.default.fileExists(atPath: file("upgrades").path) else { return [] }
        return try String(contentsOf: file("upgrades"), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private func assertChangedOnly(_ ids: Set<String>, line: UInt = #line) throws {
        let expected = Self.initial.split(separator: "\n").map { row in
            var fields = row.split(separator: " ").map(String.init)
            if ids.contains("\(fields[0]):\(fields[1])") { fields[2] = "2.0" }
            return fields.joined(separator: " ")
        }
        let actual = try String(contentsOf: file("inventory"), encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(actual, expected, "compare every version and pin, not just argv", line: line)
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
        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertNotNil(app.operations.progress, "the final selection summary stays until dismissed")
        app.operations.clear()
        XCTAssertNil(app.operations.progress)
    }

    func testExitZeroDoesNotClaimAnUnchangedPackageWasUpgraded() async throws {
        try Data().write(to: file("no-change"))
        try select("formula:jq")
        await app.upgradeSelected(try selection())
        let stored = HistoryStore(directory: harness.directory)
        let receipt = try XCTUnwrap(stored.entries.first)
        XCTAssertEqual(receipt.status, .success)
        XCTAssertFalse(receipt.title.contains("Upgraded jq"))
        XCTAssertEqual(receipt.selectedUpgradeResults?.first?.outcome, .unchanged(["1.0"]))
        XCTAssertEqual(receipt.selectedUpgradeResults, app.operations.progress?.selectedUpgradeResults)
        XCTAssertFalse(app.state.toasts.contains { String(localized: $0.title).contains("Upgraded jq") })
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

    func testFailedPreflightDoesNotUseTheCachedList() async throws {
        try select("formula:jq")
        let original = try selection()
        try Data().write(to: file("read-error"))
        await app.upgradeSelected(original)
        XCTAssertEqual(try commands(), [])
        try assertChangedOnly([])
        XCTAssertNil(app.operations.progress)
    }

    func testPartialFailureRefreshesActualVersionsAndDoesNotStartCasks() async throws {
        try Data().write(to: file("fail-redis"))
        try select("formula:jq", "formula:redis", "cask:iterm2")
        await app.upgradeSelected(try selection())
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"])
        try assertChangedOnly(["formula:jq"])
        XCTAssertEqual(app.updates.selectedIDs, ["formula:redis", "cask:iterm2"])
        XCTAssertEqual(app.history.entries.map(\.status), [.failed])
        let results = try XCTUnwrap(app.operations.progress?.selectedUpgradeResults)
        XCTAssertEqual(results.map(\.id), ["formula:jq", "formula:redis", "cask:iterm2"])
        XCTAssertEqual(results.map(\.outcome), [.updated(from: ["1.0"], to: "2.0"), .unchanged(["1.0"]), .notRun])
        XCTAssertEqual(results.last?.displayName, "iTerm2")
        XCTAssertEqual(HistoryStore(directory: harness.directory).entries.first?.selectedUpgradeResults, results)

        let panel = try await harness.host(OperationProgressPanel().padding(20),
                                           size: CGSize(width: 760, height: 420), settle: .milliseconds(120))
        XCTAssertTrue(try harness.snapshot(panel, named: "upgrade-selected-partial-result").hasVisibleContent)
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
        XCTAssertEqual(app.history.entries.last?.selectedUpgradeResults?.first?.outcome, .unverified)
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
