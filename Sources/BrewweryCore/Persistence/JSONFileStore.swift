import Darwin
import Foundation

private enum JSONFileIO {
    static let queue = DispatchQueue(label: "com.brewwery.json-persistence", qos: .utility)

    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

/// `~/Library/Application Support/Brewwery/`, the native equivalent of the Electron
/// `userData` directory the legacy app used for its settings file.
func brewweryApplicationSupportDirectory() -> URL {
    let base = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first ?? FileManager.default.homeDirectoryForCurrentUser
    return base.appendingPathComponent("Brewwery", isDirectory: true)
}

/// Small atomic JSON file store used for data that outgrows `UserDefaults` — today the
/// operation history and the favourites list.
struct JSONFileStore<Value: Codable & Sendable>: Sendable {
    let url: URL

    init(fileName: String, directory: URL = brewweryApplicationSupportDirectory()) {
        self.url = directory.appendingPathComponent(fileName)
    }

    func load(normalize: @escaping @Sendable (Value) -> Value = { $0 }) async throws -> Value? {
        try await JSONFileIO.run {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try normalize(decode(Data(contentsOf: url)))
        }
    }

    private func decode(_ data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Value.self, from: data)
    }

    func save(_ value: Value) async throws {
        try await JSONFileIO.run { try write(value) }
    }

    /// A stable sibling lock survives atomic replacement of the JSON. Unlike save,
    /// an edit cannot be applied to an unreadable base, even if a backup is possible.
    func update(default empty: Value, _ edit: @escaping @Sendable (inout Value) -> Void) async throws -> Value {
        try await JSONFileIO.run {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK, 0o600)
            guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            var current: Value
            do { current = try decode(Data(contentsOf: url)) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { current = empty }
            edit(&current)
            try replace(current)
            return current
        }
    }

    private func write(_ value: Value) throws {
        // Never overwrite corrupt data until an untouched recovery copy exists.
        if FileManager.default.fileExists(atPath: url.path) {
            let previous = try Data(contentsOf: url)
            if (try? decode(previous)) == nil {
                let backup = url.appendingPathExtension("unreadable-\(UUID().uuidString).bak")
                try FileManager.default.copyItem(at: url, to: backup)
            }
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try replace(value)
    }

    private func replace(_ value: Value) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}
