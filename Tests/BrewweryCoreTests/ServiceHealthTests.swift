import XCTest
@testable import BrewweryCore

final class ServiceHealthTests: XCTestCase {
    private let running = BrewService(name: "redis", status: .started)
    private let stopped = BrewService(name: "redis", status: .stopped)
    private let installed = [Formula(name: "redis")]

    private func compare(_ before: [BrewService]?, _ after: [BrewService]?) -> ServiceHealth? {
        ServiceHealth(formulae: ["redis"], before: before, after: after,
                      installedBefore: installed, installedAfter: installed)
    }

    func testOnlyPreviouslyRunningRelatedServicesAreFlagged() throws {
        XCTAssertNil(compare([stopped], [stopped]))
        XCTAssertNil(compare([running], [running]))
        XCTAssertNil(compare([], [stopped]))
        XCTAssertNil(compare([BrewService(name: "redis@7", status: .started)],
                             [BrewService(name: "redis@7", status: .stopped)]))
        let error = BrewService(name: "redis", status: .error)
        XCTAssertNil(compare([error], [stopped]))
        let health = try XCTUnwrap(compare([running], [error]))
        XCTAssertEqual(health.changes.map(\.after), [.error])
        XCTAssertFalse(health.isIncomplete)
    }

    func testMissingAmbiguousAndUnknownAreNotStopped() {
        let unknown = BrewService(name: "redis", status: .unknown)
        for result in [compare(nil, [stopped]), compare([running], nil), compare([running], []),
                       compare([running], [unknown]), compare([unknown], [stopped]),
                       compare([running, stopped], [stopped]), compare([running], [running, stopped])] {
            XCTAssertEqual(result?.isIncomplete, true)
            XCTAssertEqual(result?.changes, [])
        }
    }

    func testServiceNeedsOneStableFormulaIdentityAcrossBothSnapshots() {
        let a = Formula(name: "redis", fullName: "a/tap/redis")
        let b = Formula(name: "redis", fullName: "b/tap/redis")
        func check(_ name: String, _ after: [Formula]?) -> ServiceHealth? {
            ServiceHealth(formulae: [name], before: [running], after: [stopped],
                          installedBefore: [a], installedAfter: after)
        }
        XCTAssertEqual(check("a/tap/redis", [a])?.changes.map(\.name), ["redis"])
        for result in [check("redis", [a, b]), check("redis", [b]), check("redis", nil), check("b/tap/redis", [a])] {
            XCTAssertEqual(result?.isIncomplete, true)
            XCTAssertEqual(result?.changes, [])
        }
    }

    func testLegacyHistoryAndMinimalServiceReceipt() throws {
        let legacy = Data(#"{"changes":[],"isIncomplete":false}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(UpgradeImpact.self, from: legacy).serviceHealth)
        let service = BrewService(name: "redis", status: .stopped, user: "private-user", file: "/private/file", command: "private-command")
        let health = try XCTUnwrap(compare([running], [service]))
        let json = try JSONEncoder().encode(health)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("private"))
        XCTAssertEqual(try JSONDecoder().decode(ServiceHealth.self, from: json), health)
    }
}
