import XCTest
@testable import BrewweryCore

final class SelectedUpgradeResultTests: XCTestCase {
    func testImpactComparesInstalledVersionSetsAndSeparatesNamespaces() {
        let selected = [OutdatedPackage(name: "REDIS", kind: .formula, installedVersions: ["1"])]
        let before: UpgradeImpact.Inventory = (
            [Formula(name: "redis", fullName: "a/tap/redis", installedVersions: ["1"]),
             Formula(name: "jq", installedVersions: ["1", "2"]),
             Formula(name: "openssl@3", installedVersions: ["3.5.0"])],
            [Cask(token: "redis", installedVersions: ["4"])]
        )
        let after: UpgradeImpact.Inventory = (
            [Formula(name: "openssl@3", installedVersions: ["3.5.1", "3.5.0"]),
             Formula(name: "jq", installedVersions: ["2", "1", "1"]),
             Formula(name: "redis", fullName: "a/tap/redis", installedVersions: ["2"])],
            [Cask(token: "redis", name: ["Redis GUI"], installedVersions: ["5"])]
        )
        let impact = UpgradeImpact(before: before, after: after, excluding: selected)
        XCTAssertFalse(impact.isIncomplete)
        XCTAssertEqual(impact.changes.map(\.id), ["cask:redis", "formula:openssl@3"])
        XCTAssertEqual(impact.changes.map(\.displayName), ["Redis GUI", "openssl@3"])
        XCTAssertEqual(impact.changes.map(\.before), [["4"], ["3.5.0"]])
        XCTAssertEqual(impact.changes.map(\.after), [["5"], ["3.5.0", "3.5.1"]])
    }

    func testImpactNeverGuessesFromMissingDuplicateOrMetadataOnlyRows() {
        let old = Formula(name: "tool", installedVersions: ["1"])
        let new = Formula(name: "tool", installedVersions: ["2"])
        let cask = Cask(token: "app", installedVersion: "2")
        let after: UpgradeImpact.Inventory = ([new], [Cask(token: "app", installedVersions: ["3"])])
        for formulae: [Formula]? in [nil, [], [old, old], [old, new]] {
            let impact = UpgradeImpact(before: (formulae, [cask]), after: after, excluding: [])
            XCTAssertTrue(impact.isIncomplete)
            XCTAssertTrue(impact.changes.isEmpty)
        }
        let partial = UpgradeImpact(before: ([old], nil), after: after, excluding: [])
        XCTAssertTrue(partial.isIncomplete)
        XCTAssertEqual(partial.changes.map(\.id), ["formula:tool"])
    }

    func testImpactDistinguishesQualifiedTapsWithoutCountingShortOnlyTarget() {
        let selected = [OutdatedPackage(name: "a/tap/tool", kind: .formula, installedVersions: ["1"])]
        func inventory(_ version: String) -> UpgradeImpact.Inventory {
            (["a/tap/tool", "b/tap/tool"].map {
                Formula(name: "tool", fullName: $0, installedVersions: [version])
            }, [])
        }
        let impact = UpgradeImpact(before: inventory("1"), after: inventory("2"), excluding: selected)
        XCTAssertEqual(impact.changes.map(\.id), ["formula:b/tap/tool"])
        let short = UpgradeImpact(before: ([Formula(name: "tool", installedVersions: ["1"])], []),
                                  after: ([Formula(name: "tool", installedVersions: ["2"])], []), excluding: selected)
        XCTAssertTrue(short.changes.isEmpty)
    }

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
