import Darwin
import Foundation

public struct InterruptedMutation: Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: HistoryOperationKind
    public let command: String
    /// Absent in 1.2.0 journals. Only compare this value; never execute a stored path.
    public let installation: HomebrewInstallation?
    public let startedAt: Date
    fileprivate let group: pid_t
    fileprivate let boot: String
    fileprivate let leaderStart: UInt64
}

public enum MutationRecovery: Equatable, Sendable {
    case none, busy, unavailable
    case running(InterruptedMutation), needsReview(InterruptedMutation)
}

/// The lock inode never moves. The JSON is replaced atomically and contains display data,
/// never an executable instruction. Only the originating runner can signal its children.
public struct MutationJournal: Sendable {
    private let directory: URL
    private var recordURL: URL { directory.appendingPathComponent("pending-operation.json") }

    public init(directory: URL? = nil) {
        self.directory = directory ?? brewweryApplicationSupportDirectory()
    }

    public func inspect() -> MutationRecovery {
        do {
            guard let lock = try lock(shared: true) else { return .busy }
            defer { try? lock.close() }
            guard let entry = try load() else { return .none }
            return try isAlive(entry) ? .running(entry) : .needsReview(entry)
        } catch { return .unavailable }
    }

    /// Keep writers out for the entire observation, not just while inspecting
    /// the journal. A pending record may belong to a still-running orphan.
    func reserveSnapshot() throws -> FileHandle {
        guard let lock = try lock(shared: true) else { throw BrewweryError.operationInProgress }
        do {
            guard try load() == nil else { throw BrewweryError.recoveryRequired }
            return lock
        } catch {
            try? lock.close()
            throw error
        }
    }

    public func acknowledge(_ id: UUID) throws {
        guard let lock = try lock() else { throw BrewweryError.operationInProgress }
        defer { try? lock.close() }
        guard let entry = try load() else { return }
        guard entry.id == id, try !isAlive(entry) else { throw BrewweryError.operationInProgress }
        try FileManager.default.removeItem(at: recordURL)
    }

    struct Lease: Sendable {
        let id: UUID
        let lock: FileHandle
        let record: URL
        func finish() {
            // A failed unlink leaves a reviewable record, never a silently lost operation.
            do { try FileManager.default.removeItem(at: record) }
            catch { Log.process.error("Could not clear the completed operation record") }
            try? lock.close()
        }
    }

    func start(_ command: HomebrewCommand, id: UUID, installation: HomebrewInstallation, arguments: [String],
               environment: [String: String]) throws -> (ChildProcess, Lease) {
        guard let lock = try lock() else { throw BrewweryError.operationInProgress }
        var handedOff = false
        defer { if !handedOff { try? lock.close() } }
        if let previous = try load() {
            if try isAlive(previous) { throw BrewweryError.operationInProgress }
            throw BrewweryError.recoveryRequired
        }
        // Reserve an actual kernel process group *before* brew can start, not a PID written
        // after spawn. cat receives no data; EOF releases it even if the parent is SIGKILLed.
        // Once brew joins, its group survives the anchor, including any in-group helpers.
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw POSIXError(.EIO) }
        defer { close(ends[0]); close(ends[1]) }
        guard ends.allSatisfy({ fcntl($0, F_SETFD, FD_CLOEXEC) == 0 }) else { throw POSIXError(.EIO) }
        let anchor = try ChildProcess.spawn(executablePath: "/bin/cat", arguments: [],
                                            environment: [:], input: ends[0])
        Task.detached { _ = await anchor.waitForExit() }
        guard let start = try Self.processStart(anchor.pid) else { throw POSIXError(.ESRCH) }
        let entry = InterruptedMutation(id: id, kind: command.historyKind,
                                        command: command.historyKind == .brewfileInstall ? "brew bundle install --no-upgrade" : command.displayCommand(),
                                        installation: installation, startedAt: Date(), group: anchor.pid,
                                        boot: try Self.bootID(), leaderStart: start)
        try JSONEncoder().encode(entry).write(to: recordURL, options: .atomic)
        let child: ChildProcess
        do {
            child = try ChildProcess.spawn(executablePath: installation.executable, arguments: arguments,
                                           environment: environment, group: anchor.pid)
        } catch {
            try FileManager.default.removeItem(at: recordURL)
            throw error
        }
        handedOff = true
        return (child, Lease(id: id, lock: lock, record: recordURL))
    }

    private func lock(shared: Bool = false) throws -> FileHandle? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("operation.lock").path,
                      O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard flock(fd, (shared ? LOCK_SH : LOCK_EX) | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK { return nil }
            throw POSIXError(.init(rawValue: code) ?? .EIO)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func load() throws -> InterruptedMutation? {
        do {
            let entry = try JSONDecoder().decode(InterruptedMutation.self, from: Data(contentsOf: recordURL))
            guard entry.group > 1, entry.leaderStart > 0, UUID(uuidString: entry.boot) != nil else {
                throw POSIXError(.EINVAL)
            }
            return entry
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func isAlive(_ entry: InterruptedMutation) throws -> Bool {
        guard try Self.bootID() == entry.boot else { return false }
        if kill(-entry.group, 0) != 0 {
            if errno == ESRCH { return false }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        // A surviving group need not have a leader. If there is one it must not be a
        // recycled PID from an unrelated, newer group.
        return try Self.processStart(entry.group).map { $0 == entry.leaderStart } ?? true
    }

    private static func processStart(_ pid: pid_t) throws -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            if errno == ESRCH { return nil }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private static func bootID() throws -> String {
        var value = [CChar](repeating: 0, count: 64)
        var length = value.count
        guard sysctlbyname("kern.bootsessionuuid", &value, &length, nil, 0) == 0,
              let uuid = value.withUnsafeBufferPointer({ UUID(uuidString: String(cString: $0.baseAddress!)) })
        else { throw POSIXError(.EIO) }
        return uuid.uuidString
    }
}

private extension HomebrewCommand {
    var historyKind: HistoryOperationKind {
        switch self {
        case .install: .install
        case .uninstall: .uninstall
        case .upgrade, .upgradeSelected, .upgradeAll: .upgrade
        case .update: .brewUpdate
        case .addTap, .removeTap: .tap
        case .pin, .unpin: .pin
        case .cleanup: .cleanup
        case .service: .service
        case .bundleInstall: .brewfileInstall
        default: preconditionFailure("Only mutations are journaled")
        }
    }
}
