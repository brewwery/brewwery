import BrewweryCore
import BrewweryTestSupport
import XCTest
@testable import Brewwery

@MainActor
final class InventoryRefreshTests: XCTestCase {
    private func waitUntil(_ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(5)
        while !ready(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertTrue(ready())
    }

    func testOlderDataAndErrorsCannotOverwriteANewerInventory() async throws {
        let h = try await AppTestHarness(overrides: #"""
        dir=$(/usr/bin/dirname "$0")
        case "$1:$2:$3" in
          list:--formula:--versions|list:--cask:--versions)
            if [ ! -f "$dir/$2" ]; then
              /usr/bin/touch "$dir/$2"
              for i in $(/usr/bin/jot 200); do [ ! -f "$dir/release" ] || break; /bin/sleep 0.025; done
              [ "$2" = --formula ] || exit 2
              echo '{"formulae":[{"name":"jq","versions":["1"]}]}'
            else
              echo '{"formulae":[{"name":"jq","versions":["2"]}],"casks":[{"token":"iterm2","versions":["3"]}]}'
            fi
            exit 0 ;;
        esac
        """#)
        addTeardownBlock { await h.tearDown() }
        let library = h.environment.library
        let first = Task { await library.loadAll() }
        try await waitUntil {
            ["--formula", "--cask"].allSatisfy {
                FileManager.default.fileExists(atPath: h.fake.directory.appendingPathComponent($0).path)
            }
        }
        await library.loadAll()
        XCTAssertEqual(library.formulae.first?.installedVersion, "2")
        try Data().write(to: h.fake.directory.appendingPathComponent("release"))
        _ = await first.value
        XCTAssertEqual(library.formulae.first?.installedVersion, "2")
        XCTAssertEqual(library.casks.first?.installedVersion, "3")
        XCTAssertNil(library.casksError)
        XCTAssertFalse(library.isLoading)
    }

    func testSwitchingInstallationsInvalidatesBothPendingLists() async throws {
        let h = try await AppTestHarness(overrides: #"""
        dir=$(/usr/bin/dirname "$0")
        case "$1:$2:$3" in
          list:--formula:--versions|list:--cask:--versions)
            /usr/bin/touch "$dir/$2"
            for i in $(/usr/bin/jot 240); do [ ! -f "$dir/release" ] || break; /bin/sleep 0.025; done
            echo '{"formulae":[{"name":"old"}],"casks":[{"token":"old"}]}'
            exit 0 ;;
        esac
        """#)
        addTeardownBlock { await h.tearDown() }
        let next = try FakeBrew()
        defer { next.cleanUp() }
        try next.setOutdated()
        let library = h.environment.library
        let pending = Task { await library.loadAll() }
        try await waitUntil {
            ["--formula", "--cask"].allSatisfy {
                FileManager.default.fileExists(atPath: h.fake.directory.appendingPathComponent($0).path)
            }
        }
        let saved = await h.environment.changeHomebrewPath(next.executable.path)
        XCTAssertTrue(saved.valid)
        try Data().write(to: h.fake.directory.appendingPathComponent("release"))
        let stale = await pending.value
        XCTAssertNil(stale.formulae)
        XCTAssertNil(stale.casks)
        XCTAssertEqual(library.formulae.map(\.name), ["wget"])
        XCTAssertTrue(library.casks.isEmpty)
        XCTAssertFalse(library.isLoading)
    }

    func testInvalidOutdatedResponseCannotClearTheLastGoodCount() async throws {
        let h = try await AppTestHarness()
        addTeardownBlock { await h.tearDown() }
        let updates = h.environment.updates
        try h.fake.setOutdated(formulae: ["jq"])
        await updates.refresh()
        let lastChecked = try XCTUnwrap(updates.lastChecked)
        try "{}".write(to: h.fake.outdatedFile, atomically: true, encoding: .utf8)
        await updates.refresh(silently: true)
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates.lastChecked, lastChecked)
        await updates.refresh()
        XCTAssertEqual(updates.error?.code, .updatesParseFailed)
        try h.fake.setOutdated()
        await updates.refresh()
        XCTAssertEqual(updates.count, 0)
        XCTAssertNil(updates.error)
    }

    func testDetailsFailureDoesNotReplaceResultsOrFollowTheNextQuery() async throws {
        let h = try await AppTestHarness(overrides: #"if [ "$1" = info ]; then exit 2; fi"#)
        addTeardownBlock { await h.tearDown() }
        let search = SearchModel(client: h.environment.client)
        search.search("hello")
        try await waitUntil { search.activeQuery == "hello" }
        await search.details.load(PackageReference(name: "hello", kind: .formula))
        XCTAssertNotNil(search.details.error)
        XCTAssertNil(search.error)
        XCTAssertEqual(search.results.count, 3)
        search.search("world")
        XCTAssertNil(search.details.error)
        XCTAssertNil(search.details.reference)
        try await waitUntil { search.activeQuery == "world" }
        XCTAssertEqual(search.results.count, 3)
        XCTAssertNil(search.error)
    }
}
