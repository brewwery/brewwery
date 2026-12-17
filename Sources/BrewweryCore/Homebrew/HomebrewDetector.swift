import Darwin
import Foundation

/// A confirmation belongs to a specific executable and prefix, never just "whatever brew resolves to".
public struct HomebrewInstallation: Hashable, Codable, Sendable {
    public let executable: String
    public let resolvedExecutable: String
    public let prefix: String

    // Inherited by child tasks for the entire operation, including preflight and final inventory.
    @TaskLocal public static var expected: HomebrewInstallation?
}

/// Locates and validates the `brew` executable.
///
/// Search order, ported from `system.rs::detect_homebrew`:
/// 1. a validated custom path, when one is configured;
/// 2. `/opt/homebrew/bin/brew` (Apple Silicon), then `/usr/local/bin/brew` (Intel);
/// 3. `brew` resolved from `PATH` via `/usr/bin/which`.
///
/// A saved path is an explicit choice. Reset is required to resume automatic discovery.
public actor HomebrewDetector {
    /// `BREW_PATHS` — checked in this order.
    public static let standardPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    private var customPath: String?
    private var automaticPath: String?
    /// The fixed locations probed after the custom path. Injectable so an Intel-only layout
    /// or a Mac without Homebrew can be reproduced on any machine.
    private let candidatePaths: [String]
    /// Environment used for the `PATH` lookup and for probing executables.
    private let environment: [String: String]

    public init(
        customPath: String? = nil,
        candidatePaths: [String] = HomebrewDetector.standardPaths,
        environment: [String: String] = HomebrewEnvironment.values()
    ) {
        self.customPath = customPath.flatMap { $0.isEmpty ? nil : $0 }
        self.candidatePaths = candidatePaths
        self.environment = environment
    }

    public func currentCustomPath() -> String? { customPath }

    /// Applies a custom path after validating it. An invalid path is not stored.
    @discardableResult
    public func setCustomPath(_ path: String) -> BrewPathValidationResult {
        let validation = Self.validate(path: path)
        if validation.valid {
            customPath = validation.path
            Log.homebrew.info("Custom Homebrew path applied")
        }
        return validation
    }

    public func clearCustomPath() {
        customPath = nil
        automaticPath = nil
    }

    /// A missing saved installation must not silently authorize writes to another one.
    @discardableResult
    public func applyStoredCustomPath(_ path: String?) -> BrewPathValidationResult? {
        guard let path, !path.isEmpty else {
            clearCustomPath()
            return nil
        }
        let validation = setCustomPath(path)
        if !validation.valid { customPath = path }
        return validation
    }

    public func detect() -> BrewDetectionResult {
        let checkedPaths = checkedPaths()
        let path: String?
        if customPath != nil {
            path = validatedCustomPath()
        } else if let automaticPath {
            path = FileManager.default.isExecutableFile(atPath: automaticPath) ? automaticPath : nil
        } else {
            path = firstExistingCandidate() ?? pathFromWhich()
            automaticPath = path
        }
        let found = path != nil

        return BrewDetectionResult(
            found: found,
            path: path,
            checkedPaths: checkedPaths,
            error: found ? nil : (customPath != nil || automaticPath != nil ? .homebrewChanged : .homebrewNotFound)
        )
    }

    /// The executable to run, without falling through to a different installation.
    public func executableURL() throws(BrewweryError) -> URL {
        let detection = detect()
        guard let path = detection.path else { throw detection.error ?? .homebrewNotFound }
        return URL(fileURLWithPath: path)
    }

    public func installation() throws(BrewweryError) -> HomebrewInstallation {
        // Homebrew derives its prefix from the invocation path, which can be a symlink on Intel.
        let executable = try executableURL().standardizedFileURL.path
        let resolved = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        if let expected = HomebrewInstallation.expected,
           expected.executable != executable || expected.resolvedExecutable != resolved { throw .homebrewChanged }
        guard let probe = try? ProcessOutput.capture(executablePath: executable, arguments: ["--prefix"],
                                                      environment: HomebrewEnvironment.values()),
              probe.success, probe.stdout.hasPrefix("/"), !probe.stdout.contains("\n") else { throw .homebrewChanged }
        let actual = HomebrewInstallation(executable: executable, resolvedExecutable: resolved,
                                          prefix: URL(fileURLWithPath: probe.stdout).resolvingSymlinksInPath().path)
        if let expected = HomebrewInstallation.expected, actual != expected { throw .homebrewChanged }
        return actual
    }

    // MARK: - Internals

    private func validatedCustomPath() -> String? {
        guard let customPath else { return nil }
        return Self.validate(path: customPath).valid ? customPath : nil
    }

    /// `checked_paths()` — the custom path is prepended when it is not already a standard
    /// location, and the literal `"PATH"` marks the final fallback.
    private func checkedPaths() -> [String] {
        var paths = candidatePaths
        if let customPath, !paths.contains(customPath) {
            paths.insert(customPath, at: 0)
        }
        paths.append("PATH")
        return paths
    }

    private func firstExistingCandidate() -> String? {
        candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func pathFromWhich() -> String? {
        guard let output = try? ProcessOutput.capture(
            executablePath: "/usr/bin/which",
            arguments: ["brew"],
            environment: environment
        ), output.success else { return nil }
        let path = output.stdout
        return path.isEmpty ? nil : path
    }

    /// `validate_brew_path_internal` — absolute, existing, a regular file, executable, and
    /// able to answer `brew --version`.
    public nonisolated static func validate(path: String) -> BrewPathValidationResult {
        let normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty, normalized.hasPrefix("/") else {
            return invalid(normalized, .invalidFilePath, "Homebrew path must be an absolute path.")
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDirectory) else {
            return invalid(normalized, .invalidFilePath, "Homebrew executable does not exist.")
        }
        guard !isDirectory.boolValue else {
            return invalid(normalized, .invalidFilePath, "Homebrew path must point to an executable file.")
        }

        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: normalized)
            let permissions = (attributes[.posixPermissions] as? NSNumber)?.int16Value ?? 0
            guard permissions & 0o111 != 0 else {
                return invalid(normalized, .permissionDenied, "Homebrew path is not executable.")
            }
        } catch {
            return invalid(normalized, .permissionDenied, error.localizedDescription)
        }

        do {
            let output = try ProcessOutput.capture(
                executablePath: normalized,
                arguments: ["--version"],
                environment: HomebrewEnvironment.values()
            )
            guard output.success else {
                return invalid(normalized, .brewCommandFailed, output.stderr)
            }
            return BrewPathValidationResult(
                valid: true,
                path: normalized,
                version: output.stdout.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init)
            )
        } catch {
            return invalid(normalized, .brewCommandFailed, error.localizedDescription)
        }
    }

    private static func invalid(
        _ path: String,
        _ code: BrewweryErrorCode,
        _ message: String
    ) -> BrewPathValidationResult {
        BrewPathValidationResult(
            valid: false,
            path: path,
            version: nil,
            error: BrewweryError(code: code, message: message)
        )
    }
}
