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
    if [ -f "$dir/preview-calls" ]; then echo "$*" >> "$dir/preview-calls"; fi
    case "$1" in
      info)
        if [ "$2" = --installed ]; then
          [ ! -f "$dir/no-info" ] || exit 1
          if [ -f "$dir/duplicate-redis" ]; then
            echo '{"formulae":[{"name":"redis","full_name":"a/tap/redis","dependencies":[]},
                               {"name":"redis","full_name":"b/tap/redis","dependencies":[]},
                               {"name":"jq","dependencies":[]}]}'
            exit 0
          fi
          if [ -f "$dir/slow-info" ]; then
            echo "$$" > "$dir/info-pid"
            exec /bin/sleep 30
          fi
          /usr/bin/awk '
            $2 == "openssl@3" { ssl = "\"openssl@3\"" }
            $1 == "formula" { names[++total] = $2 }
            $1 == "cask" {
              display = $2 == "iterm2" ? "iTerm2" : $2
              casks = casks sep sprintf("{\"token\":\"%s\",\"name\":[\"%s\"],\"depends_on\":{}}", $2, display)
              sep = ","
            }
            END {
              for (i = 1; i <= total; i++) {
                dep = names[i] == "jq" ? ssl : ""
                formulas = formulas (i > 1 ? "," : "") sprintf("{\"name\":\"%s\",\"dependencies\":[%s]}", names[i], dep)
              }
              printf "{\"formulae\":[%s],\"casks\":[%s]}\n", formulas, casks
            }
          ' "$inventory"
          exit $?
        fi
        ;;
      services)
        if [ "$2" = list ]; then
          [ ! -f "$dir/no-services" ] || exit 1
          if [ -f "$dir/hold-service" ] && /bin/mv "$dir/hold-service" "$dir/service-waiting"; then
            i=0
            while [ ! -f "$dir/release-service" ] && [ "$i" -lt 400 ]; do /bin/sleep 0.03; i=$((i+1)); done
            [ -f "$dir/release-service" ] || exit 66
          fi
          if [ -f "$dir/redis-status" ]; then
            printf '[{"name":"redis","status":"%s"},{"name":"etcd","status":"none"}]\n' "$(/bin/cat "$dir/redis-status")"
            exit 0
          fi
        else
          echo "$*" >> "$dir/service-actions"
          [ "$*" = "services restart redis" ] || exit 65
          echo started > "$dir/redis-status"
          exit 0
        fi
        ;;
      list)
        case "$2" in
          --formula|--cask)
            [ ! -f "$dir/list-error-${2#--}" ] || exit 1
            /usr/bin/awk -v kind="${2#--}" '
              $1 == kind {
                field = kind == "formula" ? "name" : "token"
                display = $2 == "iterm2" ? ",\"name\":[\"iTerm2\"]" : ""
                if (kind == "formula" && $6) display = ",\"full_name\":\"" $6 "\""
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
          if [ "$kind" = formula ] && [ -f "$dir/new-iterm" ]; then
            /usr/bin/awk '$1 == "cask" && $2 == "iterm2" { $5 = "3.0" } { print }' "$inventory" > "$inventory.next"
            /bin/mv "$inventory.next" "$inventory"
          fi
          if [ "$kind:$name" = formula:redis ] && [ -f "$dir/stop-redis" ]; then
            echo none > "$dir/redis-status"
            if [ -f "$dir/hold-after-redis" ]; then
              /usr/bin/touch "$dir/redis-finished"
              /bin/sleep 12
            fi
            if [ -f "$dir/fail-service-read" ]; then : > "$dir/no-services"; fi
          fi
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

    private func serviceActions() throws -> [String] {
        guard FileManager.default.fileExists(atPath: file("service-actions").path) else { return [] }
        return try String(contentsOf: file("service-actions"), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private func waitForServiceRead() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: file("service-waiting").path) {
            guard ContinuousClock.now < deadline else { return XCTFail("Services read did not start") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testSnapshotCancelAfterNavigationDiscardsReadsAndReleasesReservation() async throws {
        let model = app.snapshots
        await model.load()
        await app.captureSnapshot()
        let first = try XCTUnwrap(model.after?.id)
        for viaPanel in [true, false] {
            try Data().write(to: file("hold-service"))
            let task = Task { await app.captureSnapshot() }
            defer { task.cancel() }
            try await waitForServiceRead()
            app.state.select(.updates)
            app.state.select(.snapshots)
            XCTAssertTrue(app.operations.isReadingSnapshot)
            await app.operations.cancel(id: UUID()) // an old command's dialog cannot stop a read
            XCTAssertFalse(app.operations.isCancelling)
            let start = ContinuousClock.now
            if viaPanel {
                app.operations.cancelSnapshot()
                XCTAssertTrue(app.operations.isCancelling)
            } else {
                await app.operations.cancel()
            }
            await task.value
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(8))
            XCTAssertFalse(app.operations.isRunning)
            XCTAssertFalse(app.operations.isCancelling)
            XCTAssertTrue(app.canCaptureSnapshot)
            XCTAssertNil(model.error)
            XCTAssertEqual(model.store.entries.map(\.id), [first])
            try FileManager.default.removeItem(at: file("service-waiting"))
        }
        XCTAssertEqual(MutationJournal(directory: harness.fake.directory).inspect(), .none)
        let reopened = SnapshotsModel(directory: harness.directory)
        await reopened.load()
        XCTAssertEqual(reopened.store.entries.map(\.id), [first])
        await app.upgradeSelected(try XCTUnwrap(app.updates.singleUpgradeForConfirmation(row("formula:jq"))))
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq"])
    }

    func testAnotherProcessCannotUpgradeDuringSnapshot() async throws {
        if ProcessInfo.processInfo.environment[fixtureKey] != nil {
            let redis = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(row("formula:redis")))
            await app.upgradeSelected(redis)
            XCTAssertEqual(app.history.entries.first?.error?.code, .operationInProgress)
            XCTAssertEqual(try commands(), [])
            return
        }
        await app.snapshots.load()
        try Data().write(to: file("stop-redis"))
        try Data().write(to: file("hold-service"))
        let capture = Task { await app.captureSnapshot() }
        defer { capture.cancel() }
        try await waitForServiceRead()
        try await harness.launchProcess(self)
        try Data().write(to: file("release-service"))
        await capture.value
        XCTAssertEqual(try commands(), [])
        let saved = try XCTUnwrap(app.snapshots.after)
        XCTAssertEqual(saved.packages[PackageReference(name: "redis", kind: .formula)]?.versions, ["1.0"])
        XCTAssertEqual(saved.services["redis"], .started)

        let redis = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(row("formula:redis")))
        await app.upgradeSelected(redis)
        XCTAssertEqual(try commands(), ["upgrade|--formula|redis"])
        await app.captureSnapshot()
        XCTAssertEqual(app.snapshots.after?.services["redis"], .stopped)
    }

    func testStaleWriterPreservesSnapshotSavedByAnotherProcess() async throws {
        let model = app.snapshots
        await model.load()
        XCTAssertTrue(model.store.entries.isEmpty)
        if ProcessInfo.processInfo.environment[fixtureKey] != nil {
            await app.captureSnapshot()
            let saved = await app.flushPersistence()
            XCTAssertTrue(saved)
            XCTAssertEqual(model.store.entries.count, 1)
            return
        }

        try await harness.launchProcess(self)
        let other = SnapshotsModel(directory: harness.directory)
        await other.load()
        let first = try XCTUnwrap(other.after?.id)
        await app.captureSnapshot()
        let second = try XCTUnwrap(model.after?.id)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(model.before?.id, first)
        let saved = await app.flushPersistence()
        XCTAssertTrue(saved)
        let reopened = SnapshotsModel(directory: harness.directory)
        await reopened.load()
        XCTAssertEqual(reopened.store.entries.map(\.id), [second, first])
    }

    func testEnvironmentSnapshotsAcrossUpgradeAndRelaunch() async throws {
        let snapshots = app.snapshots
        let archive = harness.directory.appendingPathComponent("environment-snapshots.json")
        let reopened = ProcessInfo.processInfo.environment[fixtureKey] != nil
        if !reopened {
            try Self.withDependency.write(to: file("inventory"), atomically: true, encoding: .utf8)
            await app.prepare()
            XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
        }
        XCTAssertFalse(snapshots.store.isLoaded)
        try Data().write(to: file("preview-calls"))
        await snapshots.load()
        XCTAssertEqual(try Data(contentsOf: file("preview-calls")).count, 0)
        if !reopened {
            await app.captureSnapshot()
            XCTAssertNil(snapshots.error)
            XCTAssertNil(snapshots.before)
            XCTAssertEqual(snapshots.after?.packages.count, 8)
            XCTAssertEqual(snapshots.after?.services["redis"], .started)
            let reads = try String(contentsOf: file("preview-calls"), encoding: .utf8)
                .split(separator: "\n").filter { !$0.hasPrefix("--") }.sorted()
            XCTAssertEqual(reads, ["list --cask --json=v2", "list --formula --json=v2", "services list --json"])
            try Data().write(to: file("stop-redis"))
            try select("formula:jq", "formula:redis", "cask:iterm2")
            await app.upgradeSelected(try selection())
            try assertChangedOnly(["formula:jq", "formula:openssl@3", "formula:redis", "cask:iterm2"],
                                  from: Self.withDependency)
            await app.captureSnapshot()
            let saved = await app.flushPersistence()
            XCTAssertTrue(saved)
            let json = try String(contentsOf: archive, encoding: .utf8)
            XCTAssertFalse(json.contains("plist"))
            XCTAssertFalse(json.contains("\"user\""))
            XCTAssertFalse(json.contains("\"command\""))
            try Data().write(to: file("preview-calls"))
        }

        XCTAssertEqual(snapshots.store.entries.count, 2)
        let before = try XCTUnwrap(snapshots.before)
        let after = try XCTUnwrap(snapshots.after)
        XCTAssertNotEqual(before.id, after.id)
        let report = try XCTUnwrap(snapshots.comparison)
        let changes = Dictionary(uniqueKeysWithValues: report.packages.filter { $0.change == .changed }.map { ($0.id, $0) })
        XCTAssertEqual(Set(changes.keys), ["formula:jq", "formula:redis", "formula:openssl@3", "cask:iterm2"])
        for id in ["formula:jq", "formula:redis", "cask:iterm2"] {
            XCTAssertEqual(changes[id]?.before, .versions(["1.0"]))
            XCTAssertEqual(changes[id]?.after, .versions(["2.0"]))
        }
        XCTAssertEqual(changes["formula:openssl@3"]?.before, .versions(["3.5.0"]))
        XCTAssertEqual(changes["formula:openssl@3"]?.after, .versions(["3.5.1"]))
        XCTAssertEqual(changes["cask:iterm2"]?.name, "iTerm2")
        XCTAssertEqual(report.packages.first { $0.id == "cask:redis" }?.change, .unchanged)
        let services = report.services.filter { $0.change != .unchanged }
        XCTAssertEqual(services.map(\.name), ["redis"])
        XCTAssertEqual(services.first?.before, .status(.started))
        XCTAssertEqual(services.first?.after, .status(.stopped))

        snapshots.selectSnapshot(before.id)
        XCTAssertNil(snapshots.before)
        snapshots.selectSnapshot(after.id)
        XCTAssertEqual(snapshots.before?.id, before.id)
        for toast in app.state.toasts { app.state.dismiss(toast.id) }
        app.state.select(.snapshots)
        let window = try await harness.host(RootView(), size: reopened ? Metrics.minimumWindowSize : CGSize(width: 1160, height: 850),
                                            appearance: reopened ? .aqua : .darkAqua, settle: .milliseconds(220))
        XCTAssertTrue(try harness.snapshot(window, named: reopened ? "snapshots-compact" : "snapshots-dark").hasVisibleContent)
        window.contentView = nil
        XCTAssertEqual(try Data(contentsOf: file("preview-calls")).count, 0, "Comparisons are entirely local")
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis", "upgrade|--cask|iterm2"])
        XCTAssertEqual(try serviceActions(), [])
        if !reopened { try await harness.launchProcess(self) }
    }

    func testEnvironmentSnapshotFailureKeepsPreviousBaseline() async throws {
        let model = app.snapshots
        await model.load()
        await app.captureSnapshot()
        let saved = await app.flushPersistence()
        XCTAssertTrue(saved)
        let id = try XCTUnwrap(model.after?.id)
        for failure in ["no-services", "list-error-formula", "list-error-cask"] {
            try Data().write(to: file(failure))
            await app.captureSnapshot()
            XCTAssertNotNil(model.error)
            XCTAssertEqual(model.store.entries.map(\.id), [id])
            XCTAssertNil(model.before)
            try FileManager.default.removeItem(at: file(failure))
        }
        await app.captureSnapshot()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.before?.id, id)
        XCTAssertTrue(try XCTUnwrap(model.comparison).services.allSatisfy { $0.change == .unchanged })
        XCTAssertEqual(try commands(), [])
        XCTAssertEqual(try serviceActions(), [])
    }

    private func upgradeRedisAndStopService() async throws -> OperationProgress {
        try Data().write(to: file("stop-redis"))
        let approved = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(row("formula:redis")))
        await app.upgradeSelected(approved)
        XCTAssertEqual(try commands(), ["upgrade|--formula|redis"])
        try assertChangedOnly(["formula:redis"])
        XCTAssertEqual(try serviceActions(), [])
        return try XCTUnwrap(app.operations.progress)
    }

    func testServiceHealthRequiresAnExplicitSingleUseRestartConfirmation() async throws {
        await app.system.load()
        app.state.select(.updates)
        try Data().write(to: file("preview-calls"))
        let progress = try await upgradeRedisAndStopService()
        let calls = try String(contentsOf: file("preview-calls"), encoding: .utf8)
            .split(separator: "\n").filter { $0.hasPrefix("services ") || $0.hasPrefix("upgrade ") }
        XCTAssertEqual(calls, ["services list --json", "upgrade --formula redis", "services list --json"])
        let health = try XCTUnwrap(progress.upgradeImpact?.serviceHealth)
        XCTAssertFalse(health.isIncomplete)
        XCTAssertEqual(health.changes.map(\.name), ["redis"])
        let change = try XCTUnwrap(health.changes.first)
        XCTAssertEqual(change.before, .started)
        XCTAssertEqual(change.after, .stopped)
        XCTAssertTrue(app.canRequestRestart(change, progressID: progress.id))
        XCTAssertNil(app.pendingServiceRestart)
        let window = try await harness.host(RootView(), size: CGSize(width: 1160, height: 850), settle: .milliseconds(150))
        XCTAssertTrue(try harness.snapshot(window, named: "service-health-dark").hasVisibleContent)

        app.requestServiceRestart(change, progressID: progress.id)
        let cancelled = try XCTUnwrap(app.pendingServiceRestart?.request)
        XCTAssertEqual(cancelled.command, "brew services restart redis")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(try harness.snapshot(window, named: "service-health-confirm").hasVisibleContent)
        XCTAssertEqual(try serviceActions(), [])
        app.cancelServiceRestart()
        await app.confirmServiceRestart(cancelled.id)
        XCTAssertNil(app.pendingServiceRestart)
        XCTAssertEqual(try serviceActions(), [])
        XCTAssertEqual(app.history.entries.map(\.kind), [.upgrade])

        app.requestServiceRestart(change, progressID: progress.id)
        let confirmed = try XCTUnwrap(app.pendingServiceRestart?.request)
        XCTAssertNotEqual(cancelled.id, confirmed.id)
        await app.confirmServiceRestart(confirmed.id)
        await app.confirmServiceRestart(confirmed.id)
        XCTAssertEqual(try serviceActions(), ["services restart redis"])
        XCTAssertEqual(app.services.services.first { $0.name == "redis" }?.status, .started)
        XCTAssertFalse(app.canRequestRestart(change, progressID: progress.id))
        let stored = await HistoryStore(directory: harness.directory)
        XCTAssertEqual(stored.entries.map(\.command), ["brew services restart redis", "brew upgrade --formula redis"])
        XCTAssertEqual(stored.entries.last?.upgradeImpact?.serviceHealth, health)
        XCTAssertEqual(HistoryFilter(query: "redis").groups(in: stored.entries).last?.impact?.serviceHealth, health)
    }

    func testServiceRestartRejectsReplacedTapAmbiguityAndFailedInventoryRead() async throws {
        let progress = try await upgradeRedisAndStopService()
        let change = try XCTUnwrap(progress.upgradeImpact?.serviceHealth?.changes.first)
        XCTAssertEqual(progress.restartFormulaIDs["redis"], "redis")
        let initial = try String(contentsOf: file("inventory"), encoding: .utf8)
        let replacement = "formula redis 2.0 false 2.0 vendor/tap/redis"
        for inventory in [
            initial.replacingOccurrences(of: "formula redis 2.0 false", with: replacement),
            initial + "\n" + replacement, initial
        ] {
            app.requestServiceRestart(change, progressID: progress.id)
            let request = try XCTUnwrap(app.pendingServiceRestart?.request)
            try inventory.write(to: file("inventory"), atomically: true, encoding: .utf8)
            if inventory == initial { try Data().write(to: file("list-error-formula")) }
            await app.confirmServiceRestart(request.id)
            XCTAssertNil(app.pendingServiceRestart)
            XCTAssertEqual(try serviceActions(), [])
            XCTAssertEqual(app.history.entries.map(\.kind), [.upgrade])
        }
    }

    func testServiceHealthSkipsRestartWhenRedisRecoversDuringConfirmation() async throws {
        let progress = try await upgradeRedisAndStopService()
        let change = try XCTUnwrap(progress.upgradeImpact?.serviceHealth?.changes.first)
        app.requestServiceRestart(change, progressID: progress.id)
        let request = try XCTUnwrap(app.pendingServiceRestart?.request)
        try "started".write(to: file("redis-status"), atomically: true, encoding: .utf8)
        await app.confirmServiceRestart(request.id)
        XCTAssertEqual(try serviceActions(), [])
        XCTAssertEqual(app.history.entries.map(\.kind), [.upgrade])
        XCTAssertEqual(app.services.services.first?.status, .started)
        XCTAssertFalse(app.canRequestRestart(change, progressID: progress.id))
    }

    func testServiceHealthRefusesRestartIfTheRecheckFails() async throws {
        let progress = try await upgradeRedisAndStopService()
        let change = try XCTUnwrap(progress.upgradeImpact?.serviceHealth?.changes.first)
        app.requestServiceRestart(change, progressID: progress.id)
        let request = try XCTUnwrap(app.pendingServiceRestart?.request)
        try Data().write(to: file("no-services"))
        await app.confirmServiceRestart(request.id)
        XCTAssertEqual(try serviceActions(), [])
        XCTAssertNotNil(app.services.error)
        XCTAssertEqual(app.history.entries.map(\.kind), [.upgrade])
        XCTAssertFalse(app.canRequestRestart(change, progressID: progress.id))
    }

    func testServiceHealthConfirmationCannotMoveToAnotherHomebrew() async throws {
        let progress = try await upgradeRedisAndStopService()
        let change = try XCTUnwrap(progress.upgradeImpact?.serviceHealth?.changes.first)
        app.requestServiceRestart(change, progressID: progress.id)
        let request = try XCTUnwrap(app.pendingServiceRestart?.request)
        let other = try FakeBrew(overrides: Self.fixture)
        defer { other.cleanUp() }
        try Self.initial.write(to: other.directory.appendingPathComponent("inventory"), atomically: true, encoding: .utf8)
        try "none".write(to: other.directory.appendingPathComponent("redis-status"), atomically: true, encoding: .utf8)
        let changed = await app.changeHomebrewPath(other.executable.path)
        XCTAssertTrue(changed.valid)
        XCTAssertEqual(app.services.services.first?.status, .stopped)
        await app.confirmServiceRestart(request.id)
        XCTAssertFalse(app.canRequestRestart(change, progressID: progress.id))
        XCTAssertEqual(try serviceActions(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.directory.appendingPathComponent("service-actions").path))
        XCTAssertEqual(app.history.entries.map(\.kind), [.upgrade])
    }

    func testServiceHealthDoesNotUseCachedStoppedStatusAfterFailedRead() async throws {
        try "stopped".write(to: file("redis-status"), atomically: true, encoding: .utf8)
        await app.services.refresh()
        XCTAssertEqual(app.services.services.first?.status, .stopped)
        try "started".write(to: file("redis-status"), atomically: true, encoding: .utf8)
        try Data().write(to: file("fail-service-read"))
        let progress = try await upgradeRedisAndStopService()
        XCTAssertNotNil(app.services.error)
        XCTAssertEqual(progress.upgradeImpact?.serviceHealth?.isIncomplete, true)
        XCTAssertEqual(progress.upgradeImpact?.serviceHealth?.changes, [])
    }

    func testServiceHealthUsesFreshBaselineAndSurvivesPartialFailure() async throws {
        try "stopped".write(to: file("redis-status"), atomically: true, encoding: .utf8)
        await app.services.refresh()
        try "started".write(to: file("redis-status"), atomically: true, encoding: .utf8)
        try Data().write(to: file("stop-redis"))
        try Data().write(to: file("fail-iterm2"))
        try select("formula:jq", "formula:redis", "cask:iterm2")
        await app.upgradeSelected(try selection())
        XCTAssertEqual(app.operations.progress?.status, .failed)
        XCTAssertEqual(app.operations.progress?.upgradeImpact?.serviceHealth?.changes.map(\.name), ["redis"])
        XCTAssertEqual(app.history.entries.compactMap { $0.upgradeImpact?.serviceHealth }.count, 1)
        XCTAssertEqual(try serviceActions(), [])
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

    func testChangedCaskAfterFormulaNeedsANewConfirmation() async throws {
        try select("formula:jq", "cask:iterm2")
        let approved = try selection()
        _ = try await app.client.upgradePreview(for: approved.items, installation: approved.installation)
        XCTAssertEqual(approved.items.last?.latestVersion, "2.0")
        try Data().write(to: file("new-iterm"))
        await app.upgradeSelected(approved)

        XCTAssertEqual(try commands(), ["upgrade|--formula|jq"])
        let item = try row("cask:iterm2")
        XCTAssertEqual(item.installedVersions, ["1.0"])
        XCTAssertEqual(item.latestVersion, "3.0")
        let results = try XCTUnwrap(app.operations.progress?.selectedUpgradeResults)
        XCTAssertEqual(results.map(\.outcome), [.updated(from: ["1.0"], to: "2.0"), .notRun])
        let reopened = await HistoryStore(directory: harness.directory)
        XCTAssertEqual(reopened.entries.count, 1)
        XCTAssertEqual(reopened.entries.first?.selectedUpgradeResults, results)
        let fresh = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(item))
        await app.upgradeSelected(fresh)
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq", "upgrade|--cask|iterm2"])
        XCTAssertEqual(app.operations.progress?.selectedUpgradeResults?.first?.outcome, .updated(from: ["1.0"], to: "3.0"))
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

    func testPreviewFlagsOnlyRelevantAmbiguousServiceNames() async throws {
        try Data().write(to: file("duplicate-redis"))
        try Self.initial.replacingOccurrences(of: "formula redis ", with: "formula a/tap/redis ")
            .write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.updates.refresh()
        for name in ["a/tap/redis", "jq"] {
            let selected = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(row("formula:" + name)))
            let preview = try await app.client.upgradePreview(for: selected.items, installation: selected.installation)
            XCTAssertEqual(preview.servicesIncomplete, name == "a/tap/redis")
            XCTAssertFalse(preview.dependenciesIncomplete)
            XCTAssertTrue(preview.runningServices.isEmpty)
        }
        XCTAssertEqual(try commands(), [])
    }

    func testPreviewReadsOnceWithoutChangingSelectionInventoryOrHistory() async throws {
        try Self.withDependency.write(to: file("inventory"), atomically: true, encoding: .utf8)
        try select("formula:jq", "formula:redis", "cask:iterm2")
        let selected = try selection()
        let lastCheck = app.updates.lastChecked
        try Data().write(to: file("preview-calls"))
        let preview = try await app.client.upgradePreview(for: selected.items, installation: selected.installation)
        let reads = try String(contentsOf: file("preview-calls"), encoding: .utf8)
            .split(separator: "\n").filter { $0 != "--prefix" && $0 != "--version" }
        XCTAssertEqual(reads.sorted(), ["info --installed --json=v2", "outdated --json=v2", "services list --json"])
        XCTAssertEqual(selected.items.map(preview.displayName), ["jq", "redis", "iTerm2"])
        XCTAssertEqual(preview.dependencies.map(\.id), ["formula:openssl@3"])
        XCTAssertEqual(preview.dependencies.first?.currentVersion, "3.5.0")
        XCTAssertEqual(preview.dependencies.first?.latestVersion, "3.5.1")
        XCTAssertFalse(preview.dependenciesIncomplete)
        XCTAssertEqual(preview.runningServices.map(\.name), ["redis"])
        XCTAssertFalse(preview.servicesIncomplete)
        XCTAssertEqual(try selection(), selected)
        XCTAssertEqual(app.updates.lastChecked, lastCheck)
        XCTAssertNil(app.operations.progress)
        XCTAssertTrue(app.history.entries.isEmpty)
        XCTAssertEqual(try commands(), [])
        try assertChangedOnly([], from: Self.withDependency)
    }

    func testIgnoredDependencyCanAppearInPreviewButNeverBecomesATarget() async throws {
        try Self.withDependency.write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.updates.refresh()
        app.updates.setVisibility(.ignoreVersion, for: try row("formula:openssl@3"))
        app.updates.setVisibility(.snooze, for: try row("formula:redis"))
        let all = try XCTUnwrap(app.updates.upgradeAllForConfirmation())
        let request = ConfirmationRequest.upgradeSelection(all, all: true)
        let preview = try await app.client.upgradePreview(for: all.items, installation: all.installation)
        XCTAssertEqual(preview.dependencies.map(\.id), ["formula:openssl@3"])
        XCTAssertTrue(preview.runningServices.isEmpty)
        XCTAssertEqual(request.commands, ["brew upgrade --formula jq wget", "brew upgrade --cask redis iterm2 firefox"])
        XCTAssertEqual(app.updates.ignoredCount, 2)
        XCTAssertEqual(app.updates.upgradeAllForConfirmation(), all)
        XCTAssertEqual(try commands(), [])
        try assertChangedOnly([], from: Self.withDependency)
    }

    func testPreviewDistinguishesUnavailableDataFromInvalidTargets() async throws {
        try select("formula:redis")
        let selected = try selection()
        try Data().write(to: file("no-info"))
        try Data().write(to: file("no-services"))
        let partial = try await app.client.upgradePreview(for: selected.items, installation: selected.installation)
        XCTAssertTrue(partial.dependenciesIncomplete)
        XCTAssertTrue(partial.servicesIncomplete)
        XCTAssertTrue(partial.runningServices.isEmpty)
        try Self.initial.replacingOccurrences(of: "formula redis 1.0 false", with: "formula redis 1.0 true")
            .write(to: file("inventory"), atomically: true, encoding: .utf8)
        do {
            _ = try await app.client.upgradePreview(for: selected.items, installation: selected.installation)
            XCTFail("Pinned targets require a fresh selection")
        } catch {}
        try Data().write(to: file("read-error"))
        do {
            _ = try await app.client.upgradePreview(for: selected.items, installation: selected.installation)
            XCTFail("A failed outdated read must not reuse the cached list")
        } catch {}
        XCTAssertTrue(app.history.entries.isEmpty)
        XCTAssertEqual(try commands(), [])
    }

    func testClosingDuringPreviewStopsTheReadAndCannotStartAnUpgrade() async throws {
        try Data().write(to: file("slow-info"))
        let snapshot = try XCTUnwrap(app.updates.upgradeAllForConfirmation())
        let request = ConfirmationRequest.upgradeSelection(snapshot, all: true)
        let window = try await harness.host(ConfirmationDialogView(
            request: request, onCancel: {}, onConfirm: { XCTFail("Confirmed during preview") }
        ), settle: .milliseconds(50))
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: file("info-pid").path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pid = try XCTUnwrap(pid_t(String(contentsOf: file("info-pid"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, 0), 0)
        window.contentView = nil
        while kill(pid, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotEqual(kill(pid, 0), 0)
        XCTAssertEqual(app.updates.upgradeAllForConfirmation(), snapshot)
        XCTAssertTrue(app.history.entries.isEmpty)
        XCTAssertEqual(try commands(), [])
        try assertChangedOnly([])
    }

    func testSelectionAndConfirmationRenderInBothThemesWithoutRunningAnything() async throws {
        app.state.select(.updates)
        try Self.withDependency.write(to: file("inventory"), atomically: true, encoding: .utf8)
        try select("formula:jq", "formula:redis", "cask:iterm2")
        let request = ConfirmationRequest.upgradeSelection(try selection())
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let theme = appearance == .darkAqua ? "dark" : "light"
            let window = try await harness.host(RootView(), appearance: appearance, settle: .milliseconds(150))
            XCTAssertTrue(try harness.snapshot(window, named: "updates-selected-\(theme)").hasVisibleContent)
            let size = CGSize(width: 720, height: 640)
            let dialog = try await harness.host(
                ConfirmationDialogView(request: request, onCancel: {}, onConfirm: {})
                    .frame(width: size.width, height: size.height),
                size: size, appearance: appearance, settle: .milliseconds(550)
            )
            XCTAssertTrue(try harness.snapshot(dialog, named: "confirm-selected-\(theme)").hasVisibleContent)
            dialog.contentView = nil
        }
        app.updates.clearSelection()
        let all = try XCTUnwrap(app.updates.upgradeAllForConfirmation())
        let compact = try await harness.host(
            ConfirmationDialogView(request: .upgradeSelection(all, all: true), onCancel: {}, onConfirm: {})
                .frame(width: 720, height: 420),
            size: CGSize(width: 720, height: 420), settle: .milliseconds(550)
        )
        let scrolls = harness.scrollViews(in: try XCTUnwrap(compact.contentView))
        XCTAssertTrue(scrolls.contains { ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height })
        XCTAssertTrue(try harness.snapshot(compact, named: "confirm-all-compact").hasVisibleContent)
        compact.contentView = nil
        try assertChangedOnly([], from: Self.withDependency)
        XCTAssertEqual(try commands(), [])
    }

    func testPreviewRejectsAnotherInstallationWithIdenticalVersions() async throws {
        let selected = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(row("cask:redis")))
        let first = try await app.client.upgradePreview(for: selected.items, installation: selected.installation)
        XCTAssertTrue(first.runningServices.isEmpty, "redis cask is not the service formula")
        let other = try FakeBrew(overrides: Self.fixture)
        defer { other.cleanUp() }
        try Self.initial.write(to: other.directory.appendingPathComponent("inventory"), atomically: true, encoding: .utf8)
        _ = await app.changeHomebrewPath(other.executable.path)
        XCTAssertFalse(app.updates.stillAvailable(selected))
        do {
            _ = try await app.client.upgradePreview(for: selected.items, installation: selected.installation)
            XCTFail("The same name and version cannot authorize a different installation")
        } catch let error as BrewweryError {
            XCTAssertEqual(error.code, .homebrewChanged)
        }
        XCTAssertEqual(try commands(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.directory.appendingPathComponent("upgrades").path))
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
        try select("formula:jq", "formula:redis", "cask:iterm2")
        let original = try selection()
        let preview = try await app.client.upgradePreview(for: original.items, installation: original.installation)
        XCTAssertEqual(preview.dependencies.map(\.id), ["formula:openssl@3"])
        XCTAssertEqual(try commands(), [])
        try Data().write(to: file("fail-redis"))
        await app.upgradeSelected(original)
        let remaining = try XCTUnwrap(app.operations.progress?.remainingUpgrade)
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

    func testPartialCancellationAgreesWithSavedSnapshotsAndServiceHealth() async throws {
        try Self.withDependency.write(to: file("inventory"), atomically: true, encoding: .utf8)
        await app.prepare()
        await app.snapshots.load()
        await app.captureSnapshot()
        try Data().write(to: file("stop-redis"))
        try Data().write(to: file("hold-after-redis"))
        try select("formula:jq", "formula:redis", "cask:iterm2")
        let approved = try selection()
        let preview = try await app.client.upgradePreview(for: approved.items, installation: approved.installation)
        XCTAssertEqual(preview.dependencies.map(\.id), ["formula:openssl@3"])
        let task = Task { await app.upgradeSelected(approved) }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: file("redis-finished").path) {
            guard ContinuousClock.now < deadline else { return XCTFail("Redis did not finish") }
            try await Task.sleep(for: .milliseconds(20))
        }
        await app.operations.cancel(id: try XCTUnwrap(app.operations.progress?.id))
        await task.value
        XCTAssertFalse(app.operations.isRunning)
        XCTAssertEqual(try commands(), ["upgrade|--formula|jq|redis"])
        XCTAssertEqual(try serviceActions(), [])
        let updated = SelectedUpgradeResult.Outcome.updated(from: ["1.0"], to: "2.0")
        let results = try XCTUnwrap(app.operations.progress?.selectedUpgradeResults)
        XCTAssertEqual(results.map(\.outcome), [updated, updated, .notRun])
        let history = await HistoryStore(directory: harness.directory)
        XCTAssertEqual(history.entries.map(\.status), [.cancelled])
        XCTAssertEqual(history.entries.first?.selectedUpgradeResults, results)
        let impact = try XCTUnwrap(history.entries.first?.upgradeImpact)
        XCTAssertEqual(impact.changes.map(\.id), ["formula:openssl@3"])
        XCTAssertEqual(impact.serviceHealth?.changes.map(\.name), ["redis"])
        await app.captureSnapshot()
        let snapshots = SnapshotsModel(directory: harness.directory)
        await snapshots.load()
        let report = try XCTUnwrap(snapshots.comparison)
        XCTAssertEqual(Set(report.packages.filter { $0.change == .changed }.map(\.id)),
                       ["formula:jq", "formula:redis", "formula:openssl@3"])
        XCTAssertEqual(snapshots.before?.services["redis"], .started)
        XCTAssertEqual(snapshots.after?.services["redis"], .stopped)
    }

    func testPreflightCancellationMatchesHistoryWithoutLaunchingAnyGroup() async throws {
        try Data().write(to: file("hold-service"))
        try select("formula:jq", "formula:redis", "cask:iterm2")
        let approved = try selection()
        let task = Task { await app.upgradeSelected(approved) }
        defer { task.cancel() }
        try await waitForServiceRead()
        XCTAssertNil(app.operations.progress)
        await app.operations.cancel()
        try Data().write(to: file("release-service"))
        await task.value
        XCTAssertFalse(app.operations.isRunning)
        XCTAssertEqual(try commands(), [])
        try assertChangedOnly([])
        XCTAssertEqual(app.operations.progress?.status, .cancelled)
        XCTAssertEqual(app.operations.progress?.selectedUpgradeResults?.map(\.outcome), [.notRun, .notRun, .notRun])
        let reopened = await HistoryStore(directory: harness.directory)
        XCTAssertEqual(reopened.entries.map(\.status), [.cancelled])
        XCTAssertEqual(reopened.entries.first?.error?.code, .operationCancelled)
        XCTAssertEqual(reopened.entries.first?.selectedUpgradeResults, app.operations.progress?.selectedUpgradeResults)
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
