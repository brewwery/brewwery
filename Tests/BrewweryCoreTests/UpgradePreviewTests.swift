import XCTest
@testable import BrewweryCore

final class UpgradePreviewTests: XCTestCase {
    private func row(_ name: String, _ kind: PackageKind = .formula, pinned: Bool = false) -> OutdatedPackage {
        OutdatedPackage(name: name, kind: kind, installedVersions: ["1"], latestVersion: "2", pinned: pinned)
    }

    func testWalksSharedAndCyclicDependenciesThroughCurrentPackages() {
        let info = #"""
        {"formulae":[
          {"name":"app","dependencies":["lib","peer","pinned"],"build_dependencies":["tool"]},
          {"name":"peer","dependencies":["lib"]},
          {"name":"lib","dependencies":["app"],"recommended_dependencies":["ssl"]},
          {"name":"ssl","full_name":"vendor/tap/ssl","dependencies":[]},
          {"name":"pinned","dependencies":[]},
          {"name":"tool","dependencies":[]}
        ]}
        """#
        let selected = [row("app"), row("peer")]
        let ssl = row("vendor/tap/ssl")
        let preview = UpgradePreview(
            selected: selected,
            outdated: selected + [ssl, row("pinned", pinned: true), row("tool"), ssl],
            installedJSON: info,
            services: [.init(name: "ssl", status: .started), .init(name: "app", status: .stopped),
                       .init(name: "tool", status: .started), .init(name: "peer", status: .error)]
        )
        XCTAssertEqual(preview.dependencies, [ssl])
        XCTAssertEqual(preview.runningServices.map(\.name), ["ssl"])
        XCTAssertFalse(preview.dependenciesIncomplete)
        XCTAssertFalse(preview.servicesIncomplete)
        XCTAssertFalse(preview.versionsIncomplete)
    }

    func testMissingVersionsAreFlaggedSeparatelyFromUnknownDependencies() {
        let package = OutdatedPackage(name: "jq", kind: .formula, installedVersions: [], latestVersion: " ")
        let preview = UpgradePreview(selected: [package], outdated: [package],
                                     installedJSON: #"{"formulae":[{"name":"jq","dependencies":[]}]}"#, services: [])
        XCTAssertTrue(preview.versionsIncomplete)
        XCTAssertFalse(preview.dependenciesIncomplete)
        XCTAssertFalse(preview.servicesIncomplete)
    }

    func testCaskEdgesAndDisplayNameKeepTheTwoNamespacesSeparate() {
        let info = #"""
        {"formulae":[{"name":"redis","dependencies":[]},{"name":"ssl","dependencies":[]}],
         "casks":[
           {"token":"redis","name":"Redis Desktop","depends_on":{"formula":"ssl","cask":["helper"],"macos":{}}},
           {"token":"helper","depends_on":{"arch":[{"type":"arm"}]}}
         ]}
        """#
        let cask = row("redis", .cask)
        let preview = UpgradePreview(
            selected: [cask], outdated: [row("redis"), cask, row("ssl"), row("helper", .cask), row("helper")],
            installedJSON: info, services: [.init(name: "redis", status: .started)]
        )
        XCTAssertEqual(preview.displayName(for: cask), "Redis Desktop")
        XCTAssertEqual(preview.dependencies.map(\.id), ["formula:ssl", "cask:helper"])
        XCTAssertTrue(preview.runningServices.isEmpty)
        XCTAssertFalse(preview.dependenciesIncomplete)
    }

    func testAmbiguousAliasAndMissingFieldsDoNotInventChanges() {
        let info = #"""
        {"formulae":[
          {"name":"app","dependencies":["tool","known","unknown","held"]},
          {"name":"tool","full_name":"one/tap/tool","dependencies":[]},
          {"name":"tool","full_name":"two/tap/tool","dependencies":[]},
          {"name":"known","dependencies":[]},
          {"name":"held","pinned":true,"dependencies":[]},
          {"name":"unknown"}
        ]}
        """#
        let preview = UpgradePreview(
            selected: [row("app")],
            outdated: [row("app"), row("tool"), row("one/tap/tool"), row("two/tap/tool"), row("known"), row("held")],
            installedJSON: info, services: [.init(name: "app", status: .unknown)]
        )
        XCTAssertTrue(preview.dependenciesIncomplete)
        XCTAssertTrue(preview.servicesIncomplete)
        XCTAssertEqual(preview.dependencies, [row("known")])
        XCTAssertTrue(preview.runningServices.isEmpty)
    }

    func testFailedInfoPreservesRelatedServicesWithoutAssumingDependencies() {
        let preview = UpgradePreview(selected: [row("redis")], outdated: [row("redis"), row("ssl")],
                                     installedJSON: "not JSON", services: [.init(name: "redis", status: .started)])
        XCTAssertTrue(preview.dependenciesIncomplete)
        XCTAssertTrue(preview.dependencies.isEmpty)
        XCTAssertEqual(preview.runningServices.map(\.name), ["redis"])
        XCTAssertFalse(preview.servicesIncomplete)
    }
}
