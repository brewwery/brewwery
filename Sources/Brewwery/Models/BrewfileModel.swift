import BrewweryCore
import SwiftUI

/// Where the open Brewfile came from.
enum BrewfileSource: Equatable {
    case exported
    case file(String)
    case starter(String)

    var displayName: LocalizedStringResource {
        switch self {
        case .exported: "This Mac's current setup"
        case .file(let path): "\(path)"
        case .starter(let title): "Starter: \(title)"
        }
    }

    var contentsTitle: LocalizedStringResource {
        switch self {
        case .exported: "Generated Brewfile"
        case .file: "Brewfile contents"
        case .starter: "Starter contents"
        }
    }
}

/// `hooks/use-brewfile.ts`.
@MainActor
@Observable
final class BrewfileModel {
    private(set) var document: BrewfileDocument?
    /// Only opening a document starts a new view task. Re-reading it during a check must not cancel that check.
    private(set) var documentID = UUID()
    /// Where `document` came from, shown above the comparison.
    private(set) var source: BrewfileSource?
    private(set) var isWorking = false
    private(set) var error: BrewweryError?

    struct Comparison: Equatable {
        let document: BrewfileDocument
        let installation: HomebrewInstallation
        let plan: BrewfilePlan
    }
    private(set) var comparison: Comparison?
    var plan: BrewfilePlan? { comparison?.plan }
    private(set) var checkError: BrewweryError?
    private(set) var isChecking = false
    private var checkID = UUID()

    private let client: HomebrewClient

    init(client: HomebrewClient) {
        self.client = client
    }

    func groupedEntries() -> [BrewfileEntryKind: [BrewfileEntry]] {
        Dictionary(grouping: document?.entries ?? [], by: \.kind)
    }

    /// `brew bundle dump --force --file=<temp>` followed by a read-back of the result.
    func export() async -> HistoryEntry {
        invalidate()
        isWorking = true
        error = nil
        defer { isWorking = false }

        let command = "brew bundle dump --force --file=<temp>"

        do {
            let document = try await client.exportBrewfile()
            self.document = document
            source = .exported
            documentID = UUID()
            return HistoryEntry(
                kind: .brewfileExport,
                status: .success,
                title: String(localized: "Brewfile exported"),
                command: command,
                target: document.path,
                stdout: document.rawContent,
                details: String(localized: "\(document.entries.count) entries")
            )
        } catch {
            self.error = error
            return HistoryEntry(
                kind: .brewfileExport,
                status: .failed,
                title: String(localized: "Brewfile export failed"),
                command: command,
                stderr: error.raw,
                error: error
            )
        }
    }

    /// Reads a Brewfile the user chose. Reading is not logged to history — the legacy app
    /// logged exports only, because a read changes nothing.
    func read(at path: String) async {
        invalidate()
        isWorking = true
        error = nil
        defer { isWorking = false }

        do {
            document = try await client.readBrewfile(at: path)
            source = .file(path)
            documentID = UUID()
        } catch {
            self.error = error
        }
    }

    /// Opens one of the bundled starter Brewfiles, so it can be compared and installed
    /// like a file from disk.
    func open(starter: StarterBrewfile) {
        guard !isWorking else { return }
        error = nil
        document = BrewfileDocument(path: nil, entries: BrewfileParser.parse(starter.content), rawContent: starter.content)
        source = .starter(String(localized: starter.title))
        documentID = UUID()
        invalidate()
    }

    func invalidate() {
        checkID = UUID()
        comparison = nil
        checkError = nil
        isChecking = false
    }

    /// A missing read is not an empty installation. Query only the kinds this document needs.
    @discardableResult
    func check() async -> Comparison? {
        invalidate()
        guard var document, !isWorking, error == nil else { return nil }
        let id = checkID
        isChecking = true
        defer { if checkID == id { isChecking = false } }
        do {
            if case .file(let path) = source {
                document = try await client.readBrewfile(at: path)
                guard id == checkID, !Task.isCancelled else { return nil }
                self.document = document
            }
            let installation = try await client.detector.installation()
            let kinds = Set(document.entries.map(\.kind))
            let plan = try await HomebrewInstallation.$expected.withValue(installation) {
                let formulae = kinds.contains(.brew) ? try await client.installedFormulae() : []
                let casks = kinds.contains(.cask) ? try await client.installedCasks() : []
                let taps = kinds.contains(.tap) ? try await client.taps() : []
                for tap in taps { try HomebrewIdentifier.validateTapName(tap.name) }
                return BrewfilePlan.make(entries: document.entries, installedFormulae: formulae,
                                         installedCasks: casks, installedTaps: taps)
            }
            guard id == checkID, !Task.isCancelled else { return nil }
            let checked = Comparison(document: document, installation: installation, plan: plan)
            comparison = checked
            return checked
        } catch {
            if id == checkID { checkError = .unknown(error) }
            return nil
        }
    }
}
