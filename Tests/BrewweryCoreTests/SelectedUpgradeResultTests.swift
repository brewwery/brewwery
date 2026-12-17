import XCTest
@testable import BrewweryCore

final class SelectedUpgradeResultTests: XCTestCase {
    func testNewTargetVersionCountsEvenIfOldKegIsStillInstalled() throws {
        let formulae = try PackageParser.parseFormulae(json: #"{"formulae":[{"name":"jq","versions":["1.0","2.0"]}]}"#)
        let row = OutdatedPackage(name: "JQ", kind: .formula, installedVersions: ["1.0"], latestVersion: "2.0")
        let result = SelectedUpgradeResult.reconcile([row], startedKinds: [.formula], formulae: formulae, casks: [])
        XCTAssertEqual(result.map(\.outcome), [.updated(from: ["1.0"], to: "2.0")])
    }

    func testMetadataOnlyCaskCannotProveAnUpgradeAndMissingInventoryCannotUndoNotRun() throws {
        let row = OutdatedPackage(name: "iterm2", kind: .cask, installedVersions: ["1.0"], latestVersion: "2.0")
        let casks = try PackageParser.parseCasks(json: #"{"casks":[{"token":"iterm2","version":"2.0"}]}"#)
        XCTAssertEqual(casks.first?.installedVersion, "2.0", "the UI may have a display version without inventory evidence")
        let started = SelectedUpgradeResult.reconcile([row], startedKinds: [.cask], formulae: nil, casks: casks)
        let skipped = SelectedUpgradeResult.reconcile([row], startedKinds: [.formula], formulae: nil, casks: nil)
        XCTAssertEqual(started.map(\.outcome), [.unverified])
        XCTAssertEqual(skipped.map(\.outcome), [.notRun])
    }

    func testQualifiedFormulaCanBeVerifiedButAmbiguousShortNameCannot() {
        let formulae = [Formula(name: "tool", fullName: "a/tap/tool", installedVersions: ["2.0"]),
                        Formula(name: "tool", fullName: "b/tap/tool", installedVersions: ["1.0"])]
        let selection = ["tool", "a/tap/tool", "b/tap/tool"].map {
            OutdatedPackage(name: $0, kind: .formula, installedVersions: ["1.0"], latestVersion: "2.0")
        }
        XCTAssertEqual(SelectedUpgradeResult.reconcile(selection, startedKinds: [.formula], formulae: formulae, casks: nil)
            .map(\.outcome), [.unverified, .updated(from: ["1.0"], to: "2.0"), .unchanged(["1.0"])])
    }
}
