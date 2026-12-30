import XCTest
@testable import BrewweryCore

final class EnvironmentSnapshotTests: XCTestCase {
    private func snapshot(_ formulae: [Formula] = [], casks: [Cask] = [], services: [BrewService] = [],
                          prefix: String = "/opt/test") throws -> EnvironmentSnapshot {
        let path = prefix + "/bin/brew"
        return try EnvironmentSnapshot(installation: .init(executable: path, resolvedExecutable: path, prefix: prefix),
                                       formulae: formulae, casks: casks, services: services)
    }

    func testVersionsAreSetsAndMetadataIsNotEvidence() throws {
        let first = try snapshot([
            Formula(name: "jq", installedVersions: ["1.0", "1.1", "1.1"]),
            Formula(name: "redis", fullName: "vendor/tap/redis", installedVersions: ["2.0"])
        ], casks: [Cask(token: "redis", installedVersion: "1.0")])
        let last = try snapshot([
            Formula(name: "jq", installedVersions: ["1.1", "1.0"]),
            Formula(name: "redis", fullName: "vendor/tap/redis", installedVersions: ["1.9"]),
            Formula(name: "redis", fullName: "other/tap/redis", installedVersions: ["1.7"])
        ], casks: [Cask(token: "redis", installedVersion: "2.0")])
        let comparison = try XCTUnwrap(SnapshotComparison(before: first, after: last))
        let rows = Dictionary(uniqueKeysWithValues: comparison.packages.map { ($0.id, $0) })
        XCTAssertEqual(rows["formula:jq"]?.change, .unchanged)
        XCTAssertEqual(rows["formula:vendor/tap/redis"]?.change, .changed)
        XCTAssertEqual(rows["formula:other/tap/redis"]?.change, .added)
        XCTAssertEqual(rows["cask:redis"]?.change, .unverified)
        XCTAssertEqual(rows["cask:redis"]?.after, .versions([]))
    }

    func testOnlyObservedStatusesAreComparedAndAbsenceIsNotStopped() throws {
        let first = try snapshot([Formula(name: "old", installedVersions: ["1"])], services: [
            BrewService(name: "redis", status: .stopped), BrewService(name: "db", status: .started),
            BrewService(name: "proxy", status: .started), BrewService(name: "worker", status: .unknown)
        ])
        let last = try snapshot(casks: [Cask(token: "app", installedVersions: ["2"])], services: [
            BrewService(name: "redis", status: .started), BrewService(name: "proxy", status: .error),
            BrewService(name: "agent", status: .stopped), BrewService(name: "worker", status: .started)
        ])
        let comparison = try XCTUnwrap(SnapshotComparison(before: first, after: last))
        XCTAssertEqual(comparison.packages.map(\.change), [.added, .removed])
        let services = Dictionary(uniqueKeysWithValues: comparison.services.map { ($0.name, $0) })
        XCTAssertEqual(services["redis"]?.change, .changed)
        XCTAssertEqual(services["proxy"]?.after, .status(.error))
        XCTAssertEqual(services["agent"]?.change, .added)
        XCTAssertEqual(services["db"]?.change, .removed)
        XCTAssertNil(services["db"]?.after)
        XCTAssertEqual(services["worker"]?.change, .unverified)
    }

    func testUnrelatedInstallationsAndAmbiguousIdentitiesCannotBeCompared() throws {
        XCTAssertNil(try SnapshotComparison(before: snapshot(), after: snapshot(prefix: "/opt/other")))
        XCTAssertThrowsError(try snapshot([Formula(name: "jq"), Formula(name: "jq")]))
        XCTAssertThrowsError(try snapshot(services: [BrewService(name: "redis", status: .started),
                                                    BrewService(name: "redis", status: .stopped)]))
    }
}
