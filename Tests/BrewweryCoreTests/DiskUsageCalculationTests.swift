import XCTest
@testable import BrewweryCore

final class DiskUsageCalculationTests: XCTestCase {
    private let a = PackageReference(name: "a", kind: .formula)
    private let b = PackageReference(name: "b", kind: .formula)

    private func report(_ sizes: [PackageReference: Int64], json: String) throws -> DiskUsage {
        try DiskUsage(installation: .init(executable: "/brew", resolvedExecutable: "/brew", prefix: "/Brew"),
                      cellar: sizes.filter { $0.key.kind == .formula }.values.reduce(0, +),
                      caskroom: sizes.filter { $0.key.kind == .cask }.values.reduce(0, +),
                      cache: 0, sizes: sizes, installedJSON: json)
    }

    func testCycleAndRepeatedEdgesDoNotCountRootOrMergeFormulaWithCask() throws {
        let app = PackageReference(name: "a", kind: .cask)
        let helper = PackageReference(name: "helper", kind: .cask)
        let disk = try report([a: 2, b: 3, app: 5, helper: 7], json: #"""
        {"formulae":[{"name":"a","dependencies":["b","b"]},{"name":"b","dependencies":["a"]}],
         "casks":[{"token":"a","depends_on":{"formula":"a","cask":"helper"}},
                  {"token":"helper","depends_on":{"formula":"b"}}]}
        """#)
        XCTAssertEqual(disk.footprint(for: [a]).dependencyBytes, 3)
        XCTAssertEqual(disk.footprint(for: [a, b]).dependencyBytes, 0)
        XCTAssertEqual(disk.footprint(for: [app]).total, 17)
        XCTAssertTrue(disk.footprint(for: [app]).shared.isEmpty)
        let both = disk.footprint(for: [app, a])
        XCTAssertEqual(both.shared, [b])
        XCTAssertEqual(both.total, 17)
    }

    func testAmbiguousTapOrUnmeasuredFolderDoesNotProduceMisleadingTotals() throws {
        let disk = try report([a: 1, b: 2], json: #"""
        {"formulae":[{"name":"a","dependencies":["one/tap/b"]},
                     {"name":"b","full_name":"one/tap/b","dependencies":[]},
                     {"name":"b","full_name":"two/tap/b","dependencies":[]}]}
        """#)
        XCTAssertNil(disk.footprint(for: [a]).total)
        XCTAssertTrue(disk.footprint(for: [a]).dependencies.isEmpty)
        XCTAssertNil(disk.footprint(for: [b]).dependencyBytes)
        let missing = try report([a: 1], json: #"""
        {"formulae":[{"name":"a","dependencies":["b"]},{"name":"b","dependencies":[]}]}
        """#)
        XCTAssertEqual(missing.packages.first?.bytes, 1)
        XCTAssertNil(missing.packages.first?.total)
        XCTAssertNil(try report([a: 1], json: "invalid").footprint(for: [a]).total)
    }

    func testPartialReceiptsDoNotProduceAFalseZeroOrInvalidateOtherRows() throws {
        let disk = try report([a: 1, b: 2], json: #"""
        {"formulae":[{"name":"a","dependencies":[],"installed":[
                        {"runtime_dependencies":[{"full_name":"b"}]},
                        {"runtime_dependencies":[{}]}]},
                     {"name":"b","dependencies":[]}]}
        """#)
        XCTAssertEqual(disk.footprint(for: [a]).bytes, 1)
        XCTAssertNil(disk.footprint(for: [a]).total)
        XCTAssertEqual(disk.footprint(for: [b]).total, 2)
    }

    func testDiskUsesReceiptsButPreviewUsesCandidateDependencies() throws {
        let json = #"""
        {"formulae":[{"name":"a","dependencies":["b"],"installed":[{"runtime_dependencies":[]}]},
                     {"name":"b","dependencies":[]}]}
        """#
        let disk = try report([a: 1, b: 2], json: json)
        XCTAssertEqual(disk.footprint(for: [a]).total, 1)
        let updates = [a, b].map { OutdatedPackage(name: $0.name, kind: $0.kind, installedVersions: ["1"]) }
        let preview = UpgradePreview(selected: [updates[0]], outdated: updates, installedJSON: json, services: [])
        XCTAssertEqual(preview.dependencies, [updates[1]])
        XCTAssertFalse(preview.dependenciesIncomplete)
    }
}
