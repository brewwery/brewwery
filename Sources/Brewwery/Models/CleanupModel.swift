import BrewweryCore
import SwiftUI

/// `hooks/use-cleanup.ts`.
///
/// Cleanup is preview-first by design: `brew cleanup` is only reachable after
/// `brew cleanup -n` has listed what would be removed.
@MainActor
@Observable
final class CleanupModel {
    private(set) var preview: CleanupPreview?
    private(set) var result: CleanupResult?
    private(set) var isPreviewing = false
    private(set) var error: BrewweryError?

    private let client: HomebrewClient
    private var installation: HomebrewInstallation?
    private(set) var previewID = UUID()

    init(client: HomebrewClient) {
        self.client = client
    }

    /// The Run button stays disabled until a preview has found something to remove.
    var canRunCleanup: Bool { installation != nil && preview?.items.isEmpty == false }

    func invalidate() {
        previewID = UUID()
        installation = nil
        preview = nil
        isPreviewing = false
        error = nil
        result = nil
    }

    func loadPreview() async {
        invalidate()
        let id = previewID
        isPreviewing = true
        defer { if previewID == id { isPreviewing = false } }

        do {
            let source = try await client.detector.installation()
            let fresh = try await HomebrewInstallation.$expected.withValue(source) {
                try await client.cleanupPreview()
            }
            guard previewID == id else { return }
            installation = source
            preview = fresh
        } catch {
            if previewID == id { self.error = .unknown(error) }
        }
    }

    func applyResult(_ result: CleanupResult) {
        self.result = result
        preview = nil
    }

    func applyFailure(_ error: BrewweryError) {
        preview = nil
        self.error = error
    }

    func takePreviewForRun(_ id: UUID) -> HomebrewInstallation? {
        guard id == previewID, canRunCleanup, !isPreviewing else { return nil }
        preview = nil
        defer { installation = nil }
        return installation
    }
}
