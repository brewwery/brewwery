import BrewweryCore
import SwiftUI

/// Cleanup is preview-first by design: `brew cleanup` is only reachable after
/// `brew cleanup -n` has listed what would be removed.
@MainActor
@Observable
final class CleanupModel {
    private(set) var preview: CleanupPreview?
    private(set) var result: CleanupResult?
    private(set) var isPreviewing = false
    private(set) var error: BrewweryError?
    private(set) var errorTitle: LocalizedStringResource = "Failed to preview cleanup"
    private(set) var diskUsage: DiskUsage?
    var selectedPackages = Set<PackageReference>()
    var packageFilter = ""
    private(set) var scanError: BrewweryError?
    private var scanTask: Task<Void, Never>?
    var isScanning: Bool { scanTask != nil }
    private(set) var isCancellingScan = false

    private let client: HomebrewClient
    private var installation: HomebrewInstallation?
    private(set) var previewID = UUID()

    init(client: HomebrewClient) {
        self.client = client
    }

    /// The Run button stays disabled until a preview has found something to remove.
    var canRunCleanup: Bool { installation != nil && preview?.items.isEmpty == false }

    /// Owned by the model so that navigation doesn't restart or cancel the scan.
    func startScan() {
        guard !isScanning, !isPreviewing else { return }
        invalidate()
        let id = previewID
        scanTask = Task(priority: .utility) { [weak self, client] in
            defer {
                self?.isCancellingScan = false
                self?.scanTask = nil
            }
            do {
                let report = try await client.diskUsage()
                guard self?.previewID == id, !Task.isCancelled else { return }
                self?.diskUsage = report
            } catch {
                guard self?.previewID == id, !Task.isCancelled else { return }
                self?.scanError = .unknown(error)
            }
        }
    }

    func invalidate() {
        // Retain the slot until the previous worker and its brew process have exited.
        if let scanTask {
            isCancellingScan = true
            scanTask.cancel()
        }
        clearDiskUsage()
        scanError = nil
        resetPreview()
    }

    private func clearDiskUsage() {
        diskUsage = nil
        selectedPackages.removeAll()
        packageFilter = ""
    }

    private func resetPreview() {
        previewID = UUID()
        installation = nil
        preview = nil
        isPreviewing = false
        error = nil
        errorTitle = "Failed to preview cleanup"
        result = nil
    }

    func loadPreview() async {
        if isScanning { invalidate() } else { resetPreview() }
        let id = previewID
        isPreviewing = true
        defer { if previewID == id { isPreviewing = false } }

        do {
            await scanTask?.value
            guard previewID == id, !Task.isCancelled else { return }
            let source = try await client.detector.installation()
            let fresh = try await HomebrewInstallation.$expected.withValue(source) {
                try await client.cleanupPreview()
            }
            guard previewID == id else { return }
            if diskUsage?.installation != source { clearDiskUsage() }
            diskUsage?.estimatedCleanup = fresh.totalSize
            installation = source
            preview = fresh
        } catch {
            if previewID == id {
                self.error = .unknown(error)
                if self.error?.code == .homebrewChanged { clearDiskUsage() }
                diskUsage?.estimatedCleanup = nil
            }
        }
    }

    func applyResult(_ result: CleanupResult) {
        self.result = result
        preview = nil
    }

    func applyFailure(_ error: BrewweryError) {
        preview = nil
        errorTitle = switch error.code {
        case .operationCancelled: "Cleanup cancelled"
        case .operationTimeout: "Cleanup timed out"
        case .cleanupPreviewFailed: "Failed to preview cleanup"
        case .cleanupPreviewChanged: "Cleanup preview changed"
        default: "Cleanup failed"
        }
        self.error = error
    }

    func takePreviewForRun(_ id: UUID) -> (installation: HomebrewInstallation, preview: CleanupPreview)? {
        guard id == previewID, canRunCleanup, !isPreviewing, !isScanning, let installation, let preview else { return nil }
        clearDiskUsage()
        self.preview = nil
        self.installation = nil
        return (installation, preview)
    }
}
