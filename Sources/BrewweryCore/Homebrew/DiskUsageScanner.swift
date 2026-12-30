import Darwin
import Foundation

/// One worker per request. Walking a large Cellar must not occupy either the UI or
/// the shared Homebrew client. Only read file metadata, never open package contents.
actor DiskUsageScanner {
    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private var links = Set<FileID>()
    private var packages = [PackageReference: Int64]()

    func scan(source: HomebrewInstallation, cellar: String, caskroom: String, cache: String,
              configuredCache: String?, installedInfo: @Sendable () async throws -> String) async throws -> DiskUsage {
        let prefix = URL(fileURLWithPath: source.prefix, isDirectory: true)
        let bin = URL(fileURLWithPath: source.resolvedExecutable).deletingLastPathComponent()
        let repository = bin.lastPathComponent == "bin" ? bin.deletingLastPathComponent() : prefix
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let formulae = try root(cellar)
        let casks = try root(caskroom)
        let downloads = try root(cache)
        let cachePath = configuredCache?.nilIfEmpty ?? home.appendingPathComponent("Library/Caches/Homebrew").path
        guard [prefix, repository].contains(where: { $0.appendingPathComponent("Cellar").path == formulae.path }),
              casks.path == prefix.appendingPathComponent("Caskroom").path,
              downloads.path == (try root(cachePath)).path,
              ![home, prefix, formulae, casks].contains(where: { contains(downloads, $0) }),
              ![formulae, casks].contains(where: { contains($0, downloads) })
        else { throw BrewweryError.invalidFilePath("Unexpected Homebrew storage directories.") }

        let cellarBytes = try measure(formulae, kind: .formula)
        let caskBytes = try measure(casks, kind: .cask)
        let cacheBytes = try measure(downloads, kind: nil)
        try Task.checkCancellation()
        let info: String?
        do {
            info = packages.isEmpty ? nil : try await installedInfo()
        } catch let error as BrewweryError where error.code == .homebrewChanged || error.code == .operationCancelled {
            throw error
        } catch {
            // Inventory is optional; a failed read must not erase measured sizes.
            info = nil
        }
        try Task.checkCancellation()
        return try DiskUsage(installation: source, cellar: cellarBytes, caskroom: caskBytes,
                             cache: cacheBytes, sizes: packages, installedJSON: info)
    }

    private func contains(_ directory: URL, _ path: URL) -> Bool {
        path.pathComponents.starts(with: directory.pathComponents)
    }

    private func root(_ output: String) throws -> URL {
        let path = output.trimmed
        let components = path.split(separator: "/")
        guard path.hasPrefix("/"), !components.isEmpty, !path.contains("\0"), !path.contains(where: \.isNewline),
              !components.contains(".."), !components.contains(".") else { throw BrewweryError.invalidFilePath(path) }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        // Resolve prefix aliases (e.g. /var), but leave the root itself for lstat.
        return url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent, isDirectory: true)
    }

    private func measure(_ root: URL, kind: PackageKind?) throws -> Int64 {
        try Task.checkCancellation()
        var folder = stat()
        guard lstat(root.path, &folder) == 0 else {
            if errno == ENOENT { return 0 } // e.g. no casks installed yet
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard folder.st_mode & S_IFMT == S_IFDIR else { throw BrewweryError.invalidFilePath(root.path) }
        var failure: Error?
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [], options: [],
            errorHandler: { _, error in failure = error; return false }
        ) else { throw BrewweryError.invalidFilePath(root.path) }

        var bytes: Int64 = 0
        var package: PackageReference?
        for case let url as URL in entries {
            try Task.checkCancellation()
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let type = info.st_mode & S_IFMT
            if entries.level == 1 {
                package = type == S_IFDIR && info.st_dev == folder.st_dev && !url.lastPathComponent.hasPrefix(".")
                    ? kind.map { PackageReference(name: url.lastPathComponent, kind: $0) } : nil
                if let package { packages[package] = 0 }
            }
            // DirectoryEnumerator does not descend into symlinks. Skip mounted trees too.
            if type == S_IFDIR && info.st_dev != folder.st_dev { entries.skipDescendants() }
            guard type == S_IFREG, info.st_dev == folder.st_dev else { continue }
            if info.st_nlink > 1, !links.insert(FileID(device: info.st_dev, inode: info.st_ino)).inserted { continue }
            let allocated = Int64(info.st_blocks) * 512
            bytes += allocated
            if let package { packages[package, default: 0] += allocated }
        }
        if let failure { throw failure }
        return bytes
    }
}
