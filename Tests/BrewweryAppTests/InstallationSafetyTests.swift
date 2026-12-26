import BrewweryCore
import BrewweryTestSupport
import XCTest
@testable import Brewwery

@MainActor
final class InstallationSafetyTests: XCTestCase {
    private var harness: AppTestHarness!
    private var other: FakeBrew!
    private var app: AppEnvironment { harness.environment }
    private func file(_ name: String) -> URL { harness.fake.directory.appendingPathComponent(name) }

    private static let script = #"""
    dir=$(/usr/bin/dirname "$0")
    case "$1:$2" in
      --version:) [ ! -f "$dir/unavailable" ] || exit 1 ;;
      --prefix:)
        [ ! -f "$dir/no-prefix" ] || exit 1
        if [ -f "$dir/moved" ]; then echo "$dir/new"; exit 0; fi ;;
      cleanup:-n)
        echo "$*" >> "$dir/log"
        [ ! -f "$dir/fail-preview" ] || exit 2
        echo 'Would remove: /fixture/Cellar/test/1 (1MB)'
        if [ -f "$dir/drift" ]; then echo 'Would remove: /fixture/Cellar/redis/7 (2MB)'; fi
        exit 0 ;;
      update:) echo update >> "$dir/log"; /usr/bin/touch "$dir/drift"; exit 0 ;;
      cleanup:|upgrade:*|bundle:*|services:stop|uninstall:*|pin:*)
        echo "$*" >> "$dir/log"
        if [ "$2" = --formula ]; then
          for i in $(/usr/bin/jot 200); do [ ! -e "$dir/hold" ] && break; /bin/sleep 0.025; done
        fi
        exit 0 ;;
      list:--formula|list:--cask)
        if [ -f "$dir/missing-inventory" ]; then echo '{}'; exit 0; fi
        if [ -f "$dir/invalid-$2" ]; then echo '{"formulae":[{"name":" "}],"casks":[{}]}'; exit 0; fi
        [ ! -f "$dir/fail-$2" ] || exit 2
        if [ "$2" = --formula ] && [ -f "$dir/installed" ]; then
          echo '{"formulae":[{"name":"jq","versions":["1"]}]}'; exit 0
        fi ;;
      tap:)
        if [ -f "$dir/invalid-tap" ]; then echo 'invalid tap output'; exit 0; fi
        [ ! -f "$dir/fail-tap" ] || exit 2 ;;
    esac
    """#

    override func setUp() async throws {
        harness = try await AppTestHarness(overrides: Self.script)
        other = try FakeBrew(overrides: Self.script)
        try harness.fake.setOutdated(formulae: ["jq"], casks: ["iterm2"])
        try other.setOutdated(formulae: ["jq"], casks: ["iterm2"])
        await harness.assertUsingDouble()
    }

    override func tearDown() async throws {
        await harness?.tearDown()
        other?.cleanUp()
    }

    private func log(_ brew: FakeBrew) -> [String] {
        let text = try? String(contentsOf: brew.directory.appendingPathComponent("log"), encoding: .utf8)
        return (text ?? "").split(separator: "\n").map(String.init)
    }

    private func chooseBoth() async throws -> UpgradeSelection {
        await app.updates.refresh()
        for row in app.updates.updates { app.updates.setSelected(true, for: row) }
        return try XCTUnwrap(app.updates.selectionForConfirmation())
    }

    func testPackageAndServiceActionsRejectPrefixDriftEvenAfterRefreshingUpdates() async throws {
        await app.prepare()
        XCTAssertTrue(app.library.isInstalled(name: "wget", kind: .formula))
        XCTAssertTrue(app.services.services.contains { $0.name == "redis" })
        try Data().write(to: file("moved"))
        await app.updates.refresh()
        await assertMutationsRefused()
    }

    func testPackageAndServiceActionsRejectRetargetedSymlinkEvenWhenOutdatedFailed() async throws {
        let link = file("brew-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: harness.fake.executable)
        app.settings.customHomebrewPath = link.path
        harness.fake.clearOutdated()
        await app.prepare()
        XCTAssertNotNil(app.updates.error)
        XCTAssertTrue(app.library.isInstalled(name: "wget", kind: .formula))
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other.executable)
        await assertMutationsRefused()
    }

    private func assertMutationsRefused() async {
        await app.performServiceAction(.stop, on: "redis")
        await app.uninstallPackage(.init(name: "wget", kind: .formula))
        await app.setPinned(true, formula: "wget")
        await app.refreshHomebrewMetadata()
        XCTAssertEqual(app.history.entries.map { $0.error?.code }, Array(repeating: .homebrewChanged, count: 4))
        XCTAssertTrue(log(harness.fake).isEmpty)
        XCTAssertTrue(log(other).isEmpty)
    }

    func testFailedInitialPrefixCannotBeReplacedByASubsequentCommand() async throws {
        try Data().write(to: file("no-prefix"))
        await app.prepare()
        try FileManager.default.removeItem(at: file("no-prefix"))
        await app.uninstallPackage(.init(name: "wget", kind: .formula))
        XCTAssertEqual(app.history.entries.first?.error?.code, .homebrewChanged)
        XCTAssertTrue(log(harness.fake).isEmpty)
        let saved = await app.changeHomebrewPath(harness.fake.executable.path)
        XCTAssertTrue(saved.valid)
        await app.performServiceAction(.stop, on: "redis")
        XCTAssertEqual(log(harness.fake), ["services stop redis"])
    }

    func testMetadataUpdateDiscardsConfirmedCleanup() async throws {
        await app.prepare()
        await app.cleanup.loadPreview()
        let approved = app.cleanup.previewID
        XCTAssertTrue(app.cleanup.canRunCleanup)
        await app.refreshHomebrewMetadata()
        XCTAssertFalse(app.cleanup.canRunCleanup)
        await app.runCleanup(previewID: approved)
        XCTAssertEqual(log(harness.fake), ["cleanup -n", "update"])
    }

    func testCleanupRechecksPlanAndRequiresNewApprovalAfterDriftOrFailedRead() async throws {
        for marker in ["drift", "fail-preview"] {
            await app.cleanup.loadPreview()
            let approved = app.cleanup.previewID
            try Data().write(to: file(marker))
            await app.runCleanup(previewID: approved)
            XCTAssertEqual(app.cleanup.error?.code, marker == "drift" ? .cleanupPreviewChanged : .cleanupPreviewFailed)
            XCTAssertTrue(app.history.entries.isEmpty)
            XCTAssertNil(app.cleanup.result)
            XCTAssertFalse(app.cleanup.canRunCleanup)
            try FileManager.default.removeItem(at: file(marker))
            await app.runCleanup(previewID: approved)
            XCTAssertFalse(log(harness.fake).contains("cleanup"))
        }
        await app.cleanup.loadPreview()
        await app.runCleanup(previewID: app.cleanup.previewID)
        XCTAssertEqual(log(harness.fake).filter { $0 == "cleanup" }.count, 1)
        XCTAssertEqual(app.cleanup.result?.success, true)
    }

    private func openBrewfile(_ text: String = "brew \"jq\"") async {
        app.brewfile.open(starter: .init(id: "test", title: "Test", description: "", content: text))
        await app.checkBrewfile()
    }

    func testSingleUpgradeRejectsChangedInstallationEvenWithIdenticalVersions() async throws {
        await app.updates.refresh()
        let row = try XCTUnwrap(app.updates.updates.first { $0.name == "jq" })
        let approved = try XCTUnwrap(app.updates.singleUpgradeForConfirmation(row))
        _ = await app.client.setCustomPath(other.executable.path)
        await app.upgradeSelected(approved)
        XCTAssertTrue(log(harness.fake).isEmpty)
        XCTAssertTrue(log(other).isEmpty)
    }

    func testNoAutomaticFallbackForCleanupOrBufferedMutation() async throws {
        let detector = HomebrewDetector(customPath: harness.fake.executable.path, candidatePaths: [other.executable.path],
                                        environment: ["PATH": harness.fake.directory.path])
        let client = HomebrewClient(detector: detector, journal: MutationJournal(directory: harness.directory))
        let subject = AppEnvironment(client: client, settings: app.settings, history: app.history,
                                     favorites: app.favorites, ignoredUpdates: app.ignoredUpdates, updateDriver: nil)
        await subject.cleanup.loadPreview()
        XCTAssertTrue(subject.cleanup.canRunCleanup)
        try Data().write(to: file("unavailable"))
        await subject.runCleanup(previewID: subject.cleanup.previewID)
        XCTAssertEqual(subject.cleanup.error?.code, .homebrewChanged)
        do { _ = try await client.updateMetadata(); XCTFail("Unexpected fallback") }
        catch { XCTAssertEqual(error.code, .homebrewChanged) }
        XCTAssertEqual(log(harness.fake), ["cleanup -n"])
        XCTAssertTrue(log(other).isEmpty)
    }

    func testChangedPrefixRejectsAndConsumesCleanupPreview() async throws {
        await app.cleanup.loadPreview()
        try Data().write(to: file("moved"))
        await app.runCleanup(previewID: app.cleanup.previewID)
        XCTAssertEqual(app.cleanup.error?.code, .homebrewChanged)
        XCTAssertFalse(app.cleanup.canRunCleanup)
        XCTAssertEqual(log(harness.fake), ["cleanup -n"])
    }

    func testRepointingASymlinkWithTheSamePrefixInvalidatesThePreview() async throws {
        let link = file("brew-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: harness.fake.executable)
        let saved = await app.changeHomebrewPath(link.path)
        XCTAssertTrue(saved.valid)
        let installation = try await app.client.detector.installation()
        XCTAssertEqual(installation.prefix, harness.fake.directory.resolvingSymlinksInPath().path)
        await app.cleanup.loadPreview()
        XCTAssertTrue(app.cleanup.canRunCleanup)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other.executable)
        await app.runCleanup(previewID: app.cleanup.previewID)
        XCTAssertEqual(app.cleanup.error?.code, .homebrewChanged)
        XCTAssertEqual(log(harness.fake), ["cleanup -n"])
        XCTAssertTrue(log(other).isEmpty)
    }

    func testSaveAndResetDiscardConfirmationsAndValidationDoesNotPersist() async throws {
        let old = harness.fake.executable.path
        func restored() throws -> String {
            SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: harness.suiteName))).customHomebrewPath
        }
        let draft = await app.client.validate(path: other.executable.path)
        XCTAssertTrue(draft.valid)
        XCTAssertEqual(try restored(), old)
        let restarted = AppEnvironment(settings: app.settings, history: app.history, favorites: app.favorites,
                                       ignoredUpdates: app.ignoredUpdates, updateDriver: nil)
        let selectedAtStartup = await restarted.client.detector.currentCustomPath()
        XCTAssertEqual(selectedAtStartup, old)
        let invalid = await app.changeHomebrewPath(file("invalid").path)
        XCTAssertFalse(invalid.valid)
        XCTAssertEqual(try restored(), old)

        await app.cleanup.loadPreview()
        let preview = app.cleanup.previewID
        let selection = try await chooseBoth()
        await openBrewfile()
        let approved = try XCTUnwrap(app.brewfile.comparison)
        let saved = await app.changeHomebrewPath(other.executable.path)
        XCTAssertTrue(saved.valid)
        XCTAssertEqual(try restored(), other.executable.path)
        XCTAssertFalse(app.cleanup.canRunCleanup)
        XCTAssertTrue(app.updates.selectedIDs.isEmpty)
        XCTAssertNil(app.brewfile.comparison)
        await app.upgradeSelected(selection)
        await app.installMissingFromBrewfile(approved)
        await app.cleanup.loadPreview()
        await app.runCleanup(previewID: preview)
        XCTAssertEqual(log(other), ["cleanup -n"])
        XCTAssertTrue(app.cleanup.canRunCleanup)
        let reset = await app.changeHomebrewPath(nil)
        XCTAssertTrue(reset.valid)
        XCTAssertEqual(try restored(), "")
        XCTAssertFalse(app.cleanup.canRunCleanup)
        XCTAssertEqual(app.system.detection?.path, old)
        XCTAssertFalse(app.library.formulae.isEmpty)
        XCTAssertEqual(app.updates.count, 2)
    }

    func testChangingPathBetweenGroupsCannotRedirectAnUpgrade() async throws {
        let selection = try await chooseBoth()
        try Data().write(to: file("hold"))
        let task = Task { await app.upgradeSelected(selection) }
        let deadline = ContinuousClock.now + .seconds(5)
        while log(harness.fake).isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(app.operations.isRunning)
        let refused = await app.changeHomebrewPath(other.executable.path)
        XCTAssertFalse(refused.valid)
        // Even a change below the UI guard cannot send the second group to another brew.
        await app.client.setCustomPath(other.executable.path)
        try FileManager.default.removeItem(at: file("hold"))
        await task.value
        XCTAssertEqual(log(harness.fake), ["upgrade --formula jq"])
        XCTAssertTrue(log(other).isEmpty)
        XCTAssertEqual(app.operations.progress?.selectedUpgradeResults?.map(\.outcome), [.unverified, .notRun])
    }

    func testBrewfileRequiresEveryRelevantReadEvenWithCachedRows() async throws {
        await app.library.loadAll()
        for marker in ["fail---formula", "fail---cask", "fail-tap", "missing-inventory"] {
            try Data().write(to: file(marker))
            await openBrewfile("tap \"owner/repo\"\nbrew \"jq\"\ncask \"iterm2\"")
            XCTAssertNotNil(app.brewfile.checkError, marker)
            XCTAssertNil(app.brewfile.plan, marker)
            try FileManager.default.removeItem(at: file(marker))
            await app.checkBrewfile()
            XCTAssertNotNil(app.brewfile.comparison)
        }
        try Data().write(to: file("fail-tap"))
        await openBrewfile()
        XCTAssertEqual(app.brewfile.plan?.missing.map(\.name), ["jq"])
        XCTAssertTrue(log(harness.fake).isEmpty)
    }

    func testMalformedInventoryDuringConfirmationCannotStartABundleInstall() async throws {
        for marker in ["invalid---formula", "invalid---cask", "invalid-tap"] {
            await openBrewfile("tap \"owner/repo\"\nbrew \"jq\"\ncask \"iterm2\"")
            let comparison = try XCTUnwrap(app.brewfile.comparison)
            try Data().write(to: file(marker))
            await app.installMissingFromBrewfile(comparison)
            XCTAssertNotNil(app.brewfile.checkError, marker)
            XCTAssertNil(app.brewfile.plan, marker)
            try FileManager.default.removeItem(at: file(marker))
        }
        XCTAssertTrue(log(harness.fake).isEmpty)
        XCTAssertTrue(app.history.entries.isEmpty)
    }

    func testBrewfileRechecksTheConfirmedDocumentPlanAndInstallation() async throws {
        await openBrewfile()
        let original = try XCTUnwrap(app.brewfile.comparison)
        await openBrewfile("brew \"redis\"")
        await app.installMissingFromBrewfile(original)
        await openBrewfile()
        try Data().write(to: file("installed"))
        await app.installMissingFromBrewfile(original)
        XCTAssertEqual(app.brewfile.plan?.isSatisfied, true)
        try FileManager.default.removeItem(at: file("installed"))
        await app.checkBrewfile()
        try Data().write(to: file("fail---formula"))
        await app.installMissingFromBrewfile(original)
        XCTAssertNotNil(app.brewfile.checkError)
        try FileManager.default.removeItem(at: file("fail---formula"))
        await app.checkBrewfile()
        await app.client.setCustomPath(other.executable.path)
        await app.installMissingFromBrewfile(original)
        XCTAssertNil(app.brewfile.plan)
        XCTAssertTrue(log(harness.fake).isEmpty)
        XCTAssertTrue(log(other).isEmpty)
        XCTAssertTrue(app.history.entries.isEmpty)
    }

    func testBrewfileEditedOrDeletedOnDiskRequiresANewConfirmation() async throws {
        let path = file("Brewfile")
        try #"brew "jq""#.write(to: path, atomically: true, encoding: .utf8)
        await app.brewfile.read(at: path.path)
        await app.checkBrewfile()
        let original = try XCTUnwrap(app.brewfile.comparison)

        try #"brew "redis""#.write(to: path, atomically: true, encoding: .utf8)
        await app.installMissingFromBrewfile(original)
        let updated = try XCTUnwrap(app.brewfile.comparison)
        XCTAssertEqual(updated.plan.missing.map(\.name), ["redis"])
        try FileManager.default.removeItem(at: path)
        await app.installMissingFromBrewfile(updated)
        XCTAssertNotNil(app.brewfile.checkError)
        XCTAssertNil(app.brewfile.plan)
        XCTAssertTrue(log(harness.fake).isEmpty)
        XCTAssertTrue(app.history.entries.isEmpty)
    }

    func testReviewRequiresOriginalInstallationButAcceptsLegacyJournal() async throws {
        for legacy in [false, true] {
            let id = UUID()
            _ = try await app.client.updateMetadata(historyID: id)
            await app.client.finishRecording(id, saved: false)
            if legacy {
                let record = file("pending-operation.json")
                var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
                object.removeValue(forKey: "installation")
                try JSONSerialization.data(withJSONObject: object).write(to: record, options: .atomic)
            }
            await app.checkInterruption()
            guard case .needsReview(let entry) = app.recovery else { return XCTFail("Lost record") }
            XCTAssertEqual(entry.installation == nil, legacy)
            if !legacy {
                await app.client.setCustomPath(other.executable.path)
                await app.reviewInterruption()
                XCTAssertEqual(app.recovery, .needsReview(entry))
                XCTAssertTrue(app.history.entries.isEmpty)
                await app.client.setCustomPath(harness.fake.executable.path)
            }
            await app.reviewInterruption()
            XCTAssertEqual(app.recovery, .none)
            XCTAssertEqual(app.history.entries.first?.id, id)
        }
    }
}
